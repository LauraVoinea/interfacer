%% The ping participant, implemented by its own mini_gen_server.
-module(ping_pong_ping_otp_encoded).
-behaviour(mini_gen_server).

-include("interfacer.hrl").
-interface(ping_in).

-export([start_link/2, init/1, handle_call/3, handle_cast/2]).
-export_type([ping_in/0]).

-type start() :: {start}.
-type ping_in() :: mini_gen_server:gen_server_in(none(), none(), start())
                 | {reply, ping_pong_pong_otp_encoded:pong()}.
-type pong_server() :: pid_of(ping_pong_pong_otp_encoded:pong_in()).
-type state() :: {pong_server(), integer()}.

-spec start_link(pong_server(), integer()) -> {ok, pid_of(ping_in())} | {error, term()}.
start_link(Pong, PingsLeft) ->
  mini_gen_server:start_link(?MODULE, {Pong, PingsLeft}, []).

-spec init(state()) -> {ok, state()}.
init(State) ->
  {ok, State}.

-spec handle_cast(start(), state()) -> {stop, normal | {unexpected_cast, term()}, state()}.
handle_cast({start}, {Pong, PingsLeft} = State) ->
  ping_loop(Pong, PingsLeft),
  {stop, normal, State};
handle_cast(Msg, State) ->
  {stop, {unexpected_cast, Msg}, State}.

-spec handle_call(term(), mini_gen_server:from(term()), state()) ->
        {stop, {unexpected_call, term()}, state()}.
handle_call(Msg, _From, State) ->
  {stop, {unexpected_call, Msg}, State}.

-spec ping_loop(pong_server(), integer()) -> ok.
ping_loop(Pong, PingsLeft) ->
  if PingsLeft > 0 ->
      io:format("Pinging ~p...~n", [PingsLeft]),
      {pong} = mini_gen_server:call(Pong, {ping}),
      ping_loop(Pong, PingsLeft - 1);
    true ->
      mini_gen_server:cast(Pong, {stop})
  end.

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/ping_pong/otp/*.erl
%%   erl -pa ebin -noshell -eval 'ping_pong_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/ping_pong/otp/*.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/ping_pong/otp/ping_pong_ping_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize ping_pong_ping_otp_encoded
