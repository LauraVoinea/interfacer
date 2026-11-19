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
-module(mini_gen_server_tests).
-moduledoc "`mini_gen_server` module tests, at run time through `test/data/counter.erl`.".
-author("laura").

%%% Includes.
-include_lib("eunit/include/eunit.hrl").


%%% ----------------------------------------------------------------------------
%%% Fixtures.
%%% ----------------------------------------------------------------------------

-doc "Calls, casts, registered names and stopping.".
counter_test_() ->
  {setup, fun startup/0, fun cleanup/1, [
    fun calls_and_casts/0,
    fun registered_name/0
  ]}.

-doc "Compiles and loads the counter module.".
startup() ->
  Dir = filename:dirname(?FILE),
  {ok, counter, Bin} = compile:file(filename:join(Dir, "data/counter.erl"),
    [binary, {i, filename:join(Dir, "../include")}, return_errors]),
  {module, counter} = code:load_binary(counter, "counter.erl", Bin),
  ok.

-doc "Unloads the counter module.".
cleanup(_) ->
  code:purge(counter),
  code:delete(counter).


%%% ----------------------------------------------------------------------------
%%% Tests.
%%% ----------------------------------------------------------------------------

-doc "Tests calls and casts on a counter started with start_link/3.".
calls_and_casts() ->
  {ok, Counter} = counter:start_link(),
  ?assertEqual(0, counter:value(Counter)),
  ok = counter:add(Counter, 5),
  ok = counter:add(Counter, 2),
  ?assertEqual(7, counter:value(Counter)),
  ok = counter:reset(Counter),
  ?assertEqual(0, counter:value(Counter)),
  ?assertEqual(ok, counter:stop(Counter)),
  ?assert(gone(fun() -> mini_gen_server:call(Counter, value, 100) end)).

-doc "Tests a counter registered under a name.".
registered_name() ->
  Name = interfacer_test_counter,
  {ok, Pid} = mini_gen_server:start({local, Name}, counter, 1, []),
  ?assertMatch({error, {already_started, Pid}}, mini_gen_server:start({local, Name}, counter, 1, [])),
  ?assertEqual(1, mini_gen_server:call(Name, value)),
  ok = mini_gen_server:cast(Name, {add, 1}),
  ?assertEqual(2, mini_gen_server:call(Name, value)),
  ok = mini_gen_server:call(Name, stop),
  ?assert(gone(fun() -> mini_gen_server:call(Name, value) end)).


%%% ----------------------------------------------------------------------------
%%% Helpers.
%%% ----------------------------------------------------------------------------

-doc "Whether a call to a server that has stopped, or is stopping, exits.".
gone(Call) ->
  try Call() of
    _ -> false
  catch
    exit:{Reason, {mini_gen_server, call, _}} -> lists:member(Reason, [noproc, normal])
  end.
