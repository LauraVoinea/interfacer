%% The producer participant, implemented by its own mini_gen_server.
-module(count_producer_otp_encoded).
-behaviour(mini_gen_server).

-include("interfacer.hrl").
-interface(producer_in).

-export([start_link/2, init/1, handle_call/3, handle_cast/2]).
-export_type([producer_in/0]).

-type inc() :: {inc}.
-type producer_in() :: mini_gen_server:gen_server_in(none(), none(), inc())
                     | {reply, count_counter_otp_encoded:total()}.
-type counter() :: pid_of(count_counter_otp_encoded:counter_in()).
-type state() :: {counter(), integer()}.

-spec start_link(counter(), integer()) -> {ok, pid_of(producer_in())} | {error, term()}.
start_link(Counter, NumMessages) ->
  mini_gen_server:start_link(?MODULE, {Counter, NumMessages}, []).

-spec init(state()) -> {ok, state()}.
init(State) ->
  {ok, State}.

-spec handle_cast(inc(), state()) -> {stop, normal | {unexpected_cast, term()}, state()}.
handle_cast({inc}, {Counter, NumMessages} = State) ->
  producer_loop(Counter, NumMessages),
  {stop, normal, State};
handle_cast(Msg, State) ->
  {stop, {unexpected_cast, Msg}, State}.

-spec handle_call(term(), mini_gen_server:from(term()), state()) ->
        {stop, {unexpected_call, term()}, state()}.
handle_call(Msg, _From, State) ->
  {stop, {unexpected_call, Msg}, State}.

-spec producer_loop(counter(), integer()) -> ok.
producer_loop(Counter, NumMessages) ->
  if NumMessages =< 0 ->
      {total, Total} = mini_gen_server:call(Counter, {get}),
      io:format("Total: ~p.~n", [Total]);
    true ->
      mini_gen_server:cast(Counter, {inc}),
      producer_loop(Counter, NumMessages - 1)
  end.

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/count/otp/*.erl
%%   erl -pa ebin -noshell -eval 'count_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/count/otp/*.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/count/otp/count_producer_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize count_producer_otp_encoded
