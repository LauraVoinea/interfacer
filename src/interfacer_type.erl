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
-module(interfacer_type).
-moduledoc """
Types as Interfacer sees them.

| Type | Meaning |
|---|---|
| `any` | unknown (`term()`, `dynamic()`, `_`): never a definite error |
| `none` | the empty type |
| `{atom, A}`, `atom` | a singleton atom, or any atom |
| `integer`, `float`, `number`, `binary`, `map`, `function`, `reference`, `port` | |
| `nil`, `{list, T}` | `[]`, and lists of `T` |
| `tuple`, `{tuple, Ts}` | any tuple, or a tuple of fixed arity |
| `{pid, I}` | a pid of a process with interface `I`; `{pid, any}` is a plain `pid()` |
| `{union, Ts}` | normalised: flat, sorted, at least two alternatives |
| `{var, V}` | a type variable of a generic spec |
| `{named, Label, T}` | `T`, printed as `Label` in diagnostics |
| `{ref, Key, Label}` | a recursive occurrence of the named type `Key`, as in `foo_in() :: {req, pid_of(foo_in())}`, unfolded when inspected |

Inclusion is three-valued: `yes`, `no` (definitely not included) or `imprecise`
(e.g. an unknown payload). Pids are contravariant: `pid_of(J) =< pid_of(I)` when
`I` is included in `J`. Recursive types are compared coinductively: a comparison
met again while it is being made holds.
""".
-author("laura").

%%% Public API.
-export([from_ast/2, forget/0]).
-export([union/1, tuple/1, unname/1, unfold/1, alts/1, expand/1, element_type/2]).
-export([sub/2, overlap/2, parts/3]).
-export([unify/3, subst/2, vars/1, mentions_pid/1, is_known_pid/1]).
-export([record_type/3, record_update/4, record_field/4]).
-export([pretty/1]).

%%% Public types.
-export_type([type/0, ctx/0, inclusion/0, subst/0]).


%%% ----------------------------------------------------------------------------
%%% Macro and record definitions.
%%% ----------------------------------------------------------------------------

%% Maximum number of alternatives a tuple is expanded to.
-define(EXPAND_LIMIT, 256).

%% Maximum depth of named types expanded while converting a type.
-define(SEEN_LIMIT, 64).

%% Maximum number of recursive occurrences unfolded in a row.
-define(UNFOLD_LIMIT, 16).

%% Maximum length of a printed type.
-define(PRETTY_LIMIT, 240).


%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

-doc "A type; see the module documentation.".
-type type() :: term().

-doc """
Context for converting abstract types: `mod`, the current module; `vars`, type
variable bindings; `resolve_type(Mod, Name, Arity)`, returning
`{ok, Params, Body, Ctx}` or `error`; `resolve_record(Name)`, returning
`{ok, [{Field, TypeAst | undefined}]}` or `error`; and `seen`, the named types
being expanded.
""".
-type ctx() :: #{atom() => term()}.

-doc "The result of an inclusion check.".
-type inclusion() :: yes | no | imprecise.

-doc "Bindings of type variables.".
-type subst() :: #{atom() => type()}.


%%% ----------------------------------------------------------------------------
%%% Conversion from abstract types.
%%% ----------------------------------------------------------------------------

-doc "Converts an `erl_parse` abstract type.".
-spec from_ast(Ast :: erl_parse:abstract_type(), Ctx :: ctx()) -> type().
from_ast({ann_type, _, [_Var, Ast]}, Ctx) -> from_ast(Ast, Ctx);
from_ast({paren_type, _, [Ast]}, Ctx) -> from_ast(Ast, Ctx);
from_ast({var, _, '_'}, _) -> any;
from_ast({var, _, Var}, Ctx) -> maps:get(Var, maps:get(vars, Ctx, #{}), {var, Var});
from_ast({atom, _, Atom}, _) -> {atom, Atom};
from_ast({integer, _, _}, _) -> integer;
from_ast({char, _, _}, _) -> integer;
from_ast({op, _, _, _}, _) -> integer;
from_ast({op, _, _, _, _}, _) -> integer;
from_ast({type, _, union, Asts}, Ctx) -> union([from_ast(Ast, Ctx) || Ast <- Asts]);
from_ast({type, _, tuple, any}, _) -> tuple;
from_ast({type, _, tuple, Asts}, Ctx) -> tuple([from_ast(Ast, Ctx) || Ast <- Asts]);
from_ast({type, _, record, [{atom, _, Name} | Fields]}, Ctx) ->
  record_type(Name, maps:from_list([{Field, from_ast(Ast, Ctx)}
    || {type, _, field_type, [{atom, _, Field}, Ast]} <- Fields]), Ctx);
from_ast({type, _, map, _}, _) -> map;
from_ast({type, _, 'fun', _}, _) -> function;
from_ast({type, _, bounded_fun, _}, _) -> function;
from_ast({type, _, range, _}, _) -> integer;
from_ast({type, _, binary, _}, _) -> binary;
from_ast({type, _, nil, []}, _) -> nil;
from_ast({type, _, Name, Args}, Ctx) when is_list(Args) ->
  builtin(Name, [from_ast(Arg, Ctx) || Arg <- Args]);
from_ast({user_type, _, Name, Args}, Ctx) ->
  user_type(maps:get(mod, Ctx), Name, Args, Ctx);
from_ast({remote_type, _, [{atom, _, Mod}, {atom, _, Name}, Args]}, Ctx) ->
  user_type(Mod, Name, Args, Ctx);
from_ast(_, _) ->
  any.

-doc "Forgets the definitions behind recursive occurrences, at the start of a run.".
-spec forget() -> ok.
forget() ->
  [erase(Key) || {Key = {?MODULE, ref, _}, _} <- get()],
  ok.

-doc "Converts a built-in type.".
builtin(Name, _) when Name =:= term; Name =:= any; Name =:= dynamic -> any;
builtin(Name, _) when Name =:= none; Name =:= no_return -> none;
builtin(Name, _) when Name =:= atom; Name =:= module; Name =:= node -> atom;
builtin(boolean, _) -> union([{atom, true}, {atom, false}]);
builtin(Name, _)
  when
  Name =:= integer; Name =:= non_neg_integer; Name =:= pos_integer;
  Name =:= neg_integer; Name =:= char; Name =:= byte; Name =:= arity ->
  integer;
builtin(float, _) -> float;
builtin(number, _) -> number;
builtin(Name, _)
  when Name =:= binary; Name =:= bitstring; Name =:= nonempty_binary; Name =:= nonempty_bitstring ->
  binary;
builtin(Name, [Elem]) when Name =:= list; Name =:= nonempty_list -> {list, Elem};
builtin(Name, []) when Name =:= list; Name =:= nonempty_list -> {list, any};
builtin(Name, _) when Name =:= string; Name =:= nonempty_string -> {list, integer};
builtin(Name, _)
  when
  Name =:= maybe_improper_list; Name =:= nonempty_maybe_improper_list;
  Name =:= nonempty_improper_list ->
  {list, any};
builtin(tuple, _) -> tuple;
builtin(mfa, _) -> tuple([atom, atom, integer]);
builtin(pid, _) -> {pid, any};
builtin(port, _) -> port;
builtin(reference, _) -> reference;
builtin(identifier, _) -> union([{pid, any}, port, reference]);
builtin(map, _) -> map;
builtin(Name, _) when Name =:= function; Name =:= 'fun' -> function;
builtin(timeout, _) -> union([integer, {atom, infinity}]);
builtin(nil, _) -> nil;
builtin(_, _) -> any.

-doc """
Converts a user-defined type. `pid_of/1` is the pid of a process with the given
interface, in whichever module it is defined.
""".
user_type(_Mod, pid_of, [Arg], Ctx) ->
  {pid, from_ast(Arg, Ctx)};
user_type(Mod, Name, Args, Ctx) ->
  Seen = maps:get(seen, Ctx, #{}),
  ArgTypes = [from_ast(Arg, Ctx) || Arg <- Args],
  Key = {Mod, Name, ArgTypes},
  Label = label(Mod, Name, ArgTypes, Ctx),
  case maps:is_key(Key, Seen) of
    true ->
      % Recursive occurrence.
      {ref, Key, Label};
    false when map_size(Seen) > ?SEEN_LIMIT ->
      {named, Label, any};
    false ->
      Resolve = maps:get(resolve_type, Ctx),
      case Resolve(Mod, Name, length(Args)) of
        {ok, Params, Body, DefCtx} ->
          Bind = maps:from_list(lists:zip(Params, ArgTypes)),
          Type = {named, Label, from_ast(Body, DefCtx#{vars => Bind, seen => Seen#{Key => true}})},
          put({?MODULE, ref, Key}, Type),
          Type;
        error ->
          {named, Label, any}
      end
  end.

-doc "The label of a user-defined type, with its module when it is another.".
label(Mod, Name, ArgTypes, Ctx) ->
  Prefix =
    case Mod =:= maps:get(mod, Ctx) of
      true -> "";
      false -> atom_to_list(Mod) ++ ":"
    end,
  lists:flatten([Prefix, atom_to_list(Name), "(", lists:join(", ", [pretty(Arg) || Arg <- ArgTypes]),
    ")"]).

-doc """
The type of a record `Name` of the context: its fields have the types in
`Given`, else their declared types, else `term()`. `tuple()` if the record is
not known.
""".
-spec record_type(atom(), #{atom() => type()}, ctx()) -> type().
record_type(Name, Given, Ctx) ->
  Key = {record, Name},
  Seen = maps:get(seen, Ctx, #{}),
  Resolve = maps:get(resolve_record, Ctx),
  case {maps:is_key(Key, Seen), Resolve(Name)} of
    {false, {ok, Fields}} ->
      Ctx0 = Ctx#{seen => Seen#{Key => true}},
      Elems = [case maps:find(Field, Given) of
                 {ok, Type} -> Type;
                 error when Default =:= undefined -> any;
                 error -> from_ast(Default, Ctx0)
               end || {Field, Default} <- Fields],
      case tuple([{atom, Name} | Elems]) of
        none -> none;
        Type -> {named, "#" ++ atom_to_list(Name) ++ "{}", Type}
      end;
    _ ->
      tuple
  end.

-doc "The type of `R#Name{...}`, for `R` of type `Type`: fields not in `Given` keep their types in `Type`.".
-spec record_update(type(), atom(), #{atom() => type()}, ctx()) -> type().
record_update(none, _, _, _) ->
  none;
record_update(Type, Name, Given, Ctx) ->
  case (maps:get(resolve_record, Ctx))(Name) of
    {ok, Fields} ->
      Kept = maps:from_list(
        [{Field, Elem} || {K, {Field, _}} <- lists:zip(lists:seq(1, length(Fields)), Fields),
          not maps:is_key(Field, Given),
          Elem <- [element_type(K + 1, Type)],
          Elem =/= none, Elem =/= any]),
      record_type(Name, maps:merge(Kept, Given), Ctx);
    error ->
      tuple
  end.

-doc "The type of `R#Name.Field`, for `R` of type `Type`: `term()` if not known.".
-spec record_field(type(), atom(), atom(), ctx()) -> type().
record_field(none, _, _, _) ->
  none;
record_field(Type, Name, Field, Ctx) ->
  case (maps:get(resolve_record, Ctx))(Name) of
    {ok, Fields} ->
      case index_of(Field, [Field0 || {Field0, _} <- Fields]) of
        {ok, K} ->
          case element_type(K + 1, Type) of
            none -> any;
            Elem -> Elem
          end;
        error ->
          any
      end;
    error ->
      any
  end.

-doc "The position of `Elem` in a list.".
index_of(Elem, List) ->
  index_of(Elem, List, 1).

index_of(_, [], _) -> error;
index_of(Elem, [Elem | _], K) -> {ok, K};
index_of(Elem, [_ | Rest], K) -> index_of(Elem, Rest, K + 1).


%%% ----------------------------------------------------------------------------
%%% Construction and normal form.
%%% ----------------------------------------------------------------------------

-doc "A tuple type: `none` if any element is.".
-spec tuple(Elems :: [type()]) -> type().
tuple(Elems) ->
  case lists:member(none, [strip(Elem) || Elem <- Elems]) of
    true -> none;
    false -> {tuple, Elems}
  end.

-doc "The union of types, in normal form.".
-spec union(Types :: [type()]) -> type().
union(Types) ->
  case flatten(Types) of
    [] ->
      none;
    [Type] ->
      Type;
    Flat ->
      case lists:member(any, Flat) of
        true ->
          any;
        false ->
          case absorb(dedup(Flat)) of
            [] -> none;
            [Type] -> Type;
            More -> {union, More}
          end
      end
  end.

-doc """
The alternatives of unions, flattened. Alternatives keep their names, so
diagnostics can say `#state{}` or `pid_of(foo_in())` rather than spell the type
out.
""".
flatten(Types) ->
  lists:flatmap(
    fun(Type) ->
      case strip(Type) of
        {union, Alts} -> flatten(Alts);
        none -> [];
        any -> [any];
        _ -> [Type]
      end
    end,
    Types
  ).

-doc """
One alternative per type, sorted by type; of several names for the same type the
largest term is kept, so the result does not depend on order.
""".
dedup(Types) ->
  Keyed = lists:foldl(
    fun(Type, Keyed0) ->
      maps:update_with(unname(Type), fun(Old) -> max(Old, Type) end, Type, Keyed0)
    end,
    #{}, Types
  ),
  [Type || {_, Type} <- lists:sort(maps:to_list(Keyed))].

-doc "The type without its top-level names.".
-spec strip(Type :: type()) -> type().
strip({named, _, Type}) -> strip(Type);
strip(Type) -> Type.

-doc "Removes the alternatives included in a wider one, such as `{atom, a}` in `atom`.".
absorb(Types) ->
  Plain = [strip(Type) || Type <- Types],
  Has = fun(Type) -> lists:member(Type, Plain) end,
  [Type || Type <- Types, not absorbed(Type, Has)].

-doc "Whether an alternative is included in a wider one present.".
absorbed({named, _, Type}, Has) -> absorbed(Type, Has);
absorbed({atom, _}, Has) -> Has(atom);
absorbed({tuple, _}, Has) -> Has(tuple);
absorbed(Type, Has) when Type =:= integer; Type =:= float -> Has(number);
absorbed(nil, Has) -> Has({list, any});
absorbed({list, Elem}, Has) when Elem =/= any -> Has({list, any});
absorbed(_, _) -> false.

-doc "The type without any names.".
-spec unname(Type :: type()) -> type().
unname({named, _, Type}) -> unname(Type);
unname({union, Alts}) -> union([unname(Alt) || Alt <- Alts]);
unname({tuple, Elems}) -> tuple([unname(Elem) || Elem <- Elems]);
unname({list, Elem}) -> {list, unname(Elem)};
unname({pid, Iface}) -> {pid, unname(Iface)};
unname(Type) -> Type.

-doc "The type without top-level names, a recursive occurrence replaced by its definition.".
-spec unfold(Type :: type()) -> type().
unfold(Type) ->
  unfold(Type, ?UNFOLD_LIMIT).

unfold({named, _, Type}, N) ->
  unfold(Type, N);
unfold({ref, Key, _}, N) when N > 0 ->
  case get({?MODULE, ref, Key}) of
    undefined -> any;
    Type -> unfold(Type, N - 1)
  end;
unfold({ref, _, _}, _) ->
  any;
unfold(Type, _) ->
  Type.

-doc "The alternatives of a type, top-level names removed.".
-spec alts(Type :: type()) -> [type()].
alts(Type) ->
  case unfold(Type) of
    {union, Alts} ->
      [unfold(Alt) || Alt <- Alts];
    Unfolded ->
      case unname(Unfolded) of
        none -> [];
        {union, _} -> alts(unname(Unfolded));
        _ -> [Unfolded]
      end
  end.

-doc """
The alternatives with tuples distributed over unions in their elements, so that
`{get, a | b}` becomes `{get, a}` and `{get, b}`.
""".
-spec expand(Type :: type()) -> [type()].
expand(Type) ->
  lists:flatmap(fun expand_alt/1, alts(Type)).

-doc "Expands one alternative. A recursive element is not expanded further.".
expand_alt({tuple, Elems}) ->
  Choices = [case strip(Elem) of
               {ref, _, _} -> [Elem];
               _ -> expand(Elem)
             end || Elem <- Elems],
  case lists:foldl(fun(Choice, N) -> N * max(1, length(Choice)) end, 1, Choices) of
    N when N =< ?EXPAND_LIMIT, N > 0 -> [tuple(Combo) || Combo <- cartesian(Choices)];
    _ -> [{tuple, Elems}]
  end;
expand_alt(Type) ->
  [Type].

-doc "The cartesian product of lists.".
cartesian([]) -> [[]];
cartesian([Choice | Rest]) -> [[Elem | Tail] || Elem <- Choice, Tail <- cartesian(Rest)].

-doc "The type of element `N`, from 1, of a tuple type, over its alternatives.".
-spec element_type(N :: pos_integer(), Type :: type()) -> type().
element_type(N, Type) ->
  union([case Alt of
           {tuple, Elems} when length(Elems) >= N -> lists:nth(N, Elems);
           tuple -> any;
           any -> any;
           _ -> none
         end || Alt <- alts(Type)]).


%%% ----------------------------------------------------------------------------
%%% Inclusion.
%%% ----------------------------------------------------------------------------

-doc """
Whether every value of `Sub` is also a value of `Super`.

### Returns
- `yes` if it is
- `no` if it definitely is not
- `imprecise` if it cannot be told, e.g. for an unknown payload
""".
-spec sub(Sub :: type(), Super :: type()) -> inclusion().
sub(Sub, Super) ->
  sub_(unname(Sub), unname(Super)).

sub_(Type, Type) -> yes;
sub_(_, any) -> yes;
sub_(none, _) -> yes;
sub_(any, _) -> imprecise;
sub_(_, none) -> no;
sub_(Sub, Super) when element(1, Sub) =:= ref; element(1, Super) =:= ref ->
  assume({sub, Sub, Super}, yes, fun() -> sub_(unname(unfold(Sub)), unname(unfold(Super))) end);
sub_({union, Alts}, Super) ->
  all_of(fun(Alt) -> sub_(Alt, Super) end, Alts);
sub_(Sub, Super = {union, _}) ->
  Alts = alts(Super),
  all_of(fun(Part) -> best_of(fun(Alt) -> sub_(Part, Alt) end, Alts) end, expand_alt(Sub));
sub_({var, Var}, {var, Var}) -> yes;
sub_({var, _}, _) -> imprecise;
sub_(_, {var, _}) -> imprecise;
sub_({atom, Atom0}, {atom, Atom1}) -> yes_no(Atom0 =:= Atom1);
sub_({atom, _}, atom) -> yes;
sub_(atom, {atom, _}) -> imprecise;
sub_(integer, number) -> yes;
sub_(float, number) -> yes;
sub_(number, integer) -> imprecise;
sub_(number, float) -> imprecise;
sub_(nil, {list, _}) -> yes;
sub_({list, _}, nil) -> imprecise;
sub_({list, Elem0}, {list, Elem1}) ->
  case sub_(Elem0, Elem1) of
    no -> imprecise; % The empty list fits either.
    Result -> Result
  end;
sub_({tuple, Elems0}, {tuple, Elems1}) when length(Elems0) =:= length(Elems1) ->
  % Tuples with different tags are told apart before their other elements are
  % compared, which can be pids of large interfaces.
  Pairs = lists:zip(Elems0, Elems1),
  case [no || {{atom, Atom0}, {atom, Atom1}} <- Pairs, Atom0 =/= Atom1] of
    [] -> all_of(fun({Elem0, Elem1}) -> sub_(Elem0, Elem1) end, Pairs);
    _ -> no
  end;
sub_({tuple, _}, {tuple, _}) -> no;
sub_({tuple, _}, tuple) -> yes;
sub_(tuple, {tuple, _}) -> imprecise;
sub_({pid, Iface0}, {pid, Iface1}) -> pid_sub(Iface0, Iface1);
sub_(Type, Type) -> yes;
sub_(_, _) -> no.

-doc """
The parts of `Type` whose inclusion in `Iface` is `Result`: whole alternatives
of `Type` where all of their expansion has that result, expanded ones otherwise.
""".
-spec parts(Type :: type(), Iface :: type(), Result :: inclusion()) -> [type()].
parts(Type, Iface, Result) ->
  lists:flatmap(
    fun(Alt) ->
      Expanded = expand(Alt),
      case [Part || Part <- Expanded, sub(Part, Iface) =:= Result] of
        [] -> [];
        Parts when length(Parts) =:= length(Expanded) -> [Alt];
        Parts -> Parts
      end
    end,
    alts(Type)
  ).

-doc "Pids are contravariant in their interfaces.".
pid_sub(_, any) -> yes;
pid_sub(any, _) -> imprecise;
pid_sub(Iface0, Iface1) -> sub_(Iface1, Iface0).

yes_no(true) -> yes;
yes_no(false) -> no.

-doc """
The inclusion of all parts, each found by `Fun`: `no` if any is not, without
looking at the parts after it.
""".
all_of(Fun, Parts) ->
  all_of(Fun, Parts, yes).

all_of(_, [], Result) ->
  Result;
all_of(Fun, [Part | Parts], Result) ->
  case Fun(Part) of
    no -> no;
    imprecise -> all_of(Fun, Parts, imprecise);
    yes -> all_of(Fun, Parts, Result)
  end.

-doc """
The inclusion in any alternative, each found by `Fun`: `yes` if one includes it,
without looking at the alternatives after it.
""".
best_of(Fun, Alts) ->
  best_of(Fun, Alts, no).

best_of(_, [], Result) ->
  Result;
best_of(Fun, [Alt | Alts], Result) ->
  case Fun(Alt) of
    yes -> yes;
    imprecise -> best_of(Fun, Alts, imprecise);
    no -> best_of(Fun, Alts, Result)
  end.

-doc """
A comparison met again while it is being made holds: it is assumed for the
duration of the comparison.
""".
assume(Goal, Holds, Fun) ->
  Key = {?MODULE, assumed},
  Assumed =
    case get(Key) of
      undefined -> [];
      Goals -> Goals
    end,
  case lists:member(Goal, Assumed) of
    true ->
      Holds;
    false ->
      put(Key, [Goal | Assumed]),
      try Fun() after put(Key, Assumed) end
  end.


%%% ----------------------------------------------------------------------------
%%% Overlap.
%%% ----------------------------------------------------------------------------

-doc "Whether a value can belong to both types. Used for patterns against interfaces.".
-spec overlap(Type0 :: type(), Type1 :: type()) -> boolean().
overlap(Type0, Type1) ->
  ov(unname(Type0), unname(Type1)).

ov(any, _) -> true;
ov(_, any) -> true;
ov(none, _) -> false;
ov(_, none) -> false;
ov(Type0, Type1) when element(1, Type0) =:= ref; element(1, Type1) =:= ref ->
  assume({ov, Type0, Type1}, true, fun() -> ov(unname(unfold(Type0)), unname(unfold(Type1))) end);
ov({union, Alts}, Type) -> lists:any(fun(Alt) -> ov(Alt, Type) end, Alts);
ov(Type, {union, Alts}) -> lists:any(fun(Alt) -> ov(Type, Alt) end, Alts);
ov({var, _}, _) -> true;
ov(_, {var, _}) -> true;
ov({atom, Atom0}, {atom, Atom1}) -> Atom0 =:= Atom1;
ov({atom, _}, atom) -> true;
ov(atom, {atom, _}) -> true;
ov(Type0, Type1) when (Type0 =:= integer orelse Type0 =:= float), Type1 =:= number -> true;
ov(number, Type) when Type =:= integer; Type =:= float -> true;
ov(nil, {list, _}) -> true;
ov({list, _}, nil) -> true;
ov({list, _}, {list, _}) -> true;
ov({tuple, Elems0}, {tuple, Elems1}) when length(Elems0) =:= length(Elems1) ->
  lists:all(fun({Elem0, Elem1}) -> ov(Elem0, Elem1) end, lists:zip(Elems0, Elems1));
ov({tuple, _}, tuple) -> true;
ov(tuple, {tuple, _}) -> true;
ov({pid, _}, {pid, _}) -> true;
ov(Type, Type) -> true;
ov(_, _) -> false.


%%% ----------------------------------------------------------------------------
%%% Type variables.
%%% ----------------------------------------------------------------------------

-doc """
One-way unification of a template, which may contain variables, with a type:
binds unbound variables.

### Returns
- `{ok, Subst}` with the extended bindings
- `fail` if the type does not fit the template
""".
-spec unify(Template :: type(), Type :: type(), Subst :: subst()) -> {ok, subst()} | fail.
unify(Template, Type, Subst) ->
  u(unname(Template), unname(Type), Subst).

u(Template, Type, Subst) when element(1, Template) =:= ref; element(1, Type) =:= ref ->
  assume({u, Template, Type, Subst}, {ok, Subst},
    fun() -> u(unname(unfold(Template)), unname(unfold(Type)), Subst) end);
u(Template, any, Subst) ->
  % Nothing is known about the type: its variables stay unconstrained.
  {ok, lists:foldl(fun(Var, Subst0) -> maps:merge(#{Var => any}, Subst0) end, Subst, vars(Template))};
u({var, Var}, Type, Subst) ->
  case maps:is_key(Var, Subst) of
    true -> {ok, Subst};
    false -> {ok, Subst#{Var => Type}}
  end;
u({tuple, Templates}, {tuple, Types}, Subst) when length(Templates) =:= length(Types) ->
  lists:foldl(
    fun({Template, Type}, {ok, Subst0}) -> u(Template, Type, Subst0);
      (_, fail) -> fail
    end,
    {ok, Subst}, lists:zip(Templates, Types)
  );
u({tuple, _}, _, _) ->
  fail;
u({atom, Atom}, {atom, Atom}, Subst) ->
  {ok, Subst};
u({atom, _}, _, _) ->
  fail;
u({pid, TemplateIface}, {pid, Iface}, Subst) ->
  % A pid inside a message, e.g. the reply pid of a call: bind from every
  % alternative of its interface that fits, joining the results.
  Results = [Subst0 || Alt <- alts(Iface), Template <- alts(TemplateIface),
    {ok, Subst0} <- [u(Template, Alt, #{})]],
  case Results of
    [] ->
      case vars(TemplateIface) of
        [] -> {ok, Subst};
        _ -> fail
      end;
    _ ->
      {ok, join_substs(Subst, Results)}
  end;
u({list, Template}, {list, Type}, Subst) ->
  u(Template, Type, Subst);
u(Template, _, Subst) ->
  case vars(Template) of
    [] -> {ok, Subst};
    _ -> fail
  end.

-doc "Joins substitutions: each variable not yet bound gets the union of its bindings.".
join_substs(Subst, Results) ->
  lists:foldl(
    fun(Result, Subst0) ->
      maps:fold(
        fun(Var, Type, Subst1) ->
          case maps:is_key(Var, Subst) of
            true -> Subst1;
            false -> Subst1#{Var => union([Type | [maps:get(Var, Subst1) || maps:is_key(Var, Subst1)]])}
          end
        end,
        Subst0, Result
      )
    end,
    Subst, Results
  ).

-doc "Substitutes bound variables; unbound ones become `any`.".
-spec subst(Subst :: subst(), Type :: type()) -> type().
subst(Subst, {var, Var}) ->
  maps:get(Var, Subst, any);
subst(Subst, {named, Label, Type}) ->
  case vars(Type) of
    [] -> {named, Label, Type};
    _ -> subst(Subst, Type)
  end;
subst(Subst, {union, Alts}) ->
  union([subst(Subst, Alt) || Alt <- Alts]);
subst(Subst, {tuple, Elems}) ->
  tuple([subst(Subst, Elem) || Elem <- Elems]);
subst(Subst, {list, Elem}) ->
  {list, subst(Subst, Elem)};
subst(Subst, {pid, Iface}) ->
  {pid, subst(Subst, Iface)};
subst(_, Type) ->
  Type.

-doc "The type variables of a type.".
-spec vars(Type :: type()) -> [atom()].
vars(Type) ->
  lists:usort(vars_(Type)).

vars_({var, Var}) -> [Var];
vars_({named, _, Type}) -> vars_(Type);
vars_({union, Alts}) -> lists:flatmap(fun vars_/1, Alts);
vars_({tuple, Elems}) -> lists:flatmap(fun vars_/1, Elems);
vars_({list, Elem}) -> vars_(Elem);
vars_({pid, Iface}) -> vars_(Iface);
vars_(_) -> [].

-doc "Whether the type mentions a pid.".
-spec mentions_pid(Type :: type()) -> boolean().
mentions_pid(Type) ->
  mentions(fun({pid, _}) -> true; (_) -> false end, Type, []).

-doc "Whether the type mentions a pid whose interface is known.".
-spec is_known_pid(Type :: type()) -> boolean().
is_known_pid(Type) ->
  mentions(fun({pid, Iface}) -> unname(Iface) =/= any; (_) -> false end, Type, []).

-doc "Whether the type has a part for which `Fun` holds, unfolding each recursive type once.".
mentions(Fun, Type, Seen) ->
  Fun(Type) orelse
    case Type of
      {named, _, Type0} -> mentions(Fun, Type0, Seen);
      {union, Alts} -> lists:any(fun(Alt) -> mentions(Fun, Alt, Seen) end, Alts);
      {tuple, Elems} -> lists:any(fun(Elem) -> mentions(Fun, Elem, Seen) end, Elems);
      {list, Elem} -> mentions(Fun, Elem, Seen);
      {ref, Key, _} -> not lists:member(Key, Seen) andalso mentions(Fun, unfold(Type, 1), [Key | Seen]);
      _ -> false
    end.


%%% ----------------------------------------------------------------------------
%%% Printing.
%%% ----------------------------------------------------------------------------

-doc "The type as Erlang type syntax, shortened to 240 characters.".
-spec pretty(Type :: type()) -> string().
pretty(Type) ->
  Text = text(Type),
  case length(Text) > ?PRETTY_LIMIT of
    true -> lists:sublist(Text, ?PRETTY_LIMIT - 3) ++ "...";
    false -> Text
  end.

-doc "The type as Erlang type syntax, in full.".
-spec text(Type :: type()) -> string().
text(Type) ->
  lists:flatten(p(Type)).

p(any) -> "term()";
p(none) -> "none()";
p({atom, Atom}) -> io_lib:write_atom(Atom);
p(atom) -> "atom()";
p(integer) -> "integer()";
p(float) -> "float()";
p(number) -> "number()";
p(binary) -> "binary()";
p(map) -> "map()";
p(function) -> "fun()";
p(reference) -> "reference()";
p(port) -> "port()";
p(nil) -> "[]";
p({list, any}) -> "list()";
p({list, integer}) -> "string()";
p({list, Elem}) -> ["[", p(Elem), "]"];
p(tuple) -> "tuple()";
p({tuple, Elems}) -> ["{", lists:join(", ", [p(Elem) || Elem <- Elems]), "}"];
p({pid, any}) -> "pid()";
p({pid, Iface}) -> ["pid_of(", p(Iface), ")"];
p({union, Alts}) -> lists:join(" | ", dedup_strings([lists:flatten(p(Alt)) || Alt <- Alts]));
p({var, Var}) -> atom_to_list(Var);
p({named, Label, _}) -> Label;
p({ref, _, Label}) -> Label;
p(_) -> "?".

-doc "Each string once: different types may print alike, e.g. two `#state{}` with different field types.".
dedup_strings(Strings) ->
  lists:reverse(lists:foldl(
    fun(String, Acc) ->
      case lists:member(String, Acc) of
        true -> Acc;
        false -> [String | Acc]
      end
    end,
    [], Strings
  )).
