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
-module(interfacer_log).
-moduledoc "Log output for the macros in log.hrl.".
-author("laura").

%%% Public API.
-export([write/6]).

%%% Public types.
-export_type([level/0]).


%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

-doc "Log level, from 1 (trace) to 5 (error).".
-type level() :: 1..5.


%%% ----------------------------------------------------------------------------
%%% Public API.
%%% ----------------------------------------------------------------------------

-doc """
Writes the log statement on the standard error when its `Level` is at least
`Threshold`.

### Returns
- `ok`
""".
-spec write(Level, Threshold, Mod, Line, Fmt, Params) -> ok
  when
  Level :: level(),
  Threshold :: level(),
  Mod :: module(),
  Line :: non_neg_integer(),
  Fmt :: io:format(),
  Params :: [term()].
write(Level, Threshold, Mod, Line, Fmt, Params) when Level >= Threshold ->
  io:format(standard_error, "[~s - ~p:~p] - ~ts~n",
    [name(Level), Mod, Line, io_lib:format(Fmt, Params)]);
write(_, _, _, _, _, _) ->
  ok.


%%% ----------------------------------------------------------------------------
%%% Helpers.
%%% ----------------------------------------------------------------------------

-doc "Name of the log level.".
-spec name(level()) -> string().
name(1) -> "TRACE";
name(2) -> "DEBUG";
name(3) -> "INFO";
name(4) -> "WARN";
name(5) -> "ERROR".
