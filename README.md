# SMLMicro

SMLMicro is a small, statically typed language for microcontrollers, in the
Standard ML family. Programs are compiled on a workstation to compact
bytecode, checked by a verifier, and run by an interpreter written in C23.
One runtime runs many applications side by side, and each application is a
set of isolated processes that send each other messages, as in Erlang.

## Status

Under construction, with nothing released yet. The language, the image format
and the interfaces still change without notice.

| | |
|---|---|
| Works | the language, its compiler and a reference evaluator; memory management; reading and building binary data; applications of several processes that send each other messages |
| In progress | timers and deadlines; faster execution |
| Designed, not built | access to devices: pins, serial lines, I2C |
| Not started | embedding in C firmware, sleep, restarting failed processes, Zephyr, a release |

Programs run on macOS, Linux and FreeBSD, on QEMU's `mps3-an547` machine, and
on two boards: Alif's Ensemble DevKit (Cortex-M55) and Nordic's nRF54L15-PDK
(Cortex-M33). A port to the RP2040 is on hold.

## Features

- **Types without annotations.** Algebraic data, pattern matching, modules and
  type inference from Standard ML, with integers of fixed sizes. There is no
  null, and a signed overflow is a fault, never a wrong number.
- **Isolated processes.** Each has its own heap, which no other process can
  reach, so a fault in one cannot damage another.
- **Fair scheduling.** Every step costs fuel, so no application can keep the
  processor to itself.
- **Bounded memory.** An application states its memory in a manifest, and all
  of it is reserved when it loads. Regions free memory without a collection,
  and the compiler checks that no reference outlives its region.
- **Binary data by pattern.** Wire formats are matched and built directly:

  ```sml
  (* A frame: a marker, a kind, a length, and that many bytes of data. *)
  fun decode (frame : bytes) =
    case frame of
      <<0xA5:u8, kind:u8, n:u16, data:bytes(n), _:bytes>> => kind + total (data, 0w0)
    | _ => 0w0

  and total (data : bytes, sum) =
    case data of
      <<x:u8, rest:bytes>> => total (rest, sum + x)
    | _ => sum
  ```

- **Checked images.** A verifier checks every image when it is built and again
  when it is loaded, so the runtime trusts no compiler.

## Processes and messages

A process is a small program of its own, with its own memory. Processes share
nothing: they work together by sending each other messages. This one keeps a
running total:

```sml
(* A message says "add this number", or "send the total to this process". *)
datatype message = Add of int | Get of int Process.pid

fun count (total, inbox : message Process.mailbox) : unit =
  case Process.receive inbox of
    Add n => count (total + n, inbox)
  | Get asker => (Process.send (asker, total); count (total, inbox))

fun counter ((), inbox) = count (0, inbox)
```

`receive` waits for the next message, and `case` picks the line that fits it.
Then `count` calls itself with the new total and waits again. That is a loop:
nothing piles up, and no variable ever changes.

Another process uses the counter by its name:

```sml
fun visitor ((), inbox : int Process.mailbox) =
  (Service.send (Services.counter, Add 2);
   Service.send (Services.counter, Add 3);
   Service.send (Services.counter, Get (Process.self inbox));
   if Process.receive inbox = 5 then () else General.unreachable ())
```

- **Messages have types.** Sending the counter anything but an `Add` or a
  `Get` does not compile.
- **Messages are copied,** so no process can change another's data.
- **Sending never waits.** `send` returns at once, and its result says whether
  the message was taken: the other mailbox may be full, for example.
- **Waiting is free.** A process that waits for a message uses no fuel.

A manifest, `app.toml`, names the processes and states the memory of each, as
[this one](runtime/test/apps/ping_pong.toml) does. Then `smlmc build app.toml
counter.sml counter.img` compiles the application, and `smlm counter.img`
runs it.

## Devices

This section shows the accepted design. Devices are not built
yet, so the program does not compile today.

A process receives its devices when it starts, as a record. No device
operation makes the program wait: it starts the work, and a message says when
the answer is there. This program reads a temperature sensor every second over
I2C and sends each reading over a serial line:

```sml
datatype message = Answered

(* We ask for register 0; the sensor answers with a 16-bit number. *)
fun question out = Buffer.buildInto (out, <<0:u8>>)
fun temperature (answer : bytes) =
  case answer of <<t:i16be>> => SOME t | _ => NONE

fun main ({sensor : I2c.device, line : Stream.writer}, inbox) =
  let
    (* Waits until the sensor has answered. *)
    fun answer () =
      (Process.receive inbox;
       case I2c.answer (sensor, temperature) of
         Err I2c.Empty => answer ()            (* not yet: wait again *)
       | result => result)

    fun reading () =
      let
        val* () = I2c.exchange (sensor, 2, question)
      in
        answer ()
      end

    (* One report: a start byte, a status (0 is good) and the reading. *)
    fun report (status, t) =
      ignore (Stream.send (line, fn out =>
        Buffer.buildInto (out, <<0xA5:u8, status:u8, t:i16be>>)))

    fun pause () =
      Process.receiveUntil (inbox, Time.deadline (Time.fromSeconds 1),
                            fn Answered => NONE)

    fun run () : unit =
      (case reading () of
         Ok (SOME t) => report (0, t)
       | Err I2c.Timeout => report (1, 0)
       | _ => report (2, 0);
       pause ();
       run ())
  in
    I2c.watch (sensor, inbox, Answered);
    run ()
  end
```

- **Steps that can fail** follow `val*`: where the exchange cannot start, its
  error is at once the result of `reading`.
- **Bytes have a layout.** `<<t:i16be>>` reads a signed 16-bit number, high
  byte first, and matches only an answer of exactly two bytes.
- **A sensor that stops answering** ends in `Timeout`, which is an answer too,
  so `answer` never waits forever, and the program goes on.
- **The program names no board.** The board's description says which pins and
  which bus stand behind `sensor` and `line`.

## Documents

- [docs/design/](docs/design/README.md): the design, the one normative document, one file per section.
- [docs/implementation-plan.md](docs/implementation-plan.md): milestones,
  work items, design gates and the working method.
- [spec/](spec/README.md): formal specifications in Strata, and TLA+ models
  in `spec/tla/`.
- [docs/track/](docs/track): open work outside the plan; `tools/track`
  prints its summary.
- [CLAUDE.md](CLAUDE.md): the working agreement for every change.

## Building and checking

A build from a checkout needs clang 20 or later, CMake, Ninja, OCaml 5 with
dune, and Ruby 3.2 or later. The protocol models also need a JVM and the
TLA+ tools (`TLA_TOOLS_JAR` names the jar). Build output goes outside the
source tree, to `../microml-build` unless `BUILD=` says otherwise. The
runtime and compiler builds each generate their instruction and image
tables from `spec/` with Ruby (`RUBY=` names another interpreter).

The compiler builds with dune and the OCaml packages of an opam switch
(Menhir, Alcotest, QCheck). Load the switch's environment before running
`make` with `eval $(opam env)`, or pass the command:
`make check C=compiler DUNE='opam exec -- dune'`.

```sh
make help                 # the targets
make check C=compiler     # the compiler's build and tests
make check C=runtime      # the C runtime, plain and with sanitizers
make check C=spec/isa     # one component, specification or model
make spec                 # every specification and model
make gate                 # every suite, once before each commit
```

## License

BSD 2-Clause; see [LICENSE](LICENSE).
