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
-module(interfacer_none).
-moduledoc "A backend that supplies nothing: only declared specs are used.".
-author("laura").
-behaviour(interfacer_backend).

%%% Public API.
-export([name/0, specs/2]).


%%% ----------------------------------------------------------------------------
%%% Public API.
%%% ----------------------------------------------------------------------------

-doc "The name of the backend.".
-spec name() -> none.
name() ->
  none.

-doc "No specs.".
-spec specs(File :: file:filename(), Opts :: interfacer:options()) -> {ok, interfacer_backend:specs()}.
specs(_File, _Opts) ->
  {ok, #{}}.
