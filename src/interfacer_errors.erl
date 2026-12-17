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
-module(interfacer_errors).
-moduledoc "Pretty prints errors, warnings and infos on the standard error.".
-author("laura").

%%% Public API.
-export([show_errors/1, show_warnings/1, show_infos/1]).
-export([format_reason/1]).

%%% Public types.
-export_type([source/0]).
-export_type([errors/0, warnings/0, infos/0]).


%%% ----------------------------------------------------------------------------
%%% Macro and record definitions.
%%% ----------------------------------------------------------------------------

%% Error, warning and info cues.
-define(S_ERROR, 'Error').
-define(S_WARNING, 'Warning').
-define(S_INFO, 'Info').


%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

-doc "Error severity.".
-type severity() :: ?S_ERROR | ?S_WARNING | ?S_INFO.

-doc "Error, warning or info source file and reasons.".
-type source() :: {Filename :: file:filename(), Reasons :: [interfacer_lib:reason()]}.

-type errors() :: [source()].
-type warnings() :: [source()].
-type infos() :: [source()].


%%% ----------------------------------------------------------------------------
%%% Public API.
%%% ----------------------------------------------------------------------------

-doc "Pretty prints the list of source file errors on the standard error.".
-spec show_errors(Sources :: [source()]) -> ok.
show_errors(Sources) ->
  show(?S_ERROR, Sources).

-doc "Pretty prints the list of source file warnings on the standard error.".
-spec show_warnings(Sources :: [source()]) -> ok.
show_warnings(Sources) ->
  show(?S_WARNING, Sources).

-doc "Pretty prints the list of source file infos on the standard error.".
-spec show_infos(Sources :: [source()]) -> ok.
show_infos(Sources) ->
  show(?S_INFO, Sources).

-doc """
Formats the message of `Reason`, delegating to the `format_error/1` of the
module that reported it.

### Returns
- message as a flat string
""".
-spec format_reason(interfacer_lib:reason()) -> string().
format_reason({_, Mod, Detail}) ->
  lists:flatten(Mod:format_error(Detail));
format_reason({Mod, Detail}) ->
  lists:flatten(Mod:format_error(Detail)).


%%% ----------------------------------------------------------------------------
%%% Helpers.
%%% ----------------------------------------------------------------------------

-doc "Pretty prints the list of source files reasons of the given severity.".
-spec show(severity(), [source()]) -> ok.
show(_, []) ->
  ok;
show(Severity, [Source = {_Filename, Reasons} | Sources]) when is_list(Reasons) ->
  print_reasons(Severity, Source),
  show(Severity, Sources).

-doc "Pretty prints the specified list of reasons for file to the standard error.".
-spec print_reasons(severity(), source()) -> ok.
print_reasons(Severity, {Filename, Reasons}) ->
  Base = lists:last(filename:split(Filename)),
  [print_reason(Severity, Base, Reason) || Reason <- Reasons],
  ok.

-doc "Pretty prints the specified reason for file to the standard error.".
-spec print_reason(severity(), file:name_all(), interfacer_lib:reason()) -> ok.
print_reason(Severity, Base, Reason = {Anno, _, _}) ->
  % Error, warning or info reason with base file name. Line number is available.
  io:format(standard_error, "~ts:~w: ~ts: ~ts~n",
    [Base, Anno, Severity, format_reason(Reason)]);
print_reason(Severity, Base, Reason = {_, _}) ->
  % Error, warning or info reason with base file name. Line number unavailable.
  io:format(standard_error, "~ts: ~ts: ~ts~n", [Base, Severity, format_reason(Reason)]).
