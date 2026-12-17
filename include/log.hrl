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
%%% Client configuration macros.
%%% ----------------------------------------------------------------------------

%% Logging is compiled in when the macro log is defined, e.g. with -Dlog.

%% -----------------------------------------------------------------------------
%% The macro log_level controls the logging level, from 1 to 5. A log statement
%% is output if its level is greater or equal to log_level:
%% 1 = TRACE
%% 2 = DEBUG
%% 3 = INFO
%% 4 = WARN
%% 5 = ERROR
%% -----------------------------------------------------------------------------
-ifndef(log_level).
-define(log_level, 1).
-endif.


%%% ----------------------------------------------------------------------------
%%% Logging macros.
%%% ----------------------------------------------------------------------------

-ifdef(log).

-define(on_true(Cond, Term), case Cond of true -> Term; _ -> ok end).

%% Logging macros expanded to log output when the log macro is defined.
-define(TRACE(Fmt, Params), interfacer_log:write(1, ?log_level, ?MODULE, ?LINE, Fmt, Params)).
-define(DEBUG(Fmt, Params), interfacer_log:write(2, ?log_level, ?MODULE, ?LINE, Fmt, Params)).
-define(INFO(Fmt, Params), interfacer_log:write(3, ?log_level, ?MODULE, ?LINE, Fmt, Params)).
-define(WARN(Fmt, Params), interfacer_log:write(4, ?log_level, ?MODULE, ?LINE, Fmt, Params)).
-define(ERROR(Fmt, Params), interfacer_log:write(5, ?log_level, ?MODULE, ?LINE, Fmt, Params)).
-define(TRACE(Msg), ?TRACE(Msg, [])).
-define(DEBUG(Msg), ?DEBUG(Msg, [])).
-define(INFO(Msg), ?INFO(Msg, [])).
-define(WARN(Msg), ?WARN(Msg, [])).
-define(ERROR(Msg), ?ERROR(Msg, [])).
-define(TRACE(Fmt, Params, Cond), ?on_true(Cond, ?TRACE(Fmt, Params))).
-define(DEBUG(Fmt, Params, Cond), ?on_true(Cond, ?DEBUG(Fmt, Params))).
-define(INFO(Fmt, Params, Cond), ?on_true(Cond, ?INFO(Fmt, Params))).
-define(WARN(Fmt, Params, Cond), ?on_true(Cond, ?WARN(Fmt, Params))).
-define(ERROR(Fmt, Params, Cond), ?on_true(Cond, ?ERROR(Fmt, Params))).

-else.

-define(TRACE(Fmt, Params, Cond), ok).
-define(DEBUG(Fmt, Params, Cond), ok).
-define(INFO(Fmt, Params, Cond), ok).
-define(WARN(Fmt, Params, Cond), ok).
-define(ERROR(Fmt, Params, Cond), ok).
-define(TRACE(Fmt, Params), ok).
-define(DEBUG(Fmt, Params), ok).
-define(INFO(Fmt, Params), ok).
-define(WARN(Fmt, Params), ok).
-define(ERROR(Fmt, Params), ok).
-define(TRACE(Fmt), ok).
-define(DEBUG(Fmt), ok).
-define(INFO(Fmt), ok).
-define(WARN(Fmt), ok).
-define(ERROR(Fmt), ok).

-endif.
