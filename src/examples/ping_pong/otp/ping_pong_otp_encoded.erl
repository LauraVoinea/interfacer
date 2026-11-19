%%%-------------------------------------------------------------------
%%% ENCODED form: see include/interfacer.hrl. pid(I) is written pid_of(I)
%%% and each callback module declares its own process interface.
%%%
%%% Ported from paterl's new-use branch, src/examples/interfacer/encoded/ping_pong_otp_encoded.erl:
%%% gen_server replaced by mini_gen_server, and each interface written with
%%% mini_gen_server:gen_server_in/3.
%%%
%%% OTP-style Interfacer version of Savina ping_pong.
%%%
%%% Adapted from Savina/pingpong.
%%% Two actors repeatedly send and reply to Ping messages. A ping count is
%%% maintained and, once exhausted, causes the system to terminate.
%%%
%%% Both participants are mini_gen_servers. Ping requests use mini_gen_server:call/2
%%% and replies are call results rather than direct sends.
%%%-------------------------------------------------------------------
-module(ping_pong_otp_encoded).

-include("interfacer.hrl").

-export([start_pong/0, start_ping/2, main/0]).
-export_type([start/0, ping/0, pong/0, stop/0, ping_in/0, pong_in/0]).

-type start() :: {start}.
-type ping() :: {ping}.
-type pong() :: {pong}.
-type stop() :: {stop}.
-type ping_in() :: ping_pong_ping_otp_encoded:ping_in().
-type pong_in() :: ping_pong_pong_otp_encoded:pong_in().

-spec start_pong() -> {ok, pid_of(pong_in())} | {error, term()}.
start_pong() ->
  ping_pong_pong_otp_encoded:start_link().

-spec start_ping(pid_of(pong_in()), integer()) -> {ok, pid_of(ping_in())} | {error, term()}.
start_ping(Pong, PingsLeft) ->
  ping_pong_ping_otp_encoded:start_link(Pong, PingsLeft).

%% @doc Starts one ping process and one pong process.
-spec main() -> ok.
main() ->
  {ok, Pong} = start_pong(),
  {ok, Ping} = start_ping(Pong, 5),
  mini_gen_server:cast(Ping, {start}).

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/ping_pong/otp/*.erl
%%   erl -pa ebin -noshell -eval 'ping_pong_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/ping_pong/otp/*.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/ping_pong/otp/ping_pong_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize ping_pong_otp_encoded
