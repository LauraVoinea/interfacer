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
-module(interfacer_pattern).
-moduledoc """
The types patterns match and bind, and narrowing: what a receive or case clause
leaves to the next, what a guard's type tests narrow, and what an alias takes
from the other side. Used by the walk over function bodies for C5 of
`Checks.md`.
""".
-author("laura").

%%% Includes.
-include("interfacer_check.hrl").

%%% Public API.
-export([pat_type/3, bind_pat/4, bind_pats/4, narrow_guard/2, narrowed/3]).


%%% ----------------------------------------------------------------------------
%%% Macro definitions.
%%% ----------------------------------------------------------------------------

%% Maximum number of alternatives a value is narrowed over, clause by clause.
-define(MAX_NARROWED, 512).


%%% ----------------------------------------------------------------------------
%%% Patterns.
%%% ----------------------------------------------------------------------------

-doc "The type of the values a pattern can match.".
pat_type({var, _, '_'}, _, _) ->
  any;
pat_type(Var = {var, _, _}, #scope{vars = Vars}, _) ->
  maps:get(interfacer_bindings:id(Var), Vars, any);
pat_type({atom, _, Atom}, _, _) ->
  {atom, Atom};
pat_type({integer, _, _}, _, _) ->
  integer;
pat_type({char, _, _}, _, _) ->
  integer;
pat_type({float, _, _}, _, _) ->
  float;
pat_type({string, _, ""}, _, _) ->
  nil;
pat_type({string, _, _}, _, _) ->
  {list, integer};
pat_type({nil, _}, _, _) ->
  nil;
pat_type({cons, _, _, _}, _, _) ->
  {list, any};
pat_type({tuple, _, Pats}, Scope, Env) ->
  interfacer_type:tuple([pat_type(Pat, Scope, Env) || Pat <- Pats]);
pat_type({match, _, Pat0, Pat1}, Scope, Env) ->
  case interfacer_type:unname(pat_type(Pat0, Scope, Env)) of
    any -> pat_type(Pat1, Scope, Env);
    Type -> Type
  end;
pat_type({record, _, Name, Fields}, Scope, Env) ->
  Given = maps:from_list([{Field, pat_type(Pat, Scope, Env)}
    || {record_field, _, {atom, _, Field}, Pat} <- Fields]),
  interfacer_type:record_type(Name, Given, Env#env.ctx);
pat_type({map, _, _}, _, _) ->
  map;
pat_type({bin, _, _}, _, _) ->
  binary;
pat_type({op, _, '-', _}, _, _) ->
  number;
pat_type(_, _, _) ->
  any.

-doc "Binds the variables of the patterns to the given types, position by position.".
bind_pats(PatSeq, Types, Scope, Env) ->
  Types0 = lists:sublist(Types ++ lists:duplicate(length(PatSeq), any), length(PatSeq)),
  lists:foldl(fun({Pat, Type}, Scope0) -> bind_pat(Pat, Type, Scope0, Env) end, Scope,
    lists:zip(PatSeq, Types0)).

-doc """
The alternatives of `Type`, split over the unions in its tuples, that pattern
`Pat` can match: `Type` itself if that is all of them or none.
""".
narrow_to(Type, Pat, Scope, Env) ->
  PatType = pat_type(Pat, Scope, Env),
  Alts = interfacer_type:expand(Type),
  case length(Alts) =< ?MAX_NARROWED andalso
    [Alt || Alt <- Alts, interfacer_type:overlap(Alt, PatType)] of
    Kept = [_ | _] when length(Kept) < length(Alts) -> interfacer_type:union(Kept);
    _ -> Type
  end.

-doc "Binds the variables of a pattern matching values of `Type`.".

bind_pat(Pat, Type, Scope = #scope{vars = Vars}, Env) ->
  case interfacer_type:unname(Type) of
    none ->
      % Nothing reaches this pattern: its variables are none() too.
      Scope#scope{vars = maps:merge(maps:from_list([{Var, none} || Var <- pattern_vars(Pat)]), Vars)};
    _ ->
      bind_pat_(Pat, Type, Scope, Env)
  end.

bind_pat_({var, _, '_'}, _, Scope, _) ->
  Scope;
bind_pat_(Var = {var, _, _}, Type, Scope = #scope{vars = Vars}, _) ->
  Id = interfacer_bindings:id(Var),
  case interfacer_bindings:role(Var) =:= match orelse maps:is_key(Id, Vars) of
    true -> Scope;
    false -> Scope#scope{vars = Vars#{Id => Type}}
  end;
bind_pat_({match, _, Pat0, Pat1}, Type, Scope, Env) ->
  Scope0 = bind_pat(Pat0, narrow_to(Type, Pat1, Scope, Env), Scope, Env),
  bind_pat(Pat1, narrow_to(Type, Pat0, Scope0, Env), Scope0, Env);
bind_pat_(Pat = {tuple, _, Pats}, Type, Scope, Env) ->
  % Only the alternatives that a tuple of this size can match.
  N = length(Pats),
  PatType = pat_type(Pat, Scope, Env),
  Alts = [Alt || Alt <- interfacer_type:alts(Type),
    case Alt of
      {tuple, Elems} -> length(Elems) =:= N andalso interfacer_type:overlap(PatType, Alt);
      tuple -> true;
      any -> true;
      _ -> false
    end],
  Elems = [interfacer_type:union([case Alt of
                                    {tuple, Elems0} -> lists:nth(K, Elems0);
                                    _ -> any
                                  end || Alt <- Alts]) || K <- lists:seq(1, N)],
  Elems1 = [case Elem of none -> any; _ -> Elem end || Elem <- Elems],
  bind_pats(Pats, Elems1, Scope, Env);
bind_pat_({cons, _, Head, Tail}, Type, Scope, Env) ->
  Alts = interfacer_type:alts(Type),
  Elem =
    case [Elem0 || {list, Elem0} <- Alts] of
      _ when Alts =:= [any] -> any;
      [] -> any;
      Elems -> interfacer_type:union(Elems)
    end,
  bind_pat(Tail, Type, bind_pat(Head, Elem, Scope, Env), Env);
bind_pat_({record, _, Name, Fields}, Type, Scope, Env = #env{ctx = Ctx}) ->
  case (maps:get(resolve_record, Ctx))(Name) of
    {ok, _} ->
      lists:foldl(
        fun({record_field, _, {atom, _, Field}, Pat}, Scope0) ->
          bind_pat(Pat, interfacer_type:record_field(Type, Name, Field, Ctx), Scope0, Env);
          (_, Scope0) ->
            Scope0
        end,
        Scope, Fields
      );
    error ->
      Scope
  end;
bind_pat_({map, _, Assocs}, _, Scope, Env) ->
  lists:foldl(fun({_, _, _Key, Value}, Scope0) -> bind_pat(Value, any, Scope0, Env) end, Scope, Assocs);
bind_pat_({bin, _, Elems}, _, Scope, Env) ->
  lists:foldl(fun({bin_element, _, Elem, _, _}, Scope0) -> bind_pat(Elem, any, Scope0, Env) end, Scope,
    Elems);
bind_pat_({op, _, '++', _, Pat}, _, Scope, Env) ->
  bind_pat(Pat, {list, any}, Scope, Env);
bind_pat_(_, _, Scope, _) ->
  Scope.


%%% ----------------------------------------------------------------------------
%%% Clauses.
%%% ----------------------------------------------------------------------------

-doc """
Clause by clause, what the value can still be: the alternatives of `Type` that
no earlier clause without a guard matches in full. So in
```erlang
receive {stop, R} -> ...; Msg -> handle(Msg) end
```
`Msg` is any message of the interface except the `{stop, _}` ones.
""".
narrowed(Clauses, Type, Scope) ->
  Alts = interfacer_type:expand(Type),
  case length(Alts) > ?MAX_NARROWED of
    true ->
      [Type || _ <- Clauses];
    false ->
      {Types, _} = lists:mapfoldl(
        fun({clause, _, PatSeq, GuardSeq, _}, Alts0) ->
          Here =
            case Alts0 of
              Alts -> Type;
              [] -> Type;
              _ -> interfacer_type:union(Alts0)
            end,
          Left =
            case {PatSeq, GuardSeq} of
              {[Pat], []} -> [Alt || Alt <- Alts0, not covers(Pat, Alt, Scope)];
              _ -> Alts0
            end,
          {Here, Left}
        end,
        Alts, Clauses
      ),
      Types
  end.

-doc "Whether pattern `Pat` matches every value of the expanded alternative `Type`.".
covers(Pat, Type, Scope) ->
  covers(Pat, Type, Scope, repeated_vars(Pat)).

covers({var, _, '_'}, _, _, _) ->
  true;
covers(Var = {var, _, _}, _, #scope{vars = Vars}, Repeated) ->
  Id = interfacer_bindings:id(Var),
  interfacer_bindings:role(Var) =/= match andalso
    not maps:is_key(Id, Vars) andalso not lists:member(Id, Repeated);
covers({match, _, Pat0, Pat1}, Type, Scope, Repeated) ->
  covers(Pat0, Type, Scope, Repeated) andalso covers(Pat1, Type, Scope, Repeated);
covers({atom, _, Atom}, Type, _, _) ->
  interfacer_type:unname(Type) =:= {atom, Atom};
covers({nil, _}, Type, _, _) ->
  interfacer_type:unname(Type) =:= nil;
covers({tuple, _, Pats}, Type, Scope, Repeated) ->
  case interfacer_type:unfold(Type) of
    {tuple, Elems} when length(Elems) =:= length(Pats) ->
      lists:all(fun({Pat, Elem}) -> covers(Pat, Elem, Scope, Repeated) end, lists:zip(Pats, Elems));
    _ ->
      false
  end;
covers(_, _, _, _) ->
  false.

-doc "Variables that occur more than once in a pattern, which only match equal values.".
repeated_vars(Pat) ->
  Vars = pattern_vars(Pat),
  lists:usort(Vars -- lists:usort(Vars)).

-doc "The variables of a pattern.".
pattern_vars({var, _, '_'}) ->
  [];
pattern_vars(Var = {var, _, _}) ->
  [interfacer_bindings:id(Var)];
pattern_vars(Term) when is_tuple(Term) ->
  pattern_vars(tuple_to_list(Term));
pattern_vars(Terms) when is_list(Terms) ->
  lists:flatmap(fun pattern_vars/1, Terms);
pattern_vars(_) ->
  [].


%%% ----------------------------------------------------------------------------
%%% Guards.
%%% ----------------------------------------------------------------------------

-doc """
Narrows the variables that the type tests of a guard test, as in
```erlang
f(X) when is_pid(X) -> ...
```
where `X` is a pid. Only guards without `;` are used.
""".
narrow_guard(GuardSeq, Scope) ->
  lists:foldl(fun({Var, Type}, Scope0) -> narrow_var(Var, Type, Scope0) end, Scope, tested(GuardSeq)).

-doc "The variables a guard tests, each with the type it is tested for.".
-spec tested([[erl_parse:abstract_expr()]]) -> [{integer() | atom(), interfacer_type:type()}].
tested([Tests]) ->
  lists:flatmap(fun tested_by/1, Tests);
tested(_) ->
  [].

-doc "The variables a guard test tests.".
tested_by({op, _, 'andalso', Left, Right}) ->
  tested_by(Left) ++ tested_by(Right);
tested_by({op, _, Op, Var = {var, _, _}, {atom, _, Atom}}) when Op =:= '=:='; Op =:= '==' ->
  [{interfacer_bindings:id(Var), {atom, Atom}}];
tested_by({call, Anno, {remote, _, {atom, _, erlang}, Fun}, Args}) ->
  tested_by({call, Anno, Fun, Args});
tested_by({call, _, {atom, _, Fun}, Args = [Var = {var, _, _} | _]}) ->
  case type_test(Fun, length(Args)) of
    {ok, Type} -> [{interfacer_bindings:id(Var), Type}];
    error -> []
  end;
tested_by(_) ->
  [].

-doc "The type a type test BIF tests for.".
type_test(is_pid, 1) -> {ok, {pid, any}};
type_test(is_atom, 1) -> {ok, atom};
type_test(is_boolean, 1) -> {ok, interfacer_type:union([{atom, true}, {atom, false}])};
type_test(is_integer, 1) -> {ok, integer};
type_test(is_float, 1) -> {ok, float};
type_test(is_number, 1) -> {ok, number};
type_test(Bif, 1) when Bif =:= is_binary; Bif =:= is_bitstring -> {ok, binary};
type_test(is_list, 1) -> {ok, {list, any}};
type_test(is_tuple, 1) -> {ok, tuple};
type_test(is_map, 1) -> {ok, map};
type_test(is_function, _) -> {ok, function};
type_test(is_reference, 1) -> {ok, reference};
type_test(is_port, 1) -> {ok, port};
type_test(_, _) -> error.

-doc "Narrows the type of `Var` to the alternatives that overlap `Test`.".
narrow_var(Var, Test, Scope = #scope{vars = Vars}) ->
  case maps:find(Var, Vars) of
    {ok, Type} -> Scope#scope{vars = Vars#{Var := narrow_type(Type, Test)}};
    error -> Scope
  end.

-doc "The alternatives of `Type` that overlap `Test`.".
narrow_type(Type, Test) ->
  case interfacer_type:unname(Type) of
    any ->
      Test;
    _ ->
      case [Alt || Alt <- interfacer_type:alts(Type), interfacer_type:overlap(Alt, Test)] of
        [] ->
          Type;
        Alts ->
          interfacer_type:union([case interfacer_type:unname(Alt) of
                                   any -> Test;
                                   _ -> Alt
                                 end || Alt <- Alts])
      end
  end.
