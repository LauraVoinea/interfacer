%%%-------------------------------------------------------------------
%%% ENCODED form: see include/interfacer.hrl. pid(I) is written pid_of(I)
%%% and -interface f :: I(). is collected into one -interface([...]) at
%%% the top.
%%%
%%% Ported from paterl's new-use branch, src/examples/interfacer/encoded/fib_otp_encoded.erl:
%%% gen_server replaced by mini_gen_server, and the interface written with
%%% mini_gen_server:gen_server_in/3.
%%%
%%% OTP-style Interfacer version of Savina fib.
%%%
%%% Adapted from Savina/fib.
%%% Server that calculates the Fibonacci number sent in client requests.
%%%
%%% Each Fibonacci worker is a mini_gen_server. Recursive requests and
%%% results are expressed as mini_gen_server:call/2 interactions.
%%%-------------------------------------------------------------------
-module(fib_otp_encoded).
-behaviour(mini_gen_server).

-include("interfacer.hrl").
-interface(fib_in).
-import(io, [format/2]).

-export([start_fib/0, main/0]).
-export([init/1, handle_call/3, handle_cast/2]).
-export_type([req/0, resp/0, fib_in/0]).

%%% Messages and call replies.
-type req() :: {req, integer()}.
-type resp() :: {resp, integer()}.

%%% Interfaces.
-type fib_in() :: mini_gen_server:gen_server_in(req(), resp(), none()).

%%% No receive loop: the declarations above say which calls and casts are valid.

%% @doc Starts a Fibonacci worker process.
-spec start_fib() -> {ok, pid_of(fib_in())} | {error, term()}.
start_fib() ->
  mini_gen_server:start_link(?MODULE, [], []).

-spec init([]) -> {ok, []}.
init([]) ->
  {ok, []}.

%% @doc Handles one Fibonacci request and returns the computed term.
-spec handle_call(req(), mini_gen_server:from(resp()), []) ->
        {stop, normal, resp(), []} |
        {stop, {unexpected_call, term()}, []}.
handle_call({req, N}, _From, State) ->
  {stop, normal, {resp, fib(N)}, State};
handle_call(Msg, _From, State) ->
  {stop, {unexpected_call, Msg}, State}.

%% Defensive fallback: no cast is part of fib_in.
-spec handle_cast(term(), []) ->
        {stop, {unexpected_cast, term()}, []}.
handle_cast(Msg, State) ->
  {stop, {unexpected_cast, Msg}, State}.

%% @doc Computes the Fibonacci term, delegating recursive requests to workers.
-spec fib(integer()) -> integer().
fib(N) ->
  if N =< 2 ->
      % Base case.
      1;
    true ->
      % Inductive case: delegate computation of the (n - 1)st and (n - 2)nd
      % terms to fib process replicas.
      {ok, FibPid1} = start_fib(),
      {ok, FibPid2} = start_fib(),
      {resp, Term1} = mini_gen_server:call(FibPid1, {req, N - 1}),
      {resp, Term2} = mini_gen_server:call(FibPid2, {req, N - 2}),
      % Combine results computed for the (n - 1)st and (n - 2)nd terms.
      Term1 + Term2
  end.

%% @doc Launcher.
-spec main() -> any().
main() ->
  {ok, FibPid} = start_fib(),
  {resp, Term} = mini_gen_server:call(FibPid, {req, 16}),
  format("Result: ~p.~n", [Term]).

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/fib/otp/fib_otp_encoded.erl
%%   erl -pa ebin -noshell -eval 'fib_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/fib/otp/fib_otp_encoded.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/fib/otp/fib_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize fib_otp_encoded
