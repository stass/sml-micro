# SMLMicro

SMLMicro is a small, statically typed language for microcontrollers, in the
Standard ML family. Programs are compiled on a workstation to compact
bytecode, checked by a verifier, and run by an interpreter written in C23.
One runtime runs many applications side by side, and each application is a
set of isolated processes that send each other messages, as in Erlang.

## Status

Under construction, with nothing released yet. The language, the image format
and the interfaces still change without notice.

What works today:

- the language, its compiler and a reference evaluator;
- memory management, and reading and building binary data;
- applications of several processes that send each other messages and wait for
  answers, with timers and deadlines;
- `Process.sleep`, which pauses one process while the others go on;
- starting a process again after it stopped at a mistake.

| Where | What works there |
|---|---|
| macOS, Linux, FreeBSD | `smlm` runs programs; a pin is only simulated |
| QEMU `mps3-an547` | the tests; no devices |
| Adafruit KB2040 (RP2040, Cortex-M0+) | your own programs, loaded over USB with `smlm run`; input and output pins, the color LED, PWM, analog inputs |
| Raspberry Pi Pico (RP2040) | built like the KB2040's firmware, without the color LED; not tried on a Pico |
| Nordic nRF54L15-PDK (Cortex-M33) | input and output pins, its four buttons among them, in test firmware only |
| the same board under Zephyr | test firmware only; input and output pins, its four buttons among them, and two LEDs as PWM; the runtime runs beside a Bluetooth radio that advertises |
| Alif Ensemble DevKit (Cortex-M55) | input and output pins, in test firmware only |

What is not there yet:

- a release or a download: you build `smlm` and the firmware from this
  repository;
- serial lines, I2C and SPI on any board;
- printing, files, storage and networks for programs;
- a command that loads your own program onto the Nordic or the Alif board;
- Bluetooth for programs: under Zephyr the radio advertises and accepts no
  connection, and a program has no way to use it;
- low-power sleep modes;
- starting a whole application again after a mistake;
- a ready way to embed the runtime in a C program: the header
  [`smlmicro.h`](runtime/include/smlmicro.h) exists, but there is no example
  or package.

To see an LED blink on a board, start at [Blink an LED](docs/first-blink.md).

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

A project file, `app.toml`, names the processes. For the two above it is:

```toml
[[process]]
entry = "counter"

[[process]]
entry = "visitor"
```

What the file leaves out, the memory of a process for example, `smlmc` fills in:
an empty file is an application of one process, `main`. The option
`--listing FILE` writes down every figure, ready to copy and change. With both
pieces of the program in `counter.sml`, `smlmc build app.toml counter.sml
counter.img` compiles the application, and `smlm counter.img` runs it. It prints
nothing, since a program cannot print yet; a wrong total would stop it with a
message.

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

A process has 1024 bytes for its regions unless the project file says
otherwise, and this table needs more:

```toml
[[process]]
scratch_bytes = 2048
```

- **Freeing costs next to nothing.** Nothing is searched or collected, however
  much the region holds.
- **Nothing can be used after it is freed.** A function that returned the table
  itself would not compile:

  ```
  the result of this region block, the value at 5:18, borrows from the block's own
  region; copy that value to the heap, or to a region that encloses the block,
  before the block ends
  ```

- **The limit is checked.** Outgrowing it is a fault of that process alone.
- **Regions are optional.** What is built without one lives on the process's
  heap, and a garbage collector frees it.

## Devices

A program is handed its devices when it starts. This one blinks an LED:

```sml
(* On, wait, off, wait, and again: a loop is a function that calls itself. *)
fun blink led =
  (Pin.set (led, true);
   Process.sleep (Time.fromMilliseconds 250);
   Pin.set (led, false);
   Process.sleep (Time.fromMilliseconds 250);
   blink led)

fun main ({led : Pin.output}, _) = blink led
```

The program asks for an output pin and calls it `led`. The project file says
which pin of the board that is:

```toml
[devices]
led = "D7"
```

With SMLMicro's firmware on a KB2040 ([how](docs/first-blink.md)):

```sh
smlm new blink    # makes a directory blink with this program and project file
cd blink
smlm run          # builds the program and puts it on the board over USB
smlm stop         # takes it off again
```

The program stays on the board and starts again whenever the board has power.

- **Other devices.** On the KB2040 a project file can also name the color LED
  (`ColorLed.strip`), a pin that makes a PWM wave (`Pwm.output`) and a pin that
  measures a voltage ([`Analog.input`](docs/language/analog.md)).
- **A device can say when it is ready.** With
  [`Process.watch`](docs/language/watching.md) a program gets a message when an
  operation that a busy color LED refused is worth another attempt.
- **A mistake does not end everything.** The project file can ask for a process
  to be started again: in [examples/restart](examples/restart/restart.sml) an
  LED keeps blinking while another process fails over and over.
- **More to try.** [examples/candle](examples/candle/candle.sml) turns the
  KB2040's color LED into a candle.

## Documents

- [docs/design/](docs/design/README.md): the design, the one normative document, one file per section.
- [docs/first-blink.md](docs/first-blink.md): from a board in its box to a
  blinking LED, for somebody new to all this.
- [docs/language/](docs/language): notes for programmers: how to write a process
  that [waits in several steps](docs/language/waiting.md),
  [regions and locality](docs/language/locality.md),
  [reading a button](docs/language/buttons.md),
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
