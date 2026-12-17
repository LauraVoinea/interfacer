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

%% Encapsulates internal analysis structure.
-record(analysis, {
  status = ok,
  file = "nofile" :: string(),
  result = undefined :: term(),
  errors = [] :: [interfacer_lib:reason()],
  warnings = [] :: [interfacer_lib:reason()],
  infos = [] :: [interfacer_lib:reason()]
}).

%% Prepends the new error code with its detail at Anno to the specified
%% analysis.
-define(
pushError(Code, Anno, Detail, Analysis),
  interfacer_lib:push_error(?MODULE, Anno, {Code, Detail}, Analysis)
).

%% Prepends the new warning code with its detail at Anno to the specified
%% analysis.
-define(
pushWarning(Code, Anno, Detail, Analysis),
  interfacer_lib:push_warning(?MODULE, Anno, {Code, Detail}, Analysis)
).

%% Prepends the new info code with its detail at Anno to the specified
%% analysis.
-define(
pushInfo(Code, Anno, Detail, Analysis),
  interfacer_lib:push_info(?MODULE, Anno, {Code, Detail}, Analysis)
).
