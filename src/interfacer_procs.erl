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
-module(interfacer_procs).
-moduledoc """
Reads what a module declares for the checks: the interfaces of its functions
and registered names, and the behaviour that dispatches to its callbacks. Builds
its call graph, and from it the process interface of each function, declared or
inherited from its callers. Checks the declarations: C1 and C2 of `Checks.md`.
""".
-author("laura").

%%% Includes.
-include("interfacer_lib.hrl").

%%% Public API.
-export([registered/2, dispatch_info/2, declared_ifaces/3]).
-export([call_graph/1, call_order/1, by_callsite/2, proc_ifaces/2, is_spawn/1, is_fun_expr/1]).
-export([spawn_target/2, spawn_iface/4, remote_iface/3]).
-export([check_declarations/3, format_error/1]).

%%% Public types.
-export_type([dispatch/0, dispatch_entry/0]).


%%% ----------------------------------------------------------------------------
%%% Macro definitions.
%%% ----------------------------------------------------------------------------

%% BIFs that spawn a process.
-define(SPAWNS, [spawn, spawn_link, spawn_monitor, spawn_opt, spawn_request]).

%%% Error types.

%% Interface type not declared in the module.
-define(E_UNDEF__IFACE_TYPE, e_undef__iface_type).

%% Malformed interface attribute entry.
-define(E_BAD__IFACE_ATTR, e_bad__iface_attr).

%%% Warning types.

%% Interface attribute naming a function the module does not define.
-define(W_UNDEF__IFACE_FUN, w_undef__iface_fun).

%%% Info types.

%% Module-level interface that no dispatching behaviour uses.
-define(I_UNUSED__MOD_IFACE, i_unused__mod_iface).


%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

-doc "Function reference.".
-type fun_ref() :: {Name :: atom(), Arity :: arity()}.

-doc "What a function does with another of its module; see `call_graph/1`.".
-type use() :: {local | spawned | ref, fun_ref()}.

-doc """
Messages tagged `Tag` go to the callback `Fun/Arity`, whose argument K is element
`lists:nth(K, Positions)` of the message; see `dispatch_entries/1`.
""".
-type dispatch_entry() :: {Tag :: atom(), Fun :: atom(), Arity :: arity(), Positions :: [pos_integer()]}.

-doc "How a behaviour hands messages to its callbacks, and their `-callback` specs.".
-type dispatch() :: #{behaviour := module(),
                      entries := [dispatch_entry()],
                      callbacks := #{fun_ref() => [erl_parse:abstract_type()]},
                      bctx := interfacer_type:ctx()}.


%%% ----------------------------------------------------------------------------
%%% Declared interfaces and registered names.
%%% ----------------------------------------------------------------------------

-doc "The interfaces of the registered names declared by the module.".
-spec registered(interfacer_module:mod(), interfacer_type:ctx()) -> #{atom() => interfacer_type:type()}.
registered(#{registered := Registered}, Ctx) ->
  maps:from_list([{Name, interfacer_module:type_of_name(TypeName, Ctx)}
    || {Name, TypeName} <- Registered]).

-doc """
The interfaces declared for functions, and the module-level interface for the
`-callback`s of a dispatching behaviour.
""".
-spec declared_ifaces(interfacer_module:mod(), interfacer_type:ctx(), dispatch() | undefined) ->
  #{fun_ref() => interfacer_type:type()}.
declared_ifaces(Mod, Ctx, Dispatch) ->
  #{functions := Funs, iface_module := ModIfaces} = Mod,
  FunIfaces = maps:from_list(
    [{FunRef, interfacer_module:type_of_name(TypeName, Ctx)}
      || FunRef <- maps:keys(Funs), {ok, TypeName} <- [interfacer_module:fun_iface(Mod, FunRef)]]
  ),
  case {ModIfaces, Dispatch} of
    {[], _} ->
      FunIfaces;
    {_, undefined} ->
      FunIfaces;
    {_, #{callbacks := Callbacks}} ->
      % Callbacks of a behaviour run in the server process.
      Iface = module_iface(ModIfaces, Ctx),
      maps:merge(
        maps:from_list([{FunRef, Iface} || FunRef <- maps:keys(Callbacks), maps:is_key(FunRef, Funs)]),
        FunIfaces
      )
  end.

-doc """
The module-level interface: one type, or the union of several for a callback
module of several kinds of server, as in `-interface([a_in, b_in])`.
""".
-spec module_iface([atom()], interfacer_type:ctx()) -> interfacer_type:type().
module_iface([TypeName], Ctx) ->
  interfacer_module:type_of_name(TypeName, Ctx);
module_iface(TypeNames, Ctx) ->
  Ifaces = [interfacer_module:type_of_name(TypeName, Ctx) || TypeName <- TypeNames],
  Label = lists:join(" | ", [interfacer_type:pretty(Iface) || Iface <- Ifaces]),
  {named, lists:flatten(Label), interfacer_type:union(Ifaces)}.

-doc """
Checks the interface declarations: types the module does not declare, functions
it does not define, declarations with no effect, and malformed entries.
""".
-spec check_declarations(interfacer_module:mod(), dispatch() | undefined, interfacer_lib:analysis()) ->
  interfacer_lib:analysis().
check_declarations(Mod, Dispatch, Analysis) ->
  #{types := Types, iface_funs := Entries, iface_module := ModIfaces,
    registered := Registered, functions := Funs, malformed := Malformed} = Mod,
  Anno = erl_anno:new(1),
  TypeNames = [TypeName || {_, _, TypeName} <- Entries]
    ++ [TypeName || {_, TypeName} <- Registered] ++ ModIfaces,
  Analysis0 = lists:foldl(
    fun(TypeName, Analysis1) ->
      ?pushError(?E_UNDEF__IFACE_TYPE, Anno, TypeName, Analysis1)
    end,
    Analysis, [TypeName || TypeName <- lists:usort(TypeNames),
      not maps:is_key({TypeName, 0}, Types)]
  ),
  Analysis1 = lists:foldl(
    fun(Name, Analysis2) ->
      ?pushWarning(?W_UNDEF__IFACE_FUN, Anno, Name, Analysis2)
    end,
    Analysis0, [Name || Entry = {Name, _, _} <- Entries,
      not lists:any(fun(FunRef) -> interfacer_module:declares(Entry, FunRef) end, maps:keys(Funs))]
  ),
  Analysis2 =
    if ModIfaces =/= [], Dispatch =:= undefined ->
      ?pushInfo(?I_UNUSED__MOD_IFACE, Anno, {}, Analysis1);
      true -> Analysis1
    end,
  lists:foldl(
    fun({Line, Attr, Entry}, Analysis3) ->
      ?pushError(?E_BAD__IFACE_ATTR, erl_anno:new(Line), {Attr, Entry}, Analysis3)
    end,
    Analysis2, Malformed
  ).


%%% ----------------------------------------------------------------------------
%%% Behaviours that dispatch.
%%% ----------------------------------------------------------------------------

-doc "Finds the interface model for a dispatching behaviour, if any.".
-spec dispatch_info(interfacer_module:mod(), interfacer:options()) -> dispatch() | undefined.
dispatch_info(#{behaviours := Behaviours, iface_module := ModIfaces}, Opts) when ModIfaces =/= [] ->
  case [Info || Behaviour <- Behaviours, Info <- behaviour_dispatch(Behaviour, Opts)] of
    [Info | _] -> Info;
    [] -> undefined
  end;
dispatch_info(_, _) ->
  undefined.

-doc "The dispatch entries and `-callback` specs of a behaviour, if it dispatches.".
behaviour_dispatch(Behaviour, Opts) ->
  case interfacer_module:find(Behaviour, Opts) of
    {ok, BehaviourMod = #{callbacks := Callbacks}} ->
      case dispatch_entries(BehaviourMod) of
        [] ->
          [];
        Entries ->
          [#{behaviour => Behaviour, entries => Entries, callbacks => Callbacks,
            bctx => interfacer_module:type_ctx(BehaviourMod, Opts)}]
      end;
    error ->
      []
  end.

-doc """
How a behaviour hands messages to its callbacks, read from its receives. A
clause whose pattern is a tuple tagged with an atom, and whose body calls one of
the behaviour's `-callback`s through a variable module, as in
`{cast, Msg} -> Mod:handle_cast(Msg, State)`, hands the messages with that tag
to the callback. The leading arguments of the call that are variables of the
pattern are elements of the message; the others are not.
""".
-spec dispatch_entries(interfacer_module:mod()) -> [dispatch_entry()].
dispatch_entries(#{functions := Funs, callbacks := Callbacks}) ->
  lists:usort(receive_entries(maps:values(Funs), Callbacks)).

-doc "The dispatch entries of the receive clauses in `Term`.".
receive_entries({'receive', _, Clauses}, Callbacks) ->
  clause_entries(Clauses, Callbacks);
receive_entries({'receive', _, Clauses, Timeout, After}, Callbacks) ->
  clause_entries(Clauses, Callbacks) ++ receive_entries([Timeout, After], Callbacks);
receive_entries(Term, Callbacks) when is_tuple(Term) ->
  receive_entries(tuple_to_list(Term), Callbacks);
receive_entries(Terms, Callbacks) when is_list(Terms) ->
  lists:flatmap(fun(Term) -> receive_entries(Term, Callbacks) end, Terms);
receive_entries(_, _) ->
  [].

-doc "The dispatch entries of receive clauses, and of the receives in their bodies.".
clause_entries(Clauses, Callbacks) ->
  lists:flatmap(
    fun({clause, _, Pats, _, Body}) ->
      tagged_entries(Pats, Body, Callbacks) ++ receive_entries(Body, Callbacks)
    end,
    Clauses
  ).

-doc "The entries of a receive clause whose pattern is a tuple tagged with an atom.".
tagged_entries([{tuple, _, Elems = [{atom, _, Tag} | _]}], Body, Callbacks) ->
  Vars = maps:from_list([{Var, K} || {{var, _, Var}, K} <- lists:zip(Elems, lists:seq(1, length(Elems))),
    Var =/= '_']),
  [{Tag, Fun, length(Args), Positions}
    || {Fun, Args} <- callback_calls(Body, Callbacks),
      Positions <- [leading_positions(Args, Vars)], Positions =/= []];
tagged_entries(_, _, _) ->
  [].

-doc "The calls to `-callback`s through a variable module in `Term`, outside nested receives.".
callback_calls({call, _, {remote, _, {var, _, _}, {atom, _, Fun}}, Args}, Callbacks)
  when is_map_key({Fun, length(Args)}, Callbacks) ->
  [{Fun, Args} | callback_calls(Args, Callbacks)];
callback_calls({'receive', _, _}, _) ->
  [];
callback_calls({'receive', _, _, _, _}, _) ->
  [];
callback_calls(Term, Callbacks) when is_tuple(Term) ->
  callback_calls(tuple_to_list(Term), Callbacks);
callback_calls(Terms, Callbacks) when is_list(Terms) ->
  lists:flatmap(fun(Term) -> callback_calls(Term, Callbacks) end, Terms);
callback_calls(_, _) ->
  [].

-doc "The message elements of the leading arguments that are variables of the pattern.".
leading_positions([{var, _, Var} | Args], Vars) when is_map_key(Var, Vars) ->
  [maps:get(Var, Vars) | leading_positions(Args, Vars)];
leading_positions(_, _) ->
  [].


%%% ----------------------------------------------------------------------------
%%% Call graph.
%%% ----------------------------------------------------------------------------

-doc """
What each function of the module does with the others, in one walk over its
body: `{local, F}`, it calls F in its own process; `{spawned, F}`, it calls F
from a fun passed to a spawn BIF; `{ref, F}`, it passes F as `fun F/A`.
""".
-spec call_graph(interfacer_module:mod()) -> #{fun_ref() => [use()]}.
call_graph(#{functions := Funs, name := Name}) ->
  maps:map(fun(_, Clauses) -> lists:usort(uses(Clauses, local, Name, Funs)) end, Funs).

-doc "The uses of the functions of the module in `Term`, as in `call_graph/1`.".
uses({call, _, Operator, Args}, Kind, Name, Funs) ->
  Callee =
    case Operator of
      {atom, _, Fun} -> [{Fun, length(Args)}];
      {remote, _, {atom, _, Name}, {atom, _, Fun}} -> [{Fun, length(Args)}];
      _ -> []
    end,
  ArgKind =
    fun(Arg) ->
      case is_spawn(Operator) andalso is_fun_expr(Arg) of
        true -> spawned;
        false -> Kind
      end
    end,
  [{Kind, FunRef} || FunRef <- Callee, maps:is_key(FunRef, Funs)]
    ++ uses(Operator, Kind, Name, Funs)
    ++ lists:flatmap(fun(Arg) -> uses(Arg, ArgKind(Arg), Name, Funs) end, Args);
uses({'fun', _, {function, Fun, Arity}}, _, _, _) when is_atom(Fun) ->
  [{ref, {Fun, Arity}}];
uses(Term, Kind, Name, Funs) when is_tuple(Term) ->
  uses(tuple_to_list(Term), Kind, Name, Funs);
uses(Terms, Kind, Name, Funs) when is_list(Terms) ->
  lists:flatmap(fun(Term) -> uses(Term, Kind, Name, Funs) end, Terms);
uses(_, _, _, _) ->
  [].

-doc "Whether the operator is a spawn BIF.".
is_spawn({atom, _, Fun}) ->
  lists:member(Fun, ?SPAWNS);
is_spawn({remote, _, {atom, _, Mod}, {atom, _, Fun}}) when Mod =:= erlang; Mod =:= proc_lib ->
  lists:member(Fun, ?SPAWNS);
is_spawn(_) ->
  false.

-doc "Whether the expression is a fun with clauses.".
is_fun_expr({'fun', _, {clauses, _}}) -> true;
is_fun_expr({named_fun, _, _, _}) -> true;
is_fun_expr(_) -> false.

-doc """
Callers before callees, and the reverse: depth-first from the functions nothing
calls, exported ones usually, then from the rest.
""".
-spec call_order(#{fun_ref() => [use()]}) -> {[fun_ref()], [fun_ref()]}.
call_order(Uses) ->
  Graph = maps:map(fun(_, Uses0) -> lists:usort([Callee || {Kind, Callee} <- Uses0, Kind =/= ref]) end, Uses),
  Called = lists:usort(lists:append(maps:values(Graph))),
  Roots = [FunRef || FunRef <- lists:sort(maps:keys(Graph)), not lists:member(FunRef, Called)],

  % Each function goes in front of everything it calls: reverse postorder.
  {Down, _} = lists:foldl(fun(FunRef, Acc) -> dfs(FunRef, Graph, Acc) end, {[], #{}},
    Roots ++ lists:sort(maps:keys(Graph))),
  {Down, lists:reverse(Down)}.

-doc "Depth-first traversal of the call graph.".
dfs(FunRef, Graph, {Order, Seen}) ->
  case maps:is_key(FunRef, Seen) of
    true ->
      {Order, Seen};
    false ->
      {Order0, Seen0} = lists:foldl(fun(Callee, Acc) -> dfs(Callee, Graph, Acc) end,
        {Order, Seen#{FunRef => true}}, maps:get(FunRef, Graph, [])),
      {[FunRef | Order0], Seen0}
  end.

-doc """
Functions whose parameters come from their call sites: not exported, without a
spec, called directly somewhere and never passed as `fun F/A`.
""".
-spec by_callsite(interfacer_module:mod(), #{fun_ref() => [use()]}) -> sets:set(fun_ref()).
by_callsite(#{specs := Specs, exports := Exports}, Uses) ->
  All = lists:usort(lists:append(maps:values(Uses))),
  Referenced = [FunRef || {ref, FunRef} <- All],
  sets:from_list([FunRef || {Kind, FunRef} <- All, Kind =/= ref, not maps:is_key(FunRef, Specs),
    not lists:member(FunRef, Exports), not lists:member(FunRef, Referenced)]).


%%% ----------------------------------------------------------------------------
%%% Spawns.
%%% ----------------------------------------------------------------------------

-doc """
The interface of the process a spawn BIF with arguments `Args` starts, in the
module `Here`, whose functions have the process interfaces `Ifaces`.
""".
-spec spawn_iface([erl_parse:abstract_expr()], module(), #{fun_ref() => interfacer_type:type()},
    interfacer:options()) -> interfacer_type:type().
spawn_iface(Args, Here, Ifaces, Opts) ->
  case spawn_target(Args, Here) of
    {local, FunRef} -> maps:get(FunRef, Ifaces, any);
    {remote, Mod, FunRef} -> remote_iface(Mod, FunRef, Opts);
    unknown -> any
  end.

-doc "The function a spawn BIF with arguments `Args` runs, in the module `Here`.".
-spec spawn_target([erl_parse:abstract_expr()], module()) ->
  {local, fun_ref()} | {remote, module(), fun_ref()} | unknown.
spawn_target([{'fun', _, {function, Name, Arity}}], _) ->
  {local, {Name, Arity}};
spawn_target([{'fun', _, {function, {atom, _, Mod}, {atom, _, Name}, {integer, _, Arity}}}], Here) ->
  module_target(Mod, {Name, Arity}, Here);
spawn_target([{'fun', _, {clauses, [{clause, _, [], [], Body}]}}], Here) ->
  % A fun whose last expression is a call runs that function.
  case lists:last(Body) of
    {call, _, {atom, _, Name}, Args} -> {local, {Name, length(Args)}};
    {call, _, {remote, _, {atom, _, Mod}, {atom, _, Name}}, Args} ->
      module_target(Mod, {Name, length(Args)}, Here);
    _ -> unknown
  end;
spawn_target([Fun, _Opts], Here) when element(1, Fun) =:= 'fun' ->
  spawn_target([Fun], Here);
spawn_target([{atom, _, Mod}, {atom, _, Name}, Args | _], Here) ->
  module_target(Mod, {Name, list_length(Args)}, Here);
spawn_target([_Node, {atom, _, Mod}, {atom, _, Name}, Args], Here) ->
  module_target(Mod, {Name, list_length(Args)}, Here);
spawn_target(_, _) ->
  unknown.

-doc "A function of the module `Here` or of another.".
module_target(Here, FunRef, Here) -> {local, FunRef};
module_target(Mod, FunRef, _) -> {remote, Mod, FunRef}.

-doc "The length of a list expression, if known.".
list_length({nil, _}) ->
  0;
list_length({cons, _, _, Tail}) ->
  case list_length(Tail) of
    any -> any;
    N -> N + 1
  end;
list_length(_) ->
  any.

-doc "The declared interface of a function in another module.".
-spec remote_iface(module(), fun_ref(), interfacer:options()) -> interfacer_type:type().
remote_iface(Mod, FunRef, Opts) ->
  case interfacer_module:find(Mod, Opts) of
    {ok, RemoteMod} ->
      case interfacer_module:fun_iface(RemoteMod, FunRef) of
        {ok, TypeName} -> interfacer_module:type_of_name(TypeName, interfacer_module:type_ctx(RemoteMod, Opts));
        error -> any
      end;
    error ->
      any
  end.


%%% ----------------------------------------------------------------------------
%%% Process interfaces.
%%% ----------------------------------------------------------------------------

-doc """
The process interface of each function, declared or inherited from its callers
in the same process, and the functions that run in processes of different
interfaces.
""".
-spec proc_ifaces(#{fun_ref() => [use()]}, #{fun_ref() => interfacer_type:type()}) ->
  {#{fun_ref() => interfacer_type:type()}, sets:set(fun_ref())}.
proc_ifaces(Uses, Declared) ->
  Callers = maps:fold(
    fun(Caller, Uses0, Callers0) ->
      lists:foldl(
        fun(Callee, Callers1) ->
          maps:update_with(Callee, fun(FunRefs) -> [Caller | FunRefs] end, [Caller], Callers1)
        end,
        Callers0, [Callee || {local, Callee} <- Uses0]
      )
    end,
    #{}, Uses
  ),
  Bases = inherit(maps:map(fun(_, Iface) -> [Iface] end, Declared), Declared, Callers,
    maps:keys(Uses)),
  Ifaces = maps:map(
    fun(_, [Iface]) ->
      Iface;
      (_, Ifaces0) ->
        % Called in processes with different interfaces.
        Label = lists:join(" | ", [interfacer_type:pretty(Iface) || Iface <- Ifaces0]),
        {named, lists:flatten(Label), interfacer_type:union(Ifaces0)}
    end,
    Bases
  ),
  {Ifaces, sets:from_list([FunRef || FunRef := [_, _ | _] <- Bases])}.

-doc "The declared interfaces each function can run under, through its callers.".
-spec inherit(Bases, Declared, Callers, FunRefs) -> Bases
  when
  Bases :: #{fun_ref() => [interfacer_type:type()]},
  Declared :: #{fun_ref() => interfacer_type:type()},
  Callers :: #{fun_ref() => [fun_ref()]},
  FunRefs :: [fun_ref()].
inherit(Bases, Declared, Callers, FunRefs) ->
  Bases0 = lists:foldl(
    fun(FunRef, Bases1) when is_map_key(FunRef, Declared) ->
      Bases1;
      (FunRef, Bases1) ->
        case lists:usort(lists:append([maps:get(Caller, Bases1, [])
          || Caller <- maps:get(FunRef, Callers, [])])) of
          [] -> Bases1;
          Ifaces -> Bases1#{FunRef => Ifaces}
        end
    end,
    Bases, FunRefs
  ),
  case Bases0 =:= Bases of
    true -> Bases;
    false -> inherit(Bases0, Declared, Callers, FunRefs)
  end.


%%% ----------------------------------------------------------------------------
%%% Diagnostics.
%%% ----------------------------------------------------------------------------

-doc """
Formats `Detail` to human-readable form.

See the error, warning and info types above for the codes.

### Returns
- message as a possibly deep [`io_lib:chars()`](`t:io_lib:chars/0`) list
""".
-spec format_error(Detail :: interfacer_lib:detail()) -> io_lib:chars().
format_error({?E_UNDEF__IFACE_TYPE, TypeName}) ->
  io_lib:format(
    "interface type '~p()' is not declared in this module",
    [TypeName]
  );
format_error({?E_BAD__IFACE_ATTR, {Attr, Entry}}) ->
  io_lib:format(
    "-~p entry '~0p' is not of the form ~s",
    [Attr, Entry, attr_form(Attr)]
  );
format_error({?W_UNDEF__IFACE_FUN, Name}) ->
  io_lib:format(
    "-interface names '~p', which this module does not define",
    [Name]
  );
format_error({?I_UNUSED__MOD_IFACE, {}}) ->
  "the module-level -interface is not used: no behaviour of this module hands messages to its callbacks".

-doc "The forms an interface attribute entry may take.".
attr_form(interface) -> "T, {F, T} or {F, A, T}";
attr_form(registered_interface) -> "{Name, T}".
