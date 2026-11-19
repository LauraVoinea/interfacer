%%%-------------------------------------------------------------------
%%% ENCODED form: see include/interfacer.hrl. pid(I) is written pid_of(I)
%%% and -interface f :: I(). is collected into one -interface([...]) at
%%% the top.
%%%
%%% Ported from paterl's new-use branch, src/examples/interfacer/encoded/kfork_otp_encoded.erl:
%%% gen_server replaced by mini_gen_server, and the interface written with
%%% mini_gen_server:gen_server_in/3.
%%%
%%% OTP-style Interfacer version of Savina kfork.
%%%
%%% Adapted from Savina/fjthrput.
%%% Models the creation of n actors that are given a number of messages, for
%%% each of which a computation is performed. The benchmark is parameterized by
%%% the number of actor processes. Since the array type is not available in
%%% Pat, the original fixes the number of actor processes to 3.
%%%-------------------------------------------------------------------
-module(kfork_otp_encoded).
-behaviour(mini_gen_server).

-include("interfacer.hrl").
-interface(actor_in).
-import(io, [format/2]).

-export([start_actor/0, main/0]).
-export([init/1, handle_call/3, handle_cast/2]).
-export_type([packet/0, actor_in/0]).

%%% Messages.
-type packet() :: {packet}.

%%% Interfaces.
-type actor_in() :: mini_gen_server:gen_server_in(none(), none(), packet()).

%%% No receive loop: the declarations above say which calls and casts are valid.

%% @doc Starts an actor process handling packet requests.
-spec start_actor() -> {ok, pid_of(actor_in())} | {error, term()}.
start_actor() ->
  mini_gen_server:start_link(?MODULE, [], []).

-spec init([]) -> {ok, []}.
init([]) ->
  {ok, []}.

%% @doc Actor callback handling packet requests.
-spec handle_cast(packet(), []) -> {noreply, []}.
handle_cast({packet}, State) ->
  Self = self(),
  format("~p Received packet.~n", [Self]),
  {noreply, State}.

%% Defensive fallback: no call is part of actor_in.
-spec handle_call(term(), mini_gen_server:from(term()), []) ->
        {stop, {unexpected_call, term()}, []}.
handle_call(Msg, _From, State) ->
  {stop, {unexpected_call, Msg}, State}.

%% @doc Sends the given number of messages to the specified actor process.
-spec flood(integer(), pid_of(actor_in())) -> ok.
flood(NumMessages, Actor) ->
  if NumMessages =< 0 ->
      ok;
    true ->
      mini_gen_server:cast(Actor, {packet}),
      flood(NumMessages - 1, Actor)
  end.

%% @doc Launcher.
-spec main() -> any().
main() ->
  {ok, Actor1} = start_actor(),
  {ok, Actor2} = start_actor(),
  {ok, Actor3} = start_actor(),
  flood(5, Actor1),
  flood(10, Actor2),
  flood(15, Actor3).

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/kfork/otp/kfork_otp_encoded.erl
%%   erl -pa ebin -noshell -eval 'kfork_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/kfork/otp/kfork_otp_encoded.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/kfork/otp/kfork_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize kfork_otp_encoded
