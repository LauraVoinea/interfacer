%%%-------------------------------------------------------------------
%%% ENCODED form: see include/interfacer.hrl. pid(I) is written pid_of(I)
%%% and -interface f :: I(). is collected into one -interface([...]) at
%%% the top.
%%%
%%% Ported from paterl's new-use branch, src/examples/interfacer/encoded/master_worker_master_otp_encoded.erl:
%%% gen_server replaced by mini_gen_server, and the interface written with
%%% mini_gen_server:gen_server_in/3.
%%%
%%% The master of the one-module-per-participant OTP master_worker example.
%%%
%%% This module implements one participant, so the call component of master_in()
%%% is the argument type of handle_call/3 directly, not hidden behind a
%%% state that names the participant.
%%%
%%% Note that master_in() lists only task(): run_pool/1 reaches the pool with
%%% mini_gen_server:call/2, whose own receive takes the pool's reply. In the
%%% plain version the master received the workers' results directly, and its
%%% interface had to be the union of the tasks and the results.
%%%-------------------------------------------------------------------
-module(master_worker_master_otp_encoded).
-behaviour(mini_gen_server).

-include("interfacer.hrl").
-interface(master_in).
-import(io, [format/2]).

-export([start_link/0]).
-export([init/1, handle_call/3, handle_cast/2]).
-export_type([master_in/0]).

%%% Interface.
%%% Message types are declared once in master_worker_msgs_otp_encoded and
%%% referred to remotely.
-type master_in() :: mini_gen_server:gen_server_in(master_worker_msgs_otp_encoded:task(),
                                                   master_worker_msgs_otp_encoded:result(),
                                                   none()).

-type state() :: [].

%% @doc Starts the master server.
%% start_link/0 here returns a master pid and nothing else, so the declared
%% return type is checkable rather than asserted.
-spec start_link() -> {ok, pid_of(master_in())} | {error, term()}.
start_link() ->
  mini_gen_server:start_link(?MODULE, [], []).

-spec init([]) -> {ok, state()}.
init([]) ->
  {ok, []}.

%% @doc Handles one incoming client task.
-spec handle_call(master_worker_msgs_otp_encoded:task(),
                  mini_gen_server:from(master_worker_msgs_otp_encoded:result()),
                  state()) ->
        {reply, master_worker_msgs_otp_encoded:result(), state()} |
        {stop, {unexpected_call, term()}, state()}.
handle_call({task, N}, _From, State) ->
  format("Received task to compute ~b.~n", [N]),
  Result = run_pool(N),
  format("Received result ~b from workers.~n", [Result]),
  {reply, {result, Result}, State};
handle_call(Msg, _From, State) -> % defensive
  {stop, {unexpected_call, Msg}, State}.

-spec handle_cast(term(), state()) ->
        {stop, {unexpected_cast, term()}, state()}.
handle_cast(Msg, State) -> % defensive
  {stop, {unexpected_cast, Msg}, State}.

%% @doc Delegates the whole task to a fresh pool and returns its total.
-spec run_pool(integer()) -> integer().
run_pool(Chunks) ->
  {ok, Pool} = master_worker_pool_otp_encoded:start_link(),
  {result, Result} = mini_gen_server:call(Pool, {run, Chunks}),
  Result.

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/master_worker/otp/*.erl
%%   erl -pa ebin -noshell -eval 'master_worker_roles_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/master_worker/otp/*.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/master_worker/otp/master_worker_master_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize master_worker_master_otp_encoded
