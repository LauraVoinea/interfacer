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
-module(interfacer_send).
-moduledoc """
Checks the message of a send against the interface of its target: C4 of
`Checks.md`.
""".
-author("laura").

%%% Includes.
-include("interfacer_lib.hrl").
-include("interfacer_check.hrl").

%%% Public API.
-export([analyze_send/6, to_pid/2, to_pid_type/2, describe_target/1, format_error/1]).


%%% ----------------------------------------------------------------------------
%%% Macro definitions.
%%% ----------------------------------------------------------------------------

%%% Error types.

%% Message not in the target's interface.
-define(E_BAD__MSG, e_bad__msg).

%%% Info types.

%% Send that could not be fully checked.
-define(I_IMP__MSG, i_imp__msg).

%% Send to a pid of unknown interface.
-define(I_UNK__PID, i_unk__pid).

%% Send to a registered name with no declared interface.
-define(I_UNK__NAME, i_unk__name).

%% Send to a target of unknown type.
-define(I_UNK__TARGET, i_unk__target).


%%% ----------------------------------------------------------------------------
%%% Sends.
%%% ----------------------------------------------------------------------------

-doc "Analyzes a send to each kind of target the destination can be.".
analyze_send(DestType, MsgType, Dest, Anno, Env, Analysis) ->
  lists:foldl(
    fun(Target, Analysis0) -> analyze_send_to(Target, MsgType, Dest, Anno, Env, Analysis0) end,
    Analysis, interfacer_type:alts(DestType)
  ).

-doc "Checks the message of a send against the interface of its target.".
analyze_send_to(Target, MsgType, Dest, Anno, Env, Analysis) ->
  Desc = describe_target(Dest),
  case to_pid(Target, Env) of
    {pid, any} ->
      ?reportInfo(?I_UNK__PID, Anno, Desc, Env, Analysis);
    {pid, Iface} ->
      case interfacer_type:sub(MsgType, Iface) of
        yes ->
          Analysis;
        imprecise ->
          ?reportInfo(?I_IMP__MSG, Anno,
            {Desc, interfacer_type:pretty(interfacer_type:union(interfacer_type:parts(MsgType, Iface, imprecise))),
              interfacer_type:pretty(Iface)}, Env, Analysis);
        no ->
          lists:foldl(
            fun(Bad, Analysis0) ->
              ?reportError(?E_BAD__MSG, Anno,
                {kind(Bad, Iface), interfacer_type:pretty(Bad), Desc, interfacer_type:pretty(Iface),
                  pid_hint(Bad, Iface)}, Env, Analysis0)
            end,
            Analysis, interfacer_type:parts(MsgType, Iface, no)
          )
      end;
    {atom, undefined} ->
      Analysis;
    {atom, Name} ->
      ?reportInfo(?I_UNK__NAME, Anno, Name, Env, Analysis);
    _ ->
      ?reportInfo(?I_UNK__TARGET, Anno, Desc, Env, Analysis)
  end.

-doc """
For a message carrying a pid that accepts too little: what that pid must also
accept, as when a caller passes `self()` but the server may answer with more
than the caller receives.
""".
pid_hint(Msg, Iface) ->
  Elems =
    case interfacer_type:unfold(Msg) of
      {tuple, Elems0} -> Elems0;
      _ -> []
    end,
  Missing = [interfacer_type:union(interfacer_type:parts(Required, Accepted, no))
    || Alt <- interfacer_type:expand(Iface), tag(Alt) =:= tag(Msg), arity(Alt) =:= length(Elems),
    interfacer_type:overlap(Msg, Alt),
    {tuple, AltElems} <- [interfacer_type:unfold(Alt)],
    {Elem, AltElem} <- lists:zip(Elems, AltElems),
    {pid, Accepted} <- [interfacer_type:unfold(Elem)],
    {pid, Required} <- [interfacer_type:unfold(AltElem)],
    interfacer_type:sub({pid, Accepted}, {pid, Required}) =:= no],
  case Missing of
    [Type | _] -> interfacer_type:pretty(Type);
    [] -> none
  end.

-doc "Whether the message is wrong in its tag, a leading atom, or only in its payload.".
kind(Msg, Iface) ->
  case tag(Msg) of
    error ->
      "message";
    Tag ->
      case [Alt || Alt <- interfacer_type:expand(Iface), tag(Alt) =:= Tag, arity(Alt) =:= arity(Msg)] of
        [] -> "tag";
        _ -> "payload"
      end
  end.

-doc "The tag of a message: its leading atom.".
tag(Type) ->
  case interfacer_type:unfold(Type) of
    {tuple, [Elem | _]} ->
      case interfacer_type:unname(Elem) of
        {atom, Atom} -> {ok, Atom};
        _ -> error
      end;
    {atom, Atom} ->
      {ok, Atom};
    _ ->
      error
  end.

-doc "The arity of a message: the size of its tuple.".
arity(Type) ->
  case interfacer_type:unfold(Type) of
    {tuple, Elems} -> length(Elems);
    _ -> 0
  end.

-doc "How a send target is shown in diagnostics.".
describe_target({var, _, Var}) -> atom_to_list(Var);
describe_target({atom, _, Name}) -> atom_to_list(Name);
describe_target({call, _, {atom, _, self}, []}) -> "self()";
describe_target(Expr) -> interfacer_lib:expr_text(Expr).


%%% ----------------------------------------------------------------------------
%%% Registered names.
%%% ----------------------------------------------------------------------------

-doc "Registered names stand for the process registered under them.".
to_pid({atom, Name}, #env{registered = Registered}) ->
  case maps:find(Name, Registered) of
    {ok, Iface} -> {pid, Iface};
    error -> {atom, Name}
  end;
to_pid(Type, _) ->
  interfacer_type:unfold(Type).

-doc "The type with registered names replaced by the pids of their processes.".
to_pid_type(Type, Env) ->
  interfacer_type:union([to_pid(Alt, Env) || Alt <- interfacer_type:alts(Type)]).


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
format_error({?E_BAD__MSG, {Kind, Msg, Target, Iface, Hint}}) ->
  io_lib:format(
    "~s mismatch: '~s' is sent to '~s', whose interface '~s' does not accept it~s",
    [Kind, Msg, Target, Iface,
      case Hint of
        none -> "";
        _ -> io_lib:format(": the pid in it must also accept '~s'", [Hint])
      end]
  );
format_error({?I_IMP__MSG, {Target, Msg, Iface}}) ->
  io_lib:format(
    "could not fully check the send to '~s': '~s' against '~s'",
    [Target, Msg, Iface]
  );
format_error({?I_UNK__PID, Target}) ->
  io_lib:format(
    "cannot check the send to '~s': it refers to a process with no known interface",
    [Target]
  );
format_error({?I_UNK__NAME, Name}) ->
  io_lib:format(
    "cannot check the send to the registered name '~p': it has no declared interface",
    [Name]
  );
format_error({?I_UNK__TARGET, Target}) ->
  io_lib:format(
    "cannot check the send to '~s': its type is unknown",
    [Target]
  ).
