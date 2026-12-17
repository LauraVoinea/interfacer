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
-module(interfacer_spec).
-moduledoc """
Applies specs at calls: binds their type variables from the pids passed in,
checks the arguments where a spec mentions pids, and gives the result and the
replies the call waits for: C6 of `Checks.md`.
""".
-author("laura").

%%% Includes.
-include("interfacer_lib.hrl").
-include("interfacer_check.hrl").

%%% Public API.
-export([spec_clause/2, spec_params/3, apply_spec/7, check_replies/8, format_error/1]).


%%% ----------------------------------------------------------------------------
%%% Macro definitions.
%%% ----------------------------------------------------------------------------

%%% Error types.

%% Argument not accepted by the process passed with it.
-define(E_BAD__ARG, e_bad__arg).

%% Process argument with no messages of the form the spec expects.
-define(E_NO__MSG_FORM, e_no__msg_form).

%% Process argument that does not accept everything the spec says it may be
%% sent.
-define(E_BAD__PID_ARG, e_bad__pid_arg).

%% Reply that a call waits for in a process whose interface does not accept it.
-define(E_BAD__REPLY, e_bad__reply).

%% Arguments that fit no clause of a spec with several clauses.
-define(E_NO__SPEC_CLAUSE, e_no__spec_clause).


%%% ----------------------------------------------------------------------------
%%% Specs.
%%% ----------------------------------------------------------------------------

-doc "The parameter and result types of a spec clause.".
-spec spec_clause(erl_parse:abstract_type(), interfacer_type:ctx()) ->
  {[interfacer_type:type()], interfacer_type:type()}.
spec_clause({type, _, 'fun', [{type, _, product, Args}, Ret]}, Ctx) ->
  {[interfacer_type:from_ast(Arg, Ctx) || Arg <- Args], interfacer_type:from_ast(Ret, Ctx)};
spec_clause({type, _, bounded_fun, [Fun, Constraints]}, Ctx) ->
  Bounds = [{Var, Type} || {type, _, constraint, [{atom, _, is_subtype}, [{var, _, Var}, Type]]}
    <- Constraints, interfacer_type:from_ast(Type, Ctx) =/= any],
  Vars = lists:foldl(
    fun(_, Vars0) ->
      maps:from_list([{Var, interfacer_type:from_ast(Type, Ctx#{vars => Vars0})}
        || {Var, Type} <- Bounds])
    end,
    #{}, [1, 2]
  ),
  spec_clause(Fun, Ctx#{vars => Vars});
spec_clause(_, _) ->
  {[], any}.

-doc "The parameter types of the spec clauses of arity `Arity`, joined.".
-spec spec_params([erl_parse:abstract_type()], interfacer_type:ctx(), arity()) -> [interfacer_type:type()].
spec_params(Clauses, Ctx, Arity) ->
  Converted = [spec_clause(Clause, Ctx) || Clause <- Clauses],
  case [Params || {Params, _} <- Converted, length(Params) =:= Arity] of
    [] ->
      lists:duplicate(Arity, any);
    ParamLists ->
      [interfacer_type:union([lists:nth(K, Params) || Params <- ParamLists])
        || K <- lists:seq(1, Arity)]
  end.


%%% ----------------------------------------------------------------------------
%%% Calls.
%%% ----------------------------------------------------------------------------

-doc """
Applies a function's spec to the argument types: checks the arguments where the
spec talks about processes, and computes the result type and the replies to the
pids in the messages of its pid parameters. A spec with several clauses is
applied clause by clause, to the alternatives of the arguments that fit each.
""".
apply_spec([{Params, Ret}], Args, ArgTypes, Anno, Label, Env, Analysis)
  when length(Params) =:= length(ArgTypes) ->
  case lists:any(fun interfacer_type:mentions_pid/1, Params) of
    true -> instantiate(Params, Ret, Args, ArgTypes, Anno, Label, Env, Analysis);
    false -> {Ret, none, Analysis}
  end;
apply_spec(Clauses, Args, ArgTypes, Anno, Label, Env, Analysis) ->
  Arity = [Clause || Clause = {Params, _} <- Clauses, length(Params) =:= length(ArgTypes)],
  Fits = [{Alt, [Clause || Clause = {Params, _} <- Arity,
    interfacer_type:sub(Alt, interfacer_type:tuple(Params)) =/= no]}
    || Alt <- interfacer_type:expand(interfacer_type:tuple(ArgTypes))],
  WithPid = lists:any(fun({Params, _}) -> lists:any(fun interfacer_type:mentions_pid/1, Params) end, Arity),
  Analysis0 =
    case [Alt || {Alt, []} <- Fits] of
      Unfit = [_ | _] when WithPid ->
        ?reportError(?E_NO__SPEC_CLAUSE, Anno, {lists:flatten(Label), args_text(Unfit)}, Env, Analysis);
      _ ->
        Analysis
    end,
  {Results, Analysis1} = lists:mapfoldl(
    fun(Clause = {Params, _}, Analysis2) ->
      case [Alt || {Alt, Fitting} <- Fits, lists:member(Clause, Fitting)] of
        [] ->
          {[], Analysis2};
        Alts ->
          Narrowed = [interfacer_type:union([interfacer_type:element_type(K, Alt) || Alt <- Alts])
            || K <- lists:seq(1, length(Params))],
          {Type, Replies, Analysis3} = apply_spec([Clause], Args, Narrowed, Anno, Label, Env, Analysis2),
          {[{Type, Replies}], Analysis3}
      end
    end,
    Analysis0, Arity
  ),
  case lists:append(Results) of
    [] -> {any, none, Analysis1};
    Pairs -> {interfacer_type:union([Type || {Type, _} <- Pairs]),
      interfacer_type:union([Replies || {_, Replies} <- Pairs]), Analysis1}
  end.

-doc "The text of alternatives of arguments, each as an argument list.".
args_text(Alts) ->
  lists:flatten(lists:join(" | ",
    [["(", lists:join(", ", [interfacer_type:pretty(Elem) || Elem <- Elems]), ")"]
      || {tuple, Elems} <- [interfacer_type:unfold(Alt) || Alt <- Alts]])).

-doc """
Instantiates a generic spec from the pids passed to it, checks the other
arguments against the substitutions, and computes the result type and the
replies to the pids in the messages of the generic pid parameters.
""".
instantiate(Params, Ret, Args, ArgTypes, Anno, Label, Env, Analysis) ->
  Indexed = lists:zip3(lists:seq(1, length(Params)), Params, ArgTypes),
  PidParams = [Param || Param = {_, Type, _} <- Indexed, interfacer_type:mentions_pid(Type)],
  Generic = [Param || Param = {_, Type, _} <- PidParams, interfacer_type:vars(Type) =/= []],

  % Pass 1: bind type variables from the pids passed in.
  {Substs0, Analysis0} = lists:foldl(
    fun({K, Param, ArgType}, {Substs, Analysis1}) ->
      {Substs1, Analysis2} = lists:mapfoldl(
        fun(Subst, Analysis3) ->
          case match_param(Param, ArgType, Subst, Env) of
            [] -> {[Subst], no_match(K, Param, ArgType, Args, Anno, Label, Env, Analysis3)};
            More -> {More, Analysis3}
          end
        end,
        Analysis1, Substs
      ),
      {lists:usort(lists:append(Substs1)), Analysis2}
    end,
    {[#{}], Analysis}, Generic
  ),

  % Keep the substitutions that bind the variables of the other parameters and
  % of the result: for call/2, a server's calls, not its casts.
  Wanted = lists:usort(lists:append([interfacer_type:vars(Param) || {_, Param, _} <- Indexed,
    not interfacer_type:mentions_pid(Param)]) ++ interfacer_type:vars(Ret)),
  Bound = [Var || {_, Param, _} <- Generic, Var <- interfacer_type:vars(Param)],
  Relevant = [Var || Var <- Wanted, lists:member(Var, Bound)],
  Substs1 =
    case [Subst || Subst <- Substs0, lists:all(fun(Var) -> maps:is_key(Var, Subst) end, Relevant)] of
      [] -> Substs0;
      Some -> Some
    end,

  % Pass 2: arguments typed by variables must fit one of the substitutions.
  {Accepting, Analysis4} = lists:foldl(
    fun({K, Param, ArgType}, {Substs, Analysis1}) ->
      case interfacer_type:vars(Param) of
        [] ->
          {Substs, Analysis1};
        _ ->
          Kept = [Subst || Subst <- Substs,
            interfacer_type:overlap(ArgType, interfacer_type:subst(Subst, Param))],
          Bad = [Type || Type <- interfacer_type:expand(ArgType),
            not lists:any(
              fun(Subst) -> interfacer_type:sub(Type, interfacer_type:subst(Subst, Param)) =/= no end,
              Substs
            )],
          Analysis2 =
            case Bad of
              [] ->
                Analysis1;
              _ ->
                ?reportError(?E_BAD__ARG, Anno,
                  {lists:flatten(Label), K, interfacer_type:pretty(interfacer_type:union(Bad)),
                    describe_servers(PidParams, Args, Env)}, Env, Analysis1)
            end,
          case Kept of
            [] -> {Substs, Analysis2};
            _ -> {Kept, Analysis2}
          end
      end
    end,
    {Substs1, Analysis0}, [Param || Param = {_, Type, _} <- Indexed, not interfacer_type:mentions_pid(Type)]
  ),

  % A pid parameter without variables: the argument must accept at least the
  % messages of the parameter's interface.
  Analysis5 = lists:foldl(
    fun({K, Param, ArgType}, Analysis1) -> check_pid_arg(K, Param, ArgType, Anno, Label, Env, Analysis1) end,
    Analysis4, PidParams -- Generic
  ),

  % A spec that returns a parameter's pid type, as where/1 does, returns the
  % argument's own pid type.
  PidTemplates = [{interfacer_type:unname(Template), ArgType} || {_, Param, ArgType} <- PidParams,
    Template = {pid, _} <- interfacer_type:alts(Param)],
  Type = interfacer_type:union(
    [case lists:keyfind(interfacer_type:unname(RetAlt), 1, PidTemplates) of
       {_, ArgType} ->
         interfacer_type:union([Pid || Alt <- interfacer_type:alts(ArgType),
           Pid = {pid, _} <- [interfacer_send:to_pid(Alt, Env)]]);
       false ->
         interfacer_type:union([interfacer_type:subst(Subst, RetAlt) || Subst <- Accepting])
     end || RetAlt <- interfacer_type:alts(Ret)]),
  Replies = interfacer_type:union([interfacer_type:subst(Subst, Reply)
    || {_, Param, _} <- Generic, Reply <- reply_ifaces(Param), Subst <- Accepting]),
  {Type, Replies, Analysis5}.

-doc "The interfaces of the pids in the messages of a pid parameter.".
reply_ifaces(Param) ->
  [Reply || {pid, Iface} <- interfacer_type:alts(Param), Msg <- interfacer_type:alts(Iface),
    {tuple, Elems} <- [interfacer_type:unfold(Msg)], Elem <- Elems,
    {pid, Reply} <- [interfacer_type:unfold(Elem)]].

-doc """
Checks that the caller's process interface accepts the replies a call to a
function of another module, declared with `-interface`, waits for.
""".
check_replies(Replies, FunRef, RemoteMod, Anno, Label, Self, Env, Analysis)
    when Self =/= undefined ->
  case interfacer_module:fun_iface(RemoteMod, FunRef) =/= error andalso interfacer_type:parts(Replies, Self, no) of
    Bad = [_ | _] ->
      ?reportError(?E_BAD__REPLY, Anno,
        {lists:flatten(Label), interfacer_type:pretty(interfacer_type:union(Bad)),
          interfacer_type:pretty(Self)}, Env, Analysis);
    _ ->
      Analysis
  end;
check_replies(_, _, _, _, _, _, _, Analysis) ->
  Analysis.

-doc """
Matches a parameter template that mentions `pid_of` against an argument type,
one substitution per alternative of the argument's interface.
""".
match_param(Template, ArgType, Subst, Env) ->
  TemplateAlts = interfacer_type:alts(Template),
  lists:usort(lists:flatmap(
    fun(Arg) ->
      case interfacer_send:to_pid(Arg, Env) of
        {pid, ArgIface} ->
          [Subst0 || {pid, TemplateIface} <- TemplateAlts,
            Subst0 <- match_iface(TemplateIface, ArgIface, Subst)];
        _ ->
          []
      end
    end,
    interfacer_type:alts(ArgType)
  )).

-doc "Unifies the alternatives of a template interface with those of an argument interface.".
match_iface(TemplateIface, ArgIface, Subst) ->
  case interfacer_type:unname(ArgIface) of
    any ->
      [Subst];
    _ ->
      [Subst0 || Alt <- interfacer_type:alts(ArgIface), Template <- interfacer_type:alts(TemplateIface),
        {ok, Subst0} <- [interfacer_type:unify(Template, Alt, Subst)]]
  end.

-doc "Reports a pid argument with no messages of the form the spec expects.".
no_match(K, Param, ArgType, Args, Anno, Label, Env, Analysis) ->
  Known = [Alt || Alt <- interfacer_type:alts(ArgType), {pid, Iface} <- [interfacer_send:to_pid(Alt, Env)],
    interfacer_type:unname(Iface) =/= any],
  case Known of
    [] ->
      Analysis;
    _ ->
      Ifaces = interfacer_type:union([Iface || {pid, Iface} <- [interfacer_send:to_pid(Alt, Env) || Alt <- Known]]),
      ?reportError(?E_NO__MSG_FORM, Anno,
        {lists:flatten(Label), K, interfacer_lib:expr_text(lists:nth(K, Args)), interfacer_type:pretty(Ifaces),
          interfacer_type:pretty(Param)}, Env, Analysis)
  end.

-doc "Checks that a pid argument accepts everything the parameter's interface may be sent.".
check_pid_arg(K, Param, ArgType, Anno, Label, Env, Analysis) ->
  case interfacer_type:sub(interfacer_send:to_pid_type(ArgType, Env), Param) of
    no ->
      ?reportError(?E_BAD__PID_ARG, Anno,
        {lists:flatten(Label), K, interfacer_type:pretty(ArgType), interfacer_type:pretty(Param)}, Env,
        Analysis);
    _ ->
      Analysis
  end.

-doc "The pid arguments of a call, each with its type.".
describe_servers(PidParams, Args, Env) ->
  [{interfacer_send:describe_target(lists:nth(K, Args)), interfacer_type:pretty(interfacer_send:to_pid_type(ArgType, Env))}
    || {K, _, ArgType} <- PidParams].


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
format_error({?E_BAD__ARG, {Label, K, Arg, Servers}}) ->
  io_lib:format(
    "'~s': argument ~p, '~s', is not accepted by ~s",
    [Label, K, Arg, lists:join(", ",
      [io_lib:format("'~s' of type '~s'", [Server, Type]) || {Server, Type} <- Servers])]
  );
format_error({?E_NO__MSG_FORM, {Label, K, Arg, Iface, Template}}) ->
  io_lib:format(
    "'~s': argument ~p, '~s', refers to a process with interface '~s', which has no messages of the "
    "form '~s'",
    [Label, K, Arg, Iface, Template]
  );
format_error({?E_BAD__PID_ARG, {Label, K, Arg, Param}}) ->
  io_lib:format(
    "'~s': argument ~p is a '~s', which does not accept everything '~s' may be sent",
    [Label, K, Arg, Param]
  );
format_error({?E_BAD__REPLY, {Label, Reply, Iface}}) ->
  io_lib:format(
    "'~s' waits in this process for '~s', which its interface '~s' does not accept",
    [Label, Reply, Iface]
  );
format_error({?E_NO__SPEC_CLAUSE, {Label, Args}}) ->
  io_lib:format(
    "'~s': arguments '~s' fit no clause of its spec",
    [Label, Args]
  ).
