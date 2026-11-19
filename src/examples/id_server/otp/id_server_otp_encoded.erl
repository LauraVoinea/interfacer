%%%-------------------------------------------------------------------
%%% ENCODED form: see include/interfacer.hrl. pid(I) is written pid_of(I)
%%% and -interface f :: I(). is collected into one -interface([...]) at
%%% the top.
%%%
%%% gen_server replaced by mini_gen_server, and the interface written with
%%% mini_gen_server:gen_server_in/3.
%%%
%%% mini_gen_server version of id_server.erl, using mini_gen_server:cast/2
%%% for init and mini_gen_server:call/2 for get. Message and interface types
%%% are exactly those of id_server.erl.
%%%
%%% Adapted from the Codebeam id_server_demo.
%%%
%%% The module has no receive expression. The place of the receive patterns is
%%% taken by mini_gen_server callbacks, while id_server_in declares which
%%% messages may reach the server.
%%%
%%% get()'s pid_of(id_client_in()) payload is carried on every call, but
%%% handle_call/3 does not need it: the call's own From already carries the
%%% reply, so Client is bound and unused. It is kept because the type is kept.
%%%
%%% Errors:
%%%   caught:     "unexpected message" (bad tag in the call argument),
%%%               "type mismatch" (bad pid_of(id_client_in()) payload),
%%%               "callback outside the declared interface";
%%%   not caught: "omitted Id reply" -- behavioural, out of scope;
%%%   changed:    "extra Init request" crashes handle_cast/2
%%%               (function_clause) instead of sitting unmatched:
%%%               mini_gen_server dispatches every cast.
%%%-------------------------------------------------------------------
-module(id_server_otp_encoded).
-behaviour(mini_gen_server).

-include("interfacer.hrl").
%% Processes running this callback module have this interface. The callback
%% specs below are checked against it rather than defining it.
%%
%% This interface declaration takes no function name. Since the callback module is
%% conventionally one process, the declaration goes on the module. The
%% function-level form is used further down, for id_client/1.
-interface(id_server_in).
%%% API.
-export([start_link/0, id_client/1, main/0]).

%%% mini_gen_server callbacks.
-export([init/1, handle_call/3, handle_cast/2]).

-export_type([init/0, get/0, id/0, id_server_in/0, id_client_in/0]).

-interface([{id_client, id_client_in}]).

%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

%%% Messages.

%% ID server.
-type init() :: {init, integer()}.
-type get() :: {get, pid_of(id_client_in())}.
-type id() :: {id, integer()}.

%%% Interfaces.

%% ID server and client.
-type id_server_in() :: mini_gen_server:gen_server_in(get(), id(), init()).
-type id_client_in() :: id().

%%% ----------------------------------------------------------------------------
%%% Server.
%%% ----------------------------------------------------------------------------

%% @doc Starts the Id Server process.
-spec start_link() -> {ok, pid_of(id_server_in())} | {error, term()}.
start_link() ->
  mini_gen_server:start_link(?MODULE, [], []).

%% @doc Starts without an id value; init() is supplied by the first cast.
-spec init([]) -> {ok, undefined}.
init([]) ->
  {ok, undefined}.

%% @doc Handles the one-time Init message.
-spec handle_cast(init(), undefined) -> {noreply, integer()}.
% handle_cast({reset}, _N) ->     % Uncomment for "callback outside the declared
%  {noreply, 0};                 % interface": caught. reset is not in the cast
%                                   component of id_server_in, and the module
%                                   declaration is what this clause is checked
%                                   against, so adding a clause cannot widen it.
handle_cast({init, N}, undefined) ->
  {noreply, N}.

%% @doc Handles Get requests by replying with the next id.
-spec handle_call(get(), mini_gen_server:from(id()), integer()) ->
        {reply, id(), integer()}.
handle_call({get, _Client}, _From, N) ->
  {reply, {id, N}, N + 1}.
%%handle_call({get, _Client}, _From, N) -> {noreply, N}.  % Uncomment for "omitted Id reply": NOT caught (behavioural).

%%% ----------------------------------------------------------------------------
%%% Client.
%%% ----------------------------------------------------------------------------

%% The spec types Server as pid_of(id_server_in()), so Interfacer checks the
%% call below against that interface. id_client/1 needs a declaration of its own
%% because it calls self(): the client is a plain process, not this callback
%% module, so the module-level declaration above does not cover it.
-spec id_client(pid_of(id_server_in())) -> integer().
id_client(Server) ->
  case mini_gen_server:call(Server, {get, self()}) of % Mistype tag for "unexpected message".
%%  case mini_gen_server:call(Server, {gte, self()}) of  % Uncomment for "unexpected message": gte is not a tag of id_server_in.
%%  case mini_gen_server:call(Server, {get, 16}) of       % Uncomment for "type mismatch": 16 is not a pid_of(id_client_in()).
    {id, Id} -> Id
  end.

%%% ----------------------------------------------------------------------------
%%% Launcher.
%%% ----------------------------------------------------------------------------

%% @doc Launcher.
-spec main() -> any().
main() ->
  {ok, Server} = start_link(),
  mini_gen_server:cast(Server, {init, 5}),
%%  mini_gen_server:cast(Server, {init, 5}),  % Uncomment for "extra Init request":
%%                                              now a crash (function_clause in handle_cast/2),
%%                                              not silently unmatched. See header note.
  %% The client runs in its own process; the launcher only waits for it.
  {Client, Ref} = spawn_monitor(fun() ->
    Id = id_client(Server),
    io:format("Id: ~p~n", [Id])
  end),
  receive
    {'DOWN', Ref, process, Client, normal} -> ok;
    {'DOWN', Ref, process, Client, Reason} -> exit(Reason)
  end.

%% Run:
  % erlc -I include -pa ebin -o ebin src/examples/id_server/otp/id_server_otp_encoded.erl
  % erl -pa ebin -noshell -eval 'id_server_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
  % dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/id_server/otp/id_server_otp_encoded.erl
%% etylizer:
  % etylizer -P _build/etylizer -I include -I src src/examples/id_server/otp/id_server_otp_encoded.erl
%% eqWAlizer:
  % elp eqwalize id_server_otp_encoded
