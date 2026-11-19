%%%
%%% %CopyrightBegin%
%%%
%%% Copyright the University of Glasgow 2026. All Rights Reserved.
%%%
%%% Licensed under the Apache License, Version 2.0 (the "License");
%%% you may not use this file except in compliance with the License.
%%% You may obtain a copy of the License at
%%%
%%%     http://www.apache.org/licenses/LICENSE-2.0
%%%
%%% Unless required by applicable law or agreed to in writing, software
%%% distributed under the License is distributed on an "AS IS" BASIS,
%%% WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
%%% See the License for the specific language governing permissions and
%%% limitations under the License.
%%%
%%% %CopyrightEnd%
%%% Original: https://github.com/erlang/otp/blob/OTP-29.1.2/lib/stdlib/src/gen_server.erl
-module(mini_gen_server).
-moduledoc """
A minimal gen_server: calls and casts only.

Use `call_in/2` and `cast_in/1` to describe the messages a server accepts, and
`pid_of/1` around their union to describe a server PID. Give each request
with a different reply type its own call alternative. The reply argument
of `call_in/2` is the full message, such as `{reply, integer()}`.

Left out on purpose:

- `handle_info`
- system messages
- code change
- hibernation
- timeouts in callback returns
- global and via names

Replies carry no reference, so a caller that catches a call timeout and calls
again could receive the late reply; `call/2` waits with `infinity`.
""".
-author("laura").

%%% Includes.
-include("interfacer.hrl").

%%% Public API.
-export([start/3, start/4, start_link/3, start_link/4]).
-export([call/2, call/3, cast/2, reply/2]).

%%% Internal exports.
-export([init_it/4]).

%%% Public types.
-export_type([call_in/2, cast_in/1, info_in/1]).
-export_type([gen_server_pid/3, gen_server_pid/4, gen_server_in/3, gen_server_in/4, from/1]).

%% Used only by -interface below; exported so that erlc does not warn it is unused.
-export_type([server_in/0]).

%% How the server loop hands each message of a callback module's interface to a
%% callback, read by Interfacer: {Tag, Callback, Arity, Positions}, where argument
%% K of the callback is element nth(K, Positions) of the message.
-dispatch([{call, handle_call, 3, [3, 2]}, {cast, handle_cast, 2, [2]}]).

-interface([{init_it, server_in}, {call, client_in}, {do_start, client_in}]).


%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

-doc "A call whose caller accepts the full reply message type `ReplyMessage`.".
-type call_in(Request, ReplyMessage) :: {call, pid_of(ReplyMessage), Request}.

-doc "A cast carrying `Message`.".
-type cast_in(Message) :: {cast, Message}.

-doc "An unwrapped message. This alias does not add handle_info support.".
-type info_in(Message) :: Message.

-doc "Pid of a client waiting for a reply with payload `Payload`.".
-type from(Payload) :: pid_of({reply, Payload}).

-doc "Calls, casts, and raw info messages for a process implementing this interface.".
-type gen_server_in(Request, ReplyMessage, Cast, Info) ::
  call_in(Request, ReplyMessage) | cast_in(Cast) | info_in(Info).

-doc "Pid of a process with the structural call, cast, and info interface.".
-type gen_server_pid(Request, ReplyMessage, Cast, Info) ::
  pid_of(gen_server_in(Request, ReplyMessage, Cast, Info)).

-doc "Call and cast messages; the second argument is the reply payload.".
-type gen_server_in(Request, Payload, Cast) ::
  call_in(Request, {reply, Payload}) | cast_in(Cast).

-doc "Pid of a server that accepts calls and casts; the second argument is the reply payload.".
-type gen_server_pid(Request, Payload, Cast) ::
  pid_of(gen_server_in(Request, Payload, Cast)).

%%% Interfaces of the server process and of the processes that call it.

-doc "The server process before its callback module is known.".
-type server_in() :: gen_server_in(term(), term(), term()).

-doc "Result of starting a server.".
-type start_result() :: {ok, pid()} | {error, term()}.

-doc "A process that starts or calls a server.".
-type client_in() :: {reply, term()}
| {started, pid(), start_result()}
| {'DOWN', reference(), process, term(), term()}.


%%% ----------------------------------------------------------------------------
%%% Callbacks.
%%% ----------------------------------------------------------------------------

-doc "Initializes the server state.".
-callback init(Args :: term()) -> {ok, State :: term()} | {stop, Reason :: term()}.

-doc "The callback return forms, parameterized by the reply payload.".
-type handle_call_result(Reply) ::
  {reply, Reply, NewState :: term()}
  | {noreply, NewState :: term()}
  | {stop, Reason :: term(), Reply, NewState :: term()}
  | {stop, Reason :: term(), NewState :: term()}.

%% Ordinary Erlang type checkers see from/1 as pid(), so they cannot
%% infer a Reply parameter from From. Interfacer uses handle_call_result/1 with
%% the reply type in the declared interface instead.
-doc "Handles a call, whose reply goes to `From`.".
-callback handle_call(Request :: term(), From :: from(term()), State :: term()) ->
  handle_call_result(term()).

-doc "Handles a cast.".
-callback handle_cast(Msg :: term(), State :: term()) ->
  {noreply, NewState :: term()} | {stop, Reason :: term(), NewState :: term()}.

-doc "Cleans up before the server stops.".
-callback terminate(Reason :: term(), State :: term()) -> term().

-optional_callbacks([terminate/2]).


%%% ----------------------------------------------------------------------------
%%% Starting.
%%% ----------------------------------------------------------------------------

%%% The options argument is accepted for compatibility and ignored.

-doc "Starts a server running the callback module `Mod`.".
-spec start(module(), term(), list()) -> start_result().
start(Mod, Args, _Opts) ->
  do_start(nolink, undefined, Mod, Args).

-doc "Starts a server running the callback module `Mod`, registered as `Name`.".
-spec start({local, atom()}, module(), term(), list()) -> start_result().
start({local, Name}, Mod, Args, _Opts) ->
  do_start(nolink, Name, Mod, Args).

-doc "Starts a server running the callback module `Mod`, linked to the caller.".
-spec start_link(module(), term(), list()) -> start_result().
start_link(Mod, Args, _Opts) ->
  do_start(link, undefined, Mod, Args).

-doc """
Starts a server running the callback module `Mod`, registered as `Name` and
linked to the caller.
""".
-spec start_link({local, atom()}, module(), term(), list()) -> start_result().
start_link({local, Name}, Mod, Args, _Opts) ->
  do_start(link, Name, Mod, Args).

-doc "Spawns the server and waits for it to start.".
-spec do_start(link | nolink, atom(), module(), term()) -> start_result().
do_start(Link, Name, Mod, Args) ->
  Starter = self(),
  Pid =
    case Link of
      link -> spawn_link(?MODULE, init_it, [Starter, Name, Mod, Args]);
      nolink -> spawn(?MODULE, init_it, [Starter, Name, Mod, Args])
    end,
  Ref = erlang:monitor(process, Pid),
  receive
    {started, Pid, Result} ->
      erlang:demonitor(Ref, [flush]),
      Result;
    {'DOWN', Ref, process, Pid, Reason} ->
      {error, Reason}
  end.

-doc "Registers the server, initializes it and runs its loop.".
-spec init_it(pid_of(client_in()), atom(), module(), term()) -> ok.
init_it(Starter, Name, Mod, Args) ->
  case register_name(Name) of
    true ->
      case Mod:init(Args) of
        {ok, State} ->
          Starter ! {started, self(), {ok, self()}},
          loop(Mod, State);
        {stop, Reason} ->
          Starter ! {started, self(), {error, Reason}},
          exit(Reason)
      end;
    {false, Pid} ->
      Starter ! {started, self(), {error, {already_started, Pid}}},
      ok
  end.

-doc "Registers the server under `Name`, unless `undefined`.".
-spec register_name(atom()) -> true | {false, pid() | undefined}.
register_name(undefined) ->
  true;
register_name(Name) ->
  try register(Name, self())
  catch error:badarg -> {false, whereis(Name)}
  end.


%%% ----------------------------------------------------------------------------
%%% Server loop.
%%% ----------------------------------------------------------------------------

-doc "Hands each call and cast to the callback module.".
-spec loop(module(), term()) -> ok.
loop(Mod, State) ->
  receive
    {call, From, Request} ->
      case Mod:handle_call(Request, From, State) of
        {reply, Reply, NewState} ->
          reply(From, Reply),
          loop(Mod, NewState);
        {noreply, NewState} ->
          loop(Mod, NewState);
        {stop, Reason, Reply, NewState} ->
          reply(From, Reply),
          terminate(Mod, Reason, NewState);
        {stop, Reason, NewState} ->
          terminate(Mod, Reason, NewState)
      end;
    {cast, Msg} ->
      case Mod:handle_cast(Msg, State) of
        {noreply, NewState} ->
          loop(Mod, NewState);
        {stop, Reason, NewState} ->
          terminate(Mod, Reason, NewState)
      end
  end.

-doc "Calls the optional `terminate/2` callback and stops.".
-spec terminate(module(), term(), term()) -> ok.
terminate(Mod, Reason, State) ->
  _ =
    case erlang:function_exported(Mod, terminate, 2) of
      true -> try Mod:terminate(Reason, State) catch _:_ -> ok end;
      false -> ok
    end,
  case Reason of
    normal -> ok;
    _ -> exit(Reason)
  end.


%%% ----------------------------------------------------------------------------
%%% Calls, casts and replies.
%%% ----------------------------------------------------------------------------

-doc "Calls the server, waiting for its reply.".
-spec call(Server, Request) -> Reply
  when
  Server :: gen_server_pid(Request, Reply, _) | atom().
call(Server, Request) ->
  call(Server, Request, infinity).

-doc "Calls the server, waiting for its reply up to `Timeout`.".
-spec call(Server, Request, timeout()) -> Reply
  when
  Server :: gen_server_pid(Request, Reply, _) | atom().
call(Server, Request, Timeout) ->
  case where(Server) of
    undefined ->
      exit({noproc, {?MODULE, call, [Server, Request]}});
    Pid ->
      Ref = erlang:monitor(process, Pid),
      Pid ! {call, self(), Request},
      receive
        {reply, Reply} ->
          erlang:demonitor(Ref, [flush]),
          Reply;
        {'DOWN', Ref, process, _, Reason} ->
          exit({Reason, {?MODULE, call, [Server, Request]}})
      after Timeout ->
        erlang:demonitor(Ref, [flush]),
        exit({timeout, {?MODULE, call, [Server, Request]}})
      end
  end.

-doc "Casts a message to the server.".
-spec cast(gen_server_pid(_, _, Msg) | atom(), Msg) -> ok.
cast(Server, Msg) ->
  case where(Server) of
    undefined -> ok;
    Pid -> Pid ! {cast, Msg}, ok
  end.

-doc "Replies to the client of a call.".
-spec reply(from(Reply), Reply) -> ok.
reply(Client, Reply) ->
  Client ! {reply, Reply},
  ok.

-doc "The pid of the server: given, or registered under the name.".
-spec where(gen_server_pid(I, A, I2) | atom()) -> gen_server_pid(I, A, I2) | undefined.
where(Server) when is_atom(Server) -> whereis(Server);
where(Server) -> Server.
