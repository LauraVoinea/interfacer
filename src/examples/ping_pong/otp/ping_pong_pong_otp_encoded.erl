%% The pong participant, implemented by its own mini_gen_server.
-module(ping_pong_pong_otp_encoded).
-behaviour(mini_gen_server).

-include("interfacer.hrl").
-interface(pong_in).

-export([start_link/0, init/1, handle_call/3, handle_cast/2]).
-export_type([pong_in/0, pong/0]).

-type ping() :: {ping}.
-type pong() :: {pong}.
-type stop() :: {stop}.
-type pong_in() :: mini_gen_server:gen_server_in(ping(), pong(), stop()).

-spec start_link() -> {ok, pid_of(pong_in())} | {error, term()}.
start_link() ->
  mini_gen_server:start_link(?MODULE, pong_role, []).

-spec init(pong_role) -> {ok, pong_role}.
init(pong_role) ->
  {ok, pong_role}.

-spec handle_cast(stop(), pong_role) -> {stop, normal | {unexpected_cast, term()}, pong_role}.
handle_cast({stop}, pong_role) ->
  {stop, normal, pong_role};
handle_cast(Msg, State) ->
  {stop, {unexpected_cast, Msg}, State}.

-spec handle_call(ping(), mini_gen_server:from(pong()), pong_role) ->
        {reply, pong(), pong_role} | {stop, {unexpected_call, term()}, pong_role}.
handle_call({ping}, _From, pong_role) ->
  io:format("Ponging~n", []),
  {reply, {pong}, pong_role};
handle_call(Msg, _From, State) ->
  {stop, {unexpected_call, Msg}, State}.

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/ping_pong/otp/*.erl
%%   erl -pa ebin -noshell -eval 'ping_pong_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/ping_pong/otp/*.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/ping_pong/otp/ping_pong_pong_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize ping_pong_pong_otp_encoded
