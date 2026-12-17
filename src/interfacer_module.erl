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
-module(interfacer_module).
-moduledoc """
Reads a module: parses it with `epp` and indexes what Interfacer needs.

Other modules, such as behaviours and the modules of remote types and specs,
are found by name in the source directories given by the `src_dirs` option,
and cached for the run.
""".
-author("laura").

%%% Public API.
-export([load/2, find/2, forget/0, type_ctx/2, type_of_name/2]).
-export([declares/2, fun_iface/2]).

%%% Public types.
-export_type([mod/0]).


%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

-doc """
A loaded module.

- `iface_module`: the module-level interfaces, from `-interface(T).` or the
  type names in a list
- `iface_funs`: the function interfaces, from `-interface([{F, T}, {F, A, T}])`
- `registered`: the interfaces of registered names, from `-registered_interface`
- `malformed`: the entries of these attributes of none of their forms
""".
-type mod() :: #{
  name := module() | undefined,
  file := file:filename(),
  forms := [erl_parse:abstract_form()],
  exports := [{atom(), arity()}],
  behaviours := [module()],
  records := #{atom() => [{atom(), erl_parse:abstract_type() | undefined}]},
  types := #{{atom(), arity()} => {[atom()], erl_parse:abstract_type()}},
  specs := #{{atom(), arity()} => [erl_parse:abstract_type()]},
  callbacks := #{{atom(), arity()} => [erl_parse:abstract_type()]},
  functions := #{{atom(), arity()} => [erl_parse:abstract_clause()]},
  iface_module := [atom()],
  iface_funs := [{atom(), arity() | any, atom()}],
  registered := [{atom(), atom()}],
  malformed := [{non_neg_integer(), atom(), term()}]
}.


%%% ----------------------------------------------------------------------------
%%% Public API.
%%% ----------------------------------------------------------------------------

-doc """
Loads the module in `File`, using the `includes` option and the directory of
`File` as include directories.

### Returns
- `{ok, Mod}` with the indexed module
- `{error, Reason}` if the file cannot be read or parsed
""".
-spec load(File, Opts) -> {ok, Mod} | {error, Reason}
  when
  File :: file:filename(),
  Opts :: interfacer:options(),
  Mod :: mod(),
  Reason :: term().
load(File, Opts) ->
  Includes = proplists:get_value(includes, Opts, []) ++ [filename:dirname(File)],
  case epp:parse_file(File, [{includes, Includes}]) of
    {ok, Forms} ->
      case [Error || {error, Error} <- Forms] of
        [] -> {ok, index(File, Forms)};
        [Error | _] -> {error, {parse, Error}}
      end;
    {error, Reason} ->
      {error, Reason}
  end.

-doc """
Finds the module `Name` in the source directories, cached for the run.

### Returns
- `{ok, Mod}` with the indexed module
- `error` if it is not found or cannot be read
""".
-spec find(Name :: module(), Opts :: interfacer:options()) -> {ok, mod()} | error.
find(Name, Opts) ->
  Key = {?MODULE, Name},
  case get(Key) of
    undefined ->
      Result = find_uncached(Name, Opts),
      put(Key, Result),
      Result;
    Cached ->
      Cached
  end.

-doc "Empties the cache, at the start of a run.".
-spec forget() -> ok.
forget() ->
  [erase(Key) || {Key = {?MODULE, _}, _} <- get()],
  interfacer_type:forget().

-doc """
The context `interfacer_type:from_ast/2` needs to read the types written in
`Mod`.
""".
-spec type_ctx(Mod :: mod(), Opts :: interfacer:options()) -> interfacer_type:ctx().
type_ctx(Mod = #{name := Name, records := Records}, Opts) ->
  #{mod => Name, vars => #{}, seen => #{},
    resolve_type => fun(Mod0, Name0, Arity) -> resolve_type(Mod, Mod0, Name0, Arity, Opts) end,
    resolve_record => fun(Record) -> maps:find(Record, Records) end}.

-doc "Whether an `-interface` entry, `{F, T}` or `{F, A, T}`, declares the function `FunRef`.".
-spec declares({atom(), arity() | any, atom()}, {atom(), arity()}) -> boolean().
declares({Name0, Arity0, _}, {Name, Arity}) ->
  Name0 =:= Name andalso (Arity0 =:= any orelse Arity0 =:= Arity).

-doc "The interface type the first `-interface` entry that declares `FunRef` names, if any.".
-spec fun_iface(mod(), {atom(), arity()}) -> {ok, atom()} | error.
fun_iface(#{iface_funs := Entries}, FunRef) ->
  case [TypeName || Entry = {_, _, TypeName} <- Entries, declares(Entry, FunRef)] of
    [TypeName | _] -> {ok, TypeName};
    [] -> error
  end.

-doc "The type named by an interface attribute: a 0-arity type of the module.".
-spec type_of_name(TypeName :: atom(), Ctx :: interfacer_type:ctx()) -> interfacer_type:type().
type_of_name(TypeName, Ctx) ->
  interfacer_type:from_ast({user_type, erl_anno:new(0), TypeName, []}, Ctx).


%%% ----------------------------------------------------------------------------
%%% Indexing.
%%% ----------------------------------------------------------------------------

-doc "Indexes the forms of a module.".
index(File, Forms) ->
  Mod = #{name => undefined, file => File, forms => Forms, exports => [], behaviours => [],
    records => #{}, types => #{}, specs => #{}, callbacks => #{}, functions => #{},
    iface_module => [], iface_funs => [], registered => [], malformed => []},
  lists:foldl(fun index_form/2, Mod, interfacer_bindings:forms(Forms)).

-doc "Indexes a form.".
index_form({attribute, _, module, Name}, Mod) when is_atom(Name) ->
  Mod#{name := Name};
index_form({attribute, _, export, FunRefs}, Mod = #{exports := Exports}) ->
  Mod#{exports := Exports ++ FunRefs};
index_form({attribute, _, Attr, Name}, Mod = #{behaviours := Behaviours})
  when Attr =:= behaviour; Attr =:= behavior ->
  Mod#{behaviours := Behaviours ++ [Name]};
index_form({attribute, _, record, {Name, Fields}}, Mod = #{records := Records}) ->
  Mod#{records := Records#{Name => [field(Field) || Field <- Fields]}};
index_form({attribute, _, Attr, {Name, Body, Params}}, Mod = #{types := Types})
  when Attr =:= type; Attr =:= opaque; Attr =:= nominal ->
  Mod#{types := Types#{{Name, length(Params)} => {[Var || {var, _, Var} <- Params], Body}}};
index_form({attribute, _, spec, {{Name, Arity}, Clauses}}, Mod = #{specs := Specs}) ->
  Mod#{specs := Specs#{{Name, Arity} => Clauses}};
index_form({attribute, _, spec, {{_Mod, Name, Arity}, Clauses}}, Mod = #{specs := Specs}) ->
  Mod#{specs := Specs#{{Name, Arity} => Clauses}};
index_form({attribute, _, callback, {{Name, Arity}, Clauses}}, Mod = #{callbacks := Callbacks}) ->
  Mod#{callbacks := Callbacks#{{Name, Arity} => Clauses}};
index_form({attribute, Anno, Attr, Value}, Mod)
  when Attr =:= interface; Attr =:= registered_interface ->
  Entries =
    case is_list(Value) of
      true -> Value;
      false -> [Value]
    end,
  lists:foldl(fun(Entry, Mod0) -> index_entry(Attr, Entry, Anno, Mod0) end, Mod, Entries);
index_form({function, _, Name, Arity, Clauses}, Mod = #{functions := Funs}) ->
  Mod#{functions := Funs#{{Name, Arity} => Clauses}};
index_form(_, Mod) ->
  Mod.

-doc "The name and declared type of a record field.".
field({record_field, _, {atom, _, Field}}) ->
  {Field, undefined};
field({record_field, _, {atom, _, Field}, _Default}) ->
  {Field, undefined};
field({typed_record_field, RecordField, Type}) ->
  {element(1, field(RecordField)), Type}.

-doc "Indexes an entry of an interface attribute.".
index_entry(interface, TypeName, _, Mod = #{iface_module := TypeNames}) when is_atom(TypeName) ->
  Mod#{iface_module := TypeNames ++ [TypeName]};
index_entry(interface, {Name, TypeName}, _, Mod = #{iface_funs := Entries})
  when is_atom(Name), is_atom(TypeName) ->
  Mod#{iface_funs := Entries ++ [{Name, any, TypeName}]};
index_entry(interface, {Name, Arity, TypeName}, _, Mod = #{iface_funs := Entries})
  when is_atom(Name), is_integer(Arity), Arity >= 0, is_atom(TypeName) ->
  Mod#{iface_funs := Entries ++ [{Name, Arity, TypeName}]};
index_entry(registered_interface, {Name, TypeName}, _, Mod = #{registered := Registered})
  when is_atom(Name), is_atom(TypeName) ->
  Mod#{registered := Registered ++ [{Name, TypeName}]};
index_entry(Attr, Entry, Anno, Mod = #{malformed := Malformed}) ->
  Mod#{malformed := Malformed ++ [{erl_anno:line(Anno), Attr, Entry}]}.


%%% ----------------------------------------------------------------------------
%%% Helpers.
%%% ----------------------------------------------------------------------------

-doc "Finds the module `Name` in the source directories.".
find_uncached(Name, Opts) ->
  Files = [File || Dir <- proplists:get_value(src_dirs, Opts, []),
    File <- [filename:join(Dir, atom_to_list(Name) ++ ".erl")], filelib:is_regular(File)],
  case Files of
    [File | _] ->
      case load(File, Opts) of
        {ok, Mod} -> {ok, Mod};
        {error, _} -> error
      end;
    [] ->
      error
  end.

-doc "Resolves the type `Mod0:Name/Arity` named in `Mod`.".
resolve_type(Mod = #{name := Name}, Mod0, Name0, Arity, Opts) ->
  Source =
    case Mod0 of
      Name -> {ok, Mod};
      _ -> find(Mod0, Opts)
    end,
  case Source of
    {ok, Def = #{types := Types}} ->
      case maps:find({Name0, Arity}, Types) of
        {ok, {Params, Body}} -> {ok, Params, Body, type_ctx(Def, Opts)};
        error -> error
      end;
    error ->
      error
  end.
