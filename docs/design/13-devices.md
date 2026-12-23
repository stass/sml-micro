# 13 Devices

## Decisions every reader needs

- **A device belongs to one process, from the load of its app to the end of the engine.** A program does not open, close, look up or pass on a device. A process is handed its devices when it starts, as it is handed its mailbox, in a record whose type says what it needs; policy says which device of the board each field gets.
- **Every operation returns at once.** A long operation is two: one starts it, one takes its outcome. The receive loop of section 12 stays the only way to wait.
- **A device tells the program by a message the program chose.** The message carries nothing and is a hint: the program then asks the device, and the device's answer is what counts. Input that comes too fast piles up in the driver, never in the mailbox.
- **Bytes cross only in memory the driver lends**, for one callback, to read or to fill. No address of a program's memory reaches a driver, and a lent span is private to its device, so no scope has a deadline.
- **When a process ends, the engine starts the end policy the board states for each of its devices**, on the host's fuel, and promises no more than that start.
- **A kind of device is one declaration**, from which the build makes the program's typed structure, the table of C functions a driver fills, and a fake driver.

## Context and requirements

No SMLMicro code runs in an interrupt handler: a driver is native code of the firmware, and a process parses, decides and replies in its turns. Work with a deadline shorter than a board shows for the engine stays native, and the board report (section 16) gives three latencies to decide that with numbers: interrupt to handler entry, handler entry to the driver's signal, and signal to the first instruction of the handling process. 0.1 has pins, byte streams and I2C on boards, and the console, arguments, calendar time and files on POSIX hosts (section 21). One image runs on any board with devices of the kinds it names, and on a desk with fake ones.

The design rests on a survey of other systems, on four designs written out with the same programs, and on a review (`records:reviews/2026-12-23-devices-prior-art.md@e726bd3`, `records:reviews/2026-12-23-devices-alternatives.md@e726bd3`, `records:reviews/2026-12-23-devices-proposal-1-astra-max.md@e726bd3`, `records:reviews/2026-12-23-devices-proposal-2.md@e726bd3`). Its riskiest claim, that one holder and one operation at a time let the engine do without transfer records and their identities, is tested by a model before any driver is written ("Verification").

## Overview

### The surface

`Stream`, `I2c` and `Pin`, with their types, functions and errors, are names of this design; the rest is as sections 4, 7 and 12 give it. This program reads a sensor on I2C each second and reports on a serial line. It keeps no state for the exchange: the device refuses a second one while the first is out, and its timeout always arrives. Section 19 walks through a program that parses frames from a stream.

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

A **kind** is a type of device with its operations: `Pin.output`, `Stream.reader`, `I2c.device`. A **device** is a value of a kind's abstract type. No expression makes one, it is not sendable, and no top-level value holds one, by the rules that keep a mailbox with its process (section 12). So a device never moves between processes. A kind is one structure for every board; what a board chose lies behind the value, in C.

A process class that the manifest starts takes `unit` or a record whose fields are all devices. The compiler writes one **need** for each field into the image: the class, the field's name and the identification of its kind, a digest of the kind's public part (operations, types, errors, prices) and of nothing a board states. The manifest says nothing of devices. A class that takes devices starts exactly one process, so each device has one holder.

A device is granted whole: the program may do everything its kind offers. What a board wants granted apart it lists apart, each part a device of its own kind, as a UART is a reader and a writer, so the division is a type.

### Operations and lent bytes

| Form | The program writes | What crosses |
|---|---|---|
| call | `Pin.set (led, true)` | Scalars in; scalars or a status out |
| take | `Stream.take (rx, fn input => ...)` | The driver lends bytes to read while the callback runs. The callback's value comes back; a stream's is the count of bytes it used |
| fill | `Stream.send (tx, fn w => ...)` | The driver lends room; the callback writes through a writer (section 7); the driver gets the count |

A call is one step. A take and a fill are scoped calls (below). Each operation has its own closed error type (section 4). A fill's callback returns `(unit, 'e) result`, as section 7 fixes, and the operation's error has a case that carries `'e`.

The driver owns every buffer for the life of the firmware, in storage the board build declares, outside the engine's arenas. A take lends only bytes received since the device's last reset. A fill's room is never read and is sent only up to the writer's count, which the VM owns; a driver that must pad a frame pads from storage of its own. So no byte of an earlier holder is seen or sent, and nothing is cleared between holders.

**A callback reserves private storage only**: its device's own span and nothing of the unit behind the device. A program that sits in a callback delays its own device, never a bus. That is why a scope needs no deadline.

### Scoped resources

There are no finalizers, so a lent span exists only inside a **scoped call**: the operation takes a callback, the VM runs it, and the span goes back when the scope closes or its process ends.

The compiler lowers a scoped call to three consecutive instructions, which admission keeps together: one opens the scope, one calls the callback through its closure, one closes the scope. The slots they use follow from the operation's row in the generated table of kinds (`spec/isa`). Neither allocates, and the callback is `nosuspend` (section 5).

**Opening** decides before it acquires anything. It first tests the process's own state, a free region mark and room for the descriptor, and faults with `RegionLimit` otherwise. Then it asks the driver once. If the driver declines, as it does while the device's span is lent, the instruction writes the operation's outcome, acquires nothing, and the process continues after the closing instruction. If the driver lends, the same step opens a region whose mark records the scope and writes the callback's argument.

**The closing instruction is the commit point.** The callback is preempted and resumed like any code (section 9). The closing step checks the callback's result against the scope's own record and faults on one that is not valid, such as a count above the count lent, having changed nothing. Otherwise it hands the driver the result, leaves the region and writes the outcome. A process ended before that step has abandoned the operation, whatever its callback returned.

**The close of a writer.** A fill's closing instruction reads one word of the callback's result, the disposition, zero exactly for `Ok ()` (section 7, Writers). On zero it hands the driver the writer's count; on any other word it abandons the fill and nothing is sent.

**One rule gives every release.** The closing instruction of a scope and the teardown of its process remove the scope's mark, and nothing else does; each tells the driver. Teardown removes marks from the innermost outward, before anything else, and no frame holds a cleanup obligation. `LEAVE` removes only a region's mark and a closing instruction only a scope's, and each faults with `RegionLimit` on the other kind.

### A long operation

A long operation is two operations with the driver's work between them: `I2c.exchange` starts, `I2c.answer` takes the outcome.

- **Accepted** is the fill's closing step answering `Ok`. From there the operation belongs to the **unit**, the hardware behind the device, which serves its devices in turn, so one client cannot keep it.
- **One outcome.** An accepted operation ends once, with its answer or an error. `Timeout` is one, made by the unit's own timer whether or not the hardware ever answers, within the board's bound from acceptance, the wait for the unit included. The bound is on the outcome, not on the delivery of the hint.
- **Kept.** The outcome stays in the device's private storage until it is taken, and `answer` gives `Empty` while there is none. The unit is free as soon as its hardware is, whatever the program has taken.
- **Quiet.** A device accepts the next start only when the earlier outcome was taken and nothing of the earlier operation can still touch its storage or its record: no DMA, no handler in progress, no late confirmation of a cancel, no port thread. Until then a start answers `Busy`. A taken `Timeout` does not make a device quiet, and a reset is done only when the device is.

One operation at a time, with the last rule, takes the place of request slots, transfer records and their identities: nothing new starts while something old can still arrive.

### A watch

A device has one watch, and a second replaces the first. A watch is a registration of section 12, which `Process.cancel` ends. A delivery is owed:

- when the watch is installed, so that work that came earlier is not missed;
- when the driver signals: new input, a loss, an end, an outcome, room, a reset done;
- when a take used something and usable input remains.

A take that used nothing owes nothing until the driver signals again, so an incomplete frame causes no spinning. A signal during a callback is kept, and owed deliveries merge into one marker. A delivery proves nothing: the operation after it reports the state, `Empty` included, so an old marker is harmless, as is a peer that sends the same message. Canceling a watch ends the interest and releases nothing.

A driver signals by setting its device's ready flag, after it has published what its functions will read, and by waking the host loop (section 14). At an observation the engine clears a flag that is set, and only then owes the delivery. Cleared before anything is looked at, and only ever set by the driver, the flag loses no wakeup and cannot wrap. Counts stay with the driver, where an operation reads them. The mailbox never holds more than the one marker: a stream keeps the bytes that fit its room and reports the rest as `Err (Stream.Lost n)` before the bytes that follow (section 7).

### Ends

The board states an **end policy** for each device, from those its kind lists: a pin `off`, `on` or `hold`; a writer `drain` or `drop`; a transaction `cancel`. The driver's `reset` carries it out and answers done, later or failed.

| What ends | What happens |
|---|---|
| A process, or each process of a halted app | Its scope marks are removed. Then a mandatory tranche for each of its devices starts the reset: one bounded call for each ended incarnation, counted in section 11's mandatory figure |
| A reset that answers later | The driver signals when it is done, and the engine continues it as ordinary service work, never by polling, whether or not anyone watches. The restarted holder meets `Busy` and is told by its watch. A restart waits for no driver |
| A reset that fails, or a unit that is wedged | The device, or every device of the unit, is unavailable: its operations say so, and the health report says why. Other units go on. The host recovers |
| The engine | The host resets every device and keeps the table of devices and their storage until every reset is done: quiet arenas are not quiet drivers (section 14) |

**Promised:** when the holder ends and the host goes on granting fuel, the end policy of each of its devices is started, whatever fuel the app has. **Not promised:** anything for a program that is alive but stuck, which the health report shows and the host ends by stopping the app; anything from a host that stops calling the engine; a time by which a policy completes; that `hold` is safe. An output that must be off within a physical deadline needs protection outside the engine.

### The driver's side

A driver implements a unit and fills the generated table of each kind its unit offers. A kind's declaration states its operations, each with its form, scalar arguments, errors and price, and two facts of behavior: the end policies a board may choose from, and the identity that two devices of one unit never share, such as an I2C address. The contract is the same for every kind:

1. The engine calls a driver only through a table, on the engine thread, one call at a time. A driver never calls the engine.
2. A function never waits. Every whole step, the crossing included, fits its price at its board's R (section 16): operations, openings, closings, declines, resets, and a watch with the encoding of its message.
3. While a scope is open the lent span is the program's.
4. A unit's devices operate and end independently. The unit is taken at acceptance, never at an opening.
5. Accepted work has one outcome, and storage is reused only when the device is quiet.
6. A driver serializes its own contexts, interrupt handlers and port threads among them, and publishes its state to its own functions by the port's discipline (section 14).

A device with no watch and nothing in flight is idle, as its driver knows, so the engine needs no tick for it.

### The board's side

A board manifest names **units**, each with its driver and wiring, and **devices**, each with its kind, its unit, the fields its kind asks of a board and its end policy. The build generates the table of devices and their storage, and refuses a hardware resource in two units, two devices of one unit with the same identity, and a device without an end policy. Only a unit whose driver multiplexes, as standard output's does, may carry several devices of one identity. A host keeps one physical thing one identity across engines.

The firmware's policy says which field of which class gets which device, and `smlm` takes the same bindings from its command line (section 21). An image states no board. When a kind changes, an image built with the other identification is refused at load, and a driver stops compiling where a function changed.

**Sharing.** Processes of one app share a device through its holder, which has a `service`. Apps with different parts on one bus each hold a device, and the unit runs whole operations in turn. Apps with one sink get devices of a multiplexing unit; an exclusive part wanted by several apps is offered by its holder over a route. For native code on the same hardware the unit arbitrates and answers `Busy`.

### Load and replay

Policy carries **bindings**: a class, a field, and a device of the engine's table. A device bound twice refuses the selection before any image is read. Needs and bindings then agree exactly, kind for kind. Admission derives the entry's argument words from the class's needs, in label order, holds them to the entry frame as it holds any argument (sections 9 and 10), and refuses a class with needs that does not start exactly one process. The start step writes them at every incarnation. The twelve argument words of a call, the mailbox's among them, bound the devices of one process.

`smlm_init` is handed the table of kinds and the table of devices, and a device instruction is admitted against the first. A device value is the position of its field among its process's devices, and each crossing compares the kind, so a forged word reaches at most another device of the same process and kind.

A trace records both tables by identification, with the bindings, and every outcome a driver decides, where the engine uses it: declines, lent lengths and bytes, a writer's room, statuses, ready flags found set, reset answers (section 17). A replay compares what the program submitted and needs no driver.

### Host services

Each host service is a kind (section 21). Standard input is a `Stream.reader`. Standard output and standard error are writers of a multiplexing unit whose end policy is `drain`, so accepted output is written or its failure reported. Calendar time is a call, and an argument's bytes are lent by a take.

**Files.** A granted directory or file name is a device like any other, bound by policy, which also states its access. An open through it gives a **handle**: a value of the file interface, owned by the process that opened it, with a generation, from a quota that policy states for the process. The handle keeps the mode it was opened in, within the binding's access, and every later operation is held to it. The table of handles is the file unit's, so a program that opens no file never meets one, and the host reserves the descriptors and threads of every quota when it builds the table of devices. Section 21 has the rest. Sockets come later in the same way.

## Invariants

| Invariant | Why it holds | What would break it | Checked by |
|---|---|---|---|
| A physical thing has one holder | Bindings name devices of the trusted table and are counted before any image is read; the board build refuses aliases | Taking the device from the image | Two apps bound to one device, and two board entries on one line, are refused |
| A process reaches only its devices, each as its kind | A device word is a position among its own process's devices, and each crossing compares the kind | Trusting the word's type | Hand-assembled images: a word past the process's devices, and one of another kind, fault |
| No address of a process or an arena is handed to a driver | No form carries one. That a unit's DMA stays in its own storage is the driver's contract | A form with a `bytes` argument | A check on the generated signatures |
| Old work never changes new storage | A start is accepted only when the device is quiet | Reuse as soon as the outcome was taken | The ownership model, execution 2 |
| No wakeup is lost, and none spins | The three cases that owe a delivery; the flag cleared before anything is looked at | A count in place of the flag; a delivery owed while bytes merely remain | The model, execution 4 |
| A paused callback holds no unit | A unit is taken at acceptance | Reserving the bus at an opening | The model, execution 3 |
| An end policy starts without the app's fuel | Its start is mandatory work, bounded for each device and incarnation | Polling a late reset as mandatory work | An app with no fuel faults: exactly the owed tranches run, and a reset that stays late stops no other app |

Each check has a seeded fault that fails it: the one-holder rule keyed on the image, the kind compare removed, a `bytes` argument in a kind, storage reused at the take, a count in place of the flag, the bus taken at the opening, the reset charged to the app.

## Interfaces

The exact facts are in specifications: `spec/isa` (the device instructions and the table of kinds), `spec/image` (needs), `spec/budget` (the checks on a board manifest and on bindings), `spec/ownership` (the states of a device, its scope, its outcome and its reset), `spec/sched` (the tranche of a reset) and `spec/trace` (the records). The health report (section 14) shows each device that is unavailable, with the reason, and the ages of an untaken outcome, an open scope and a reset not done.

## Failure handling

| Situation | Result |
|---|---|
| A need without a binding or a binding without a need, kinds that differ, a kind the firmware lacks | The entry is refused, naming the field and both kinds |
| A start while an outcome is untaken, the device is not quiet, a reset is not done, or a native client has the unit | `Err Busy` |
| A take with nothing to lend, or no outcome yet | `Err Empty` |
| A fill the driver declines, or whose callback returns an error | Nothing is sent; the error says which |
| An operation on an unavailable device, on a closed file handle, or outside the mode a handle was opened in | An error of the operation; nothing is read or written |
| A process ended inside a callback | The scope is abandoned when its mark is removed; the device's reset follows |
| A driver function that does not return | Outside the contract; the host recovers as from a stalled engine (section 14) |

## Security

An image is untrusted input to the loader (section 10). It can make a device of its process do what the kind allows, at the rate its fuel allows; a part that must be paced states the pace in a board field, and its unit keeps that state across restarts. It can keep a lent span, which delays its own device only. Authority is policy's bindings: an image states kinds, never devices or access, and a file's mode is held by the file unit from the open on. No integer from a program becomes an address. A peer can send the message a watch delivers, so nothing rests on a delivery. A trace confers nothing: its sizes and statuses are checked against the kinds, and it supplies no pointer and no binding. Drivers are trusted as the firmware is.

## Verification

Beside the checks of "Invariants":

- **The ownership model, in TLA+, before any driver:** two devices of one unit held in two apps, a native client, two incarnations, a completion handler that runs by itself, a writer, a lent span, an untaken outcome and a late confirmation of a cancel. Old work never changes new storage, accepted work has one outcome, no released span is touched, no paused callback holds a unit, and a recoverable device becomes usable again. Each property has a `_broken_` configuration that fails it alone.
- **Its executions, replayed** with hand-assembled images and a native driver the test controls: (1) the holder stopped before, during and after its callback and just after the commit; (2) a timeout, a restart, and the old completion after the new start; (3) one callback kept while the other device submits; (4) merged deliveries, nothing used, then input or a loss; (5) the engine given up with work outstanding. Seeded: the quiet test removed.
- **Conformance cases of each kind**, one set, run against the generated fake and every real driver, since a fake cannot show that a real driver keeps the contract. Seeded: a driver that takes its unit at the opening. A fake answers from a script and logs every call, so a test is an image, a script and an expected log under `smlm` in logical time.
- **Counting tests, in the gate:** a call, a take and a fill copy and allocate nothing in the engine. Seeded: a copy added to a crossing.
- **Replay:** a recorded run replays with no driver. Seeded: a recorded length beyond the kind's bound, which is refused.
- **On a board:** the reference UART driver with DMA under ring wrap during its copy, timeout, late completion, reset and restart, and two I2C parts on one bus held in two apps.

## Costs

| Path | Work | Least possible |
|---|---|---|
| A call | One step: the device at the word's position, its kind compared, one indirect call. No copy, allocation or search | The indirect call |
| A take or a fill | The scoped call's steps and two driver calls; the engine copies nothing. A driver that receives into a ring copies once, into the span it lends | The same; no copy with direct lending of the ring, which is later work |
| A signal | One word read at an observation when no flag is set, else one for each device; one tranche; one receive | The same |

The cycles of a device call are not measured (tracker `device_call_cost`). Storage that each driver owns is larger than a shared pool when many devices are idle: a few hundred bytes for each stream, stated in the board manifest and shown in the planning report (section 16).

## Alternatives considered

Four designs were written out in full (`records:reviews/2026-12-23-devices-alternatives.md@e726bd3`).

- *Every device a service of section 12.* Rejected: each input device needs a forwarding process, a pin write becomes a message, bytes are copied twice, fast input fills the mailbox, and with no holder no process's end is the moment to reset a device. It remains the way to share one exclusive part between apps.
- *Imports, requests and handles*, with rights, completions, pool blocks, loan deadlines and a transfer record beside each request. Rejected: about seventeen concepts for a program's author against four; the holder is the app, so a stopped app's device stays as it was; and a shared pool is what makes deadlines, quotas and clearing on reuse necessary.
- *Devices as modules chosen at build.* Rejected: authority would be the link, so one image could not be bound another way or run against fakes, and a part's driver written once needs functors.
- *Copying bytes in and out instead of lending.* Rejected: a long frame needs a copy that resumes over several steps, and a pointer into a process's memory would reach a driver.
- *Transfer identities, a session number, or a count of signals.* Rejected: a start accepted only when the device is quiet leaves a late completion nothing to be mistaken for, and a count can wrap and lose the only wakeup.
- *A field of the entry's record for each open file.* Rejected: a program that reads a list of paths does not know how many files it opens, and a reused slot lets a stale value write to another file.
- *Generated register accessors* (rejected by the owner, section 20), *rights that divide a device's operations, events that carry data.* A kind with a few operations is the boundary, two parts are two devices, and a watch that carries nothing cannot flood a mailbox.

## Risks and open questions

- **The hard part moved into trusted C.** Quiet, arbitration and publication are each unit's to get right. The conformance cases and one complete DMA driver are the evidence, and the model comes before both.
- **A device cannot move**, and sharing inside an app costs a message.
- **Nothing is cleared between holders.** The earlier promise to sanitize a block before another app reuses it is met by construction, since nothing of an earlier holder is lent or sent. Whether a clearing at a device's reset is kept beside it is the owner's (tracker `block_tail_never_transmitted`).
- **A stopped app's outputs.** "Ends" promises a start, not a state (tracker `device_state_after_app_stop`).
- **Several steps with waits between them.** How a program writes them is open (section 20, "Open questions"). This section gives what any answer over the receive loop needs and no more: operations return at once, and a watch sends a message of the program's choice.
- **Kind declarations and board manifests** are written by product authors, so the tool that reads them ships with a release and is not a Ruby generator (tracker `kind_and_board_manifest_tool`).
- **Parts the gates decide** (section 20). G7a: the public part of a kind that its identification covers, and the prices of the first kinds. G7b: the ownership model, the publication of a driver's state, a stable source during the DMA driver's copy, how a snapshot samples what a driver owns.
