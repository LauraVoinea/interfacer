%%%-------------------------------------------------------------------
%%% ENCODED form: see include/interfacer.hrl. pid(I) is written pid_of(I)
%%% and -interface f :: I(). is collected into one -interface([...]) at
%%% the top.
%%%
%%% Ported from paterl's new-use branch, src/examples/interfacer/encoded/master_worker_pool_otp_encoded.erl:
%%% gen_server replaced by mini_gen_server, and the interface written with
%%% mini_gen_server:gen_server_in/3.
%%%
%%% The pool of the one-module-per-participant OTP master_worker example.
%%%
%%% This module implements one participant, so the call component of pool_in() is
%%% the argument type of handle_call/3 directly. Worker results arrive as
%%% synchronous call replies, taken by mini_gen_server:call/2's own receive,
%%% so pool_in() lists only the run request.
%%%-------------------------------------------------------------------
-module(master_worker_pool_otp_encoded).
-behaviour(mini_gen_server).

-include("interfacer.hrl").
-interface(pool_in).
-import(io, [format/2]).

-export([start_link/0]).
-export([init/1, handle_call/3, handle_cast/2]).
-export_type([pool_in/0]).

%%% Interface.
%%% Message types are declared once in master_worker_msgs_otp_encoded and
%%% referred to remotely.
-type pool_in() :: mini_gen_server:gen_server_in(master_worker_msgs_otp_encoded:run(),
                                                 master_worker_msgs_otp_encoded:result(),
                                                 none()).

-type state() :: [].

%% @doc Starts the pool, which farms tasks and harvests results.
%% start_link/0 here returns a pool pid and nothing else, so the declared
%% return type is checkable rather than asserted.
-spec start_link() -> {ok, pid_of(pool_in())} | {error, term()}.
start_link() ->
  mini_gen_server:start_link(?MODULE, [], []).

-spec init([]) -> {ok, state()}.
init([]) ->
  {ok, []}.

%% @doc Handles one pool run request.
-spec handle_call(master_worker_msgs_otp_encoded:run(),
                  mini_gen_server:from(master_worker_msgs_otp_encoded:result()),
                  state()) ->
        {stop, normal, master_worker_msgs_otp_encoded:result(), state()} |
        {stop, {unexpected_call, term()}, state()}.
handle_call({run, Chunks}, _From, State) ->
  Result = pool(Chunks),
  {stop, normal, {result, Result}, State};
handle_call(Msg, _From, State) -> % defensive
  {stop, {unexpected_call, Msg}, State}.

-spec handle_cast(term(), state()) ->
        {stop, {unexpected_cast, term()}, state()}.
handle_cast(Msg, State) -> % defensive
  {stop, {unexpected_cast, Msg}, State}.

%% @doc Pool that interfaces with workers to farm tasks and harvest results.
-spec pool(integer()) -> integer().
pool(Chunks) ->
  Workers = farm(0, Chunks, []),
  harvest(Workers, 0).

%% @doc Distributes tasks between worker processes.
-spec farm(integer(), integer(),
           [{integer(), pid_of(master_worker_worker_otp_encoded:worker_in())}]) ->
        [{integer(), pid_of(master_worker_worker_otp_encoded:worker_in())}].
farm(Count, Chunks, Workers) ->
  if Count == Chunks ->
      lists:reverse(Workers);
    true ->
      Task = Count + 1,
      {ok, Worker} = master_worker_worker_otp_encoded:start_link(),
      format("Farmed chunk ~b to worker ~p.~n", [Task, Worker]),
      farm(Task, Chunks, [{Task, Worker} | Workers])
  end.

%% @doc Collects and sums the individual results of the tasks assigned to
%% workers.
-spec harvest([{integer(), pid_of(master_worker_worker_otp_encoded:worker_in())}], integer()) ->
        integer().
harvest([], Acc) ->
  Acc;
harvest([{Task, Worker} | Workers], Acc) ->
  {result, Result} = mini_gen_server:call(Worker, {work, Task}),
  format("Harvested chunk ~b with result ~b.~n", [Task, Result]),
  harvest(Workers, Acc + Result).

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/master_worker/otp/*.erl
%%   erl -pa ebin -noshell -eval 'master_worker_roles_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/master_worker/otp/*.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/master_worker/otp/master_worker_pool_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize master_worker_pool_otp_encoded
