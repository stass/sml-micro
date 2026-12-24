# 13 Devices

## Decisions every reader needs

- **A device has one holder at a time: the process in one slot of one app.** The slot outlives its processes: each one that starts in it is handed the same devices, as it is handed its mailbox, in a record that policy binds to devices of the board.
- **Every operation returns at once.** A long one is a start and a take of its outcome, and the receive loop of section 12 stays the only way to wait.
- **A device tells the program by a message the program chose**, a hint that carries nothing: what counts is the device's answer to the operation that follows.
- **Bytes cross only in memory the driver lends**, for one callback. A lent span is private to its device, so no scope has a deadline.
- **The end of a holder is the reset of each of its devices, and nothing else tells a driver of it.** The engine starts the reset on the host's fuel and forgets it: the device answers `Busy` until it is quiet, then signals.
- **What is hard about a bus is written once**, as a transaction unit in portable C; a bus driver adds a start, an abort and a report of completion.
- **A kind of device is one declaration**, from which the build makes the program's typed structure, the C table a driver fills, and a fake driver. Kinds, drivers and boards are declared in TOML, as an app is, and `smlmc` alone reads them: the number of an operation and of an error case, which an image and a firmware share, is its place in name order, which `smlmc` derives and nobody writes.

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
          | Err I2c.Exchange.Busy => ()   (* the last reading is still out *)
          | Err _ => report (line, 3, 0) )
    | Answered =>
        ( case I2c.answer (thermo, celsius) of
            Err I2c.Answer.Empty => ()    (* a hint with nothing behind it *)
          | Ok (SOME raw) => report (line, 0, raw)
          | Err I2c.Answer.Timeout => report (line, 1, 0)
          | Err I2c.Answer.NoAnswer => report (line, 2, 0)
          | _ => report (line, 3, 0) )
  ; run (self, thermo, line) )

fun main ({thermo : I2c.device, line : Stream.writer}, self) =
  ( Process.sendEvery (self, Time.fromSeconds 1, Tick)
  ; Process.watch (thermo, self, Answered)
  ; run (self, thermo, line) )
```

An error case is written with its operation, `I2c.Answer.Timeout`, so the two matches name no case of each other's ("Declarations"), and `Process.watch` sets the watch of a device of any kind ("A watch").

### What a device is

A **kind** is a type of device with its operations: `Pin.output`, `Stream.reader`, `I2c.device`. Devices have one abstract type, `'k Process.device`, whose parameter says the kind: with each kind the build makes a type that stands for it, which has no values and which no program can name, and the kind's name is `Process.device` at that type. So `I2c.device` and `Stream.reader` are two types, an operation takes devices of its own kind alone, and a function may take a device of any kind, as `Process.watch` does ("A watch"). A diagnostic names the type of a declared kind by the kind's name, which the compiler keeps with the type that stands for it, and prints `Process.device` at anything else as it prints any type. A **device** is a value of such a type, which a program is handed and never opens, closes, looks up or passes on: no expression makes one, it is not sendable, and no top-level value holds one, by the rules that keep a mailbox with its process (section 12), which hold for `Process.device` whatever its parameter. A kind is one structure for every board; what a board chose lies behind the value.

A process class that the manifest starts takes `unit` or a record whose fields are all devices, each of a declared kind: a field of the type `Process.device` at anything but a kind, as at `int`, is refused, and one whose kind the program leaves open is refused as any entry whose type keeps a variable is. The compiler writes one **need** for each field into the image: the class, the field's name and the identification of its kind, the first eight bytes of a digest of what a program can tell of the kind (its name, and each operation's name, form, types, errors and price) and of nothing else: no comment, no order of declaration, nothing a board states. Eight bytes tell kinds apart that no one made to collide, and that is all they do: an identification confers nothing, since an image's operations are judged and run by the firmware's own table. The manifest says nothing of devices. Such a class has exactly one process slot, and a process that restarts there holds what the last one held.

A device is granted whole: what a board wants granted apart it lists apart, each part a device of its own kind, as a UART is a reader and a writer, so the division is a type.

### Operations and lent bytes

| Form | The program writes | What crosses |
|---|---|---|
| call | `Pin.set (led, true)` | Scalars in; scalars or a status out |
| take | `I2c.answer (thermo, fn reply => ...)` | The driver lends an outcome's bytes to read while the callback runs; the close takes the outcome whole, and the callback's value comes back, of any type that a callback may return (section 5) |
| take_prefix | `Stream.take (rx, fn input => ...)` | The driver lends the bytes it has; the callback returns the count of them that it used, from the first, which the close takes and the operation answers |
| fill | `Stream.send (tx, fn w => ...)` | The driver lends room; the callback writes through a writer (section 7); the driver gets the count |

The two takes differ in what the close commits, and nothing else that a declaration states tells it: an operation named `take`, or a callback that returns an `int`, may be of either form. So the form states it, and is part of the identification. What a `take_prefix` leaves is lent again with what follows, so a frame is read in one operation and one commit.

A call is one step, and what it moves crosses in registers: at most three words of arguments and two of results, each by value. An operation that can fail answers a status, which is one of the two words of results; the other holds the result's scalars, or those that the error case carries. The instruction names the operation in one byte, so a kind has at most 256 operations, and a host's table of kinds with more is refused (section 9). A kind that needs more bytes than that has a take or a fill. A take and a fill are scoped calls. Each operation has its own closed error type (section 4); one that cannot fail belongs to a kind that is quiet as soon as it is reset, as a pin is. A fill's callback returns `(unit, 'e) result` (section 7), and what it returns in `Err` comes back in the case `Callback` of the operation's error. The build adds that case to the error type of every fill, and no declaration states it: a declared case carries scalars alone. No driver answers `Callback`: it has no status number, and the cases that have one keep theirs beside it. A take and a fill each declare at least one case, and one that declares none is refused: an opening can be declined, as while the device's span is lent, and the driver then needs a case to answer.

The instructions of a crossing write its outcome and no more: that the driver accepted, or the number of the case it answered, with that case's scalars. The `result` that the program sees, with the callback's value in `Ok` or its error in `Callback`, is built by the compiled code around them under section 6's rules of layout, as any value is. One too wide for the slots of a return is an object, which the effect check counts, and no instruction of a crossing allocates.

The driver owns every buffer for the life of the firmware, in storage the board build declares, outside the engine's arenas. A take lends only bytes received since the device's last reset. A fill's room is never read and is sent only up to the writer's count, which the VM owns; a driver that must pad a frame pads from its own storage. So no byte of an earlier holder is seen or sent, and nothing is cleared between holders (section 20).

**A callback reserves private storage only**: its device's own span, nothing of the unit. A program that sits in a callback delays its own device, never a bus, so a scope needs no deadline.

### Scoped resources

A lent span exists only inside a **scoped call**, which the compiler lowers to three consecutive instructions that admission keeps together: one opens the scope, one calls the callback through its closure, one closes the scope. Their slots follow from the operation's row in the generated table of kinds. The row states the operation's form, and admission refuses an instruction of another form than its operation's: a call that names a take, a scoped call that names a call, the close of a take for a `take_prefix`. So the firmware's table, never the image, decides what a close reads and commits. Neither allocates, and the callback is `nosuspend` (section 5).

**Opening** decides before it acquires anything. It tests the process's own state and faults with `RegionLimit` where no mark or room is free (section 9). Then it asks the driver once. If the driver declines, as it does while the device's span is lent or a start would answer `Busy`, the instruction writes the operation's outcome and the process continues after the closing instruction. If the driver lends, the same step opens a region whose mark records the scope, and writes the callback's argument.

**The closing instruction is the commit point.** The callback is preempted like any code. The closing step reads of its result only what the driver gets: nothing of a take's, the count of a `take_prefix`, or a fill's disposition, on which the driver gets the writer's count or nothing is sent (section 7, Writers). It faults with `Bounds` on a count below zero or above the count lent, after the test of its scope's mark (section 7) and having changed nothing. Otherwise it tells the driver, leaves the region and writes the outcome; a start that sends bytes is accepted here. A process ended before that step has abandoned the operation.

**A span goes back in one of two ways**: its scope's closing instruction returns it, or its device's reset abandons it once the holder has ended. An ended process's marks and scratch are discarded whole, with no walk and no call to a driver: a scope holds only its own device's private span, and every device of an ended holder is reset, scope open or not.

### A watch

A device has one watch, a registration of section 12, which `Process.cancel` ends; a second takes the first's slot. `Process.watch (device, mailbox, message)` sets it and returns its token: one function for a device of every kind, beside the timers' (section 12), so no made structure binds a watch that its declaration lacks. Its type is `'k Process.device * 'm Process.mailbox * local 'm -> Process.token`, an ordinary polymorphic type, which a signature can state; the message is copied as a timer's is, so it may be `local`. A function that sets a watch on whatever device it is handed is therefore typed as any other, with no annotation, and a value that is no device is refused with the diagnostic of any application whose argument has a wrong type: the watch has none of its own. The registration is the same for every kind. It names the device by its word among its process's, and that word is tested, as on every use of a device, before anything of a registration changes: one that names no device of the process faults with `Bounds` and leaves a watch as it was. Its message asks the program to **attempt** its operation, by one rule, stated for the program:

- installing a watch owes an attempt, so that what came earlier is not missed;
- a change that the program does not make itself and that can make an unsuccessful attempt useful owes one: input, a loss, an end, an outcome, quiet, and room, also after a send that found some room but too little for its frame;
- a program's own close or take owes none: a start refused because a callback on the same device was open, or its last outcome not taken, is the program's to try again behind it. Taking input while more remains is the one exception and owes one; the report of a loss counts as input;
- owed attempts merge into one message;
- an attempt that takes nothing owes none by itself, so an incomplete frame causes no spinning.

A message proves nothing: the attempt reports the state, `Empty` included, so an old message, or a peer's copy of one, is harmless. The message's origin names the watch and carries no count (section 12): signals merge before the engine sees them, and counts stay with the device, where an operation reads them. A stream keeps the bytes that fit its room and reports the rest as `Err (Stream.Take.Lost n)` before the bytes that follow (section 7).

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

### Declarations

Three files state what no program states: a **kind declaration**, written by whoever defines an interface; a **driver declaration**, written by the author of the driver's C and kept beside it; and a **board manifest**, written by whoever wires a product, which is the board description of sections 10 and 16 and has its units and devices here. Each is TOML, as an app manifest is, and `smlmc` reads it as it reads that one (section 8): under a bound on the text, with every table and key the format lacks refused by its name. A product author with a release writes all three for hardware of their own and the last alone for a board whose drivers exist, with nothing but a release and a C compiler.

A kind, its driver on one family of chips, and a board:

```toml
structure = "Pin"

[kind.output]
ends = ["off", "on", "hold"]
fields = { pin = "u8" }
identity = ["pin"]

[kind.output.operations]
set = { form = "call", arguments = ["bool"], price = 1 }
```

```toml
driver = "vendor_gpio"
kinds = ["Pin.output"]
wiring = { port = "u8" }
claims = { pin = ["port"] }
```

```toml
[unit.gpio6]
driver = "vendor_gpio"
port = 6

[device.led]
kind = "Pin.output"
unit = "gpio6"
end = "off"
pin = 2
```

**One reader, and no operation's number is written.** The compiler writes a kind's identification into an image's needs, and the firmware's table of kinds must hold the same bytes, so one implementation computes them, and it is the one that writes the firmware's table. `smlmc` reads a declaration into a canonical form: a structure's kinds, a kind's operations and an operation's error cases each in the order of their names. An operation's place in that order is the number an instruction holds; an error case's place is the number a driver answers, and the generated error type declares its cases in that order. The identification is the start of the BLAKE2b-256 digest of the part of the canonical form that a program can tell: the kind's name with its structure's, and each operation's name, form, types, error cases with the scalars each carries, and price. Two kinds of different names thus have two texts to digest, however alike their operations, and a build and a firmware each refuse two kinds of one identification. So a declaration that is reordered, commented, or given other fields, end policies or identity is the same kind with the same numbers, and two declarations of one identification cannot number an operation differently. The order of an operation's arguments is kept, being part of its type. Arguments, results, fields and wiring take their types from one closed set of scalars, which holds no address. A field and a wiring key alone may also have the type `storage_bytes`: the value a board gives it is a count of bytes, at least one, and the build declares that many for the device or the unit, outside the arenas. A size identifies no hardware, so such a field is no part of an identity and such a key no part of a claim. The driver finds the bytes and their count in the constant state of the device or of the unit; a program is told nothing of them but what an operation of the kind answers, as `Stream.room` does, and meets them only as bytes that the driver lends. A field is no part of the identification, whatever its type.

**What `smlmc` does with them.** `smlmc build` reads the kinds of a release, which it carries as it carries the Basis, and a product's own from files its command line names, and makes each kind's structure in memory: no signature is written to a file, and an app manifest names none. A structure declared twice is refused, one of the release or of the Basis included, as are two kinds of one identification.

**The structure of a kind** is an ordinary structure, as one written in the Basis is, and binds what its declaration states and nothing else. Its types are its kinds, each under its own name ("What a device is"), and its values are their operations. Beside each operation that can fail stands a structure of the operation's name with its first letter in upper case, which binds the operation's error type as `error` and each of its cases: `I2c.answer` answers `Err I2c.Answer.Timeout`, whose case `I2c.Answer.Timeout` is of the type `I2c.Answer.error`. A fill's error type has one parameter, its callback's error, and its structure binds `Callback` beside the declared cases. So a case is named with its operation, and two operations of a structure may each have a case of one name: `I2c.Exchange.Unavailable` and `I2c.Answer.Unavailable` are constructors of two types, and every fill has a `Callback` of its own. A structure written by hand in the Basis names an error type as `Buffer.buildError` and keeps its cases apart by the choice of their names (section 4); the author of a declaration chooses each operation's cases by themselves, and the made structure keeps them so. A name is first judged by itself, as one that a program can write. Each list of a declaration is judged by the rule of all its lists ("What of a declaration reaches the C"). Two checks are left after that, and each keeps a structure from binding a name twice: the operations of a structure's kinds are values of that one structure, so they are judged as one list, in which no two names are alike, whatever the case of their letters, which keeps their structures apart as well; and a fill declares no case named `Callback`, which its structure binds already. No other pair of names is compared: a case may be named as an operation, as a kind or as a case of another operation, and an operation may have any name that a program can write, `watch` among them.

`smlmc board` reads a board manifest with the declarations of its kinds and drivers, named on its command line, and writes the C that a firmware compiles: a header for each kind (the numbers of its operations, of their error cases and of its end policies, and the structure of its fields), a structure for each driver's wiring, the table of the kinds the board's devices are of, the table of devices with each one's constant state and declared storage, and the fake's adapters. It judges a board whole and writes nothing of one it refuses. Every table it writes passes the checks of `smlm_init` (section 14), a kind without an operation being refused where it is declared, and it publishes its files as `smlmc build` publishes an image: none is a file it read, and none appears unless all do. `smlmc plan` reads the same manifest through the same reader (section 16). The storage that fields and wiring keys of the type `storage_bytes` ask for is declared in the table of devices, each count below a bound and their sum taken with checked arithmetic, placed and aligned as the target's port states for memory that a transfer uses, and the planning report shows it.

**A driver's facts come from the driver.** Its declaration states the kinds it offers, whether it multiplexes, its wiring, each key with its type, and its **claims**: the hardware that a unit of it must have alone. A claim is the name of a sort of hardware on the target and the wiring keys whose values say which part of it, the whole before its part, as a port before a pin. A unit gives a value for every wiring key of its driver and for no other key, and a device for every field of its kind, so a kind has no field of a name that a device's table has a meaning for (`kind`, `unit`, `end`). Two units of a board conflict, and the board is refused with both named, when they claim hardware of one name and the values of one claim are the other's or begin them: a port's unit conflicts with another unit on that port and with any unit on a pin of it. A claim is thus made of the values a driver needs in order to find its hardware: a board's author cannot leave it out or spell it another way and still have a working unit. A driver that reads, changes and writes a register of several pins claims the port, and its pins are devices of that unit, told apart by their identity; a driver whose hardware sets and clears single pins may claim a pin. Native code that uses hardware is a unit of a driver that offers no kind, and its claims count as any other's. The names of what is claimed are the target's, one set for all its drivers, which its port states. The check covers what drivers declare under those names: what handwritten C touches beyond that, no reader of a manifest sees.

A driver's declaration admits only what its driver supports. It may narrow the type of a wiring key, and of a field of a kind it offers, to a range, and `smlmc` refuses a value outside it. What no range states, such as a port that has fewer pins than its neighbors, the driver refuses while the firmware is built: its header supplies an assertion over a unit's and a device's constants, which the generated C states for each of them. So no value reaches a device at run time as one its driver must refuse: an operation that cannot fail is never asked to, and no admitted value makes the driver's C undefined.

The driver's name heads the C names the driver defines: its functions for each kind it offers, its resets, and the type of its own state. `smlmc` writes those names and never reads the driver's C, so a name the driver lacks, or a driver whose C uses a wiring key its declaration lacks, fails the firmware's build. The **fake** is the one driver `smlmc` knows without a declaration: it offers every kind and has no wiring, and a board for a desk names it.

**What of a declaration reaches the C.** A name, only where it fits the grammar of an identifier in ASCII and a bound on its length, and only as a part of a name that `smlmc` composes: a prefix of its own and the parts, joined by `_`, with each `_` inside a part written twice. A part begins with a letter, so a composed name reads back into its parts in one way: no two lists of parts compose alike, and no declaration is refused for the names it composes. Every name written is composed so, the member of a generated structure for a field or a wiring key and the name of a file included, so no declared name stands in the C by itself, where it could be a word of C or of a header, and none meets a fixed name of the generator, the engine or the fake. A name without `_` is written as it is. Names of different roles that share a namespace of C or of files, as an operation and an end policy of one kind do, stand behind different fixed words of the generator, so one spelling in two roles gives two names; the fake's names are the generator's. Two names of one list that differ only in the case of their letters are refused where they are declared, since a file system may hold them as one file; an integer, only as `smlmc` prints the value it parsed and found in the range of its declared type; a size of storage, only below a bound, summed with checked arithmetic. No string of a declaration is copied: no comment, path, include, expression or type spelling is taken from one, and the files written have names that `smlmc` composes, in the directory its command line names. A driver's name alone stands at the head of C names, those the driver defines, as a part like any other: it has the same grammar and may not begin as the generator's and the engine's names do. The bounds hold for a run as a whole: the text read, the tables built, the C written, and the work of finding the place of a fault.

### Load and replay

The firmware's policy carries **bindings**, and `smlm` takes them from its command line (section 21): a class by its number in the image, a field by its name, and a device by its place in the engine's table. A device bound twice refuses the selection before any image is read, one that an app loaded earlier holds included. Needs and bindings then agree exactly, kind for kind, each kind found by its identification in the table of kinds that `smlm_init` and the verifier are both handed (sections 10 and 14), so an image built against another identification is refused. Admission derives the entry's argument words from the needs, one for each (sections 9 and 10), and refuses a class with needs that does not start exactly one process. The word of a device is its place among its process's, from 0 in the order of the class's needs. A class's count of needs is taken from one read, and its process is handed exactly the devices that were bound under that count.

A trace records both tables by identification, the bindings, and every answer of a driver that the engine uses; a reset gives none. A replay compares what the program submitted and needs no driver (section 17).

## Invariants

| Invariant | Why it holds | What would break it | Checked by |
|---|---|---|---|
| A physical thing has one holder, unless a unit multiplexes or policy shares a directory | Bindings name devices of the trusted table and are counted before any image is read; the board build refuses aliases | Taking the device from the image | Two apps bound to one device, and two board entries on one line, are refused |
| A process reaches only its devices, each as its kind | A device word is a position among its process's devices, and each crossing compares the kind | Trusting the word's type | Hand-assembled images: a word past the devices, and one of another kind, fault with `Bounds`, the driver not asked |
| No address of a process or an arena reaches a driver | No form carries one | A form with a `bytes` argument | A check on each kind's structure as the compiler makes it |
| Old work never changes new storage or another device's operation | Nothing starts where an operation not yet quiet could touch it | A unit freed at its timeout; a second report for one start; an expiry taken without a look at the deadline | The ownership model |
| Nothing of a holder reaches the next, and no span stays lent | Every device of an ended holder is reset, scope open or not, and answers `Busy` until quiet | A reset only where a scope was open | The model: an end inside nested callbacks and inside a build, the engine given up, a restart while a reset is at work |
| No wakeup is lost, and none spins | The rule of a watch; a publication is read after the clearing or leaves the flag set | A count for the flag; an attempt owed while bytes merely remain | The model; the conformance cases |
| A paused callback holds no unit | A unit is taken at acceptance | Reserving the bus at an opening | The model |
| An end policy starts without the app's fuel | Its start is mandatory work, bounded for each device and incarnation | Charging the reset to the app | An app with no fuel and no open scope faults: exactly the owed tranches run |
| An image and a firmware that agree on a kind's identification agree on the number of each operation and error case | Both numbers are places in name order, derived by the one reader that computes the identification | A number written in the declaration, or taken from its order | A kind of two operations declared in both orders: one identification, one generated table, and one image that reaches each operation's own function under either and takes each error case as its own |
| No two units of a board claim one piece of hardware, or a whole and its part | A claim is made of the wiring values by which the driver finds its hardware, and a claim whose values begin another's conflicts with it | Claims that a board's author lists apart from the wiring; a comparison for equality alone | Two units on one port, and a port's unit beside a unit on one of its pins, are refused, both named |
| No text of a declaration is C that its author chose | Names enter by an identifier's grammar inside composed names, numbers as the tool prints them, nothing else | A string or a number's own spelling copied out | Declarations with C punctuation, keywords and control bytes in every name and string: each refused, or written as C that holds none of them |

Each check is seeded with the first break its row names, and must fail.

## Interfaces

The exact facts are in specifications: `spec/isa` (the device instructions and the forms of an operation), `spec/image` (needs), `spec/budget` (the checks on a board manifest and on bindings), `spec/ownership` (the states of a scope and of a client of the transaction unit), `spec/sched` (the tranche of a reset) and `spec/trace` (the records). The keys of the three declarations have one reader, the compiler's, and are stated there. The health report is section 14's.

## Failure handling

A class whose needs and bindings do not agree, or whose kind the firmware lacks, is refused at load, naming the field and both kinds. An operation answers its case `Busy` where a start cannot yet be accepted or a writer has no room, its case `Empty` where there is nothing to take, and an error of its own on an unavailable device, having read and written nothing. A driver function that does not return is outside the contract: the host recovers as from a stalled engine (section 14).

`smlmc` refuses a declaration as it refuses an app manifest, with status 1 and one line of printable ASCII that names the file and, where the reader finds them within its bound, the line and the table or key at fault, any text of the declaration escaped. A kind is refused for what the instruction set bounds (`spec/isa`), for a word outside the format's closed sets, for two operations of one name in a structure, with both places named, and for a fill's declared case `Callback`; a board for what "The board's side" and "Declarations" state, exactly as `spec/budget` lists.

## Security

An image is untrusted input to the loader (section 10). It can make a device of its process do what the kind allows, at the rate its fuel allows; a part that must be paced states the pace in a board field, and its unit keeps that state across restarts. Authority is policy's bindings: an image states kinds, never devices or access. No integer from a program becomes an address, and nothing rests on a delivery. A trace confers nothing: its sizes and statuses are checked against the kinds, and it supplies no pointer and no binding. Drivers and the transaction unit are trusted as the firmware is. A declaration is untrusted input to `smlmc`, though its author is trusted as the firmware is: a product builds with declarations it did not write, and a build must not become a way to run a stranger's C. The text is bounded before it is parsed, every count and size in it is bounded and summed with checked arithmetic, and "Declarations" states all that reaches the generated C. A declaration confers nothing by itself: a driver that claims to multiplex, a price below the driver's work and a claim left unmarked are defects of trusted firmware, for which the conformance cases and a board's cycles are the evidence, and which no reader finds.

## Verification

- **The ownership model, in TLA+, before any driver:** the transaction unit with two devices held in two apps and a native client, two incarnations, a completion that runs by itself, a late confirmation of an abort, a reset that the engine starts and forgets, a writer and a lent span. Safety is the rows above that name it, with one outcome for accepted work; progress, under assumptions stated apart, is that a recoverable device becomes usable, an accepted operation gets its turn and a waiting program is told. Each property has a `_broken_` configuration that fails it alone.
- **Its executions, replayed** with hand-assembled images and a bus driver the test controls, among them: a holder ended inside nested callbacks and inside a build; a start refused as `Busy` after a timeout and a restart, and accepted after the old completion; room that grows after a frame did not fit; the engine given up with a scope open; a restart, and a second end, while a reset is at work. Seeded: the quiet test removed; a reset that leaves a lent span lent. A `take_prefix` whose callback returns a count below zero, or above the count lent, faults with `Bounds` and takes nothing, and a count of zero and one of all that was lent are taken. Seeded: the test for a count below zero removed. A call that names a scoped operation, and the close of a take for a `take_prefix`, are refused at admission. Seeded: the comparison of forms removed.
- **Conformance cases of each kind**, the watch's rule among them, against the generated fake and every real driver. Seeded: a driver that takes its unit at the opening; a writer that signals room only after `Busy`.
- **Counting tests, in the gate:** a call, a take and a fill copy and allocate nothing in the engine; the end of a process with scopes open costs one driver call for each of its devices. Seeded: a copy added to a crossing; a driver call for each mark.
- **Replay:** a recorded run replays with no driver. Seeded: a recorded length beyond the kind's bound, which is refused.
- **On a board:** the reference UART driver with DMA under ring wrap during its copy, timeout, late completion, reset and restart, and two I2C parts on one bus held in two apps.
- **Declarations, in the compiler's suite.** A comment, the order of kinds, operations and error cases, a field, an end policy and the identity leave an identification and every number as they were; a changed name of the kind, of its structure or of an operation, form, type, error case or price changes the identification. Seeded: a digest of the text as written, which a comment then changes; the price left out of the digest. The kind of two operations declared in both orders, with the image of the invariant's row, each driver function answering an error. Seeded: numbers by the order of declaration, which crosses the two functions and their error cases while the identification stays. Counted: a build reads each admitted declaration once. Seeded: a second read for the identification. A declaration changed only from `take` to `take_prefix` has another identification. Seeded: one word digested for both forms. The names of a structure: two kinds with an operation of one name, also where the two differ in the case of a letter, are refused with both places named, as are a fill that declares a case `Callback` and a take and a fill that declare no case. One structure with two fills, a case of one name in two operations, a case named as an operation and as a kind, an operation `watch`, and a kind and an operation of one name is admitted, and a program that matches the shared case of each operation takes each driver function's answer in that operation's arm, while a pattern that names one operation's case for the other's result is refused, and a call that declares a case `Callback` is admitted. Seeded: an operation's cases bound in the kind's structure itself, under which the second case of a name hides the first and the program is refused; one error type for two operations of the same cases, which admits the pattern; the comparison of operations made within one kind, which admits one name in two kinds; the refusal of a fill's `Callback` removed. A fill whose driver answers each declared case, and whose callback returns an error, gives the program each as its own case, a callback's error too wide for the slots of a return among them, whose result is an object that the effect check counts. Seeded: `Callback` numbered among the driver's cases, which moves those after it. `storage_bytes` as the type of an argument, of a result, of a case's scalar and of a field of an identity is refused in each place. Seeded: the type added to the scalars, which admits it as an argument.
- **The type of devices.** In the compiler's suite and the differential suite against the fakes, `Process.watch` on a reader, on a writer and on a device of another structure, each with a message of its own, and inside a function that takes a device of any kind and is used at two, sets the watch of the device it was handed: each fake's signal delivers that device's message and no other. Seeded: a kind's parameter never generalized, which refuses the function at its second kind; the registration made for the process's first device, whatever the argument. An `int` in the device's place is refused with the mismatch of any argument, and so is a reader handed to an operation of a writer. Seeded: one type for the kinds of a structure, which admits the reader as a writer. An entry with two fields of two kinds writes each field's need with its own kind's identification; one with a field of the type `int Process.device`, and one whose field's kind nothing decides, are refused. Seeded: the two identifications exchanged; the entry's test made on the type's constructor alone, which admits `int Process.device`. A device in a message is refused, whatever its kind and also inside a type that hides it, while a function that takes devices and an empty list of them stay admitted at top level. Seeded: a device's word counted as sendable. A hand-assembled image whose watch names a word that is no device of its process, though the engine's table has a device at that place, faults with `Bounds` and leaves the watch it had set as it was. Seeded: the word looked up in the engine's table.
- **Board refusals,** each from one admitted board with one fault, refused with exactly its reason, and a multiplexing unit with several devices of one identity admitted. Seeded: the comparison of claims removed, which admits two units on one port; the comparison made for equality alone, which admits a port's unit beside a unit on one of its pins. A refused board leaves the output directory as it was. Seeded: files written as each is ready.
- **The generated C** compiles on every supported host with warnings as errors and is byte-identical across runs and hosts and for declarations named in another order; blink runs on a board from generated tables. Seeded: tables written in the order the files were read. The conformance cases of each real driver include the least and the greatest value its declaration admits for every wiring key and field, and a negative compile test has a pin that its port lacks. A negative compile test: a driver whose C uses a wiring key that its declaration lacks. Structure `A_b` with kind `c` beside structure `A` with kind `b_c`, and a field named as a word of C, give C that compiles, with a name for each. Seeded: a `_` inside a part written once, under which the two kinds have one name.
- **Hostile declarations:** a fuzz target over the three readers and the writer, whose output for every admitted input is compiled in the long run, against a driver that asserts nothing of its own, so that a failure there is the writer's; names that are C keywords, hold punctuation or bytes outside ASCII, or exceed the bound; an integer outside its type's range; sizes whose sum overflows. Seeded: the grammar check on a name removed, which writes the declaration's text into the C.

## Costs

| Path | Work | Least possible |
|---|---|---|
| A call | One step: the device at the word's position, its kind compared, one indirect call. No copy, allocation or search | The indirect call |
| A take or a fill | The scoped call's steps and two driver calls; the engine copies nothing. A driver that receives into a ring copies once, into the span it lends | No copy, with direct lending of the ring, later |
| A signal | One flag read for each device at an observation, counted in B (section 16); one tranche; one receive | One read while no flag is set |
| The end of a holder | One tranche and one driver call for each of its devices | The same |

The cycles of `Pin.set` and of a pin's reset are measured on two boards (`records:measurements/2026-12-23-pin-set-and-reset-cycles.md@c6dd4f6`); a closure call beside it and an observation's flag reads are not (tracker `device_call_cost`). Storage that each driver owns exceeds a shared pool's when many devices are idle: a few hundred bytes for each stream, shown in the planning report (section 16). A build parses each admitted declaration once, the release's kinds included, a few KiB in all; `smlmc board` runs when a declaration changes, and nothing of a declaration is read on a device, whose tables are constants.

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
- *A kind as an SMLMicro signature with annotations.* Rejected: forms, prices, end policies, identity and fields need new syntax, which is a fork of the language, and a board is no signature, so a second format would remain.
- *Datalog facts that the specifications read too.* Rejected: Strata is Ruby, which a firmware user with a release lacks, and `spec/isa` states rules on any table of kinds and lists no kind, so there is no second list to keep in step.
- *A C header that the firmware's compiler reads, or a format of our own.* Rejected: the compiler would read C and the preprocessor would act on untrusted text; a format of our own is one more parser, its diagnostics and its fuzz target, where the app manifest's reader exists.
- *Another released tool: a second executable, a C tool, a Ruby generator.* Rejected: `smlmc` reads a kind in any case, to type a program and to compute the identification, and reads the board for `plan`; its job is to turn what a product's authors write into what an engine and a firmware build consume. A second executable adds a released file and a pairing of versions and separates nothing; a C tool needs a second TOML reader and a second digest; a Ruby generator serves the kinds and boards of a release alone.
- *An operation's number written beside its name, or taken from the order of declaration.* Rejected: the first is a second fact to keep in step with the name, and under the second a reordered declaration keeps its identification and runs another operation.
- *No driver declaration:* a unit that lists its own claims and says that it multiplexes, and wiring written as initializers that the C compiler checks. Rejected, though it is one file fewer: a driver's facts would be stated again in every board, an omitted key is zero in C, and the author who puts two units on one port is the one who would have to write the claim that refuses it.
- *Claims as address ranges.* Rejected: a pin, an interrupt line and a DMA channel have no address.
- *A description of each chip's hardware,* in which a port contains its pins and aliases resolve to one resource. Not designed: it is a fourth declaration. A claim that names the whole before its part refuses a port's unit beside a unit on one of that port's pins without it; what it would add is a port's unit that leaves single pins to other drivers, and one resource found under two names (tracker `claim_of_a_port_and_of_its_pin`).
- *One error type for a structure.* Rejected: a match on a start would name the cases that only its take answers, against section 4's rule, a fill's parameter would spread to every operation of the structure, and a case added to one operation would break the matches on all.
- *A case of one name in several error types, resolved by the type expected where it is used.* Rejected: it is no SML, it needs rules for patterns, `open` and replication, and an operation added later can leave a use that was decided in need of an annotation.
- *Cases as names of the kind's structure, `I2c.Busy`,* as the Basis names its own. Rejected by the owner (section 20): no two operations of a structure could share a case, so `I2c.exchange` and `I2c.answer` could not both answer `Unavailable`; a structure could have one fill, since every fill has a `Callback`; and the made structure needed a test over all its names, with a rule for the name that each clash is refused under. A case named with its operation needs none of the three, at the price of a word in each pattern.
- *A `watch` in every made structure, `I2c.watch`.* Rejected by the owner (section 20): it is a name that no declaration states and that no operation could then have, and `Stream.watch` takes a reader or a writer, which only an overload types.
- *`Process.watch` with a condition on the type of its argument,* that it be a kind's, as `=` has one on its operands' (section 4). Rejected for the one type of devices with the kind as its parameter. The condition makes `watch` a name that the compiler types and no program could write: its use is never generalized, so a function that sets a watch on a device it is handed needs an annotation wherever nothing else decides the kind, and it has refusals of its own, for a type that is no device and for one that nothing decides. The one type adds a type's name and nothing to the rules of typing, and asks of the compiler that it know the kind behind a device's type, for an entry's needs and for a diagnostic: `watch` is typed as `Process.sendEvery` is, a wrong argument is the mismatch of any other, the rules that keep a device with its process are stated once for the type and not for each kind, and whether an entry's field is a device is a question of its type alone.
- *One form for both takes.* Rejected: a callback that returns a count and a value makes the program that takes an outcome supply a count that means nothing, and the form cannot be told from the callback's type or the operation's name, since an outcome's callback may return an `int`. A key beside `form = "take"` adds a default, and its combinations with a call and a fill to refuse.
- *The callback's error as a case that the declaration names, or the callback's result returned whole.* Rejected: the first is a key that every fill must have, with a refusal for each way to get it wrong; under the second a program matches `Ok (Ok ())`, and a block that was discarded is an `Ok`.
- *Declared names without `_`, a check that refuses names that compose alike, or each part behind its length.* Rejected: the first two refuse declarations that are right, the second by what an unrelated declaration holds, and the third makes every name harder to read, where doubling changes only a name that has a `_`.

## Risks and open questions

- **The hard part is trusted C.** Quiet, the turn and publication are the transaction unit's, written once; a stream's driver has its own. The conformance cases and one complete DMA driver are the evidence, and the model comes before both.
- **A driver finishes a reset without the engine**, and a scope that held what no reset reaches would need a release of its own.
- **A stopped app's outputs.** "Ends" promises a start, not a state (tracker `device_state_after_app_stop`).
- **A claim reaches as far as its driver declares**, under names that a target's drivers must share, and it is coarse: a driver that claims a whole port keeps every other driver off its pins, those it has no device on included (tracker `claim_of_a_port_and_of_its_pin`).
- **The verifier as a tool** is handed the table of kinds an image was built against (section 10), and a released `smlm-verify` cannot hold a product's kinds, so `smlmc build` hands it that table as data, in a form that section 10 is to state (tracker `verifier_tool_table_of_kinds`).
- **What a take answers while it cannot lend**, as during a reset or inside a callback on its own device, and which cases a writer has for a stream that closed and one that failed, are not stated (tracker `take_answer_while_device_resets`).
