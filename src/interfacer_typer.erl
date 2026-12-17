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
-module(interfacer_typer).
-moduledoc """
TypEr backend: runs `typer --show` on the file and parses the specs it prints.

TypEr prints declared specs as they are and inferred success typings for the
rest, one `-spec` per line.

Options: `typer`, the path to the executable; `plt`, the path to a PLT,
otherwise TypEr's default; `includes`, passed on as `-I`.
""".
-author("laura").
-behaviour(interfacer_backend).

%%% Public API.
-export([name/0, specs/2, parse/1]).


%%% ----------------------------------------------------------------------------
%%% Public API.
%%% ----------------------------------------------------------------------------

-doc "The name of the backend.".
-spec name() -> typer.
name() ->
  typer.

-doc """
The specs TypEr shows for the functions of `File`.

### Returns
- `{ok, Specs}` with the parsed specs
- `{error, typer_not_found}` if there is no TypEr executable
- `{error, {typer, Status, Lines}}` if TypEr fails, with the first lines of its
  output
""".
-spec specs(File :: file:filename(), Opts :: interfacer:options()) ->
  {ok, interfacer_backend:specs()} | {error, term()}.
specs(File, Opts) ->
  case executable(Opts) of
    false ->
      {error, typer_not_found};
    Exe ->
      Plt =
        case proplists:get_value(plt, Opts) of
          undefined -> [];
          Path -> ["--plt", Path]
        end,
      Includes = lists:append([["-I", Dir] || Dir <- proplists:get_value(includes, Opts, [])]),
      case run(Exe, ["--show"] ++ Plt ++ Includes ++ [File]) of
        {0, Out} -> {ok, parse(Out)};
        {Status, Out} -> {error, {typer, Status, first_lines(Out, 3)}}
      end
  end.

-doc "The specs in TypEr's output: every line starting with `-spec` is one spec form.".
-spec parse(Out :: binary()) -> interfacer_backend:specs().
parse(Out) ->
  Lines = string:split(unicode:characters_to_list(Out), "\n", all),
  maps:from_list([Spec || Line <- Lines, lists:prefix("-spec ", Line), Spec <- parse_spec(Line)]).


%%% ----------------------------------------------------------------------------
%%% Helpers.
%%% ----------------------------------------------------------------------------

-doc """
The TypEr executable: from the options, the path, or the running Erlang.

### Returns
- the path of the executable
- `false` if there is none
""".
-spec executable(Opts :: interfacer:options()) -> file:filename() | false.
executable(Opts) ->
  case proplists:get_value(typer, Opts) of
    undefined ->
      case os:find_executable("typer") of
        false ->
          Local = filename:join([code:root_dir(), "bin", "typer"]),
          filelib:is_regular(Local) andalso Local;
        Exe ->
          Exe
      end;
    Exe ->
      case filelib:is_regular(Exe) of
        true -> Exe;
        false -> os:find_executable(Exe)
      end
  end.

-doc "Runs the executable, collecting its exit status and output.".
run(Exe, Args) ->
  Port = open_port({spawn_executable, Exe},
    [{args, Args}, exit_status, stderr_to_stdout, binary, use_stdio]),
  collect(Port, []).

-doc "Collects the output of a port until it exits.".
collect(Port, Acc) ->
  receive
    {Port, {data, Data}} -> collect(Port, [Data | Acc]);
    {Port, {exit_status, Status}} -> {Status, iolist_to_binary(lists:reverse(Acc))}
  end.

-doc "Parses one `-spec` line.".
parse_spec(Line) ->
  case erl_scan:string(Line) of
    {ok, Tokens, _} ->
      case erl_parse:parse_form(Tokens) of
        {ok, {attribute, _, spec, {{Name, Arity}, Clauses}}} -> [{{Name, Arity}, Clauses}];
        _ -> []
      end;
    _ ->
      []
  end.

-doc "The first `N` lines of the output.".
first_lines(Out, N) ->
  lists:sublist(string:split(unicode:characters_to_list(Out), "\n", all), N).
