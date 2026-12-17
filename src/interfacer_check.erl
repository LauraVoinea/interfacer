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
-module(interfacer_check).
-moduledoc """
Checks the sends and receives of a module against its process interfaces, by
the rules of `Checks.md`.

1. Every function gets a process interface: declared with `-interface`, or
   inherited from its local callers, including calls inside funs unless the fun
   is passed to a spawn BIF. A function called in processes with different
   interfaces gets their union.
2. Parameters of local functions without a declared spec get the types of their
   arguments at local call sites. Declared specs win, then call sites, then the
   backend. Passes repeat until nothing changes.
3. Sends: the message must be included in the target's interface. Receives:
   each clause must match some message of the process interface, and its
   variables take their types from the messages that earlier clauses have not
   taken. Calls to functions whose specs mention `pid_of`: generic specs are
   instantiated from the server reference, so `mini_gen_server:call(S, R)`
   checks `R` against `S`'s call component and returns that request's reply,
   which the caller's process must accept. A function declared to run in a
   process with interface `J`, called by one with interface `I`: `J` must be in
   `I`.
4. Callback modules of a behaviour whose receives hand messages to its
   callbacks: each callback clause is checked against the messages dispatched
   to it, every such message must have a clause, and the clause's result must
   fit the behaviour's `-callback` spec for the reply type of its requests.
5. A function whose spec's result mentions a pid of known interface: the
   result of each clause must be included in it.

Errors are definite mismatches. Warnings are dead clauses, and functions whose
declared interface their caller's process lacks. Infos are what could not be
checked. A problem that depends on a helper's arguments is reported at the call
that passes them.

`interfacer_procs` reads the declarations and gives step 1, `interfacer_pattern`
types patterns and narrows, `interfacer_spec` applies specs at calls and
`interfacer_send` checks sends.
""".
-author("laura").

%%% Includes.
-include("log.hrl").
-include("interfacer_lib.hrl").
-include("interfacer_check.hrl").

%%% Public API.
-export([module/4, format_error/1]).

%%% Public types.
-export_type([fun_ref/0, inferred/0]).


%%% ----------------------------------------------------------------------------
%%% Macro and record definitions.
%%% ----------------------------------------------------------------------------

%%% Generic constants.

%% Maximum number of passes.
-define(PASSES, 30).

%% Maximum number of call sites a function is checked with one by one.
-define(MAX_SITES, 64).

%% Used only by ?DEBUG, which is empty unless logging is compiled in.
-compile({nowarn_unused_function, [{changed, 2}]}).

%%% Error types.

%% Registered process that does not accept everything its name's interface
%% says.
-define(E_BAD__REGISTER, e_bad__register).

%% Dispatched message with no callback clause.
-define(E_NO__CB_CLAUSE, e_no__cb_clause).

%% Callback result the behaviour does not accept.
-define(E_BAD__CB_RESULT, e_bad__cb_result).

%% Function result its spec does not include, where the spec's result mentions
%% a pid of known interface.
-define(E_BAD__RESULT, e_bad__result).

%%% Warning types.

%% Receive clause matching no message of the process interface.
-define(W_DEAD__RECV_CLAUSE, w_dead__recv_clause).

%% Callback clause matching no message dispatched to it.
-define(W_DEAD__CB_CLAUSE, w_dead__cb_clause).

%% Callee declared to run in a process with an interface its caller's process
%% does not include.
-define(W_BAD__CALLEE_IFACE, w_bad__callee_iface).

%%% Info types.

%% Callback the behaviour never calls.
-define(I_NO__CB_CALL, i_no__cb_call).

%% Parameter types that did not settle.
-define(I_NO__FIXPOINT, i_no__fixpoint).

%%% Wrapper type.

%% Diagnostic found inside a helper, moved to the call that causes it.
-define(VIA__CALL, via__call).

%% What the passes infer, kept in the analysis result.
-record(infer, {
  sites = #{} :: #{fun_ref() => #{fun_ref() => [{site(), [interfacer_type:type()]}]}},
  rets = #{} :: #{fun_ref() => interfacer_type:type()},
  alt_rets = #{} :: #{fun_ref() => #{interfacer_type:type() => interfacer_type:type()}},
  settled = false :: boolean()
}).


%%% ----------------------------------------------------------------------------
%%% Type definitions.
%%% ----------------------------------------------------------------------------

-doc "Function reference.".
-type fun_ref() :: {Name :: atom(), Arity :: arity()}.

-doc "Call site: the line of the call and the calling function.".
-type site() :: {Line :: non_neg_integer(), Caller :: fun_ref()}.


-doc """
What the passes found for each function: the interface of the process it runs
in, its parameter types and its result type.
""".
-type inferred() :: #{fun_ref() => #{iface := interfacer_type:type() | undefined,
                                     params := [interfacer_type:type()],
                                     ret := interfacer_type:type() | undefined}}.


%%% ----------------------------------------------------------------------------
%%% Public API.
%%% ----------------------------------------------------------------------------

-doc """
Checks the sends and receives of the loaded module `Mod`.

`Specs` are the backend's specs for the functions of `Mod`, and `Others` those
for the functions of the other modules of the run.

### Returns
- `{Result, Inferred}`, `Inferred` being what the passes found for each
  function, and `Result` either `{ok, Inferred, Warnings, Infos}` if there are
  no errors, or `{error, Errors, Warnings, Infos}`
""".
-spec module(Mod, Specs, Others, Opts) -> {interfacer_lib:result(), inferred()}
  when
  Mod :: interfacer_module:mod(),
  Specs :: #{fun_ref() => [erl_parse:abstract_type()]},
  Others :: #{module() => #{fun_ref() => [erl_parse:abstract_type()]}},
  Opts :: interfacer:options().
module(Mod = #{file := File}, Specs, Others, Opts) ->
  Env = (init_env(Mod, Specs, Opts))#env{others = Others},
  ?DEBUG("Check module '~p'.", [Env#env.name]),
  Analysis = infer(Env, ?PASSES, #analysis{file = File, result = #infer{}}),
  Analysis0 = report_functions(Env#env{mode = report}, Analysis),
  Analysis1 = interfacer_procs:check_declarations(Mod, Env#env.dispatch, Analysis0),
  Analysis2 = check_settled(Analysis1),
  Inferred = inferred(Env, Analysis2),
  {interfacer_lib:return(Analysis2#analysis{result = Inferred}), Inferred}.


%%% ----------------------------------------------------------------------------
%%% Environment.
%%% ----------------------------------------------------------------------------

-doc "Builds the module-wide context of the analysis.".
-spec init_env(interfacer_module:mod(), map(), interfacer:options()) -> #env{}.
init_env(Mod = #{name := Name, file := File}, Specs, Opts) ->
  Ctx = interfacer_module:type_ctx(Mod, Opts),
  Dispatch = interfacer_procs:dispatch_info(Mod, Opts),
  Declared = interfacer_procs:declared_ifaces(Mod, Ctx, Dispatch),
  Uses = interfacer_procs:call_graph(Mod),
  {Ifaces, Shared} = interfacer_procs:proc_ifaces(Uses, Declared),
  #env{mod = Mod, name = Name, file = File, ctx = Ctx, opts = Opts, backend = Specs,
    registered = interfacer_procs:registered(Mod, Ctx), dispatch = Dispatch,
    by_callsite = interfacer_procs:by_callsite(Mod, Uses), order = interfacer_procs:call_order(Uses),
    declared = Declared, ifaces = Ifaces, shared = Shared}.

-doc "What the passes found for each function.".
-spec inferred(#env{}, interfacer_lib:analysis()) -> inferred().
inferred(Env = #env{mod = #{functions := Funs}, ifaces = Ifaces},
    Analysis = #analysis{result = #infer{rets = Rets}}) ->
  maps:from_list(
    [{FunRef, #{iface => maps:get(FunRef, Ifaces, undefined),
      params => param_types(FunRef, Env, Analysis),
      ret => maps:get(FunRef, Rets, undefined)}} || FunRef <- maps:keys(Funs)]
  ).


%%% ----------------------------------------------------------------------------
%%% Passes.
%%% ----------------------------------------------------------------------------

%%% Parameter types flow from callers to callees and result types the other way,
%%% so passes alternate between the two orders, and each pass uses what the
%%% functions before it in the same pass found. The state is the #infer{} result
%%% of the analysis: call sites (callee => caller => sites), results, and
%%% callback results per message.

-doc "Analyzes the functions until what the passes infer settles.".
-spec infer(#env{}, non_neg_integer(), interfacer_lib:analysis()) -> interfacer_lib:analysis().
infer(_, 0, Analysis) ->
  Analysis;
infer(Env = #env{order = {Down, Up}, mod = #{functions := Funs}}, N, Analysis) ->
  Before = snapshot(Analysis),
  Order =
    case N rem 2 of
      0 -> Down;
      1 -> Up
    end,
  Analysis0 = lists:foldl(
    fun(FunRef, Analysis1) ->
      analyze_function(FunRef, maps:get(FunRef, Funs), Env, clear_sites_from(FunRef, Analysis1))
    end,
    Analysis, Order
  ),
  After = snapshot(Analysis0),
  ?DEBUG("Pass ~p: ~p function(s) changed.", [?PASSES - N + 1, changed(Before, After)]),
  case After =:= Before of
    true ->
      Infer = Analysis0#analysis.result,
      Analysis0#analysis{result = Infer#infer{settled = true}};
    false ->
      infer(Env, N - 1, Analysis0)
  end.

-doc "What a pass changes: joined parameter types, results and callback results.".
snapshot(#analysis{result = Infer = #infer{sites = Sites, rets = Rets, alt_rets = AltRets}}) ->
  {maps:map(fun(FunRef, _) -> joined_sites(FunRef, Infer) end, Sites), Rets, AltRets}.

-doc "The number of functions whose parameter types or results changed.".
changed({Params0, Rets0, AltRets0}, {Params1, Rets1, AltRets1}) ->
  Changed = fun(Map0, Map1) ->
    [Key || Key <- lists:usort(maps:keys(Map0) ++ maps:keys(Map1)),
      maps:find(Key, Map0) =/= maps:find(Key, Map1)]
  end,
  length(lists:usort(Changed(Params0, Params1) ++ Changed(Rets0, Rets1)
    ++ Changed(AltRets0, AltRets1))).

-doc "Records the result type of `FunRef`, during the passes.".
-spec record_ret(fun_ref(), interfacer_type:type(), #env{}, interfacer_lib:analysis()) ->
  interfacer_lib:analysis().
record_ret(FunRef, Type, #env{mode = infer}, Analysis = #analysis{result = Infer}) ->
  Analysis#analysis{result = Infer#infer{rets = (Infer#infer.rets)#{FunRef => Type}}};
record_ret(_, _, _, Analysis) ->
  Analysis.

-doc "Records the results of the callback `FunRef` per message, during the passes.".
record_alt_rets(FunRef, AltRets, #env{mode = infer}, Analysis = #analysis{result = Infer}) ->
  Analysis#analysis{result = Infer#infer{alt_rets = (Infer#infer.alt_rets)#{FunRef => AltRets}}};
record_alt_rets(_, _, _, Analysis) ->
  Analysis.

-doc "Records a call site of `Callee` with its argument types, during the passes.".
record_callsite(Callee, ArgTypes, Site = {_, Caller}, #env{mode = infer},
    Analysis = #analysis{result = Infer = #infer{sites = Sites}}) ->
  ByCaller = maps:get(Callee, Sites, #{}),
  Sites0 = Sites#{Callee => ByCaller#{Caller => [{Site, ArgTypes} | maps:get(Caller, ByCaller, [])]}},
  Analysis#analysis{result = Infer#infer{sites = Sites0}};
record_callsite(_, _, _, _, Analysis) ->
  Analysis.

-doc "Forgets the call sites recorded in `Caller`, before it is analyzed again.".
clear_sites_from(Caller, Analysis = #analysis{result = Infer = #infer{sites = Sites}}) ->
  Sites0 = maps:map(fun(_, ByCaller) -> maps:remove(Caller, ByCaller) end, Sites),
  Analysis#analysis{result = Infer#infer{sites = Sites0}}.

-doc "The call sites of `FunRef` with their argument types.".
-spec callee_sites(fun_ref(), #infer{}) -> [{site(), [interfacer_type:type()]}].
callee_sites(FunRef, #infer{sites = Sites}) ->
  lists:append(maps:values(maps:get(FunRef, Sites, #{}))).

-doc "The argument types of `FunRef` at all its call sites, joined.".
-spec joined_sites(fun_ref(), #infer{}) -> [interfacer_type:type()] | none.
joined_sites(FunRef, Infer) ->
  case callee_sites(FunRef, Infer) of
    [] -> none;
    Sites -> join_args([ArgTypes || {_, ArgTypes} <- Sites])
  end.

-doc "The union of argument lists, position by position.".
join_args(ArgLists = [First | _]) ->
  [interfacer_type:union([lists:nth(K, ArgTypes) || ArgTypes <- ArgLists])
    || K <- lists:seq(1, length(First))].

-doc "Reports the parameter types that did not settle within the passes.".
-spec check_settled(interfacer_lib:analysis()) -> interfacer_lib:analysis().
check_settled(Analysis = #analysis{result = #infer{settled = true}}) ->
  Analysis;
check_settled(Analysis) ->
  ?pushInfo(?I_NO__FIXPOINT, erl_anno:new(1), ?PASSES, Analysis).


%%% ----------------------------------------------------------------------------
%%% Reporting.
%%% ----------------------------------------------------------------------------

-doc """
Analyzes every function once more, reporting what goes wrong.

A function whose parameters come from several call sites is checked once per
site. What goes wrong only for some sites is reported at those sites: a bad
request passed to a helper that sends it is reported where the request is
written.
""".
-spec report_functions(#env{}, interfacer_lib:analysis()) -> interfacer_lib:analysis().
report_functions(Env = #env{mod = #{functions := Funs}}, Analysis) ->
  maps:fold(
    fun(FunRef, Clauses, Analysis0) ->
      report_function(FunRef, Clauses, Env, Analysis0)
    end,
    Analysis, Funs
  ).

-doc "Analyzes one function, reporting what goes wrong.".
report_function(FunRef, Clauses, Env, Analysis = #analysis{result = Infer}) ->
  case callee_sites(FunRef, Infer) of
    Sites when length(Sites) > 1, length(Sites) =< ?MAX_SITES ->
      ByArgs = maps:groups_from_list(fun({_, ArgTypes}) -> ArgTypes end,
        fun({Site, _}) -> Site end, Sites),
      Runs = [begin
        Run = analyze_function(FunRef, Clauses, Env#env{override = #{FunRef => ArgTypes}},
          interfacer_lib:reset_reasons(Analysis)),
        {lists:usort(SitesHere), reasons(Run)}
      end || {ArgTypes, SitesHere} <- maps:to_list(ByArgs)],
      Joined = reasons(analyze_function(FunRef, Clauses, Env, interfacer_lib:reset_reasons(Analysis))),
      add_reasons(attribute(FunRef, Runs, Joined, Env), Analysis);
    _ ->
      analyze_function(FunRef, Clauses, Env, Analysis)
  end.

-doc "The reasons in an analysis, each with its severity.".
reasons(#analysis{errors = Errors, warnings = Warnings, infos = Infos}) ->
  lists:usort([{error, Reason} || Reason <- Errors] ++ [{warning, Reason} || Reason <- Warnings]
    ++ [{info, Reason} || Reason <- Infos]).

-doc "Adds reasons, each with its severity, to the analysis.".
add_reasons(Reasons, Analysis) ->
  lists:foldl(
    fun({error, Reason}, Analysis0 = #analysis{errors = Errors}) ->
      Analysis0#analysis{errors = [Reason | Errors], status = error};
      ({warning, Reason}, Analysis0 = #analysis{warnings = Warnings}) ->
        Analysis0#analysis{warnings = [Reason | Warnings]};
      ({info, Reason}, Analysis0 = #analysis{infos = Infos}) ->
        Analysis0#analysis{infos = [Reason | Infos]}
    end,
    Analysis, Reasons
  ).

-doc """
Moves the diagnostics found with some sites' arguments to those sites.

A diagnostic found with every site's arguments stays where it is, as found with
all sites joined. The others move to the sites that cause them. If some of those
sites are in functions whose parameters do not come from call sites, only those
are used; the rest just pass the value on.
""".
attribute(FunRef, Runs, Joined, #env{by_callsite = ByCallsite}) ->
  Key = fun({Severity, {Loc, _, _}}) -> {Loc, Severity} end,
  [_ | _] = AllKeys = [lists:usort([Key(Reason) || Reason <- Reasons]) || {_, Reasons} <- Runs],
  CommonKeys = lists:foldl(fun(Keys, Acc) -> [K || K <- Acc, lists:member(K, Keys)] end,
    hd(AllKeys), tl(AllKeys)),
  Common = lists:usort(lists:append(
    [case [Reason || Reason <- Joined, Key(Reason) =:= K] of
       [] -> [Reason || {_, Reasons} <- Runs, Reason <- Reasons, Key(Reason) =:= K];
       Reasons -> Reasons
     end || K <- CommonKeys])),
  Moved = lists:usort([Reason || {_, Reasons} <- Runs, Reason <- Reasons,
    not lists:member(Key(Reason), CommonKeys)]),
  Common ++ lists:append(
    [begin
       Sites = lists:usort([Site || {SitesHere, Reasons} <- Runs, lists:member(Reason, Reasons),
         Site <- SitesHere]),
       Anchored = [Site || Site = {_, Caller} <- Sites, not sets:is_element(Caller, ByCallsite)],
       [{Severity, {Line, ?MODULE, {?VIA__CALL, {Loc, FunRef, {Mod, Detail}}}}}
         || {Line, _} <- case Anchored of [] -> Sites; _ -> Anchored end]
     end || Reason = {Severity, {Loc, Mod, Detail}} <- Moved]).


%%% ----------------------------------------------------------------------------
%%% Functions.
%%% ----------------------------------------------------------------------------

-doc "Analyzes a function, as a callback if it is one of a dispatching behaviour.".
-spec analyze_function(FunRef, Clauses, Env, Analysis) -> Analysis0
  when
  FunRef :: fun_ref(),
  Clauses :: [erl_parse:abstract_clause()],
  Env :: #env{},
  Analysis :: interfacer_lib:analysis(),
  Analysis0 :: interfacer_lib:analysis().
analyze_function(FunRef, Clauses, Env = #env{ifaces = Ifaces}, Analysis) ->
  Self = maps:get(FunRef, Ifaces, undefined),
  ?TRACE("Analyze function '~s'.", [fun_ref_text(FunRef)]),
  case callback_entry(FunRef, Env) of
    {ok, Entry} ->
      analyze_callback(FunRef, Clauses, Entry, Self, Env, Analysis);
    error ->
      {Types, Analysis0} = lists:mapfoldl(
        fun({Params, Ret, {clause, Anno, PatSeq, GuardSeq, Body}}, Analysis1) ->
          Scope0 = interfacer_pattern:bind_pats(PatSeq, Params, init_scope(FunRef, Self, Env), Env),
          Scope = interfacer_pattern:narrow_guard(GuardSeq, Scope0),
          {Type, _, Analysis2} = analyze_expr_seq(Body, Scope, Env,
            Analysis1),
          {Type, check_result(FunRef, Anno, Type, Ret, Env, Analysis2)}
        end,
        Analysis, param_runs(FunRef, Clauses, Env, Analysis)
      ),
      record_ret(FunRef, interfacer_type:union(Types), Env, Analysis0)
  end.

-doc """
The function clauses, each with the parameter types it is checked with and the
result its spec allows, `undefined` without a spec. For a spec with several
clauses, once for each spec clause its patterns overlap, and with their union if
they overlap none.
""".
param_runs(FunRef = {_, Arity}, Clauses, Env = #env{mod = #{specs := Specs}, ctx = Ctx}, Analysis) ->
  Joined = param_types(FunRef, Env, Analysis),
  SpecClauses =
    case maps:find(FunRef, Specs) of
      {ok, AstClauses} ->
        [SpecClause || SpecClause = {Params, _} <- [interfacer_spec:spec_clause(AstClause, Ctx)
          || AstClause <- AstClauses], length(Params) =:= Arity];
      error ->
        []
    end,
  JoinedRet =
    case SpecClauses of
      [] -> undefined;
      _ -> interfacer_type:union([Ret || {_, Ret} <- SpecClauses])
    end,
  case SpecClauses of
    [_, _ | _] ->
      lists:append(
        [case [{Params, Ret, Clause} || {Params, Ret} <- SpecClauses,
            lists:all(fun({Pat, Param}) -> interfacer_type:overlap(interfacer_pattern:pat_type(Pat, #scope{fun_ref = FunRef}, Env), Param) end,
              lists:zip(PatSeq, Params))] of
           [] -> [{Joined, JoinedRet, Clause}];
           Runs -> Runs
         end || Clause = {clause, _, PatSeq, _, _} <- Clauses]);
    _ ->
      [{Joined, JoinedRet, Clause} || Clause <- Clauses]
  end.

-doc """
Checks the result of a function clause against its spec, where the spec's result
mentions a pid of known interface.
""".
check_result(FunRef, Anno, Type, Ret, Env, Analysis) when Ret =/= undefined ->
  case interfacer_type:is_known_pid(Ret) andalso interfacer_type:sub(Type, Ret) =:= no of
    true ->
      ?reportError(?E_BAD__RESULT, Anno,
        {FunRef, interfacer_type:pretty(interfacer_type:union(interfacer_type:parts(Type, Ret, no))),
          interfacer_type:pretty(Ret)}, Env, Analysis);
    false ->
      Analysis
  end;
check_result(_, _, _, _, _, Analysis) ->
  Analysis.

-doc """
The scope at the start of a function clause.

`self` is the interface receives are checked against, `me` the type of `self()`.
For a function that runs in processes with different interfaces, `self` is
their union and `me` a pid of unknown interface.
""".
-spec init_scope(fun_ref(), interfacer_type:type() | undefined, #env{}) -> #scope{}.
init_scope(FunRef, Self, #env{shared = Shared}) ->
  #scope{vars = #{}, self = Self, me = me(FunRef, Self, Shared), fun_ref = FunRef}.

-doc "The type of `self()` in `FunRef`.".
me(_, undefined, _) ->
  {pid, any};
me(FunRef, Self, Shared) ->
  case sets:is_element(FunRef, Shared) of
    true -> {pid, any};
    false -> {pid, Self}
  end.

-doc """
The parameter types of `FunRef`: from its declared spec, from its call sites,
or from the backend.
""".
-spec param_types(fun_ref(), #env{}, interfacer_lib:analysis()) -> [interfacer_type:type()].
param_types(FunRef = {_, Arity}, Env = #env{mod = #{specs := Specs}, ctx = Ctx},
    #analysis{result = Infer}) ->
  case maps:find(FunRef, Specs) of
    {ok, Clauses} ->
      interfacer_spec:spec_params(Clauses, Ctx, Arity);
    error ->
      Backend =
        case maps:find(FunRef, Env#env.backend) of
          {ok, BackendClauses} -> interfacer_spec:spec_params(BackendClauses, Ctx, Arity);
          error -> lists:duplicate(Arity, any)
        end,
      case sets:is_element(FunRef, Env#env.by_callsite) of
        false ->
          Backend;
        true ->
          Found =
            case maps:find(FunRef, Env#env.override) of
              {ok, Override} -> Override;
              error -> joined_sites(FunRef, Infer)
            end,
          case Found of
            Sites when is_list(Sites) ->
              [case interfacer_type:unname(Site) of
                 any -> Type;
                 _ -> Site
               end || {Site, Type} <- lists:zip(Sites, Backend)];
            none ->
              % No call sites seen yet. Starting from the backend's types instead
              % would keep them through recursive calls.
              lists:duplicate(Arity, none)
          end
      end
  end.


%%% ----------------------------------------------------------------------------
%%% Callbacks of a dispatching behaviour.
%%% ----------------------------------------------------------------------------

-doc "The dispatch entry of the callback `FunRef`, if any.".
-spec callback_entry(fun_ref(), #env{}) -> {ok, interfacer_procs:dispatch_entry()} | error.
callback_entry({Name, Arity}, #env{dispatch = #{entries := Entries}}) ->
  case [Entry || Entry = {_, Name0, Arity0, _} <- Entries, Name0 =:= Name, Arity0 =:= Arity] of
    [Entry | _] -> {ok, Entry};
    [] -> error
  end;
callback_entry(_, _) ->
  error.

-doc "Analyzes a callback against the messages the behaviour dispatches to it.".
analyze_callback(FunRef, Clauses, {Tag, _, _, Positions}, Self, Env, Analysis) ->
  case dispatched(Tag, Self) of
    [] ->
      #env{dispatch = #{behaviour := Behaviour}} = Env,
      Analysis0 = ?reportInfo(?I_NO__CB_CALL, first_anno(Clauses),
        {FunRef, interfacer_type:pretty(Self), Behaviour}, Env, Analysis),
      record_ret(FunRef, none, Env, Analysis0);
    Alts ->
      analyze_callback_clauses(FunRef, Clauses, Alts, Positions, Self, Env, Analysis)
  end.

-doc "The messages of the interface that the behaviour hands to the callback for `Tag`.".
-spec dispatched(atom(), interfacer_type:type()) -> [interfacer_type:type()].
dispatched(Tag, Iface) ->
  [Alt || Alt = {tuple, [{atom, Tag0} | _]} <- interfacer_type:expand(Iface), Tag0 =:= Tag].

-doc """
Analyzes the clauses of a callback: each against the messages it matches, every
message with a clause, and each result against the behaviour's `-callback` spec.
""".
analyze_callback_clauses(FunRef, Clauses, Alts, Positions, Self, Env, Analysis) ->
  #env{dispatch = #{behaviour := Behaviour}} = Env,
  Others = param_types(FunRef, Env, Analysis),
  {Results, Analysis0} = lists:mapfoldl(
    fun({clause, Anno, PatSeq, GuardSeq, Body}, Analysis1) ->
      MsgPats = lists:sublist(PatSeq, length(Positions)),
      Matched = [Alt || Alt <- Alts,
        lists:all(
          fun({Pat, Pos}) ->
            interfacer_type:overlap(interfacer_pattern:pat_type(Pat, #scope{fun_ref = FunRef}, Env), interfacer_type:element_type(Pos, Alt))
          end,
          lists:zip(MsgPats, Positions)
        )],
      Analysis2 =
        case Matched of
          [] ->
            ?reportWarning(?W_DEAD__CB_CLAUSE, Anno,
              {FunRef, pats_text(MsgPats), Behaviour, interfacer_type:pretty(Self)}, Env, Analysis1);
          _ ->
            Analysis1
        end,
      MsgParams = [interfacer_type:union([interfacer_type:element_type(Pos, Alt) || Alt <- Matched]) || Pos <- Positions],
      Params = MsgParams ++ lists:nthtail(length(Positions), Others),
      Scope0 = interfacer_pattern:bind_pats(PatSeq, Params, init_scope(FunRef, Self, Env), Env),
      Scope = interfacer_pattern:narrow_guard(GuardSeq, Scope0),
      {Type, _, Analysis3} = analyze_expr_seq(Body, Scope, Env,
        Analysis2),
      Analysis4 = check_callback_result(FunRef, Anno, MsgPats, MsgParams, Type, Env, Analysis3),
      {{Matched, Type}, Analysis4}
    end,
    Analysis, Clauses
  ),
  Covered = lists:append([Matched || {Matched, _} <- Results]),
  Analysis5 = lists:foldl(
    fun(Alt, Analysis1) ->
      ?reportError(?E_NO__CB_CLAUSE, first_anno(Clauses),
        {Behaviour, interfacer_type:pretty(Alt), FunRef}, Env, Analysis1)
    end,
    Analysis0, [Alt || Alt <- Alts, not lists:member(Alt, Covered)]
  ),

  % What the callback returns for each message, for calls to it from within the
  % module, such as handle_call/3 calling itself.
  AltRets = maps:from_list(
    [{Alt, interfacer_type:union([Type || {Matched, Type} <- Results, lists:member(Alt, Matched)])}
      || Alt <- Alts]),
  Analysis6 = record_alt_rets(FunRef, AltRets, Env, Analysis5),
  record_ret(FunRef, interfacer_type:union([Type || {_, Type} <- Results]), Env, Analysis6).

-doc """
The result of a local call to a callback: what the callback returns for the
messages its arguments can be, minus results the behaviour does not accept,
which are reported where they are returned.
""".
callback_call(FunRef, {_Tag, _, _, Positions}, ArgTypes, Env, #analysis{result = Infer}) ->
  case maps:find(FunRef, Infer#infer.alt_rets) of
    {ok, PerAlt} ->
      Matched = [Alt || Alt <- maps:keys(PerAlt),
        lists:all(
          fun({K, Pos}) -> interfacer_type:overlap(lists:nth(K, ArgTypes), interfacer_type:element_type(Pos, Alt)) end,
          lists:zip(lists:seq(1, length(Positions)), Positions)
        )],
      interfacer_type:union(
        [Type || Alt <- Matched,
          Expected <- [callback_expected(FunRef, [interfacer_type:element_type(Pos, Alt) || Pos <- Positions], Env)],
          Type <- interfacer_type:alts(maps:get(Alt, PerAlt)),
          interfacer_type:sub(Type, Expected) =/= no]);
    error ->
      none
  end.

-doc "The annotation of the first clause.".
first_anno([{clause, Anno, _, _, _} | _]) ->
  Anno.

-doc """
The result the behaviour's `-callback` spec allows for these messages, with its
type variables bound from them: the reply type of a call.
""".
callback_expected(FunRef, MsgParams, #env{dispatch = #{callbacks := Callbacks, bctx := BehaviourCtx}}) ->
  case maps:find(FunRef, Callbacks) of
    {ok, [Clause | _]} ->
      {CbParams, CbRet} = interfacer_spec:spec_clause(Clause, BehaviourCtx),
      Subst = lists:foldl(
        fun({K, Actual}, Subst0) ->
          case interfacer_type:unify(lists:nth(K, CbParams), Actual, Subst0) of
            {ok, Subst1} -> Subst1;
            fail -> Subst0
          end
        end,
        #{}, lists:zip(lists:seq(1, length(MsgParams)), MsgParams)
      ),
      interfacer_type:subst(Subst, CbRet);
    _ ->
      any
  end.

-doc "Checks the result of a callback clause against the behaviour's `-callback` spec.".
check_callback_result(FunRef, Anno, MsgPats, MsgParams, Type,
    Env = #env{dispatch = #{behaviour := Behaviour}}, Analysis) ->
  Expected = callback_expected(FunRef, MsgParams, Env),
  case interfacer_type:sub(Type, Expected) of
    no ->
      ?reportError(?E_BAD__CB_RESULT, Anno,
        {FunRef, pats_text(MsgPats), interfacer_type:pretty(interfacer_type:union(interfacer_type:parts(Type, Expected, no))),
          Behaviour, interfacer_type:pretty(Expected)}, Env, Analysis);
    _ ->
      Analysis
  end.


%%% ----------------------------------------------------------------------------
%%% Expressions.
%%% ----------------------------------------------------------------------------

-doc "Analyzes an expression sequence. Its type is that of its last expression.".
-spec analyze_expr_seq(ExprSeq, Scope, Env, Analysis) -> {Type, Scope0, Analysis0}
  when
  ExprSeq :: [erl_parse:abstract_expr()],
  Scope :: #scope{},
  Env :: #env{},
  Analysis :: interfacer_lib:analysis(),
  Type :: interfacer_type:type(),
  Scope0 :: #scope{},
  Analysis0 :: interfacer_lib:analysis().
analyze_expr_seq([], Scope, _Env, Analysis) ->
  {any, Scope, Analysis};
analyze_expr_seq(ExprSeq, Scope, Env, Analysis) ->
  lists:foldl(
    fun(Expr, {_, Scope0, Analysis0}) -> analyze_expr(Expr, Scope0, Env, Analysis0) end,
    {any, Scope, Analysis}, ExprSeq
  ).

-doc "Analyzes a list of expressions, in order, returning their types.".
analyze_exprs(Exprs, Scope, Env, Analysis) ->
  {Types, Scope0, Analysis0} = lists:foldl(
    fun(Expr, {Types0, Scope1, Analysis1}) ->
      {Type, Scope2, Analysis2} = analyze_expr(Expr, Scope1, Env, Analysis1),
      {[Type | Types0], Scope2, Analysis2}
    end,
    {[], Scope, Analysis}, Exprs
  ),
  {lists:reverse(Types), Scope0, Analysis0}.

-doc "Analyzes an expression, returning its type.".
-spec analyze_expr(Expr, Scope, Env, Analysis) -> {Type, Scope0, Analysis0}
  when
  Expr :: erl_parse:abstract_expr(),
  Scope :: #scope{},
  Env :: #env{},
  Analysis :: interfacer_lib:analysis(),
  Type :: interfacer_type:type(),
  Scope0 :: #scope{},
  Analysis0 :: interfacer_lib:analysis().
analyze_expr(Var = {var, _, _}, Scope = #scope{vars = Vars}, _, Analysis) ->
  {maps:get(interfacer_bindings:id(Var), Vars, any), Scope, Analysis};
analyze_expr({atom, _, Atom}, Scope, _, Analysis) ->
  {{atom, Atom}, Scope, Analysis};
analyze_expr({integer, _, _}, Scope, _, Analysis) ->
  {integer, Scope, Analysis};
analyze_expr({char, _, _}, Scope, _, Analysis) ->
  {integer, Scope, Analysis};
analyze_expr({float, _, _}, Scope, _, Analysis) ->
  {float, Scope, Analysis};
analyze_expr({string, _, ""}, Scope, _, Analysis) ->
  {nil, Scope, Analysis};
analyze_expr({string, _, _}, Scope, _, Analysis) ->
  {{list, integer}, Scope, Analysis};
analyze_expr({nil, _}, Scope, _, Analysis) ->
  {nil, Scope, Analysis};
analyze_expr({tuple, _, Exprs}, Scope, Env, Analysis) ->
  {Types, Scope0, Analysis0} = analyze_exprs(Exprs, Scope, Env, Analysis),
  {interfacer_type:tuple(Types), Scope0, Analysis0};
analyze_expr({cons, _, Head, Tail}, Scope, Env, Analysis) ->
  {[HeadType, TailType], Scope0, Analysis0} = analyze_exprs([Head, Tail], Scope, Env, Analysis),
  Elem =
    case interfacer_type:unname(TailType) of
      {list, Type} -> Type;
      nil -> none;
      _ -> any
    end,
  {strict([HeadType, TailType], {list, interfacer_type:union([HeadType, Elem])}), Scope0, Analysis0};
analyze_expr({bin, _, Elems}, Scope, Env, Analysis) ->
  {_, Scope0, Analysis0} = analyze_exprs([Expr || {bin_element, _, Expr, _, _} <- Elems], Scope, Env,
    Analysis),
  {binary, Scope0, Analysis0};
analyze_expr({op, Anno, '!', Dest, Msg}, Scope, Env, Analysis) ->
  % Send.
  {[DestType, MsgType], Scope0, Analysis0} = analyze_exprs([Dest, Msg], Scope, Env, Analysis),
  Analysis1 =
    case strict([DestType, MsgType], ok) of
      ok ->
        interfacer_send:analyze_send(DestType, MsgType, Dest, Anno, Env,
          Analysis0);
      none ->
        Analysis0
    end,
  {strict([DestType], MsgType), Scope0, Analysis1};
analyze_expr({op, _, Op, Left, Right}, Scope, Env, Analysis) when Op =:= 'andalso'; Op =:= 'orelse' ->
  % Short-circuit operators: the right operand may not be evaluated.
  {LeftType, Scope0, Analysis0} = analyze_expr(Left, Scope, Env, Analysis),
  {_, Scope1, Analysis1} = analyze_expr(Right, Scope0, Env, Analysis0),
  {strict([LeftType], op_type(Op, [LeftType])), Scope1, Analysis1};
analyze_expr({op, _, Op, Left, Right}, Scope, Env, Analysis) ->
  {Types, Scope0, Analysis0} = analyze_exprs([Left, Right], Scope, Env, Analysis),
  {strict(Types, op_type(Op, Types)), Scope0, Analysis0};
analyze_expr({op, _, Op, Operand}, Scope, Env, Analysis) ->
  {Type, Scope0, Analysis0} = analyze_expr(Operand, Scope, Env, Analysis),
  {strict([Type], op_type(Op, [Type])), Scope0, Analysis0};
analyze_expr({match, _, Pat, Expr}, Scope, Env, Analysis) ->
  {Type, Scope0, Analysis0} = analyze_expr(Expr, Scope, Env, Analysis),
  {Type, interfacer_pattern:bind_pat(Pat, Type, Scope0, Env), Analysis0};
analyze_expr({maybe_match, _, Pat, Expr}, Scope, Env, Analysis) ->
  {Type, Scope0, Analysis0} = analyze_expr(Expr, Scope, Env, Analysis),
  {Type, interfacer_pattern:bind_pat(Pat, Type, Scope0, Env), Analysis0};
analyze_expr({call, Anno, Operator, Args}, Scope, Env, Analysis) ->
  analyze_call(Operator, Args, Anno, Scope, Env, Analysis);
analyze_expr({'case', Anno, Expr, Clauses}, Scope, Env, Analysis) ->
  {Type, Scope0, Analysis0} = analyze_expr(Expr, Scope, Env, Analysis),
  case interfacer_type:unname(Type) of
    none -> {none, Scope0, Analysis0};
    _ -> analyze_clauses(Clauses, Type, Anno, Scope0, Env, Analysis0)
  end;
analyze_expr({'if', Anno, Clauses}, Scope, Env, Analysis) ->
  analyze_clauses(Clauses, any, Anno, Scope, Env, Analysis);
analyze_expr({'receive', Anno, Clauses}, Scope, Env, Analysis) ->
  {Results, Analysis0} = analyze_receive(Clauses, Scope, Env, Analysis),
  branch_result(Results, Anno, Scope, Analysis0);
analyze_expr({'receive', Anno, Clauses, TimeoutExpr, TimeoutBody}, Scope, Env, Analysis) ->
  {Timeout, Scope0, Analysis0} = analyze_expr(TimeoutExpr, Scope, Env, Analysis),
  {Results, Analysis1} = analyze_receive(Clauses, Scope, Env, Analysis0),
  {TimeoutType, TimeoutScope, Analysis2} =
    case interfacer_type:unname(Timeout) of
      {atom, infinity} -> {none, Scope, Analysis1};
      _ -> analyze_expr_seq(TimeoutBody, Scope, Env, Analysis1)
    end,
  branch_result(Results ++ [{TimeoutType, TimeoutScope}], Anno, Scope0, Analysis2);
analyze_expr({'try', _, Body, CaseClauses, CatchClauses, After}, Scope, Env, Analysis) ->
  {BodyType, Scope0, Analysis0} = analyze_expr_seq(Body, Scope, Env, Analysis),
  {CaseType, _, Analysis1} =
    case CaseClauses of
      [] -> {BodyType, Scope0, Analysis0};
      _ -> analyze_clauses(CaseClauses, BodyType, 0, Scope0, Env, Analysis0)
    end,
  {CatchTypes, Analysis2} = lists:mapfoldl(
    fun({clause, _, PatSeq, _, CatchBody}, Analysis3) ->
      Scope1 = interfacer_pattern:bind_pats(PatSeq, [any || _ <- PatSeq], Scope, Env),
      {Type, _, Analysis4} = analyze_expr_seq(CatchBody, Scope1, Env, Analysis3),
      {Type, Analysis4}
    end,
    Analysis1, CatchClauses
  ),
  {_, _, Analysis5} = analyze_expr_seq(After, Scope, Env, Analysis2),
  {interfacer_type:union([CaseType | CatchTypes]), Scope, Analysis5};
analyze_expr({'catch', _, Expr}, Scope, Env, Analysis) ->
  {_, _, Analysis0} = analyze_expr(Expr, Scope, Env, Analysis),
  {any, Scope, Analysis0};
analyze_expr({block, _, ExprSeq}, Scope, Env, Analysis) ->
  analyze_expr_seq(ExprSeq, Scope, Env, Analysis);
analyze_expr({'fun', _, {clauses, Clauses}}, Scope, Env, Analysis) ->
  {function, Scope, analyze_fun_clauses(Clauses, Scope, Env, Analysis)};
analyze_expr({named_fun, Anno, _Name, Clauses}, Scope = #scope{vars = Vars}, Env, Analysis) ->
  Inner = case interfacer_bindings:fun_id(Anno) of
    undefined -> Scope;
    Id -> Scope#scope{vars = Vars#{Id => function}}
  end,
  {function, Scope, analyze_fun_clauses(Clauses, Inner, Env, Analysis)};
analyze_expr({'fun', _, _}, Scope, _, Analysis) ->
  {function, Scope, Analysis};
analyze_expr({lc, _, Expr, Quals}, Scope, Env, Analysis) ->
  {Scope0, Analysis0} = analyze_quals(Quals, Scope, Env, Analysis),
  {Type, _, Analysis1} = analyze_expr(Expr, Scope0, Env, Analysis0),
  {{list, Type}, Scope, Analysis1};
analyze_expr({bc, _, Expr, Quals}, Scope, Env, Analysis) ->
  {Scope0, Analysis0} = analyze_quals(Quals, Scope, Env, Analysis),
  {_, _, Analysis1} = analyze_expr(Expr, Scope0, Env, Analysis0),
  {binary, Scope, Analysis1};
analyze_expr({mc, _, Expr, Quals}, Scope, Env, Analysis) ->
  {Scope0, Analysis0} = analyze_quals(Quals, Scope, Env, Analysis),
  {_, _, Analysis1} = analyze_expr(Expr, Scope0, Env, Analysis0),
  {map, Scope, Analysis1};
analyze_expr({record, _, Name, Fields}, Scope, Env, Analysis) ->
  {Given, Scope0, Analysis0} = analyze_record_fields(Fields, Scope, Env, Analysis),
  {interfacer_type:record_type(Name, Given, Env#env.ctx), Scope0, Analysis0};
analyze_expr({record, _, Expr, Name, Fields}, Scope, Env, Analysis) ->
  {Type, Scope0, Analysis0} = analyze_expr(Expr, Scope, Env, Analysis),
  {Given, Scope1, Analysis1} = analyze_record_fields(Fields, Scope0, Env, Analysis0),
  {interfacer_type:record_update(Type, Name, Given, Env#env.ctx), Scope1, Analysis1};
analyze_expr({record_field, _, Expr, Name, {atom, _, Field}}, Scope, Env, Analysis) ->
  {Type, Scope0, Analysis0} = analyze_expr(Expr, Scope, Env, Analysis),
  {interfacer_type:record_field(Type, Name, Field, Env#env.ctx), Scope0, Analysis0};
analyze_expr({record_index, _, _, _}, Scope, _, Analysis) ->
  {integer, Scope, Analysis};
analyze_expr({map, _, Assocs}, Scope, Env, Analysis) ->
  {_, Scope0, Analysis0} = analyze_exprs(lists:append([[Key, Value] || {_, _, Key, Value} <- Assocs]),
    Scope, Env, Analysis),
  {map, Scope0, Analysis0};
analyze_expr({map, _, Expr, Assocs}, Scope, Env, Analysis) ->
  {_, Scope0, Analysis0} = analyze_exprs(
    [Expr | lists:append([[Key, Value] || {_, _, Key, Value} <- Assocs])], Scope, Env, Analysis),
  {map, Scope0, Analysis0};
analyze_expr({'maybe', _, Body}, Scope, Env, Analysis) ->
  {_, _, Analysis0} = analyze_expr_seq(Body, Scope, Env, Analysis),
  {any, Scope, Analysis0};
analyze_expr({'maybe', _, Body, {'else', _, Clauses}}, Scope, Env, Analysis) ->
  {_, _, Analysis0} = analyze_expr_seq(Body, Scope, Env, Analysis),
  {_, _, Analysis1} = analyze_clauses(Clauses, any, 0, Scope, Env, Analysis0),
  {any, Scope, Analysis1};
analyze_expr(_, Scope, _, Analysis) ->
  % Other expressions: nothing known about their type.
  {any, Scope, Analysis}.

-doc "The type of the result of an operator.".
op_type(Op, _) when Op =:= '++'; Op =:= '--' ->
  {list, any};
op_type(Op, _)
  when
  Op =:= 'andalso'; Op =:= 'orelse'; Op =:= 'not';
  Op =:= '=='; Op =:= '/='; Op =:= '=:='; Op =:= '=/=';
  Op =:= '<'; Op =:= '>'; Op =:= '=<'; Op =:= '>=';
  Op =:= 'and'; Op =:= 'or'; Op =:= 'xor' ->
  interfacer_type:union([{atom, true}, {atom, false}]);
op_type(Op, _)
  when
  Op =:= 'div'; Op =:= 'rem'; Op =:= 'band'; Op =:= 'bor';
  Op =:= 'bxor'; Op =:= 'bsl'; Op =:= 'bsr'; Op =:= 'bnot' ->
  integer;
op_type('/', _) ->
  float;
op_type(Op, Types) when Op =:= '+'; Op =:= '-'; Op =:= '*' ->
  case lists:usort([interfacer_type:unname(Type) || Type <- Types]) of
    [integer] -> integer;
    [float] -> float;
    [float, integer] -> float;
    _ -> number
  end;
op_type(_, _) ->
  number.

-doc """
Analyzes the clauses of a fun. A fun runs in the process that made it, unless
it was passed to a spawn BIF (see `analyze_args/5`). Its bindings do not leak.
""".
analyze_fun_clauses(Clauses, Scope, Env, Analysis) ->
  lists:foldl(
    fun({clause, _, PatSeq, Guards, Body}, Analysis0) ->
      Bound = interfacer_pattern:bind_pats(PatSeq, [any || _ <- PatSeq], Scope, Env),
      Scope0 = interfacer_pattern:narrow_guard(Guards, Bound),
      {_, _, Analysis1} = analyze_expr_seq(Body, Scope0, Env,
        Analysis0),
      Analysis1
    end,
    Analysis, Clauses
  ).

-doc "`none()` if any of `Types` is: an operand that never returns, neither does the expression.".
strict(Types, Type) ->
  case lists:member(none, [interfacer_type:unname(Type0) || Type0 <- Types]) of
    true -> none;
    false -> Type
  end.

-doc "Analyzes the qualifiers of a comprehension.".
analyze_quals(Quals, Scope, Env, Analysis) ->
  lists:foldl(
    fun(Qual, {Scope0, Analysis0}) -> analyze_qual(Qual, Scope0, Env, Analysis0) end,
    {Scope, Analysis}, Quals
  ).

-doc "Analyzes a qualifier: a generator binds its pattern, a filter is an expression.".
analyze_qual({Gen, _, Pat, Expr}, Scope, Env, Analysis)
  when Gen =:= generate; Gen =:= generate_strict ->
  % List generator.
  {Type, Scope0, Analysis0} = analyze_expr(Expr, Scope, Env, Analysis),
  Elem =
    case interfacer_type:unname(Type) of
      {list, Type0} -> Type0;
      _ -> any
    end,
  {interfacer_pattern:bind_pat(Pat, Elem, Scope0, Env), Analysis0};
analyze_qual({Gen, _, Pat, Expr}, Scope, Env, Analysis)
  when
  Gen =:= b_generate; Gen =:= b_generate_strict;
  Gen =:= m_generate; Gen =:= m_generate_strict ->
  % Binary or map generator.
  {_, Scope0, Analysis0} = analyze_expr(Expr, Scope, Env, Analysis),
  {interfacer_pattern:bind_pat(Pat, any, Scope0, Env), Analysis0};
analyze_qual({zip, _, Gens}, Scope, Env, Analysis) ->
  analyze_quals(Gens, Scope, Env, Analysis);
analyze_qual(Expr, Scope, Env, Analysis) ->
  % Filter.
  {_, Scope0, Analysis0} = analyze_expr(Expr, Scope, Env, Analysis),
  {Scope0, Analysis0}.

-doc "Analyzes the clauses of a `case`, `if` or `try`, matching values of type `Scrutinee`.".
analyze_clauses(Clauses, Scrutinee, Anno, Scope, Env, Analysis) ->
  {Results, Analysis0} = lists:mapfoldl(
    fun({{clause, _, PatSeq, GuardSeq, Body}, Here}, Analysis1) ->
      Bound = interfacer_pattern:bind_pats(PatSeq, [Here || _ <- PatSeq], Scope, Env),
      Scope0 = interfacer_pattern:narrow_guard(GuardSeq, Bound),
      {Type, Scope1, Analysis2} = analyze_expr_seq(Body, Scope0, Env,
        Analysis1),
      {{Type, Scope1}, Analysis2}
    end,
    Analysis, lists:zip(Clauses, interfacer_pattern:narrowed(Clauses, Scrutinee, Scope))
  ),
  branch_result(Results, Anno, Scope, Analysis0).

-doc """
Analyzes the clauses of a `receive`: each must match some message of the
process interface, and binds its variables from the messages earlier clauses
have not taken.
""".
analyze_receive(Clauses, Scope = #scope{self = Self}, Env, Analysis) ->
  Iface =
    case Self of
      undefined -> any;
      _ -> Self
    end,
  lists:mapfoldl(
    fun({{clause, ClauseAnno, [Pat], GuardSeq, Body}, Here}, Analysis1) ->
      Analysis2 =
        case Self =/= undefined andalso
          not interfacer_type:overlap(interfacer_pattern:pat_type(Pat, Scope, Env), Self) of
          true ->
            ?reportWarning(?W_DEAD__RECV_CLAUSE, ClauseAnno,
              {pats_text([Pat]), interfacer_type:pretty(Self)}, Env, Analysis1);
          false ->
            Analysis1
        end,
      Bound = interfacer_pattern:bind_pat(Pat, Here, Scope, Env),
      Scope0 = interfacer_pattern:narrow_guard(GuardSeq, Bound),
      {Type, Scope1, Analysis3} = analyze_expr_seq(Body, Scope0, Env,
        Analysis2),
      {{Type, Scope1}, Analysis3}
    end,
    Analysis, lists:zip(Clauses, interfacer_pattern:narrowed(Clauses, Iface, Scope))
  ).

-doc "Combines branch results and assigns each exported variable its join type.".
branch_result(Results, Anno, Scope = #scope{vars = Before}, Analysis) ->
  Vars = lists:foldl(
    fun({Join, Incoming}, Acc) ->
      Types = [maps:get(Id, BranchVars, any) ||
        {Id, {Type, #scope{vars = BranchVars}}} <- lists:zip(Incoming, Results),
        interfacer_type:unname(Type) =/= none],
      Acc#{Join => interfacer_type:union(Types)}
    end,
    Before, interfacer_bindings:joins(Anno)
  ),
  {interfacer_type:union([Type || {Type, _} <- Results]), Scope#scope{vars = Vars}, Analysis}.

-doc "Analyzes the field values of a record expression.".
analyze_record_fields(Fields, Scope, Env, Analysis) ->
  lists:foldl(
    fun({record_field, _, {atom, _, Field}, Expr}, {Given, Scope0, Analysis0}) ->
      {Type, Scope1, Analysis1} = analyze_expr(Expr, Scope0, Env, Analysis0),
      {Given#{Field => Type}, Scope1, Analysis1};
      ({record_field, _, {var, _, '_'}, Expr}, {Given, Scope0, Analysis0}) ->
        {_, Scope1, Analysis1} = analyze_expr(Expr, Scope0, Env, Analysis0),
        {Given, Scope1, Analysis1};
      (_, Acc) ->
        Acc
    end,
    {#{}, Scope, Analysis}, Fields
  ).


%%% ----------------------------------------------------------------------------
%%% Calls.
%%% ----------------------------------------------------------------------------

-doc """
Analyzes a call. A call with an argument of type `none()` is never made: its
argument does not return. Nothing is checked or recorded for it, and it returns
`none()`.
""".
analyze_call(Operator, Args, Anno, Scope, Env, Analysis) ->
  {ArgTypes, Scope0, Analysis0} = analyze_args(Operator, Args, Scope, Env, Analysis),
  case lists:member(none, [interfacer_type:unname(Type) || Type <- ArgTypes]) of
    true ->
      {none, Scope0, Analysis0};
    false ->
      {Type, Analysis1} = analyze_call_(Operator, Args, ArgTypes, Anno, Scope0, Env, Analysis0),
      {Type, Scope0, Analysis1}
  end.

analyze_call_({atom, _, Name}, Args, ArgTypes, Anno, Scope, Env = #env{mod = #{functions := Funs}},
    Analysis) ->
  case maps:is_key({Name, length(Args)}, Funs) of
    true -> analyze_local_call({Name, length(Args)}, Args, ArgTypes, Anno, Scope, Env, Analysis);
    false -> analyze_bif(Name, Args, ArgTypes, Anno, Scope, Env, Analysis)
  end;
analyze_call_({remote, _, {atom, _, erlang}, {atom, _, Name}}, Args, ArgTypes, Anno, Scope, Env,
    Analysis) ->
  analyze_bif(Name, Args, ArgTypes, Anno, Scope, Env, Analysis);
analyze_call_(Operator = {remote, _, {atom, _, proc_lib}, {atom, _, Name}}, Args, ArgTypes, Anno,
    Scope, Env, Analysis) when Name =/= spawn_request ->
  case interfacer_procs:is_spawn(Operator) of
    true -> analyze_bif(Name, Args, ArgTypes, Anno, Scope, Env, Analysis);
    false -> {any, Analysis}
  end;
analyze_call_({remote, _, {atom, _, Mod}, {atom, _, Name}}, Args, ArgTypes, Anno, Scope,
    Env = #env{name = Mod}, Analysis) ->
  analyze_call_({atom, Anno, Name}, Args, ArgTypes, Anno, Scope, Env, Analysis);
analyze_call_({remote, _, {atom, _, Mod}, {atom, _, Name}}, Args, ArgTypes, Anno, Scope,
    Env = #env{opts = Opts}, Analysis) ->
  case interfacer_module:find(Mod, Opts) of
    {ok, RemoteMod = #{specs := Specs}} ->
      case maps:find({Name, length(Args)}, Specs) of
        {ok, Clauses} ->
          RemoteCtx = interfacer_module:type_ctx(RemoteMod, Opts),
          Label = io_lib:format("~p:~p/~p", [Mod, Name, length(Args)]),
          SpecClauses = [interfacer_spec:spec_clause(Clause, RemoteCtx) || Clause <- Clauses],
          {Type, Replies, Analysis0} = interfacer_spec:apply_spec(SpecClauses, Args, ArgTypes, Anno, Label, Env, Analysis),
          {Type, interfacer_spec:check_replies(Replies, {Name, length(Args)}, RemoteMod, Anno, Label,
            Scope#scope.self, Env, Analysis0)};
        error ->
          other_call(Mod, Name, Args, ArgTypes, Anno, interfacer_module:type_ctx(RemoteMod, Opts), Env,
            Analysis)
      end;
    error ->
      other_call(Mod, Name, Args, ArgTypes, Anno, Env#env.ctx, Env, Analysis)
  end;
analyze_call_(_, _, _, _, _, _, Analysis) ->
  {any, Analysis}.

-doc """
A call to a function of another module of the run without a declared spec: its
result from the backend's spec for it, read in the context `Ctx`.
""".
other_call(Mod, Name, Args, ArgTypes, Anno, Ctx, Env = #env{others = Others}, Analysis) ->
  case maps:find({Name, length(Args)}, maps:get(Mod, Others, #{})) of
    {ok, Clauses} ->
      Label = io_lib:format("~p:~p/~p", [Mod, Name, length(Args)]),
      SpecClauses = [interfacer_spec:spec_clause(Clause, Ctx) || Clause <- Clauses],
      {Type, _, Analysis0} = interfacer_spec:apply_spec(SpecClauses, Args, ArgTypes, Anno, Label, Env, Analysis),
      {Type, Analysis0};
    error ->
      {any, Analysis}
  end.

-doc """
Analyzes the arguments of a call. A fun passed to a spawn BIF runs in the new
process: inside it, `self()` is that process.
""".
analyze_args(Operator, Args, Scope, Env, Analysis) ->
  {_, Scope0, Analysis0} =
    case Operator of
      {atom, _, _} -> {any, Scope, Analysis};
      {remote, _, {atom, _, _}, {atom, _, _}} -> {any, Scope, Analysis};
      _ -> analyze_expr(Operator, Scope, Env, Analysis)
    end,
  case interfacer_procs:is_spawn(Operator) of
    false ->
      analyze_exprs(Args, Scope0, Env, Analysis0);
    true ->
      {Inner, Me} =
        case interfacer_procs:spawn_target(Args, Env#env.name) of
          {local, FunRef} ->
            Iface = maps:get(FunRef, Env#env.ifaces, undefined),
            {Iface, me(FunRef, Iface, Env#env.shared)};
          {remote, Mod, FunRef} ->
            Iface = interfacer_procs:remote_iface(Mod, FunRef, Env#env.opts),
            {Iface, {pid, Iface}};
          unknown ->
            {undefined, {pid, any}}
        end,
      #scope{self = OuterSelf, me = OuterMe} = Scope0,
      lists:foldl(
        fun(Arg, {Types, Scope1, Analysis1}) ->
          {Type, Scope2, Analysis2} =
            case interfacer_procs:is_fun_expr(Arg) of
              true ->
                {Type0, Scope3, Analysis3} =
                  analyze_expr(Arg, Scope1#scope{self = Inner, me = Me}, Env, Analysis1),
                {Type0, Scope3#scope{self = OuterSelf, me = OuterMe}, Analysis3};
              false ->
                analyze_expr(Arg, Scope1, Env, Analysis1)
            end,
          {Types ++ [Type], Scope2, Analysis2}
        end,
        {[], Scope0, Analysis0}, Args
      )
  end.


-doc "Analyzes a call to a function of the module.".
analyze_local_call(FunRef, Args, ArgTypes, Anno, Scope, Env, Analysis) ->
  Analysis0 = check_callee_iface(FunRef, Anno, Scope, Env, Analysis),
  case callback_entry(FunRef, Env) of
    {ok, Entry} -> {callback_call(FunRef, Entry, ArgTypes, Env, Analysis0), Analysis0};
    error -> analyze_plain_call(FunRef, Args, ArgTypes, Anno, Scope, Env, Analysis0)
  end.

-doc """
Checks a call to a function declared to run in a process with interface `J`
from a process with interface `I`: that process receives what `J` says, so `J`
must be included in `I`.
""".
check_callee_iface(FunRef, Anno, #scope{self = Iface, fun_ref = Caller},
    Env = #env{declared = Declared}, Analysis) when Iface =/= undefined ->
  case maps:find(FunRef, Declared) of
    {ok, CalleeIface} ->
      case interfacer_type:sub(CalleeIface, Iface) of
        no ->
          ?reportWarning(?W_BAD__CALLEE_IFACE, Anno,
            {Caller, FunRef, interfacer_type:pretty(CalleeIface), interfacer_type:pretty(Iface)}, Env,
            Analysis);
        _ ->
          Analysis
      end;
    error ->
      Analysis
  end;
check_callee_iface(_, _, _, _, Analysis) ->
  Analysis.

-doc """
Analyzes a call to a function of the module that is not a callback. Its result
is from its declared spec, else what the passes inferred or the backend says.
""".
analyze_plain_call(FunRef = {Name, Arity}, Args, ArgTypes, Anno, #scope{fun_ref = Caller},
    Env = #env{mod = #{specs := Specs}, ctx = Ctx}, Analysis) ->
  Analysis0 =
    case sets:is_element(FunRef, Env#env.by_callsite) of
      true ->
        record_callsite(FunRef, ArgTypes, {erl_anno:line(Anno), Caller}, Env, Analysis);
      false ->
        Analysis
    end,
  Label = io_lib:format("~p/~p", [Name, Arity]),
  case maps:find(FunRef, Specs) of
    {ok, Clauses} ->
      SpecClauses = [interfacer_spec:spec_clause(Clause, Ctx) || Clause <- Clauses],
      {Type, _, Analysis1} = interfacer_spec:apply_spec(SpecClauses, Args, ArgTypes, Anno, Label, Env, Analysis0),
      {Type, Analysis1};
    error ->
      #analysis{result = #infer{rets = Rets}} = Analysis0,
      Inferred = maps:get(FunRef, Rets, undefined),
      Backend =
        case maps:find(FunRef, Env#env.backend) of
          {ok, BackendClauses} ->
            interfacer_type:union([Ret || Clause <- BackendClauses, {_, Ret} <- [interfacer_spec:spec_clause(Clause, Ctx)]]);
          error ->
            undefined
        end,
      Type =
        case {Inferred, Backend} of
          {undefined, undefined} -> any;
          {undefined, _} -> Backend;
          {_, undefined} -> Inferred;
          _ ->
            case interfacer_type:is_known_pid(Inferred) of
              true -> Inferred;
              false -> Backend
            end
        end,
      {Type, Analysis0}
  end.


%%% ----------------------------------------------------------------------------
%%% BIFs that create, name or address processes.
%%% ----------------------------------------------------------------------------

-doc "Analyzes a call to a BIF.".
analyze_bif(self, [], _, _, #scope{me = Me}, _, Analysis) ->
  {Me, Analysis};
analyze_bif(Spawn, Args, _, _, _, Env, Analysis)
  when Spawn =:= spawn; Spawn =:= spawn_link; Spawn =:= spawn_opt ->
  {{pid, interfacer_procs:spawn_iface(Args, Env#env.name, Env#env.ifaces, Env#env.opts)}, Analysis};
analyze_bif(spawn_monitor, Args, _, _, _, Env, Analysis) ->
  {interfacer_type:tuple([{pid, interfacer_procs:spawn_iface(Args, Env#env.name, Env#env.ifaces, Env#env.opts)},
    reference]), Analysis};
analyze_bif(whereis, [{atom, _, Name}], _, _, _, #env{registered = Registered}, Analysis) ->
  Iface = maps:get(Name, Registered, any),
  {interfacer_type:union([{pid, Iface}, {atom, undefined}]), Analysis};
analyze_bif(whereis, _, _, _, _, _, Analysis) ->
  {interfacer_type:union([{pid, any}, {atom, undefined}]), Analysis};
analyze_bif(register, [{atom, _, Name}, PidExpr], [_, PidType], Anno, _,
    Env = #env{registered = Registered}, Analysis) ->
  Analysis0 =
    case maps:find(Name, Registered) of
      {ok, Iface} ->
        case interfacer_type:sub(PidType, {pid, Iface}) of
          no ->
            ?reportError(?E_BAD__REGISTER, Anno,
              {interfacer_lib:expr_text(PidExpr), Name, interfacer_type:pretty(PidType), interfacer_type:pretty(Iface)},
              Env, Analysis);
          _ ->
            Analysis
        end;
      error ->
        Analysis
    end,
  {{atom, true}, Analysis0};
analyze_bif(send, [Dest, _Msg], [DestType, MsgType], Anno, _, Env, Analysis) ->
  {MsgType, interfacer_send:analyze_send(DestType, MsgType, Dest, Anno, Env, Analysis)};
analyze_bif(send, [Dest, _Msg, _], [DestType, MsgType, _], Anno, _, Env, Analysis) ->
  {{atom, ok}, interfacer_send:analyze_send(DestType, MsgType, Dest, Anno, Env, Analysis)};
analyze_bif(Bif, _, _, _, _, _, Analysis)
  when Bif =:= link; Bif =:= unlink; Bif =:= is_process_alive ->
  {any, Analysis};
analyze_bif(Bif, _, _, _, _, _, Analysis)
  when Bif =:= make_ref; Bif =:= monitor; Bif =:= spawn_request ->
  {reference, Analysis};
analyze_bif(exit, [_], _, _, _, _, Analysis) ->
  % Does not return.
  {none, Analysis};
analyze_bif(Bif, _, _, _, _, _, Analysis)
  when Bif =:= error; Bif =:= throw; Bif =:= halt; Bif =:= raise ->
  % Does not return.
  {none, Analysis};
analyze_bif(element, [{integer, _, N}, _], [_, Type], _, _, _, Analysis) ->
  case interfacer_type:element_type(N, Type) of
    none -> {any, Analysis};
    Elem -> {Elem, Analysis}
  end;
analyze_bif(_, _, _, _, _, _, Analysis) ->
  {any, Analysis}.


%%% ----------------------------------------------------------------------------
%%% Diagnostics.
%%% ----------------------------------------------------------------------------

-doc "The text of a function reference.".
fun_ref_text({Name, Arity}) ->
  io_lib:format("~p/~p", [Name, Arity]).

-doc "The text of patterns, separated by commas.".
pats_text(Pats) ->
  lists:flatten(lists:join(", ", [interfacer_lib:expr_text(Pat) || Pat <- Pats])).


-doc """
Formats `Detail` to human-readable form.

See the error, warning and info types above for the codes.

### Returns
- message as a possibly deep [`io_lib:chars()`](`t:io_lib:chars/0`) list
""".
-spec format_error(Detail :: interfacer_lib:detail()) -> io_lib:chars().
format_error({?E_BAD__REGISTER, {Pid, Name, PidType, Iface}}) ->
  io_lib:format(
    "registers '~s' as '~p', but its interface '~s' does not accept all of '~s'",
    [Pid, Name, PidType, Iface]
  );
format_error({?E_NO__CB_CLAUSE, {Behaviour, Msg, FunRef}}) ->
  io_lib:format(
    "'~p' dispatches '~s' to '~s', but no clause matches it: the server would crash with "
    "function_clause",
    [Behaviour, Msg, fun_ref_text(FunRef)]
  );
format_error({?E_BAD__CB_RESULT, {FunRef, Pats, Result, Behaviour, Expected}}) ->
  io_lib:format(
    "'~s' clause '~s' returns '~s', which '~p' does not accept here: expected '~s'",
    [fun_ref_text(FunRef), Pats, Result, Behaviour, Expected]
  );
format_error({?E_BAD__RESULT, {FunRef, Result, Expected}}) ->
  io_lib:format(
    "'~s' returns '~s', which its spec does not include: expected '~s'",
    [fun_ref_text(FunRef), Result, Expected]
  );
format_error({?W_DEAD__RECV_CLAUSE, {Pat, Iface}}) ->
  io_lib:format(
    "receive clause '~s' matches no message of the process interface '~s'",
    [Pat, Iface]
  );
format_error({?W_DEAD__CB_CLAUSE, {FunRef, Pats, Behaviour, Iface}}) ->
  io_lib:format(
    "'~s' clause '~s' matches no message that '~p' dispatches to it under '~s'",
    [fun_ref_text(FunRef), Pats, Behaviour, Iface]
  );
format_error({?W_BAD__CALLEE_IFACE, {Caller, Callee, CalleeIface, CallerIface}}) ->
  io_lib:format(
    "'~s' calls '~s', declared to run in a process with interface '~s', but runs in a process with "
    "interface '~s', which does not include it",
    [fun_ref_text(Caller), fun_ref_text(Callee), CalleeIface, CallerIface]
  );
format_error({?I_NO__CB_CALL, {FunRef, Iface, Behaviour}}) ->
  io_lib:format(
    "'~s' is never called: '~s' has no messages that '~p' dispatches to it",
    [fun_ref_text(FunRef), Iface, Behaviour]
  );
format_error({?I_NO__FIXPOINT, Passes}) ->
  io_lib:format(
    "parameter types did not settle in ~p passes",
    [Passes]
  );
format_error({?VIA__CALL, {Line, FunRef, {Mod, Detail}}}) ->
  io_lib:format(
    "~s (line ~p, in '~s' called here)",
    [Mod:format_error(Detail), Line, fun_ref_text(FunRef)]
  ).

