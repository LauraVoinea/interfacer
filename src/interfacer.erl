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
-module(interfacer).
-moduledoc "Checks the messages between Erlang processes against their declared interfaces.".
-author("laura").

%%% Includes.
-include("log.hrl").
-include("interfacer_lib.hrl").

%%% Public API.
-export([main/1, check/2, analyze/2, processes/2, format_error/1]).

%%% Public types.
-export_type([opt_includes/0, opt_src_dirs/0, opt_backend/0, opt_plt/0, opt_typer/0]).
-export_type([opt_verbose/0, opt_processes/0, options/0]).


%%% ----------------------------------------------------------------------------
%%% Macro and record definitions.
%%% ----------------------------------------------------------------------------

%%% Command line arguments.

% Include directories, also passed to the backend.
-define(OPT_INCLUDES, includes).

% Directories where other modules are found by name.
-define(OPT_SRC_DIRS, src_dirs).

% Source of ordinary Erlang types.
-define(OPT_BACKEND, backend).

% PLT for TypEr.
-define(OPT_PLT, plt).

% TypEr executable.
-define(OPT_TYPER, typer).

% List info diagnostics too.
-define(OPT_VERBOSE, verbose).

% List the functions that run under each process interface.
-define(OPT_PROCESSES, processes).

%%% Error types.

%% File that cannot be read.
-define(E_BAD__FILE, e_bad__file).

%%% Warning types.

%% Backend that failed.
-define(W_BAD__BACKEND, w_bad__backend).


%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

-doc "Include directories, also passed to the backend.".
-type opt_includes() :: {?OPT_INCLUDES, [file:name_all()]}.

-doc "Directories where other modules are found by name: behaviours, and modules of remote types.".
-type opt_src_dirs() :: {?OPT_SRC_DIRS, [file:name_all()]}.

-doc "Source of ordinary Erlang types: `typer`, `dialyzer`, `none`, or a module implementing `interfacer_backend`.".
-type opt_backend() :: {?OPT_BACKEND, atom()}.

-doc "PLT for TypEr and Dialyzer.".
-type opt_plt() :: {?OPT_PLT, file:name_all()}.

-doc "TypEr executable.".
-type opt_typer() :: {?OPT_TYPER, file:name_all()}.

-doc "List info diagnostics too.".
-type opt_verbose() :: {?OPT_VERBOSE, boolean()}.

-doc "List the functions that run under each process interface.".
-type opt_processes() :: {?OPT_PROCESSES, boolean()}.

-doc "Module options.".
-type options() :: [opt_includes() | opt_src_dirs() | opt_backend() | opt_plt() | opt_typer()
  | opt_verbose() | opt_processes()].


%%% ----------------------------------------------------------------------------
%%% Public API.
%%% ----------------------------------------------------------------------------

-doc """
Runs the command line on `Args`, for the escripts `src/interfacer` and the one
rebar3 builds.

The `include` and `src` directories of the tree the escript is in are added to
those given, for `interfacer.hrl` and `mini_gen_server`.

Halts with status 0 if no file has errors, 1 otherwise.
""".
-spec main(Args :: [string()]) -> no_return().
main(Args) ->
  case argparse:run(Args, cli(tree()), #{progname => interfacer}) of
    ok -> erlang:halt(0);
    error -> erlang:halt(1)
  end.

-doc """
Checks Erlang modules for messages their processes' interfaces do not accept.

Errors and warnings are printed on the standard error, and infos too when
`verbose` is set.

### Returns
- `ok` if no module has errors
- `error` otherwise
""".
-spec check(Files, Opts) -> ok | error
  when
  Files :: [file:name()],
  Opts :: options().
check(Files, Opts) when is_list(Files), is_list(Opts) ->
  Opts0 = with_src_dirs(Files, Opts),
  RunSpecs = run_specs(Files, Opts0),
  Runs = [{File, run(File, RunSpecs, Opts0)} || File <- Files],
  Results = [Result || {_, {Result, _}} <- Runs],
  [show_result(Result, Opts0) || Result <- Results],
  case proplists:get_value(?OPT_PROCESSES, Opts0, false) of
    true -> [show_processes(File, Processes) || {File, {_, Processes}} <- Runs];
    false -> ok
  end,
  show_summary(Results, Opts0),
  case [error || {error, _, _, _} <- Results] of
    [] -> ok;
    _ -> error
  end.

-doc """
Checks an Erlang module, without printing.

### Returns
- `{ok, Inferred, Warnings, Infos}` if there are no errors, `Inferred` being
  what the passes found for each function
- `{error, Errors, Warnings, Infos}` otherwise
""".
-spec analyze(File, Opts) -> interfacer_lib:result()
  when
  File :: file:name(),
  Opts :: options().
analyze(File, Opts) ->
  element(1, run(File, run_specs([File], Opts), Opts)).

-doc """
The functions of `File` grouped by the interface of the process they run in,
declared or inherited from their callers, with `undefined` for functions no
interface reaches.

### Returns
- `[{Interface, FunRefs}]`
""".
-spec processes(File, Opts) -> [{Iface, [interfacer_check:fun_ref()]}]
  when
  File :: file:name(),
  Opts :: options(),
  Iface :: interfacer_type:type() | undefined.
processes(File, Opts) ->
  element(2, run(File, run_specs([File], Opts), Opts)).



%%% ----------------------------------------------------------------------------
%%% Command line.
%%% ----------------------------------------------------------------------------

-doc "The command line arguments, and their handler.".
-spec cli(Tree :: {ok, file:filename()} | error) -> argparse:command().
cli(Tree) ->
  #{
    arguments => [
      #{name => files,
        nargs => nonempty_list,
        type => string,
        help => "Erlang files to check"
      },
      #{name => ?OPT_INCLUDES,
        long => "-includes",
        short => $I,
        type => string,
        action => append,
        help => "include directories, also passed to the backend"
      },
      #{name => ?OPT_SRC_DIRS,
        long => "-sources",
        short => $S,
        type => string,
        action => append,
        help => "directories where other modules are found by name, such as behaviours"
      },
      #{name => ?OPT_BACKEND,
        long => "-backend",
        short => $b,
        type => {atom, unsafe},
        default => typer,
        help => "typer, dialyzer, none, or a module implementing interfacer_backend"
      },
      #{name => ?OPT_PLT,
        long => "-plt",
        type => string,
        help => "PLT for TypEr"
      },
      #{name => ?OPT_TYPER,
        long => "-typer",
        type => string,
        help => "TypEr executable"
      },
      #{name => ?OPT_PROCESSES,
        long => "-processes",
        short => $p,
        type => boolean,
        default => false,
        help => "also list the functions that run under each process interface"
      },
      #{name => ?OPT_VERBOSE,
        long => "-verbose",
        short => $v,
        type => boolean,
        default => false,
        help => "also list info diagnostics: what could not be checked"
      }
    ],
    handler =>
    fun(Args = #{files := Files}) ->
      Opts = [{?OPT_INCLUDES, maps:get(?OPT_INCLUDES, Args, []) ++ tree_dir(Tree, "include")},
        {?OPT_SRC_DIRS, maps:get(?OPT_SRC_DIRS, Args, []) ++ tree_dir(Tree, "src")}
        | [{Key, maps:get(Key, Args)} || Key <- [?OPT_BACKEND, ?OPT_PLT, ?OPT_TYPER, ?OPT_PROCESSES,
          ?OPT_VERBOSE], maps:is_key(Key, Args)]],
      check(Files, Opts)
    end
  }.

-doc """
The tree the escript is in: the nearest directory above it with
`include/interfacer.hrl`.

### Returns
- `{ok, Dir}` with the directory
- `error` if there is none
""".
-spec tree() -> {ok, file:filename()} | error.
tree() ->
  tree(filename:dirname(filename:absname(escript:script_name()))).

-doc "The nearest directory from `Dir` up with `include/interfacer.hrl`.".
-spec tree(Dir :: file:filename()) -> {ok, file:filename()} | error.
tree(Dir) ->
  case filelib:is_regular(filename:join([Dir, "include", "interfacer.hrl"])) of
    true ->
      {ok, Dir};
    false ->
      case filename:dirname(Dir) of
        Dir -> error;
        Parent -> tree(Parent)
      end
  end.

-doc "The directory `Name` of the tree, if there is one.".
-spec tree_dir(Tree :: {ok, file:filename()} | error, Name :: string()) -> [file:filename()].
tree_dir({ok, Dir}, Name) -> [filename:join(Dir, Name)];
tree_dir(error, _) -> [].


%%% ----------------------------------------------------------------------------
%%% Checking pipeline.
%%% ----------------------------------------------------------------------------

-doc """
Checks an Erlang module, one of a run whose files the backend gave `RunSpecs`:
its result, as `analyze/2` gives it, and its functions grouped by the interface
of the process they run in, as `processes/2` gives them.
""".
-spec run(file:name(), #{file:name() => {ok, interfacer_backend:specs()} | {error, term()}}, options()) ->
  {interfacer_lib:result(), [{interfacer_type:type() | undefined, [interfacer_check:fun_ref()]}]}.
run(File, RunSpecs, Opts) ->
  interfacer_module:forget(),
  Opts0 = with_src_dirs([File], Opts),
  case read_module(File, Opts0) of
    {ok, Mod} ->
      {Specs, Warnings} = file_specs(File, RunSpecs, Opts0),
      Others = maps:from_list([{list_to_atom(filename:basename(Other, ".erl")), OtherSpecs}
        || Other := {ok, OtherSpecs} <- RunSpecs, Other =/= File]),
      {Result, Inferred} = interfacer_check:module(Mod, Specs, Others, Opts0),
      Groups = maps:groups_from_list(fun({_, #{iface := Iface}}) -> Iface end,
        fun({FunRef, _}) -> FunRef end, maps:to_list(Inferred)),
      {add_warnings(Warnings, Result),
        lists:sort([{Iface, lists:sort(FunRefs)} || {Iface, FunRefs} <- maps:to_list(Groups)])};
    Error ->
      {Error, []}
  end.

-doc "Loads an Erlang module.".
-spec read_module(File, Opts) -> {ok, Mod} | {error, Errors, Warnings, Infos}
  when
  File :: file:name(),
  Opts :: options(),
  Mod :: interfacer_module:mod(),
  Errors :: interfacer_errors:errors(),
  Warnings :: interfacer_errors:warnings(),
  Infos :: interfacer_errors:infos().
read_module(File, Opts) ->
  ?DEBUG("Load module '~s'.", [File]),
  case interfacer_module:load(File, Opts) of
    {ok, Mod} ->
      {ok, Mod};
    {error, {parse, {Loc, Reporter, Detail}}} ->
      % Syntax and preprocessor errors, formatted by epp or erl_parse.
      Analysis = interfacer_lib:push_error(Reporter, Loc, Detail, #analysis{file = File}),
      interfacer_lib:return(Analysis);
    {error, Reason} ->
      Analysis = ?pushError(?E_BAD__FILE, none, Reason, #analysis{file = File}),
      interfacer_lib:return(Analysis)
  end.

-doc "The specs the selected backend gives the functions of each of `Files`, together if it can.".
-spec run_specs([file:name()], options()) ->
  #{file:name() => {ok, interfacer_backend:specs()} | {error, term()}}.
run_specs(Files, Opts) ->
  Backend = backend(Opts),
  ?DEBUG("Backend '~p' for ~p file(s).", [Backend:name(), length(Files)]),
  interfacer_backend:specs(Backend, Files, Opts).

-doc "The specs of `File` in `RunSpecs`, with a warning if the backend failed on it.".
-spec file_specs(file:name(), #{file:name() => {ok, interfacer_backend:specs()} | {error, term()}}, options()) ->
  {interfacer_backend:specs(), interfacer_errors:warnings()}.
file_specs(File, RunSpecs, Opts) ->
  case maps:get(File, RunSpecs) of
    {ok, Specs} ->
      {Specs, []};
    {error, Reason} ->
      Analysis = ?pushWarning(?W_BAD__BACKEND, none, {(backend(Opts)):name(), Reason}, #analysis{file = File}),
      {ok, _, Warnings, _} = interfacer_lib:return(Analysis),
      {#{}, Warnings}
  end.

-doc "The selected backend.".
backend(Opts) ->
  interfacer_backend:backend(proplists:get_value(?OPT_BACKEND, Opts, typer)).

-doc "Adds warnings to a result.".
add_warnings(Warnings, {ok, Result, Warnings0, Infos}) ->
  {ok, Result, Warnings ++ Warnings0, Infos};
add_warnings(Warnings, {error, Errors, Warnings0, Infos}) ->
  {error, Errors, Warnings ++ Warnings0, Infos}.

-doc "Adds the directories of `Files` to those where other modules are found.".
with_src_dirs(Files, Opts) ->
  SrcDirs = proplists:get_value(?OPT_SRC_DIRS, Opts, [])
    ++ lists:usort([filename:dirname(File) || File <- Files]),
  [{?OPT_SRC_DIRS, SrcDirs} | proplists:delete(?OPT_SRC_DIRS, Opts)].


%%% ----------------------------------------------------------------------------
%%% Output.
%%% ----------------------------------------------------------------------------

-doc "Prints the errors, warnings, and with `verbose` infos, of a result.".
show_result({ok, _, Warnings, Infos}, Opts) ->
  interfacer_errors:show_warnings(Warnings),
  show_infos(Infos, Opts);
show_result({error, Errors, Warnings, Infos}, Opts) ->
  interfacer_errors:show_warnings(Warnings),
  interfacer_errors:show_errors(Errors),
  show_infos(Infos, Opts).

-doc "Prints infos, with `verbose`.".
show_infos(Infos, Opts) ->
  case proplists:get_value(?OPT_VERBOSE, Opts, false) of
    true -> interfacer_errors:show_infos(Infos);
    false -> ok
  end.

-doc "Prints the number of errors, warnings and infos.".
show_summary(Results, Opts) ->
  Count = fun(Sources) -> length([Reason || {_, Reasons} <- Sources, Reason <- Reasons]) end,
  Errors = lists:sum([Count(Sources) || {error, Sources, _, _} <- Results]),
  Warnings = lists:sum([Count(Sources) || {_, _, Sources, _} <- Results]),
  Infos = lists:sum([Count(Sources) || {_, _, _, Sources} <- Results]),
  io:format("~p error(s), ~p warning(s), ~p info~s~n",
    [Errors, Warnings, Infos,
      case proplists:get_value(?OPT_VERBOSE, Opts, false) of
        true -> "";
        false -> " (-v to list)"
      end]).

-doc "Prints the functions that run under each process interface.".
show_processes(File, Groups) ->
  io:format("~s: processes~n", [File]),
  [io:format("  ~s~n    ~s~n",
    [case Iface of
       undefined -> "(no interface)";
       _ -> interfacer_type:pretty(Iface)
     end,
      lists:join(" ", [io_lib:format("~p/~p", [Name, Arity]) || {Name, Arity} <- FunRefs])])
    || {Iface, FunRefs} <- Groups],
  ok.


%%% ----------------------------------------------------------------------------
%%% Error formatting.
%%% ----------------------------------------------------------------------------

-doc """
Formats `Detail` to human-readable form.

### Returns
- message as a possibly deep [`io_lib:chars()`](`t:io_lib:chars/0`) list
""".
-spec format_error(Detail :: interfacer_lib:detail()) -> io_lib:chars().
format_error({?E_BAD__FILE, Reason}) ->
  io_lib:format(
    "cannot read: ~s",
    [reason_text(Reason)]
  );
format_error({?W_BAD__BACKEND, {Name, Reason}}) ->
  io_lib:format(
    "backend '~p' failed, so only the specs in the source are used: ~s",
    [Name, reason_text(Reason)]
  ).

-doc "The text of a failure reason.".
reason_text({typer, Status, Lines}) ->
  Text = lists:flatten(lists:join(" ", [Line || Line <- Lines, Line =/= ""])),
  case rejected_spec("TypEr", Text) of
    nomatch -> io_lib:format("typer exited with status ~p: ~ts", [Status, Text]);
    Rejected -> Rejected
  end;
reason_text(typer_not_found) ->
  "TypEr not found";
reason_text({dialyzer, Message}) ->
  Text = lists:flatten(lists:join(" ", string:lexemes(Message, " \n\t"))),
  case rejected_spec("Dialyzer", Text) of
    nomatch -> Text;
    Rejected -> Rejected
  end;
reason_text(Reason) when is_atom(Reason) ->
  file:format_error(Reason);
reason_text(Reason) ->
  io_lib:format("~0p", [Reason]).

-doc "The text of a spec that `Tool` rejects, if `Text` is the analysis's message about one.".
rejected_spec(Tool, Text) ->
  Opts = [{capture, all_but_first, list}, unicode],
  Conflict = "Error in contract of function [^:\\s]+:(\\S+)\\s+The contract is: (.*?)\\s+"
    "but the inferred signature is: (.*)",
  case re:run(Text, Conflict, Opts) of
    {match, [Fun, Spec, Inferred]} ->
      io_lib:format("'~ts' has spec '~ts', but ~s infers '~ts'", [Fun, Spec, Tool, Inferred]);
    nomatch ->
      case re:run(Text, "Error in contract of function [^:\\s]+:(\\S+?): (.*)", Opts) of
        {match, [Fun, Error]} -> io_lib:format("~s rejects the spec of '~ts': ~ts", [Tool, Fun, Error]);
        nomatch -> nomatch
      end
  end.
