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

%%% ----------------------------------------------------------------------------
%%% Interfacer annotations.
%%% ----------------------------------------------------------------------------

%%%   pid_of(I)                          a reference to a process with interface I
%%%   -interface(T).                     module level: processes running this
%%%                                      callback module have interface T
%%%   -interface([T1, T2]).              the same, for a callback module of two
%%%                                      kinds of server: T1 or T2
%%%   -interface([{F, T}]).              processes running F, any arity
%%%   -interface([{F, A, T}]).           processes running F/A only
%%%   -registered_interface([{N, T}]).   the process registered as N
%%%
%%% and, in a behaviour that hands messages to callbacks, such as
%%% mini_gen_server:
%%%
%%%   -dispatch([{Tag, Callback, Arity, Positions}]).
%%%                                      a message tagged Tag goes to Callback,
%%%                                      whose argument K is element
%%%                                      lists:nth(K, Positions) of the message
%%%
%%% T names a 0-arity type declared in the same module. The attributes go
%%% before the first function.

-ifndef(INTERFACER_HRL).
-define(INTERFACER_HRL, true).

%% A reference to a process with interface I.
-type pid_of(_I) :: pid().

-endif.
