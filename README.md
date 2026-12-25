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
| Works | the language, its compiler and a reference evaluator; memory management; reading and building binary data; applications of several processes that send each other messages and wait for answers, with timers and deadlines |
| In progress | access to devices: pins, serial lines, I2C; faster execution |
| Not started | embedding in C firmware, sleep, restarting failed processes, Zephyr, a release |

To see an LED blink on a board, start at [Blink an LED](docs/first-blink.md).

Programs run on macOS, Linux and FreeBSD, on QEMU's `mps3-an547` machine, and
on three boards: Alif's Ensemble DevKit (Cortex-M55), Nordic's nRF54L15-PDK
(Cortex-M33) and Adafruit's KB2040 (RP2040, Cortex-M0+), which is not tuned for
speed.

## Features

- **Types without annotations.** Algebraic data, pattern matching, modules and
  type inference from Standard ML, with integers of fixed sizes. There is no
  null, and a signed overflow is a fault, never a wrong number.
- **Isolated processes.** Each has its own heap, which no other process can
  reach, so a fault in one cannot damage another.
- **Fair scheduling.** Every step costs fuel, so no application can keep the
  processor to itself.
- **Bounded memory.** An application's image states all its memory, and all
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

A project file, `app.toml`, names the processes, as
[this one](runtime/test/apps/ping_pong.toml) does. What it leaves out, the
memory of a process for example, `smlmc` fills in: an empty file is an
application of one process, `main`. The option `--listing FILE` writes down every
figure, ready to copy and change. Then `smlmc build app.toml
counter.sml counter.img` compiles the application, and `smlm counter.img`
runs it.

## Regions

Most programs need memory for a moment only: a buffer, a table, a list on the
way to a result. A region holds such data and frees all of it at once when it
ends. This function counts the different characters of a text, and marks in a
table those it has seen:

```sml
(* How many different characters does a text have? *)
fun different (text : string) : int =
  region scratch limit 2048 in
    let
      val seen = Array.newIn (scratch, 256, false)
      fun count (i, found) =
        if i = String.size text then found
        else
          let val c = Char.ord (String.sub (text, i)) in
            if Array.sub (seen, c) then count (i + 1, found)
            else (Array.update (seen, c, true); count (i + 1, found + 1))
          end
    in
      count (0, 0)
    end
  end
```

`region scratch limit 2048 in ... end` opens a region named `scratch` that may
grow to 2048 bytes. `Array.newIn (scratch, ...)` puts the table there. At the
`end` the table is gone, and only the count is left.

- **Freeing costs next to nothing.** Nothing is searched or collected, however
  much the region holds.
- **Nothing can be used after it is freed.** A function that returned the table
  itself would not compile:

  ```
  the result of this region block, the value at 3:5, borrows from the block's own
  region; copy that value to the heap, or to a region that encloses the block,
  before the block ends
  ```

- **The limit is checked.** Outgrowing it is a fault of that process alone. The
  project file can say how much memory a process has for its regions.
- **Regions are optional.** What is built without one lives on the process's
  heap, and a garbage collector frees it.

## Devices

This section shows the accepted design. Devices are not built
yet, so the program does not compile today.

A process is given its devices when it starts. This one asks a temperature
sensor on an I2C bus for a reading every second, and sends it to a process
called `display`:

```sml
datatype reading = Celsius of i16 | NoReading

(* The question is one byte, a zero; the answer is a 16-bit number. *)
fun question out = Buffer.buildInto (out, <<0:u8>>)
fun number (answer : bytes) =
  case answer of <<n:i16be>> => SOME n | _ => NONE

fun measure sensor : unit =
  (I2c.exchange (sensor, 2, question);                (* ask for two bytes *)
   Process.sleep (Time.fromSeconds 1);                (* wait *)
   case I2c.answer (sensor, number) of                (* look at the answer *)
     Ok (SOME n) => Service.send (Services.display, Celsius n)
   | _ => Service.send (Services.display, NoReading);
   measure sensor)                                    (* and again *)

fun thermometer ({sensor : I2c.device}, _ : unit Process.mailbox) = measure sensor
```

- **Talking to a device never blocks.** `exchange` starts the work and returns
  at once; the answer is there to be looked at later. `sleep` lets a second pass
  for this process alone; the others go on.
- **A sensor that is broken or missing** gives `NoReading`, and the program
  goes on asking.
- **Bytes have a layout.** `<<n:i16be>>` matches an answer of exactly two bytes
  and reads them as a signed number, high byte first.
- **The program names no board.** The board's description says which pins and
  which bus stand behind `sensor`.

## Documents

- [docs/design/](docs/design/README.md): the design, the one normative document, one file per section.
- [docs/first-blink.md](docs/first-blink.md): from a board in its box to a
  blinking LED, for somebody new to all this.
- [docs/language/](docs/language): notes for programmers: how to write a process
  that [waits in several steps](docs/language/waiting.md),
  [regions and locality](docs/language/locality.md),
  [reading a voltage](docs/language/analog.md),
  [being told by a device](docs/language/watching.md), and
  [what a pin does when the app ends](docs/language/devices.md).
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
