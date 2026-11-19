%%%-------------------------------------------------------------------
%%% ENCODED form: see include/interfacer.hrl. pid(I) is written pid_of(I)
%%% and -interface f :: I(). is collected into one -interface([...]) at
%%% the top.
%%%
%%% Ported from paterl's new-use branch, src/examples/interfacer/encoded/master_worker_worker_otp_encoded.erl:
%%% gen_server replaced by mini_gen_server, and the interface written with
%%% mini_gen_server:gen_server_in/3.
%%%
%%% The worker of the OTP master_worker example.
%%%-------------------------------------------------------------------
-module(master_worker_worker_otp_encoded).
-behaviour(mini_gen_server).

-include("interfacer.hrl").
-interface(worker_in).
-export([start_link/0]).
-export([init/1, handle_call/3, handle_cast/2]).
-export_type([worker_in/0]).

%%% Interface.
%%% Message types are declared once in master_worker_msgs_otp_encoded and
%%% referred to remotely.
-type worker_in() :: mini_gen_server:gen_server_in(master_worker_msgs_otp_encoded:work(),
                                                   master_worker_msgs_otp_encoded:result(),
                                                   none()).

-type state() :: [].

%% @doc Starts a worker, which computes an assigned task.
%% start_link/0 here returns a worker pid and nothing else, so the declared
%% return type is checkable rather than asserted.
-spec start_link() -> {ok, pid_of(worker_in())} | {error, term()}.
start_link() ->
  mini_gen_server:start_link(?MODULE, [], []).

-spec init([]) -> {ok, state()}.
init([]) ->
  {ok, []}.

%% @doc Handles one worker task.
-spec handle_call(master_worker_msgs_otp_encoded:work(),
                  mini_gen_server:from(master_worker_msgs_otp_encoded:result()),
                  state()) ->
        {stop, normal, master_worker_msgs_otp_encoded:result(), state()} |
        {stop, {unexpected_call, term()}, state()}.
handle_call({work, Task}, _From, State) ->
  {stop, normal, {result, compute(Task)}, State};
handle_call(Msg, _From, State) -> % defensive
  {stop, {unexpected_call, Msg}, State}.

-spec handle_cast(term(), state()) ->
        {stop, {unexpected_cast, term()}, state()}.
handle_cast(Msg, State) -> % defensive
  {stop, {unexpected_cast, Msg}, State}.

%% @doc Models a complex computation that a worker performs.
-spec compute(integer()) -> integer().
compute(N) ->
  N * N.

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/master_worker/otp/*.erl
%%   erl -pa ebin -noshell -eval 'master_worker_roles_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/master_worker/otp/*.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/master_worker/otp/master_worker_worker_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize master_worker_worker_otp_encoded
