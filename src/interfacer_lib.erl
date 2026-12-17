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
-module(interfacer_lib).
-moduledoc "Manages internal errors and function results.".
-author("laura").

%%% Includes.
-include("interfacer_lib.hrl").

%%% Public API.
-export([push_error/4, push_warning/4, push_info/4]).
-export([reset_reasons/1]).
-export([return/1]).
-export([expr_text/1]).

%%% Public types.
-export_type([analysis/0]).
-export_type([reason/0, detail/0, result/0]).


%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

-doc "Encapsulates internal analysis structure. Intended for analysis modules.".
-type analysis() :: #analysis{}.

-doc "Error, warning or info detail.".
-type detail() :: term().

-doc """
Error, warning or info reason.

Replicates the standard error structure in use by all Erlang I/O modules in the
`stdlib` application.
""".
-type reason() ::
{Anno :: erl_anno:location() | none, Mod :: module(), Detail :: detail()} |
{Mod :: module(), Detail :: detail()}.

-doc "Return result.".
-type result() ::
{ok, Result :: term(), Warnings :: interfacer_errors:warnings(), Infos :: interfacer_errors:infos()} |
{error, Errors :: interfacer_errors:errors(), Warnings :: interfacer_errors:warnings(),
  Infos :: interfacer_errors:infos()}.


%%% ----------------------------------------------------------------------------
%%% Public API.
%%% ----------------------------------------------------------------------------

-doc """
Prepends the new error to the specified [`analysis()`](`t:analysis/0`).

### Returns
- updated [`analysis()`](`t:analysis/0`) with the new error prepended
""".
-spec push_error(Mod, Anno, Detail, Analysis) -> Analysis0
  when
  Mod :: module(),
  Anno :: erl_anno:anno() | none,
  Detail :: detail(),
  Analysis :: analysis(),
  Analysis0 :: analysis().
push_error(Mod, Anno, Detail, Analysis = #analysis{errors = Reasons}) ->
  Analysis#analysis{errors = [reason(Mod, Anno, Detail) | Reasons], status = error}.

-doc """
Prepends the new warning to the specified [`analysis()`](`t:analysis/0`).

### Returns
- updated [`analysis()`](`t:analysis/0`) with the new warning prepended
""".
-spec push_warning(Mod, Anno, Detail, Analysis) -> Analysis0
  when
  Mod :: module(),
  Anno :: erl_anno:anno() | none,
  Detail :: detail(),
  Analysis :: analysis(),
  Analysis0 :: analysis().
push_warning(Mod, Anno, Detail, Analysis = #analysis{warnings = Reasons}) ->
  Analysis#analysis{warnings = [reason(Mod, Anno, Detail) | Reasons]}.

-doc """
Prepends the new info to the specified [`analysis()`](`t:analysis/0`).

### Returns
- updated [`analysis()`](`t:analysis/0`) with the new info prepended
""".
-spec push_info(Mod, Anno, Detail, Analysis) -> Analysis0
  when
  Mod :: module(),
  Anno :: erl_anno:anno() | none,
  Detail :: detail(),
  Analysis :: analysis(),
  Analysis0 :: analysis().
push_info(Mod, Anno, Detail, Analysis = #analysis{infos = Reasons}) ->
  Analysis#analysis{infos = [reason(Mod, Anno, Detail) | Reasons]}.

-doc """
Empties the errors, warnings and infos of the specified
[`analysis()`](`t:analysis/0`).

### Returns
- [`analysis()`](`t:analysis/0`) with no errors, warnings or infos, and status
  `ok`
""".
-spec reset_reasons(Analysis :: analysis()) -> analysis().
reset_reasons(Analysis = #analysis{}) ->
  Analysis#analysis{status = ok, errors = [], warnings = [], infos = []}.

-doc """
Standardizes function return values following the Erlang I/O module convention.

Reasons are sorted by location and duplicates removed.

### Returns
- `{ok, Result, Warnings, Infos}` is a successful result with possible warnings
  and infos
- `{error, Errors, Warnings, Infos}` is an error result with errors and possible
  warnings and infos
""".
-spec return(Analysis :: analysis()) -> result().
return(#analysis{status = ok, file = File, result = Result, warnings = Warnings,
  infos = Infos}) ->
  {ok, Result, sources(File, Warnings), sources(File, Infos)};
return(#analysis{status = error, file = File, errors = Errors,
  warnings = Warnings, infos = Infos}) ->
  {error, sources(File, Errors), sources(File, Warnings), sources(File, Infos)}.


-doc "The text of an expression, shortened to 80 characters, for diagnostics.".
-spec expr_text(Expr :: erl_parse:abstract_expr()) -> string().
expr_text(Expr) ->
  Text = lists:flatten(erl_pp:expr(Expr)),
  case length(Text) > 80 of
    true -> lists:sublist(Text, 77) ++ "...";
    false -> Text
  end.


%%% ----------------------------------------------------------------------------
%%% Helpers.
%%% ----------------------------------------------------------------------------

-doc "Builds the reason for `Detail` at `Anno`, reported by `Mod`.".
-spec reason(module(), erl_anno:anno() | none, detail()) -> reason().
reason(Mod, none, Detail) ->
  {Mod, Detail};
reason(Mod, Anno, Detail) ->
  {erl_anno:location(Anno), Mod, Detail}.

-doc "Groups `Reasons` under `File`, sorted by location.".
-spec sources(string(), [reason()]) -> [interfacer_errors:source()].
sources(_, []) ->
  [];
sources(File, Reasons) ->
  [{File, lists:usort(fun order/2, Reasons)}].

-doc "Orders reasons by location, then by detail.".
-spec order(reason(), reason()) -> boolean().
order({Loc0, _, Detail0}, {Loc1, _, Detail1}) ->
  {Loc0, Detail0} =< {Loc1, Detail1};
order({_, _}, {_, _, _}) ->
  true;
order({_, _, _}, {_, _}) ->
  false;
order({_, Detail0}, {_, Detail1}) ->
  Detail0 =< Detail1.
