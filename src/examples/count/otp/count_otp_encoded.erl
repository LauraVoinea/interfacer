%%%-------------------------------------------------------------------
%%% ENCODED form: see include/interfacer.hrl. pid(I) is written pid_of(I)
%%% and each callback module declares its own process interface.
%%%
%%% Ported from paterl's new-use branch, src/examples/interfacer/encoded/count_otp_encoded.erl:
%%% gen_server replaced by mini_gen_server, and each interface written with
%%% mini_gen_server:gen_server_in/3.
%%%
%%% OTP-style Interfacer version of Savina count.
%%%
%%% Adapted from Savina/count.
%%% A generator actor sends messages to a receiving actor who increments a
%%% counter upon receiving a message. The generator actor retrieves the total.
%%%
%%% Both participants are mini_gen_servers. The final total is returned by
%%% mini_gen_server:call/2 rather than sent directly to the producer.
%%%-------------------------------------------------------------------
-module(count_otp_encoded).

-include("interfacer.hrl").

-export([start_counter/1, start_producer/2, main/0]).

-spec start_counter(integer()) ->
        {ok, pid_of(count_counter_otp_encoded:counter_in())} | {error, term()}.
start_counter(Total) ->
  count_counter_otp_encoded:start_link(Total).

-spec start_producer(pid_of(count_counter_otp_encoded:counter_in()), integer()) ->
        {ok, pid_of(count_producer_otp_encoded:producer_in())} | {error, term()}.
start_producer(Counter, NumMessages) ->
  count_producer_otp_encoded:start_link(Counter, NumMessages).

%% @doc Starts one counter process and one producer process.
-spec main() -> ok.
main() ->
  {ok, Counter} = start_counter(0),
  {ok, Producer} = start_producer(Counter, 16),
  mini_gen_server:cast(Producer, {inc}).

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/count/otp/*.erl
%%   erl -pa ebin -noshell -eval 'count_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/count/otp/*.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/count/otp/count_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize count_otp_encoded
