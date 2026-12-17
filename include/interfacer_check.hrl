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

-ifndef(INTERFACER_CHECK_HRL).
-define(INTERFACER_CHECK_HRL, true).

%% Module-wide context of the analysis, shared by the modules of the checks.
-record(env, {
  mod :: interfacer_module:mod(),
  name :: module(),
  file :: file:filename(),
  ctx :: interfacer_type:ctx(),
  opts :: interfacer:options(),
  backend = #{} :: #{interfacer_check:fun_ref() => [erl_parse:abstract_type()]}, % Backend specs.
  others = #{} :: #{module() => #{interfacer_check:fun_ref() => [erl_parse:abstract_type()]}}, % Backend specs of the other modules of the run.
  registered = #{} :: #{atom() => interfacer_type:type()},
  dispatch :: interfacer_procs:dispatch() | undefined,
  by_callsite = sets:new() :: sets:set(interfacer_check:fun_ref()), % Functions typed by their call sites.
  order = {[], []} :: {[interfacer_check:fun_ref()], [interfacer_check:fun_ref()]}, % Callers first, and callees first.
  declared = #{} :: #{interfacer_check:fun_ref() => interfacer_type:type()},
  ifaces = #{} :: #{interfacer_check:fun_ref() => interfacer_type:type()},
  shared = sets:new() :: sets:set(interfacer_check:fun_ref()), % Functions run in processes of different interfaces.
  mode = infer :: infer | report,
  override = #{} :: #{interfacer_check:fun_ref() => [interfacer_type:type()]} % Parameters of one call site.
}).

%% Scope of the expression being analyzed.
-record(scope, {
  vars = #{} :: #{(integer() | atom()) => interfacer_type:type()}, % Binding ID to type.
  self :: interfacer_type:type() | undefined, % Interface receives are checked against.
  me :: interfacer_type:type(), % Type of self().
  fun_ref :: interfacer_check:fun_ref()
}).

%% Pushes an error with ?pushError, in the reporting pass only.
-define(reportError(Code, Anno, Detail, Env, Analysis),
  case (Env)#env.mode of report -> ?pushError(Code, Anno, Detail, Analysis); _ -> Analysis end).

%% Pushes a warning with ?pushWarning, in the reporting pass only.
-define(reportWarning(Code, Anno, Detail, Env, Analysis),
  case (Env)#env.mode of report -> ?pushWarning(Code, Anno, Detail, Analysis); _ -> Analysis end).

%% Pushes an info with ?pushInfo, in the reporting pass only.
-define(reportInfo(Code, Anno, Detail, Env, Analysis),
  case (Env)#env.mode of report -> ?pushInfo(Code, Anno, Detail, Analysis); _ -> Analysis end).

-endif.
