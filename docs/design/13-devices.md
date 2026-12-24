# 13 Devices

## Decisions every reader needs

- **A device has one holder at a time: the process in one slot of one app.** The slot outlives its processes: each one that starts in it is handed the same devices, as it is handed its mailbox, in a record that policy binds to devices of the board.
- **Every operation returns at once.** A long one is a start and a take of its outcome, and the receive loop of section 12 stays the only way to wait.
- **A device tells the program by a message the program chose**, a hint that carries nothing: what counts is the device's answer to the operation that follows.
- **Bytes cross only in memory the driver lends**, for one callback. A lent span is private to its device, so no scope has a deadline.
- **The end of a holder is the reset of each of its devices, and nothing else tells a driver of it.** The engine starts the reset on the host's fuel and forgets it: the device answers `Busy` until it is quiet, then signals.
- **What is hard about a bus is written once**, as a transaction unit in portable C; a bus driver adds a start, an abort and a report of completion.
- **A kind of device is one declaration**, from which the build makes the program's typed structure, the C table a driver fills, and a fake driver.

## Context and requirements

No SMLMicro code runs in an interrupt handler: a driver is native code of the firmware, and a process parses, decides and replies in its turns. Work with a deadline shorter than a board shows for the engine stays native (section 16). 0.1 has pins, byte streams and I2C on boards, and the console, arguments, calendar time and files on POSIX hosts (section 21). One image runs on any board that has devices of its kinds, and on a desk with fake ones.

The design rests on a survey of other systems, four designs written out with the same programs, and reviews of its correctness and of its simplicity (`records:reviews/2026-12-23-devices-prior-art.md@e726bd3`, `records:reviews/2026-12-23-devices-alternatives.md@e726bd3`, `records:reviews/2026-12-23-devices-proposal-1-astra-max.md@e726bd3`, `records:reviews/2026-12-23-devices-proposal-2.md@e726bd3`, `records:reviews/2026-12-23-devices-design-astra-max.md@390170d`, `records:reviews/2026-12-23-devices-simplicity-opus.md@1d8e368`, `records:reviews/2026-12-23-devices-simplicity-astra.md@1d8e368`). A model tests its two riskiest claims before any driver is written ("Verification"): that one holder and one operation at a time need no transfer records or identities, and that a reset the engine starts and forgets is all an end needs.

## Overview

### A long operation: acceptance, answer, quiet

An operation that takes time, such as an exchange on a bus, is a start and a take of its outcome, with three moments between them.

- **Acceptance**: the start returned `Ok`. The work now belongs to the **unit**, the hardware behind the device, and ends exactly once. A unit serves its clients in turn, native code on the same hardware among them, so each waits for at most one operation of each other client.
- **The answer**: its outcome, a reply or an error, kept by the device until the program takes it or its holder ends. Where the unit has a timer, `Timeout` is an answer, made within the board's bound from acceptance, the wait for the turn included, whether or not the hardware responds. It says the outcome is unknown, never that nothing happened, and an operation timed out while it waited never starts. A host's system call has no timer (section 21).
- **Quiet**: nothing of it can still act: no DMA, no handler in progress, no late confirmation of an abort, no port thread. Until then the unit starts nothing the old work could touch, on the same device or on another that shares state with it. A taken `Timeout` makes nothing quiet.

A **unit is quiet** when every operation of every client of it is quiet, native code's included, no expiry of its timer is set or left to handle, and no context of its driver is still in its storage, which is the port's to establish, as it is for the arenas (section 14).

A device carries one operation at a time, as does a file handle (section 21): a start answers `Busy` until the last one is taken and quiet. That rule replaces request slots, transfer records and identities: nothing new starts where something old can still arrive. A stream has no long operation: `Stream.send` is accepted once its bytes are in the writer's room, and answers `Busy` while there is none.

### The surface

`Stream`, `I2c` and `Pin`, with their types, functions and errors, are names of this design. This program reads a sensor on I2C each second and reports on a serial line as well as it can: it skips a tick that finds the last reading still out, and drops a report the line has no room for.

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

A **kind** is a type of device with its operations: `Pin.output`, `Stream.reader`, `I2c.device`. A **device** is a value of a kind's abstract type, which a program is handed and never opens, closes, looks up or passes on: no expression makes one, it is not sendable, and no top-level value holds one, by the rules that keep a mailbox with its process (section 12). A kind is one structure for every board; what a board chose lies behind the value.

A process class that the manifest starts takes `unit` or a record whose fields are all devices. The compiler writes one **need** for each field into the image: the class, the field's name and the identification of its kind, the first eight bytes of a digest of what a program can tell of the kind (each operation's name, form, types, errors and price) and of nothing else: no comment, no order of declaration, nothing a board states. Eight bytes tell kinds apart that no one made to collide, and that is all they do: an identification confers nothing, since an image's operations are judged and run by the firmware's own table. The manifest says nothing of devices. Such a class has exactly one process slot, and a process that restarts there holds what the last one held.

A device is granted whole: what a board wants granted apart it lists apart, each part a device of its own kind, as a UART is a reader and a writer, so the division is a type.

### Operations and lent bytes

| Form | The program writes | What crosses |
|---|---|---|
| call | `Pin.set (led, true)` | Scalars in; scalars or a status out |
| take | `Stream.take (rx, fn input => ...)` | The driver lends bytes to read while the callback runs; the callback's value comes back, and the close takes what the program used |
| fill | `Stream.send (tx, fn w => ...)` | The driver lends room; the callback writes through a writer (section 7); the driver gets the count |

What a take's close takes is an outcome whole, or of a stream the count of bytes its callback returns, the rest being lent again with what follows, so a frame is read in one operation and one commit.

A call is one step, and what it moves crosses in registers: at most three words of arguments and two of results, each by value. The instruction names the operation in one byte, so a kind has at most 256 operations, and a host's table of kinds with more is refused (section 9). A kind that needs more bytes than that has a take or a fill. A take and a fill are scoped calls. Each operation has its own closed error type (section 4); one that cannot fail belongs to a kind that is quiet as soon as it is reset, as a pin is. A fill's callback returns `(unit, 'e) result` (section 7), and the operation's error has a case that carries `'e`.

The driver owns every buffer for the life of the firmware, in storage the board build declares, outside the engine's arenas. A take lends only bytes received since the device's last reset. A fill's room is never read and is sent only up to the writer's count, which the VM owns; a driver that must pad a frame pads from its own storage. So no byte of an earlier holder is seen or sent, and nothing is cleared between holders (section 20).

**A callback reserves private storage only**: its device's own span, nothing of the unit. A program that sits in a callback delays its own device, never a bus, so a scope needs no deadline.

### Scoped resources

A lent span exists only inside a **scoped call**, which the compiler lowers to three consecutive instructions that admission keeps together: one opens the scope, one calls the callback through its closure, one closes the scope. Their slots follow from the operation's row in the generated table of kinds. Neither allocates, and the callback is `nosuspend` (section 5).

**Opening** decides before it acquires anything. It tests the process's own state and faults with `RegionLimit` where no mark or room is free (section 9). Then it asks the driver once. If the driver declines, as it does while the device's span is lent or a start would answer `Busy`, the instruction writes the operation's outcome and the process continues after the closing instruction. If the driver lends, the same step opens a region whose mark records the scope, and writes the callback's argument.

**The closing instruction is the commit point.** The callback is preempted like any code. The closing step reads of its result only what the driver gets: the count of a stream's take, or a fill's disposition, on which the driver gets the writer's count or nothing is sent (section 7, Writers). It faults on a count above the count lent, having changed nothing. Otherwise it tells the driver, leaves the region and writes the outcome; a start that sends bytes is accepted here. A process ended before that step has abandoned the operation.

**A span goes back in one of two ways**: its scope's closing instruction returns it, or its device's reset abandons it once the holder has ended. An ended process's marks and scratch are discarded whole, with no walk and no call to a driver: a scope holds only its own device's private span, and every device of an ended holder is reset, scope open or not.

### A watch

A device has one watch, a registration of section 12, which `Process.cancel` ends; a second takes the first's slot. Its message asks the program to **attempt** its operation, by one rule, stated for the program:

- installing a watch owes an attempt, so that what came earlier is not missed;
- a change that the program does not make itself and that can make an unsuccessful attempt useful owes one: input, a loss, an end, an outcome, quiet, and room, also after a send that found some room but too little for its frame;
- a program's own close or take owes none: a start refused because a callback on the same device was open, or its last outcome not taken, is the program's to try again behind it. Taking input while more remains is the one exception and owes one; the report of a loss counts as input;
- owed attempts merge into one message;
- an attempt that takes nothing owes none by itself, so an incomplete frame causes no spinning.

A message proves nothing: the attempt reports the state, `Empty` included, so an old message, or a peer's copy of one, is harmless. The message's origin names the watch and carries no count (section 12): signals merge before the engine sees them, and counts stay with the device, where an operation reads them. A stream keeps the bytes that fit its room and reports the rest as `Err (Stream.Lost n)` before the bytes that follow (section 7).

A driver signals, from any of its contexts, by setting its device's ready flag once it has published what its functions will read, and waking the host loop. At an observation the engine clears a set flag and then owes the delivery to the device's watch, if there is one. The flag is ordered as the doorbell is (section 14), so no publication is missed, and it cannot wrap as a count can. The engine knows two cases, a watch installed and a flag found set; the rest of the rule is the driver's, kept by each kind's conformance cases. Section 11 gives the order that lets no device hold back another.

### Ends

The board states an **end policy** for each device, from those its kind lists: a pin `off`, `on` or `hold`; a writer `drain` or `drop`; a transaction `cancel`.

**A holder ends in one transition, its device's `reset`**, whatever ended it. In that call, which returns nothing, the driver abandons a span still lent, discards what the holder had not taken (input, an outcome, the count of a loss, a writer's failure) and starts the end policy. The device then answers `Busy` until it is quiet and the policy has ended, and signals. A reset during a reset, when a holder ends twice quickly, discards nothing new and cancels or closes nothing twice.

**The engine starts each reset and forgets it.** The start is mandatory work (section 11): one bounded call for each device of each ended incarnation, scope open or not. The engine tracks, joins and continues none: a restart waits for no driver, and the new holder meets `Busy` and is told by its watch. A driver tells, without changing anything, a device's state (usable, busy, unavailable and why) for the health report, and whether its unit is quiet for a host that gives up its engine.

| What fails or ends | What happens |
|---|---|
| A writer's accepted bytes fail | The writer is unavailable to its holder. The reset after that holder's end discards the unsent bytes and the failure, and the next holder's send tries the hardware again |
| An end policy fails, as when accepted bytes fail while a reset drains them | The policy ends there and the device is quiet and usable: the next holder is not held to what was not its own, and the health report has the failure |
| A device cannot become quiet | It is unavailable, with every device the stuck work could touch: operations say so, the health report says why, and the host recovers |
| The engine ends, however it does | The host calls each reset in the engine's place, starts no more native work on the units, and keeps the devices' table, storage and native resources until every unit is quiet (section 14) |

**Promised:** when the holder ends and the host goes on giving the engine opportunities (section 11), the reset of each of its devices is started, whatever fuel the app has. **Not promised:** anything for a program that is alive but stuck, which the health report shows and the host ends by stopping the app; anything from a host that stops calling the engine; a time by which a policy completes; that `hold` is safe. An output that must be off within a physical deadline needs protection outside the engine.

### The driver's side

A driver implements a unit and fills the generated table of each kind the unit offers. A kind's declaration states its operations, each with its form, scalar arguments, errors and price, the end policies a board may choose from, and the **identity** that two devices of one unit never share, such as an I2C address: all that a device's operations and its reset act on.

**The transaction unit.** The rules of a long operation are one state machine, and the runtime has it once, in portable C that touches no register and reads no clock: a slot for each client of a bus, holding the turn, the outcome, quiet and the timeout's deadline. A reset is no state of its own there: what it leaves at the hardware is what a taken `Timeout` leaves. A bus driver supplies a start of the operation whose turn has come, an abort, and **one report for each start**, from its handler, whether the transfer finished, failed or was aborted. The port supplies the timer, whose handler hands the unit the time, and the unit compares it with the deadline of the operation it finds, since an expiry can be left from an earlier one. A new bus's driver is then register code, and the ownership model describes one unit, not each driver's version of it. A stream's driver keeps its own storage and meets the contract directly:

1. The engine calls a driver only through a table, on the engine thread, one call at a time. A driver never calls the engine and reads nothing of it: during a call the state of the running process is out of date.
2. A function never waits. Every whole step, the crossing included, fits its price at its board's R (section 16) whatever the driver answers. A step's price has two parts: the crossing's, in the instruction table, and the driver's, in the kind's declaration, so a change of the first changes no kind's identification; the start of a reset alone has one price for every device (section 11), which covers both. Both are charged before the driver is asked, and a step that faults has paid them too.
3. While a scope is open the lent span is the program's. Storage that DMA uses is the unit's own, reachable by the transfer and coherent with the caches whenever a byte of it is lent or sent.
4. A unit's devices operate and end independently, and a reset may come at any time. The unit is taken at acceptance, never at an opening.
5. A driver serializes its own contexts, interrupt handlers and port threads among them, and publishes its state to its own functions by the port's discipline (section 14).

### The board's side

A board manifest names **units**, each with its driver and wiring, and **devices**, each with its kind, unit, end policy and the fields its kind asks of a board. The build generates the table of devices and their storage, and refuses a hardware resource in two units, a device without an end policy, and one identity twice in a unit, unless its driver multiplexes, as standard output's does. A table of devices serves one engine: a host that runs several gives each physical thing to one table, so no engine resets another's device. An entry of it names the kind it is of in the engine's table of kinds, its driver's functions for that kind and the driver's own state, which the engine hands back and never follows. `smlm_init` checks both tables whole and keeps them by reference (section 14), so no step checks an entry, and what a table names stays as it is until every unit is quiet.

**Sharing.** Processes of one app share a device through its holder, which has a `service`. Apps with different parts on one bus each hold a device, and the unit runs whole operations in turn. Apps with one sink get devices of a multiplexing unit, and an exclusive part is offered to other apps by its holder, over a route.

**Host services** are kinds too, and a file opened at run time is a **handle** of the file interface, which keeps the mode it was opened in and carries one long operation at a time (section 21).

### Load and replay

The firmware's policy carries **bindings**, and `smlm` takes them from its command line (section 21): a class by its number in the image, a field by its name, and a device by its place in the engine's table. A device bound twice refuses the selection before any image is read, one that an app loaded earlier holds included. Needs and bindings then agree exactly, kind for kind, each kind found by its identification in the table of kinds that `smlm_init` and the verifier are both handed (sections 10 and 14), so an image built against another identification is refused. Admission derives the entry's argument words from the needs, one for each (sections 9 and 10), and refuses a class with needs that does not start exactly one process. The word of a device is its place among its process's, from 0 in the order of the class's needs. A class's count of needs is taken from one read, and its process is handed exactly the devices that were bound under that count.

A trace records both tables by identification, the bindings, and every answer of a driver that the engine uses; a reset gives none. A replay compares what the program submitted and needs no driver (section 17).

## Invariants

| Invariant | Why it holds | What would break it | Checked by |
|---|---|---|---|
| A physical thing has one holder, unless a unit multiplexes or policy shares a directory | Bindings name devices of the trusted table and are counted before any image is read; the board build refuses aliases | Taking the device from the image | Two apps bound to one device, and two board entries on one line, are refused |
| A process reaches only its devices, each as its kind | A device word is a position among its process's devices, and each crossing compares the kind | Trusting the word's type | Hand-assembled images: a word past the devices, and one of another kind, fault with `Bounds`, the driver not asked |
| No address of a process or an arena reaches a driver | No form carries one | A form with a `bytes` argument | A check on the generated signatures |
| Old work never changes new storage or another device's operation | Nothing starts where an operation not yet quiet could touch it | A unit freed at its timeout; a second report for one start; an expiry taken without a look at the deadline | The ownership model |
| Nothing of a holder reaches the next, and no span stays lent | Every device of an ended holder is reset, scope open or not, and answers `Busy` until quiet | A reset only where a scope was open | The model: an end inside nested callbacks and inside a build, the engine given up, a restart while a reset is at work |
| No wakeup is lost, and none spins | The rule of a watch; a publication is read after the clearing or leaves the flag set | A count for the flag; an attempt owed while bytes merely remain | The model; the conformance cases |
| A paused callback holds no unit | A unit is taken at acceptance | Reserving the bus at an opening | The model |
| An end policy starts without the app's fuel | Its start is mandatory work, bounded for each device and incarnation | Charging the reset to the app | An app with no fuel and no open scope faults: exactly the owed tranches run |

Each check is seeded with the first break its row names, and must fail.

## Interfaces

The exact facts are in specifications: `spec/isa` (the device instructions and the forms of an operation), `spec/image` (needs), `spec/budget` (the checks on a board manifest and on bindings), `spec/ownership` (the states of a scope and of a client of the transaction unit), `spec/sched` (the tranche of a reset) and `spec/trace` (the records). The health report is section 14's.

## Failure handling

A class whose needs and bindings do not agree, or whose kind the firmware lacks, is refused at load, naming the field and both kinds. An operation answers `Err Busy` where a start cannot yet be accepted or a writer has no room, `Err Empty` where there is nothing to take, and an error of its own on an unavailable device, having read and written nothing. A driver function that does not return is outside the contract: the host recovers as from a stalled engine (section 14).

## Security

An image is untrusted input to the loader (section 10). It can make a device of its process do what the kind allows, at the rate its fuel allows; a part that must be paced states the pace in a board field, and its unit keeps that state across restarts. Authority is policy's bindings: an image states kinds, never devices or access. No integer from a program becomes an address, and nothing rests on a delivery. A trace confers nothing: its sizes and statuses are checked against the kinds, and it supplies no pointer and no binding. Drivers and the transaction unit are trusted as the firmware is.

## Verification

- **The ownership model, in TLA+, before any driver:** the transaction unit with two devices held in two apps and a native client, two incarnations, a completion that runs by itself, a late confirmation of an abort, a reset that the engine starts and forgets, a writer and a lent span. Safety is the rows above that name it, with one outcome for accepted work; progress, under assumptions stated apart, is that a recoverable device becomes usable, an accepted operation gets its turn and a waiting program is told. Each property has a `_broken_` configuration that fails it alone.
- **Its executions, replayed** with hand-assembled images and a bus driver the test controls, among them: a holder ended inside nested callbacks and inside a build; a start refused as `Busy` after a timeout and a restart, and accepted after the old completion; room that grows after a frame did not fit; the engine given up with a scope open; a restart, and a second end, while a reset is at work. Seeded: the quiet test removed; a reset that leaves a lent span lent.
- **Conformance cases of each kind**, the watch's rule among them, against the generated fake and every real driver. Seeded: a driver that takes its unit at the opening; a writer that signals room only after `Busy`.
- **Counting tests, in the gate:** a call, a take and a fill copy and allocate nothing in the engine; the end of a process with scopes open costs one driver call for each of its devices. Seeded: a copy added to a crossing; a driver call for each mark.
- **Replay:** a recorded run replays with no driver. Seeded: a recorded length beyond the kind's bound, which is refused.
- **On a board:** the reference UART driver with DMA under ring wrap during its copy, timeout, late completion, reset and restart, and two I2C parts on one bus held in two apps.

## Costs

| Path | Work | Least possible |
|---|---|---|
| A call | One step: the device at the word's position, its kind compared, one indirect call. No copy, allocation or search | The indirect call |
| A take or a fill | The scoped call's steps and two driver calls; the engine copies nothing. A driver that receives into a ring copies once, into the span it lends | No copy, with direct lending of the ring, later |
| A signal | One flag read for each device at an observation, counted in B (section 16); one tranche; one receive | One read while no flag is set |
| The end of a holder | One tranche and one driver call for each of its devices | The same |

The cycles of `Pin.set` and of a pin's reset are measured on two boards (`records:measurements/2026-12-23-pin-set-and-reset-cycles.md@c6dd4f6`); a closure call beside it and an observation's flag reads are not (tracker `device_call_cost`). Storage that each driver owns exceeds a shared pool's when many devices are idle: a few hundred bytes for each stream, shown in the planning report (section 16).

## Alternatives considered

- *Every device a service of section 12.* Rejected: a pin write becomes a message, bytes are copied twice, and fast input fills the mailbox.
- *Imports, requests and handles*, with rights, pool blocks, loan deadlines and transfer records. Rejected: a stopped app's device stays as it was, and a shared pool is what makes deadlines, quotas and clearing necessary.
- *Devices as modules chosen at build.* Rejected: one image could not be bound another way or run against fakes.
- *Copying bytes in and out.* Rejected: a long frame needs a copy that resumes over steps, and a pointer into a process's memory would reach a driver.
- *Transfer identities, a session number, or a count of signals.* Rejected: a start accepted only when the last operation is quiet leaves a late completion nothing to be mistaken for; a count can wrap and lose the only wakeup, and numbers neither events nor signals, which merge.
- *A walk over an ended process's marks, and a reset the engine follows to its end.* Rejected: the reset reaches every span, and a restarted holder can use only `Busy` and a signal, which the device gives anyway.
- *A take that never consumes, with `Stream.skip`.* Rejected: each frame would cost a second operation, and its use and its removal would be two steps that a program can let come apart, a frame parsed twice or bytes dropped unseen, while an answer's take would still take its outcome.
- *`Busy` while another client has the unit.* Rejected: a client that always wins starves the rest, and nothing tells the refused one when to try again.
- *Generated register accessors* (rejected by the owner, section 20), *rights that divide a device's operations, events that carry data.* A kind is the boundary, two parts are two devices, and a watch that carries nothing cannot flood a mailbox.

## Risks and open questions

- **The hard part is trusted C.** Quiet, the turn and publication are the transaction unit's, written once; a stream's driver has its own. The conformance cases and one complete DMA driver are the evidence, and the model comes before both.
- **A driver finishes a reset without the engine**, and a scope that held what no reset reaches would need a release of its own.
- **A stopped app's outputs.** "Ends" promises a start, not a state (tracker `device_state_after_app_stop`).
- **Kind declarations and board manifests** are written by product authors, so the tool that reads them ships with a release and is not a Ruby generator (tracker `kind_and_board_manifest_tool`).
