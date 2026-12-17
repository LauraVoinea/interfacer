%% The counter participant, implemented by its own mini_gen_server.
-module(count_counter_otp_encoded).
-behaviour(mini_gen_server).

-include("interfacer.hrl").
-interface(counter_in).

-export([start_link/1, init/1, handle_call/3, handle_cast/2]).
-export_type([counter_in/0, total/0]).

-type inc() :: {inc}.
-type get() :: {get}.
-type total() :: {total, integer()}.
-type counter_in() :: mini_gen_server:gen_server_in(get(), total(), inc()).

-spec start_link(integer()) -> {ok, pid_of(counter_in())} | {error, term()}.
start_link(Total) ->
  mini_gen_server:start_link(?MODULE, {counter, Total}, []).

-type state() :: {counter, integer()}.

-spec init(state()) -> {ok, state()}.
init(State) ->
  {ok, State}.

-spec handle_cast(inc(), state()) -> {noreply, state()} | {stop, {unexpected_cast, term()}, state()}.
handle_cast({inc}, {counter, Total}) ->
  {noreply, {counter, Total + 1}};
handle_cast(Msg, State) ->
  {stop, {unexpected_cast, Msg}, State}.

-spec handle_call(get(), mini_gen_server:from(total()), state()) ->
        {stop, normal, total(), state()} | {stop, {unexpected_call, term()}, state()}.
handle_call({get}, _From, {counter, Total} = State) ->
  {stop, normal, {total, Total}, State};
handle_call(Msg, _From, State) ->
  {stop, {unexpected_call, Msg}, State}.

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/count/otp/*.erl
%%   erl -pa ebin -noshell -eval 'count_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/count/otp/*.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/count/otp/count_counter_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize count_counter_otp_encoded
