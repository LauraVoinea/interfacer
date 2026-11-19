%%%-------------------------------------------------------------------
%%% ENCODED form: see include/interfacer.hrl. This module needs no encoding and
%%% does not include the header: it declares no interface and holds no
%%% pid-valued type.
%%%
%%% From paterl's new-use branch, src/examples/interfacer/encoded/master_worker_msgs_otp_encoded.erl.
%%%
%%% Shared message types for the one-module-per-participant OTP master_worker
%%% example.
%%%
%%% The three participant modules exchange the same four messages. They are declared
%%% once here and referred to remotely, as
%%% master_worker_msgs_otp_encoded:result().
%%% Interfacer loads this module's type table to check a payload against a
%%% type named in another module.
%%%-------------------------------------------------------------------
-module(master_worker_msgs_otp_encoded).

-export_type([task/0, run/0, work/0, result/0]).

-type task()   :: {task, integer()}.
-type run()    :: {run, integer()}.
-type work()   :: {work, integer()}.
-type result() :: {result, integer()}.

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/master_worker/otp/*.erl
%%   erl -pa ebin -noshell -eval 'master_worker_roles_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/master_worker/otp/*.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/master_worker/otp/master_worker_msgs_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize master_worker_msgs_otp_encoded
