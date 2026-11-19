%%%-------------------------------------------------------------------
%%% ENCODED form: see include/interfacer.hrl. pid(I) is written pid_of(I).
%%% This module declares no interface, so nothing is hoisted to the top.
%%%
%%% Ported from paterl's new-use branch, src/examples/interfacer/encoded/master_worker_roles_otp_encoded.erl:
%%% gen_server replaced by mini_gen_server.
%%%
%%% One-module-per-participant OTP Interfacer version of master_worker.
%%%
%%% Master-worker set-up. This module is the launcher and client; the master,
%%% pool and worker are separate mini_gen_server callback modules, and
%%% the message types they share are declared in
%%% master_worker_msgs_otp_encoded.
%%%
%%% Why one module per participant: In master_worker_otp_encoded a single callback
%%% module implements all three participants, so start_master/0 and start_pool/0
%%% both call mini_gen_server:start_link(?MODULE, ...) while claiming
%%% different return types. Only the init argument distinguishes them, which
%%% no checker can see, so those endpoint types are asserted rather than
%%% checked. Splitting the participants makes each start_link/0 return exactly one
%%% kind of process, so the declared endpoint type is established by
%%% construction.
%%%
%%% All communication uses mini_gen_server:call/2. Replies are ordinary
%%% return values, so no participant needs a client-side interface.
%%%-------------------------------------------------------------------
-module(master_worker_roles_otp_encoded).

-include("interfacer.hrl").
-import(io, [format/2]).

-export([client/2, main/0]).

%% @doc Client issuing one numerical task to the master.
-spec client(integer(), pid_of(master_worker_master_otp_encoded:master_in())) -> ok.
client(N, Master) ->
  {result, Result} = mini_gen_server:call(Master, {task, N}),
  format("Result from master: ~b.~n", [Result]).

%% @doc Launcher.
-spec main() -> ok.
main() ->
  {ok, Master} = master_worker_master_otp_encoded:start_link(),
  client(5, Master).

%% Run:
%%   erlc -I include -pa ebin -o ebin src/examples/master_worker/otp/*.erl
%%   erl -pa ebin -noshell -eval 'master_worker_roles_otp_encoded:main(), timer:sleep(500), init:stop().'
%% Dialyzer:
%%   dialyzer --src --plt _build/interfacer.plt -I include src/mini_gen_server.erl src/examples/master_worker/otp/*.erl
%% etylizer:
%%   etylizer -P _build/etylizer -I include -I src src/examples/master_worker/otp/master_worker_roles_otp_encoded.erl
%% eqWAlizer:
%%   elp eqwalize master_worker_roles_otp_encoded
