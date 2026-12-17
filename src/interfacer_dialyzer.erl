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
-module(interfacer_dialyzer).
-moduledoc """
Dialyzer backend: runs Dialyzer's success-typing analysis inside Interfacer, on
all the files of a run at once, through the TypEr core of the dialyzer
application. Gives the specs TypEr shows, and types the calls between the files
of the run.

Options: `plt`, the path to a PLT, otherwise Dialyzer's default; `includes`,
include directories.
""".
-author("laura").
-behaviour(interfacer_backend).

%%% Public API.
-export([name/0, specs/2, run_specs/2]).


%%% ----------------------------------------------------------------------------
%%% Public API.
%%% ----------------------------------------------------------------------------

-doc "The name of the backend.".
-spec name() -> dialyzer.
name() ->
  dialyzer.

-doc "The specs the analysis of `File` alone gives its functions.".
-spec specs(File :: file:filename(), Opts :: interfacer:options()) ->
  {ok, interfacer_backend:specs()} | {error, term()}.
specs(File, Opts) ->
  maps:get(File, run_specs([File], Opts)).

-doc """
The specs the analysis of `Files` together gives their functions. If it fails,
each file is analysed alone, so that only the files at fault have no specs.

### Returns
- for each file, `{ok, Specs}`, or `{error, {dialyzer, Message}}` with the
  message the analysis stopped with
""".
-spec run_specs(Files :: [file:filename()], Opts :: interfacer:options()) ->
  #{file:filename() => {ok, interfacer_backend:specs()} | {error, term()}}.
run_specs(Files, Opts) ->
  case analyze(Files, Opts) of
    {ok, ByFile} ->
      maps:from_list([{File, {ok, maps:get(filename:absname(File), ByFile, #{})}} || File <- Files]);
    {error, _} when length(Files) > 1 ->
      maps:from_list([{File, maps:get(File, run_specs([File], Opts))} || File <- Files]);
    {error, Reason} ->
      maps:from_list([{File, {error, Reason}} || File <- Files])
  end.


%%% ----------------------------------------------------------------------------
%%% Helpers.
%%% ----------------------------------------------------------------------------

-doc """
Runs the analysis on `Files` in a process of its own, so that the tables it
creates go with it.
""".
analyze(Files, Opts) ->
  Args = maps:from_list(
    [{mode, show}, {files, [filename:absname(File) || File <- Files]},
      {includes, proplists:get_value(includes, Opts, [])}, {io, io()}]
    ++ [{plt, Plt} || Plt <- [proplists:get_value(plt, Opts)], Plt =/= undefined]
  ),
  {Pid, Ref} = spawn_monitor(
    fun() ->
      put(?MODULE, []),
      ok = typer_core:run(Args),
      exit({done, lists:reverse(get(?MODULE))})
    end
  ),
  receive
    {'DOWN', Ref, process, Pid, {done, Lines}} -> {ok, by_file(Lines)};
    {'DOWN', Ref, process, Pid, {abort, Message}} -> {error, {dialyzer, Message}};
    {'DOWN', Ref, process, Pid, Reason} -> {error, Reason}
  end.

-doc "Printers that keep what the analysis shows, and stop it when it aborts.".
io() ->
  #{debug => fun(_, _) -> ok end,
    warn => fun(_, _) -> ok end,
    info => fun(Format, Data) -> put(?MODULE, [lists:flatten(io_lib:format(Format, Data)) | get(?MODULE)]) end,
    abort => fun(Format, Data) -> exit({abort, message(lists:flatten(io_lib:format(Format, Data)))}) end}.

-doc "A message the analysis stopped with, without the prefix TypEr gives it.".
message("typer: " ++ Message) -> Message;
message(Message) -> Message.

-doc "The specs shown for each file, by the absolute name of the file.".
by_file(Lines) ->
  {Specs, _} = lists:foldl(
    fun("\n%% File: " ++ Quoted, {Acc, _}) ->
        {ok, Tokens, _} = erl_scan:string(Quoted ++ "."),
        {ok, File} = erl_parse:parse_term(Tokens),
        {Acc, File};
      ("-spec " ++ _ = Line, {Acc, File}) ->
        {maps:update_with(File, fun(Lines0) -> [Line | Lines0] end, [Line], Acc), File};
      (_, State) ->
        State
    end,
    {#{}, none}, Lines
  ),
  maps:map(fun(_, Lines0) ->
    interfacer_typer:parse(unicode:characters_to_binary(lists:join("\n", lists:reverse(Lines0))))
  end, Specs).
