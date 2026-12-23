# 13 Devices

## Decisions every reader needs

- **A device belongs to one process, from the load of its app to the end of the engine.** A program does not open, close, look up or pass on a device: a process is handed its devices at its start, as it is handed its mailbox, in a record whose type says what it needs, and policy says which device of the board each field gets.
- **Every operation returns at once.** A long operation is two: one starts it, one takes its outcome. The receive loop of section 12 stays the only way to wait.
- **A device tells the program by a message the program chose.** The message carries nothing and is a hint: what counts is the device's answer to the operation that follows. Input that comes too fast piles up in the driver, never in the mailbox.
- **Bytes cross only in memory the driver lends**, for one callback, to read or to fill. No address of a program's memory reaches a driver, and a lent span is private to its device, so no scope has a deadline.
- **A holder ends in one transition, the reset of each of its devices**, which discards what the holder left and starts the end policy the board states. The engine starts it on the host's fuel and promises no more than that start.
- **A kind of device is one declaration**, from which the build makes the program's typed structure, the table of C functions a driver fills, and a fake driver.

## Context and requirements

No SMLMicro code runs in an interrupt handler: a driver is native code of the firmware, and a process parses, decides and replies in its turns. Work with a deadline shorter than a board shows for the engine stays native, and the three latencies of the board report (section 16) decide that with numbers. 0.1 has pins, byte streams and I2C on boards, and the console, arguments, calendar time and files on POSIX hosts (section 21). One image runs on any board with devices of the kinds it names, and on a desk with fake ones.

The design rests on a survey of other systems, four designs written out with the same programs, and two reviews (`records:reviews/2026-12-23-devices-prior-art.md@e726bd3`, `records:reviews/2026-12-23-devices-alternatives.md@e726bd3`, `records:reviews/2026-12-23-devices-proposal-1-astra-max.md@e726bd3`, `records:reviews/2026-12-23-devices-proposal-2.md@e726bd3`, `records:reviews/2026-12-23-devices-design-astra-max.md@390170d`). Its riskiest claim, that one holder and one operation at a time let the engine do without transfer records and their identities, is tested by a model before any driver is written ("Verification").

## Overview

### The surface

`Stream`, `I2c` and `Pin`, with their types, functions and errors, are names of this design. This program reads a sensor on I2C each second and reports on a serial line as well as it can: it skips a tick that finds the last reading still out, and drops a report the line has no room for. It keeps no state for the exchange: the device refuses a second one while the first is out, and the first always ends, with its answer or a `Timeout`.

```sml
datatype msg = Tick | Answered

fun registerZero w = Buffer.buildInto (w, <<0:u8>>)

fun celsius (reply : bytes) =
  case reply of <<raw:i16be>> => SOME raw | _ => NONE

fun report (line, code, value) =
  ignore (Stream.send (line, fn w =>
    Buffer.buildInto (w, <<0xA5:u8, code:u8, value:i16be>>)))

fun run (self, thermo, line) : unit =
  ( case Process.receive self of
      Tick =>
        ( case I2c.exchange (thermo, 2, registerZero) of
            Ok () => ()
          | Err I2c.Busy => ()            (* the last reading is still out *)
          | Err _ => report (line, 3, 0) )
    | Answered =>
        ( case I2c.answer (thermo, celsius) of
            Err I2c.Empty => ()           (* a hint with nothing behind it *)
          | Ok (SOME raw) => report (line, 0, raw)
          | Err I2c.Timeout => report (line, 1, 0)
          | Err I2c.NoAnswer => report (line, 2, 0)
          | _ => report (line, 3, 0) )
  ; run (self, thermo, line) )

fun main ({thermo : I2c.device, line : Stream.writer}, self) =
  ( Process.sendEvery (self, Time.fromSeconds 1, Tick)
  ; I2c.watch (thermo, self, Answered)
  ; run (self, thermo, line) )
```

### What a device is

A **kind** is a type of device with its operations: `Pin.output`, `Stream.reader`, `I2c.device`. A **device** is a value of a kind's abstract type. No expression makes one, it is not sendable, and no top-level value holds one, by the rules that keep a mailbox with its process (section 12). A kind is one structure for every board; what a board chose lies behind the value, in C.

A process class that the manifest starts takes `unit` or a record whose fields are all devices. The compiler writes one **need** for each field into the image: the class, the field's name and the identification of its kind, a digest of what a program can tell of the kind, each operation's name, form, types, errors and price, and of nothing else: no comment, no order of declaration, nothing a board states. The manifest says nothing of devices. A class that takes devices starts exactly one process, so each device has one holder.

A device is granted whole: the program may do everything its kind offers. What a board wants granted apart it lists apart, each part a device of its own kind, as a UART is a reader and a writer, so the division is a type.

### Operations and lent bytes

| Form | The program writes | What crosses |
|---|---|---|
| call | `Pin.set (led, true)` | Scalars in; scalars or a status out |
| take | `Stream.take (rx, fn input => ...)` | The driver lends bytes to read while the callback runs, and the callback's value comes back. Where the kind says the take **consumes**, as a stream's does, that value is the count of bytes used, which the driver gets |
| fill | `Stream.send (tx, fn w => ...)` | The driver lends room; the callback writes through a writer (section 7); the driver gets the count |

A call is one step. A take and a fill are scoped calls (below). Each operation has its own closed error type (section 4), with the cases it can return and no others; one that cannot fail belongs to a kind whose reset is always done at once, as a pin's. A fill's callback returns `(unit, 'e) result`, as section 7 fixes, and the operation's error has a case that carries `'e`.

The driver owns every buffer for the life of the firmware, in storage the board build declares, outside the engine's arenas. A take lends only bytes received since the device's last reset. A fill's room is never read and is sent only up to the writer's count, which the VM owns; a driver that must pad a frame pads from storage of its own. So no byte of an earlier holder is seen or sent.

**A callback reserves private storage only**: its device's own span and nothing of the unit behind the device. A program that sits in a callback delays its own device, never a bus. That is why a scope needs no deadline.

### Scoped resources

A lent span exists only inside a **scoped call**: the operation takes a callback, the VM runs it, and the span goes back when the scope closes or its process ends.

The compiler lowers a scoped call to three consecutive instructions, which admission keeps together: one opens the scope, one calls the callback through its closure, one closes the scope. The slots they use follow from the operation's row in the generated table of kinds. Neither allocates, and the callback is `nosuspend` (section 5).

**Opening** decides before it acquires anything. It first tests the process's own state, a free region mark and room for the descriptor, and faults with `RegionLimit` otherwise. Then it asks the driver once. If the driver declines, as it does while the device's span is lent or a start would answer `Busy`, the instruction writes the operation's outcome, acquires nothing, and the process continues after the closing instruction. If the driver lends, the same step opens a region whose mark records the scope and writes the callback's argument.

**The closing instruction is the commit point.** The callback is preempted and resumed like any code (section 9). The closing step reads of its result only what the form gives the driver: the count of a take that consumes, or a fill's disposition, on which the driver gets the writer's count or nothing is sent (section 7, Writers). It faults on a count above the count lent, having changed nothing. Otherwise it tells the driver, leaves the region and writes the outcome. A process ended before that step has abandoned the operation, whatever its callback returned.

**One rule gives every release.** The closing instruction of a scope and the teardown of its process remove the scope's mark, and nothing else does; each tells the driver. Teardown removes marks from the innermost outward, before anything else, and no frame holds a cleanup obligation.

### A long operation

A long operation is two operations with the driver's work between them: `I2c.exchange` starts, `I2c.answer` takes the outcome. A device carries one at a time, as does each file handle (section 21). A stream has none: `Stream.send` is accepted once its bytes are in the writer's room and answers `Busy` while there is none, and a failure of accepted bytes makes the writer unavailable ("Ends").

- **Accepted** is the start answering `Ok`: at a fill's closing step, or at a call's return where a start sends no bytes. From there the operation belongs to the **unit**, the hardware behind the device, which serves its clients in turn, native code on the same hardware among them, so an accepted operation waits for at most one operation of each other client.
- **One outcome.** An accepted operation ends once, with its answer or an error. Where the unit has a timer, `Timeout` is one, made whether or not the hardware ever answers, within the board's bound from acceptance, the wait for the unit included; the delivery of the hint has no bound. It says the outcome is unknown, never that nothing happened, and an operation timed out while it waited never starts. A host's system call has no such timer and may stay out (section 21).
- **Kept.** The outcome stays in the device's private storage until it is taken or its holder ends, and `answer` gives `Empty` while there is none.
- **Quiet.** An operation is quiet when nothing of it can still act: no DMA, no handler in progress, no late confirmation of a cancel, no port thread. Until then the unit starts nothing the old work could touch: not the same device's next operation, nor another device's where the two share state of the unit. A taken `Timeout` makes nothing quiet.

A start answers `Busy`, before any room is lent, until the earlier outcome was taken and the earlier operation is quiet. One operation at a time, with that rule, takes the place of request slots, transfer records and their identities: nothing new starts where something old can still arrive.

### A watch

A device has one watch, a registration of section 12, which `Process.cancel` ends; a second takes the first's slot. A delivery is owed:

- when the watch is installed, so that work that came earlier is not missed;
- when the driver signals, as it does whenever an operation that would have answered `Empty` or `Busy` can answer otherwise: input, a loss, an end, an outcome, room, an operation quiet, a reset done or failed;
- when an operation took something, bytes or the report of a loss, and more can be taken.

An operation that took nothing owes nothing until the driver signals again, so an incomplete frame causes no spinning. A signal during a callback is kept, and owed deliveries merge into one marker. A delivery proves nothing: the operation after it reports the state, `Empty` included, so an old marker is harmless, as is a peer that sends the same message. Canceling a watch ends the interest and releases nothing.

A driver signals by setting its device's ready flag, after it has published what its functions will read, and by waking the host loop. At an observation the engine clears a flag that is set, and only then owes the delivery. Under the doorbell's rule (section 14) each publication, from whichever of a driver's contexts, is read by an operation that follows the clearing or leaves the flag set, and a flag cannot wrap as a count can. Counts stay with the driver, where an operation reads them. The mailbox never holds more than the one marker: a stream keeps the bytes that fit its room and reports the rest as `Err (Stream.Lost n)` before the bytes that follow (section 7). Section 11 gives the order that lets no device hold back another.

### Ends

The board states an **end policy** for each device, from those its kind lists: a pin `off`, `on` or `hold`; a writer `drain` or `drop`; a transaction `cancel`.

**A holder ends in one transition, its device's `reset`**, whatever ended it. In it the driver abandons a span still lent, discards what the holder had not taken (input, an outcome, the count of a loss) and starts the end policy. It answers done, later or failed, and done only when the device is quiet. A reset of a device whose reset is not done joins it, so nothing is canceled or closed twice. Until it is done the device answers `Busy`, and the next holder meets nothing of the last.

| What ends | What happens |
|---|---|
| A process, or each process of a halted app | Its scope marks are removed. Then a mandatory tranche for each of its devices starts the reset, marks or none: one bounded call for each ended incarnation, counted in section 11's mandatory figure |
| A reset that answers later | The driver signals when it is done, and the engine continues it as ordinary service work, never by polling. The restarted holder meets `Busy` and is told by its watch; a restart waits for no driver |
| A reset that fails, or a unit that cannot make an operation quiet | The device, or every device of the unit, is unavailable: its operations say so, and the health report says why. Other units go on. The host recovers |
| The engine, however it ends | The host calls each reset in the engine's place and keeps the devices' table, storage and native resources until every reset is done (section 14) |

**Promised:** when the holder ends and the host goes on giving the engine opportunities (section 11), the reset of each of its devices is started, whatever fuel the app has. **Not promised:** anything for a program that is alive but stuck, which the health report shows and the host ends by stopping the app; anything from a host that stops calling the engine; a time by which a policy completes; that `hold` is safe. An output that must be off within a physical deadline needs protection outside the engine.

### The driver's side

A driver implements a unit and fills the generated table of each kind its unit offers. A kind's declaration states its operations, each with its form, scalar arguments, errors and price, and two facts of behavior: the end policies a board may choose from, and the **identity** that two devices of one unit never share, such as an I2C address: all that a device's operations and its reset act on. The contract is the same for every kind:

1. The engine calls a driver only through a table, on the engine thread, one call at a time. A driver never calls the engine.
2. A function never waits. Every whole step, the crossing included, fits its price at its board's R (section 16) whatever the driver answers: a call, an opening, a closing, a reset.
3. While a scope is open the lent span is the program's. Storage that DMA uses is the unit's own, reachable by the transfer and coherent with the caches whenever a byte of it is lent or sent.
4. A unit's devices operate and end independently: no operation or reset of one changes another. The unit is taken at acceptance, never at an opening.
5. Accepted work has one outcome, and nothing starts where an operation not yet quiet could touch it.
6. A driver serializes its own contexts, interrupt handlers and port threads among them, and publishes its state to its own functions by the port's discipline (section 14).

### The board's side

A board manifest names **units**, each with its driver and wiring, and **devices**, each with its kind, its unit, the fields its kind asks of a board and its end policy. The build generates the table of devices and their storage, and refuses a hardware resource in two units, two devices of one unit with the same identity, and a device without an end policy. Only a unit whose driver multiplexes, as standard output's does, may carry several devices of one identity. A table of devices serves one engine: a host that runs several gives each physical thing to one table, so no engine resets another's device.

The firmware's policy says which field of which class gets which device, and `smlm` takes the same bindings from its command line (section 21). When a kind changes, an image built with the other identification is refused at load, and a driver stops compiling where a function changed.

**Sharing.** Processes of one app share a device through its holder, which has a `service`. Apps with different parts on one bus each hold a device, and the unit runs whole operations in turn. Apps with one sink get devices of a multiplexing unit; an exclusive part wanted by several apps is offered by its holder over a route.

**Host services** are kinds too, and a file opened at run time is a **handle** of the file interface, which keeps the mode it was opened in and carries its own long operations (section 21).

### Load and replay

Policy carries **bindings**: a class, a field, and a device of the engine's table. A device bound twice refuses the selection before any image is read. Needs and bindings then agree exactly, kind for kind. Admission derives the entry's argument words from the class's needs, one for each in label order and at most the twelve of a call (sections 9 and 10), and refuses a class with needs that does not start exactly one process. The start step writes them at every incarnation.

`smlm_init` is handed the table of kinds and the table of devices, and the verifier the same table of kinds: each finds a need's kind there by its identification before it checks a device instruction (section 10).

A trace records both tables by identification, the bindings, and every outcome a driver decides, where the engine uses it; a replay compares what the program submitted and needs no driver (section 17).

## Invariants

| Invariant | Why it holds | What would break it | Checked by |
|---|---|---|---|
| A physical thing has one holder, unless a unit multiplexes or policy shares a directory | Bindings name devices of the trusted table and are counted before any image is read; the board build refuses aliases; a table serves one engine | Taking the device from the image | Two apps bound to one device, and two board entries on one line, are refused |
| A process reaches only its devices, each as its kind | A device word is a position among its own process's devices, and each crossing compares the kind: a forged word reaches at most another of them of its kind | Trusting the word's type | Hand-assembled images: a word past the process's devices, and one of another kind, fault |
| No address of a process or an arena is handed to a driver | No form carries one. That a unit's DMA stays in its own storage is the driver's contract | A form with a `bytes` argument | A check on the generated signatures |
| Old work never changes new storage or another device's operation | Nothing starts where an operation not yet quiet could touch it | Storage reused as soon as the outcome was taken; a unit freed at its timeout | The ownership model, executions 2 and 6 |
| Nothing of a holder reaches the next | A reset discards what the holder left, and the device answers `Busy` until it is done | An outcome kept across its holder's end | The model, execution 7 |
| No wakeup is lost, and none spins | The cases that owe a delivery; a publication is read after the clearing or leaves the flag set | A count for the flag; a delivery owed while bytes merely remain; none owed after a loss with bytes behind it | The model, execution 4 |
| A paused callback holds no unit | A unit is taken at acceptance | Reserving the bus at an opening | The model, execution 3 |
| An end policy starts without the app's fuel | Its start is mandatory work for each ended holder, marks or none, bounded for each device and incarnation | Charging the reset to the app; polling a late reset as mandatory work; queuing only a process with marks | An app with no fuel and no open scope faults: exactly the owed tranches run, and a late reset stops no other app |

Each check is seeded with the first break its row names, and must fail.

## Interfaces

The exact facts are in specifications: `spec/isa` (the device instructions and the forms of an operation), `spec/image` (needs), `spec/budget` (the checks on a board manifest and on bindings), `spec/ownership` (the states of a device, its scope, its outcome and its reset), `spec/sched` (the tranche of a reset) and `spec/trace` (the records). The health report is section 14's.

## Failure handling

| Situation | Result |
|---|---|
| A need without a binding or a binding without a need, kinds that differ, a kind the firmware lacks | The entry is refused, naming the field and both kinds |
| A start while an outcome is untaken, the earlier operation is not quiet or a reset is not done; a send with no room | `Err Busy` |
| A take with nothing to lend, or no outcome yet | `Err Empty` |
| An operation on an unavailable device | An error of the operation; nothing is read or written |
| A driver function that does not return | Outside the contract; the host recovers as from a stalled engine (section 14) |

## Security

An image is untrusted input to the loader (section 10). It can make a device of its process do what the kind allows, at the rate its fuel allows; a part that must be paced states the pace in a board field, and its unit keeps that state across restarts. Authority is policy's bindings: an image states kinds, never devices or access, and a file's mode is held by the file unit from the open on. No integer from a program becomes an address, and nothing rests on a delivery. A trace confers nothing: its sizes and statuses are checked against the kinds, and it supplies no pointer and no binding. Drivers are trusted as the firmware is.

## Verification

- **The ownership model, in TLA+, before any driver:** two devices of one unit held in two apps, a native client, two incarnations, a completion handler that runs by itself, a writer, a lent span and a late confirmation of a cancel. Safety: the four rows above that name the model, and that accepted work has one outcome and no released span is touched. Progress, under assumptions stated apart (the host goes on running the engine; hardware answers or its timer fires): a recoverable device becomes usable again, an accepted operation gets its turn, and a program that waits after `Empty` or `Busy` is told. Each property has a `_broken_` configuration that fails it alone.
- **Its executions, replayed** with hand-assembled images and a native driver the test controls: (1) the holder stopped before, during and after its callback and just after the commit; (2) a timeout, a restart, a start refused as `Busy`, the old completion, then a start accepted; (3) one callback kept while the other device submits; (4) merged deliveries, nothing used, then input, then a loss with a frame behind it; (5) the engine given up with a scope open and a reset late; (6) a timeout while the unit's handler still runs and the other device waits; (7) a fault with an outcome untaken, and a second end while the reset is late. Seeded: the quiet test removed, which accepts the early start of (2).
- **Conformance cases of each kind**, run against the generated fake and every real driver. Seeded: a driver that takes its unit at the opening.
- **Counting tests, in the gate:** a call, a take and a fill copy and allocate nothing in the engine. Seeded: a copy added to a crossing.
- **Replay:** a recorded run replays with no driver. Seeded: a recorded length beyond the kind's bound, which is refused.
- **On a board:** the reference UART driver with DMA under ring wrap during its copy, timeout, late completion, reset and restart, and two I2C parts on one bus held in two apps.

## Costs

| Path | Work | Least possible |
|---|---|---|
| A call | One step: the device at the word's position, its kind compared, one indirect call. No copy, allocation or search | The indirect call |
| A take or a fill | The scoped call's steps and two driver calls; the engine copies nothing. A driver that receives into a ring copies once, into the span it lends | The same; no copy with direct lending of the ring, later |
| A signal | One flag read for each device at an observation, counted in B (section 16); one tranche; one receive | One read while no flag is set |

The cycles of a device call and of an observation's flag reads are not measured (tracker `device_call_cost`). Storage that each driver owns exceeds a shared pool's when many devices are idle: a few hundred bytes for each stream, stated in the board manifest and shown in the planning report (section 16).

## Alternatives considered

- *Every device a service of section 12.* Rejected: each input device needs a forwarding process, a pin write becomes a message, bytes are copied twice, fast input fills the mailbox, and with no holder no process's end is the moment to reset a device.
- *Imports, requests and handles*, with rights, completions, pool blocks, loan deadlines and a transfer record beside each request. Rejected: the holder is the app, so a stopped app's device stays as it was; and a shared pool is what makes deadlines, quotas and clearing on reuse necessary.
- *Devices as modules chosen at build.* Rejected: authority would be the link, so one image could not be bound another way or run against fakes, and a part's driver written once needs functors.
- *Copying bytes in and out.* Rejected: a long frame needs a copy that resumes over several steps, and a pointer into a process's memory would reach a driver.
- *Transfer identities, a session number, or a count of signals.* Rejected: a start accepted only when the earlier operation is quiet leaves a late completion nothing to be mistaken for, and a count can wrap and lose the only wakeup.
- *`Busy` while another client has the unit.* Rejected: a client that always wins starves the rest, and nothing tells the refused one when to try again.
- *A field of the entry's record for each open file.* Rejected: a program that reads a list of paths does not know how many files it opens, and a reused slot lets a stale value write to another file.
- *Generated register accessors* (rejected by the owner, section 20), *rights that divide a device's operations, events that carry data.* A kind with a few operations is the boundary, two parts are two devices, and a watch that carries nothing cannot flood a mailbox.

## Risks and open questions

- **The hard part moved into trusted C.** Quiet, the unit's turn and publication are each unit's to get right. The conformance cases and one complete DMA driver are the evidence, and the model comes before both.
- **A device cannot move**, and sharing inside an app costs a message.
- **Nothing is cleared between holders**, since nothing of an earlier holder is lent or sent. Whether a clearing at a device's reset is kept beside that is the owner's (tracker `block_tail_never_transmitted`).
- **A stopped app's outputs.** "Ends" promises a start, not a state (tracker `device_state_after_app_stop`).
- **Several steps with waits between them** are open (section 20, "Open questions"); any answer over the receive loop needs only operations that return at once and a watch's message.
- **Kind declarations and board manifests** are written by product authors, so the tool that reads them ships with a release and is not a Ruby generator (tracker `kind_and_board_manifest_tool`).
