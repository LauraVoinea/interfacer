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
-module(interfacer_bindings).
-moduledoc """
Resolves Erlang's lexical bindings for Interfacer's structured IR.

The IR keeps the parsed Erlang node shapes and source names. Its internal
annotations identify the binding referred to by each variable occurrence,
distinguish binding from matching and reading, and describe the bindings
exported by branches. Branch inputs are in source clause order, with a
receive's timeout body last. This IR is for analysis, not for the compiler;
keep the original forms for consumers that require standard erl_anno data.
""".

-export([forms/1, id/1, role/1, joins/1, fun_id/1]).
-export_type([id/0]).

-type id() :: pos_integer().
-type scope() :: #{atom() => id()}.
-type branch_join() :: {id(), [id()]}.

-doc "Assigns binding IDs to the function forms of a module.".
-spec forms([erl_parse:abstract_form()]) -> [erl_parse:abstract_form()].
forms(Forms) ->
  {Result, _} = lists:mapfoldl(
    fun
      ({function, Anno, Name, Arity, Clauses}, Next) ->
        {Lowered, _, Next0} = clauses(Clauses, #{}, shadow, Next),
        {{function, Anno, Name, Arity, Lowered}, Next0};
      (Form, Next) ->
        {Form, Next}
    end, 1, Forms),
  Result.

-doc "The binding ID of a variable, or its name for an unresolved or original node.".
-spec id({var, term(), atom()}) -> id() | atom().
id({var, Anno, Name}) ->
  {Id, _} = get_meta(binding, Anno, {Name, unknown}),
  Id.

-doc "Whether a variable occurrence binds, matches, or reads a binding.".
-spec role({var, term(), atom()}) -> bind | match | use | unknown.
role({var, Anno, _}) ->
  {_, Role} = get_meta(binding, Anno, {undefined, unknown}),
  Role.

-doc "The exported bindings of a branching expression and their incoming bindings.".
-spec joins(term()) -> [branch_join()].
joins(Anno) ->
  get_meta(joins, Anno, []).

-doc "The recursive self binding of a named fun.".
-spec fun_id(term()) -> id() | undefined.
fun_id(Anno) ->
  get_meta(fun_binding, Anno, undefined).

get_meta(Key, Anno, Default) when is_list(Anno) ->
  proplists:get_value(Key, Anno, Default);
get_meta(_, _, Default) ->
  Default.

put_meta(Key, Value, Anno) when is_list(Anno) ->
  lists:keystore(Key, 1, Anno, {Key, Value});
put_meta(Key, Value, Anno) ->
  [{location, Anno}, {Key, Value}].

variable(Anno, Name, Id, Role) ->
  {var, put_meta(binding, {Id, Role}, Anno), Name}.

%% A case or receive head can match an imported variable. In a function head
%% a name instead shadows the enclosing variable; keys and sizes in patterns
%% are still evaluated with access to the enclosing scope.
-spec clauses([erl_parse:abstract_clause()], scope(), shadow | match, id()) ->
  {[erl_parse:abstract_clause()], [scope()], id()}.
clauses(Clauses, Scope, Mode, Next) ->
  {Pairs, Next0} = lists:mapfoldl(
    fun({clause, Anno, Pats, Guards, Body}, N) ->
      Visible =
        case Mode of
          shadow -> #{};
          match -> Scope
        end,
      {Pats0, Bound, N0} = patterns(Pats, Visible, Scope, N),
      Inside = maps:merge(Scope, Bound),
      {Guards0, _, N1} = expr(Guards, Inside, N0),
      {Body0, After, N2} = exprs(Body, Inside, N1),
      {{{clause, Anno, Pats0, Guards0, Body0}, After}, N2}
    end, Next, Clauses),
  {Result, Scopes} = lists:unzip(Pairs),
  {Result, Scopes, Next0}.

%% Allocate a new binding for every name introduced on all branches.
branch_joins(Anno, Before, [], Next) ->
  {Anno, Before, Next};
branch_joins(Anno, Before, [First | Rest] = Branches, Next) ->
  Exports = [Name || Name <- lists:sort(maps:keys(First)),
    not maps:is_key(Name, Before), lists:all(fun(S) -> maps:is_key(Name, S) end, Rest)],
  {Joins, {Scope, Next0}} = lists:mapfoldl(
    fun(Name, {Scope0, Id}) ->
      {{Id, [maps:get(Name, S) || S <- Branches]}, {Scope0#{Name => Id}, Id + 1}}
    end, {Before, Next}, Exports),
  Anno0 = case Joins of [] -> Anno; _ -> put_meta(joins, Joins, Anno) end,
  {Anno0, Scope, Next0}.

exprs(Exprs, Scope, Next) ->
  {Result, {Scope0, Next0}} = lists:mapfoldl(
    fun(E, {S, N}) ->
      {E0, S0, N0} = expr(E, S, N),
      {E0, {S0, N0}}
    end, {Scope, Next}, Exprs),
  {Result, Scope0, Next0}.

expr(Var = {var, _, '_'}, Scope, Next) ->
  {Var, Scope, Next};
expr(Var = {var, Anno, Name}, Scope, Next) ->
  case maps:find(Name, Scope) of
    {ok, Id} -> {variable(Anno, Name, Id, use), Scope, Next};
    error -> {Var, Scope, Next}
  end;
expr({Tag, Anno, Pat, Value}, Scope, Next) when Tag =:= match; Tag =:= maybe_match ->
  {Value0, AfterValue, Next0} = expr(Value, Scope, Next),
  {Pat0, AfterPat, Next1} = pattern(Pat, AfterValue, AfterValue, Next0),
  {{Tag, Anno, Pat0, Value0}, AfterPat, Next1};
expr({'case', Anno, Value, Clauses}, Scope, Next) ->
  {Value0, AfterValue, Next0} = expr(Value, Scope, Next),
  {Clauses0, Scopes, Next1} = clauses(Clauses, AfterValue, match, Next0),
  {Anno0, After, Next2} = branch_joins(Anno, AfterValue, Scopes, Next1),
  {{'case', Anno0, Value0, Clauses0}, After, Next2};
expr({Tag, Anno, Clauses}, Scope, Next) when Tag =:= 'if'; Tag =:= 'receive' ->
  {Clauses0, Scopes, Next0} = clauses(Clauses, Scope, match, Next),
  {Anno0, After, Next1} = branch_joins(Anno, Scope, Scopes, Next0),
  {{Tag, Anno0, Clauses0}, After, Next1};
expr({'receive', Anno, Clauses, Timeout, Body}, Scope, Next) ->
  {Timeout0, AfterTimeout, Next0} = expr(Timeout, Scope, Next),
  %% Names bound in the timeout expression are only visible after the receive.
  {Clauses0, Scopes, Next1} = clauses(Clauses, Scope, match, Next0),
  {Body0, AfterBody, Next2} = exprs(Body, Scope, Next1),
  {Anno0, After, Next3} = branch_joins(Anno, AfterTimeout, Scopes ++ [AfterBody], Next2),
  {{'receive', Anno0, Clauses0, Timeout0, Body0}, After, Next3};
expr({'fun', Anno, {clauses, Clauses}}, Scope, Next) ->
  {Clauses0, _, Next0} = clauses(Clauses, Scope, shadow, Next),
  {{'fun', Anno, {clauses, Clauses0}}, Scope, Next0};
expr(Node = {'fun', _, {function, _, _}}, Scope, Next) ->
  {Node, Scope, Next};
expr({bin_element, Anno, Value, Size, Types}, Scope, Next) ->
  {[Value0, Size0], After, Next0} = siblings([Value, Size], Scope, Next),
  {{bin_element, Anno, Value0, Size0, Types}, After, Next0};
expr({'fun', Anno, {function, Module, Function, Arity}}, Scope, Next) ->
  {[M, F, A], After, Next0} = siblings([Module, Function, Arity], Scope, Next),
  {{'fun', Anno, {function, M, F, A}}, After, Next0};
expr({named_fun, Anno, '_', Clauses}, Scope, Next) ->
  {Clauses0, _, Next0} = clauses(Clauses, Scope, shadow, Next),
  {{named_fun, Anno, '_', Clauses0}, Scope, Next0};
expr({named_fun, Anno, Name, Clauses}, Scope, Next) ->
  {Clauses0, _, Next0} = clauses(Clauses, Scope#{Name => Next}, shadow, Next + 1),
  {{named_fun, put_meta(fun_binding, Next, Anno), Name, Clauses0}, Scope, Next0};
expr({Tag, Anno, Body, Qualifiers}, Scope, Next)
  when Tag =:= lc; Tag =:= bc; Tag =:= mc ->
  {Qualifiers0, Inside, Next0} = qualifiers(Qualifiers, Scope, Next),
  {Body0, _, Next1} = expr(Body, Inside, Next0),
  {{Tag, Anno, Body0, Qualifiers0}, Scope, Next1};
expr({'try', Anno, Body, Of, Catch, After}, Scope, Next) ->
  {Body0, AfterBody, Next0} = exprs(Body, Scope, Next),
  {Of0, _, Next1} = clauses(Of, AfterBody, match, Next0),
  {Catch0, _, Next2} = clauses(Catch, Scope, match, Next1),
  {After0, _, Next3} = exprs(After, Scope, Next2),
  {{'try', Anno, Body0, Of0, Catch0, After0}, Scope, Next3};
expr({'catch', Anno, Body}, Scope, Next) ->
  {Body0, _, Next0} = expr(Body, Scope, Next),
  {{'catch', Anno, Body0}, Scope, Next0};
expr({'maybe', Anno, Body}, Scope, Next) ->
  {Body0, _, Next0} = exprs(Body, Scope, Next),
  {{'maybe', Anno, Body0}, Scope, Next0};
expr({'maybe', Anno, Body, {'else', ElseAnno, Else}}, Scope, Next) ->
  {Body0, _, Next0} = exprs(Body, Scope, Next),
  {Else0, _, Next1} = clauses(Else, Scope, match, Next0),
  {{'maybe', Anno, Body0, {'else', ElseAnno, Else0}}, Scope, Next1};
expr({op, Anno, Op, Left, Right}, Scope, Next) when Op =:= 'andalso'; Op =:= 'orelse' ->
  {Left0, AfterLeft, Next0} = expr(Left, Scope, Next),
  {Right0, _, Next1} = expr(Right, AfterLeft, Next0),
  {{op, Anno, Op, Left0, Right0}, AfterLeft, Next1};
expr({block, Anno, Body}, Scope, Next) ->
  {Body0, After, Next0} = exprs(Body, Scope, Next),
  {{block, Anno, Body0}, After, Next0};
expr({string, _, _} = String, Scope, Next) ->
  {String, Scope, Next};
expr(Tuple, Scope, Next) when is_tuple(Tuple), tuple_size(Tuple) >= 2 ->
  [Tag, Anno | Children] = tuple_to_list(Tuple),
  {Children0, After, Next0} = siblings(Children, Scope, Next),
  {list_to_tuple([Tag, Anno | Children0]), After, Next0};
expr(List, Scope, Next) when is_list(List) ->
  siblings(List, Scope, Next);
expr(Leaf, Scope, Next) ->
  {Leaf, Scope, Next}.

%% Tuple elements, call arguments, and operands all see the incoming scope.
%% If several siblings bind the same name, successful evaluation requires
%% their values to agree; use the first definition for later references.
siblings(Children, Scope, Next) ->
  {Result, {After, Next0}} = lists:mapfoldl(
    fun(Child, {Exported, N}) ->
      {Child0, ChildScope, N0} = expr(Child, Scope, N),
      {Child0, {maps:merge(ChildScope, Exported), N0}}
    end, {Scope, Next}, Children),
  {Result, After, Next0}.

qualifiers(Qualifiers, Scope, Next) ->
  {Result, {Scope0, Next0}} = lists:mapfoldl(
    fun(Qualifier, {S, N}) ->
      {Qualifier0, S0, N0} = qualifier(Qualifier, S, N),
      {Qualifier0, {S0, N0}}
    end, {Scope, Next}, Qualifiers),
  {Result, Scope0, Next0}.

qualifier({zip, Anno, Generators}, Scope, Next) ->
  {Generators0, Bound, Next0} = generators(Generators, Scope, Next),
  {{zip, Anno, Generators0}, maps:merge(Scope, Bound), Next0};
qualifier(Generator = {Tag, _, _, _}, Scope, Next)
  when Tag =:= generate; Tag =:= generate_strict;
       Tag =:= b_generate; Tag =:= b_generate_strict;
       Tag =:= m_generate; Tag =:= m_generate_strict ->
  {[Generator0], Bound, Next0} = generators([Generator], Scope, Next),
  {Generator0, maps:merge(Scope, Bound), Next0};
qualifier(Match = {match, _, _, _}, Scope, Next) ->
  %% Comprehension assignments (OTP 29) bind like generators.
  {Heads, Value} = assignment_parts(Match),
  {Value0, _, Next0} = expr(Value, Scope, Next),
  {Pats, Bound, Next1} = patterns([Pat || {_, Pat} <- Heads], #{}, Scope, Next0),
  Lowered = lists:foldr(fun({{Anno, _}, Pat}, Body) -> {match, Anno, Pat, Body} end,
    Value0, lists:zip(Heads, Pats)),
  {Lowered, maps:merge(Scope, Bound), Next1};
qualifier(Expr, Scope, Next) ->
  expr(Expr, Scope, Next).

assignment_parts({match, Anno, Pat, Value}) ->
  {Heads, Body} = assignment_parts(Value),
  {[{Anno, Pat} | Heads], Body};
assignment_parts(Expr) ->
  {[], Expr}.

generators(Generators, Scope, Next) ->
  {WithValues, Next0} = lists:mapfoldl(
    fun({Tag, Anno, Pat, Value}, N) ->
      {Value0, _, N0} = expr(Value, Scope, N),
      {{Tag, Anno, Pat, Value0}, N0}
    end, Next, Generators),
  {Result, {Bound, Next1}} = lists:mapfoldl(
    fun({Tag, Anno, Pat, Value}, {B, N}) ->
      {Pat0, B0, N0} = pattern(Pat, B, Scope, N),
      {{Tag, Anno, Pat0, Value}, {B0, N0}}
    end, {#{}, Next0}, WithValues),
  {Result, Bound, Next1}.

patterns(Pats, Bound, Imported, Next) ->
  {Result, {Bound0, Next0}} = lists:mapfoldl(
    fun(Pat, {B, N}) ->
      {Pat0, B0, N0} = pattern(Pat, B, Imported, N),
      {Pat0, {B0, N0}}
    end, {Bound, Next}, Pats),
  {Result, Bound0, Next0}.

pattern(Var = {var, _, '_'}, Bound, _, Next) ->
  {Var, Bound, Next};
pattern({var, Anno, Name}, Bound, _, Next) ->
  case maps:find(Name, Bound) of
    {ok, Id} -> {variable(Anno, Name, Id, match), Bound, Next};
    error -> {variable(Anno, Name, Next, bind), Bound#{Name => Next}, Next + 1}
  end;
pattern({map, Anno, Fields}, Bound, Imported, Next) ->
  {Result, {Bound0, Next0}} = lists:mapfoldl(
    fun({Tag, FieldAnno, Key, Value}, {B, N}) ->
      {Key0, _, N0} = expr(Key, Imported, N),
      {Value0, B0, N1} = pattern(Value, B, Imported, N0),
      {{Tag, FieldAnno, Key0, Value0}, {B0, N1}}
    end, {Bound, Next}, Fields),
  {{map, Anno, Result}, Bound0, Next0};
pattern({bin, Anno, Segments}, Bound, Imported, Next) ->
  %% A segment size can read binders from preceding segments in this
  %% binary, and otherwise reads the original scope.
  {Result, {Bound0, _, Next0}} = lists:mapfoldl(
    fun({bin_element, SegmentAnno, Value, Size, Types}, {B, Sizes, N}) ->
      {Size0, _, N0} = expr(Size, Sizes, N),
      {Value0, B0, N1} = pattern(Value, B, Imported, N0),
      Sizes0 =
        case Value of
          {var, _, Name} when Name =/= '_' -> Sizes#{Name => maps:get(Name, B0)};
          _ -> Sizes
        end,
      {{bin_element, SegmentAnno, Value0, Size0, Types}, {B0, Sizes0, N1}}
    end, {Bound, Imported, Next}, Segments),
  {{bin, Anno, Result}, Bound0, Next0};
pattern(Tuple, Bound, Imported, Next) when is_tuple(Tuple), tuple_size(Tuple) >= 2 ->
  [Tag, Anno | Children] = tuple_to_list(Tuple),
  {Children0, Bound0, Next0} = patterns(Children, Bound, Imported, Next),
  {list_to_tuple([Tag, Anno | Children0]), Bound0, Next0};
pattern(List, Bound, Imported, Next) when is_list(List) ->
  patterns(List, Bound, Imported, Next);
pattern(Leaf, Bound, _, Next) ->
  {Leaf, Bound, Next}.
