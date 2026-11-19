%%%
%%% %CopyrightBegin%
%%%
%%% Copyright the University of Glasgow 2026. All Rights Reserved.
%%%
%%% Licensed under the Apache License, Version 2.0 (the "License");
%%% you may not use this file except in compliance with the License.
%%% You may obtain a copy of the License at
%%%
%%%     http://www.apache.org/licenses/LICENSE-2.0
%%%
%%% Unless required by applicable law or agreed to in writing, software
%%% distributed under the License is distributed on an "AS IS" BASIS,
%%% WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
%%% See the License for the specific language governing permissions and
%%% limitations under the License.
%%%
%%% %CopyrightEnd%
%%%
-module(counter).
-moduledoc "A counter on mini_gen_server, with a call and two casts.".
-author("laura").
-behaviour(mini_gen_server).

%%% Includes.
-include("interfacer.hrl").

%%% Public API.
-export([start_link/0, value/1, add/2, reset/1, stop/1]).

%%% mini_gen_server callbacks.
-export([init/1, handle_call/3, handle_cast/2]).

-interface(counter_in).


%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

-doc "Counter interface.".
-type counter_in() :: mini_gen_server:call_in(value, {reply, integer()})
| mini_gen_server:call_in(stop, {reply, ok})
| mini_gen_server:cast_in({add, integer()} | reset).

-doc "Pid of a counter.".
-type counter() :: pid_of(counter_in()).


%%% ----------------------------------------------------------------------------
%%% Public API.
%%% ----------------------------------------------------------------------------

-doc "Starts a counter at 0.".
-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
  mini_gen_server:start_link(?MODULE, 0, []).

-doc "The value of the counter.".
-spec value(counter()) -> integer().
value(C) ->
  mini_gen_server:call(C, value).

-doc "Adds `N` to the counter.".
-spec add(counter(), integer()) -> ok.
add(C, N) ->
  mini_gen_server:cast(C, {add, N}).

-doc "Resets the counter to 0.".
-spec reset(counter()) -> ok.
reset(C) ->
  mini_gen_server:cast(C, reset).

-doc "Stops the counter.".
-spec stop(counter()) -> ok.
stop(C) ->
  mini_gen_server:call(C, stop).


%%% ----------------------------------------------------------------------------
%%% mini_gen_server callbacks.
%%% ----------------------------------------------------------------------------

-doc "Starts at `N`.".
init(N) ->
  {ok, N}.

-doc "Replies with the value, or stops.".
handle_call(value, _From, N) ->
  {reply, N, N};
handle_call(stop, _From, N) ->
  {stop, normal, ok, N}.

-doc "Adds to the value, or resets it.".
handle_cast({add, K}, N) ->
  {noreply, N + K};
handle_cast(reset, _) ->
  {noreply, 0}.
