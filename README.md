# interfacer - Erlang process interface checker

`mini_gen_server`, a gen_server with calls and casts only, and the examples, annotated with process interfaces.

## Setting up

Needs Erlang/OTP 28 or later. `make test` runs the tests. The commands at the end of each example run from the repo root after `make`; the Dialyzer ones use the PLT (persistent lookup table) that `make plt` builds. `make plt` writes it to `_build/interfacer.plt` and takes about a minute; `make clean` keeps it, `make distclean` removes it.

## The source tree

```
include/interfacer.hrl       pid_of/1
src/mini_gen_server.erl      gen_server with calls and casts only
src/examples/otp/            init and beam_lib annotated; upstream/ has the originals
src/examples/<name>/         paterl examples, each with otp/ and plain/ variants:
                             count, fib, id_server, kfork, master_worker, ping_pong
test/                        mini_gen_server_tests
test/data/                   counter, which it runs
.elp.toml                    the ELP project, for eqWAlizer on the examples
LICENSE.md                   Apache 2.0
```

## Annotations

`include/interfacer.hrl` defines `pid_of/1` as an alias of `pid()`.

| Annotation | Meaning |
|---|---|
| `pid_of(I)` | a pid of a process with interface I |
| `-interface(T).` | the processes running this callback module have interface T |
| `-interface([T1, T2]).` | the same, for a callback module of two kinds of server: T1 or T2 |
| `-interface([{F, T}, {G, A, T2}]).` | the processes running F, of any arity, have interface T; those running G/A have T2 |
| `-registered_interface([{Name, T}]).` | the process registered as Name has interface T; needed to check sends to Name |
| `-dispatch([{Tag, Callback, Arity, Positions}]).` | in a behaviour: a message tagged Tag goes to Callback, whose argument K is element `lists:nth(K, Positions)` of the message; needed to check callback modules against their interface |

T names a 0-arity type of the same module. The attributes go before the first function.

## Structural server interfaces

A `mini_gen_server` pid is a `pid_of(I)`, just like a pid of a plain Erlang
process. A process with a handwritten `receive` has the same type as a
`mini_gen_server` if it accepts the same message shapes and replies as promised.
For example, a plain process that accepts `{get, From}` and a
`mini_gen_server` that accepts `{call, From, get}` can offer the same `get`
operation, however their interfaces and messages differ.

The aliases exported by `mini_gen_server` expand to ordinary Erlang
message types. `ReplyMessage` is the whole message sent to the
client. For calls made through `mini_gen_server:call/2`, it is
`{reply, Payload}`, for example `{reply, integer()}`.

```erlang
-type call_in(Request, ReplyMessage) :: {call, pid_of(ReplyMessage), Request}.
-type cast_in(Cast) :: {cast, Cast}.
-type info_in(Info) :: Info.
-type from(Payload) :: pid_of({reply, Payload}).

-type gen_server_in(Request, Payload, Cast) ::
    call_in(Request, {reply, Payload}) | cast_in(Cast).
-type gen_server_in(Request, ReplyMessage, Cast, Info) ::
    call_in(Request, ReplyMessage) | cast_in(Cast) | info_in(Info).
-type gen_server_pid(Request, Payload, Cast) ::
    pid_of(gen_server_in(Request, Payload, Cast)).
-type gen_server_pid(Request, ReplyMessage, Cast, Info) ::
    pid_of(gen_server_in(Request, ReplyMessage, Cast, Info)).
```

The three-argument aliases take the reply payload; the four-argument ones
take the whole reply message, and the messages the server receives as they
are. `from(Payload)` is the `From` of `handle_call/3`.

`info_in(tick)` is just `tick`: a direct send does not wrap it in an
`{info, ...}` tuple. This alias describes a message shape;
`mini_gen_server` still dispatches only calls and casts. Ordinary OTP
`gen_server` can pass raw messages such as `tick` to `handle_info/2`;
its calls are `{'$gen_call', From, Request}`.

For a server whose requests have different replies, list each call
separately and put the union inside `pid_of/1`. For a counter's callback
module:

```erlang
-interface(counter_in).

-type counter_in() ::
    mini_gen_server:call_in(value, {reply, integer()})
  | mini_gen_server:call_in(stop, {reply, ok})
  | mini_gen_server:cast_in({add, integer()} | reset).

-type counter() :: pid_of(counter_in()).
```

This is one `mini_gen_server` that accepts both calls and both casts.
`mini_gen_server:call(C, value)` returns `integer()`, and
`mini_gen_server:call(C, stop)` returns `ok`. The Erlang behaviour
callback allows any payload in a reply tuple. Interfacer uses the
interface to check the specific reply expected for each request.

---

# Examples and tests

`src/examples/otp/upstream/` holds the OTP sources at commit 02e2493 on master. `src/examples/otp/init_example.erl` and `src/examples/otp/beam_lib_example.erl` are those modules renamed and annotated; `make diff` shows the changes.

## init

Four processes, each with an interface: the init process, registered as init; the boot process, spawned by do_boot/2; the on_load handler, registered as init__boot__on_load_handler; and the shutdown timer, which accepts nothing. init_reply_in() is the interface of the processes that call init's API.

A request is `{From, Request}`, answered with `{init, Reply}`:

```erlang
-type init_call(Request, Reply) :: {pid_of({init, Reply}), Request}.
```

One spec changes: boot_loop/2, `pid()` --> `pid_of(boot_in())`.

After boot, init answers `{ensure_loaded, _}` with `not_allowed`, which the spec of `init:ensure_loaded/1` omits.

## beam_lib

The crypto key server, moved from gen_server to mini_gen_server: `gen_server:` --> `mini_gen_server:` in the calls, the From in handle_call's spec, and `{_,_} = From` --> `From` in one clause head.

Three requests and no casts:

```erlang
-type crypto_server_in() ::
        mini_gen_server:gen_server_in({get_crypto_key, key_query()}, string() | error, none())
      | mini_gen_server:gen_server_in({crypto_key_fun, crypto_fun()}, ok | {error, term()}, none())
      | mini_gen_server:gen_server_in(clear_crypto_key_fun, undefined | {ok, term()}, none()).
```

## Tests

- `mini_gen_server_tests`: mini_gen_server at run time.
