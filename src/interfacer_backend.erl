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
-module(interfacer_backend).
-moduledoc """
Where ordinary Erlang type information comes from.

A backend supplies specs for the functions of a file: declared ones where the
programmer wrote them, inferred ones where not. Interfacer prefers the declared
`-spec` it reads itself.

Backends: `interfacer_typer` (TypEr, the default), `interfacer_dialyzer`
(Dialyzer's analysis, in process, of all the files of a run at once) and
`interfacer_none` (declared specs only).
""".
-author("laura").

%%% Public API.
-export([backend/1, specs/3]).

%%% Public types.
-export_type([specs/0]).


%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

-doc "Specs for the functions of a file.".
-type specs() :: #{{atom(), arity()} => [erl_parse:abstract_type()]}.


%%% ----------------------------------------------------------------------------
%%% Callbacks.
%%% ----------------------------------------------------------------------------

-doc "The name of the backend, for diagnostics.".
-callback name() -> atom().

-doc "The specs for the functions of `File`.".
-callback specs(File :: file:filename(), Opts :: interfacer:options()) ->
  {ok, specs()} | {error, term()}.

-doc """
The specs for the functions of each of `Files`, analysed together. Without it,
each file is analysed alone with `specs/2`.
""".
-callback run_specs(Files :: [file:filename()], Opts :: interfacer:options()) ->
  #{file:filename() => {ok, specs()} | {error, term()}}.

-optional_callbacks([run_specs/2]).


%%% ----------------------------------------------------------------------------
%%% Public API.
%%% ----------------------------------------------------------------------------

-doc """
The module of a backend: `typer`, `dialyzer`, `none`, or the name of any module
that implements this behaviour.
""".
-spec backend(Name :: atom()) -> module().
backend(typer) -> interfacer_typer;
backend(dialyzer) -> interfacer_dialyzer;
backend(none) -> interfacer_none;
backend(Mod) when is_atom(Mod) -> Mod.

-doc "The specs `Backend` gives the functions of each of `Files`: together, if it can.".
-spec specs(Backend :: module(), Files :: [file:filename()], Opts :: interfacer:options()) ->
  #{file:filename() => {ok, specs()} | {error, term()}}.
specs(Backend, Files, Opts) ->
  _ = code:ensure_loaded(Backend),
  case erlang:function_exported(Backend, run_specs, 2) of
    true -> Backend:run_specs(Files, Opts);
    false -> maps:from_list([{File, Backend:specs(File, Opts)} || File <- Files])
  end.
