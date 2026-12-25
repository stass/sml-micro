# 30 The Zephyr port, with a radio stack beside the engine

## Decisions every reader needs

- **Under Zephyr the port is a guest of the kernel and owns no hardware.** It is one thread, a few kernel objects and calls of Zephyr's drivers. It installs no interrupt handler, takes no interrupt priority, claims no timer channel and no peripheral, programs no memory protection region and writes no flash. Each thing the bare-metal port and Zephyr's Bluetooth both claim on the nRF54L15 (section 24, "Under Zephyr") is then Zephyr's alone, and there is no list of clashes to settle one by one.
- **The engine thread is the lowest thread of the firmware above the kernel's idle thread.** Every interrupt and every other thread preempts it at any instruction, and it preempts nothing. So no program can delay the radio or its host, however it computes; the reverse cost is stated and measured.
- **Fuel bounds the engine's own work as on every target; the time on the wall is weaker than on bare metal.** A stop is answered within P + (C + J) / (1 − U), where C is the bare-metal bound's engine work and U and J state what runs above the engine (section 16, "Under a kernel"). U and J are measured for named loads; no construction of ours bounds Zephyr's code.
- **The clock is the kernel's tick count, the alarm one kernel timer on the same count, the idle a wait on the doorbell, which is a kernel semaphore.** The port reads no counter of its own and never puts the processor to sleep: the kernel's idle thread does.
- **Zephyr's storage partition is the only flash that changes while an engine lives, and no image lies in it.** The port references no flash interface, so the bytes lent to the engine cannot change by any path of ours; a program is replaced only while the firmware does not run.
- **One archive for a core.** The runtime archive that clang builds for the bare-metal port of the same core is the one Zephyr's build links, as a prebuilt library; the firmware's configuration states the same ABI. The core build and `make gate`'s host suites never need Zephyr.
- **A radio stack is a driver that lives in Zephyr's threads and posts to the engine.** The link to a peer belongs to the firmware, not to a process: a process that faults is restarted and the peer stays connected. No type or name of Zephyr reaches a program, `smlmicro.h` or a user. What a program sees of Bluetooth is a design of its own and not this section's.
- **Unproven: a connection on the board at hand.** Zephyr's sample starts and advertises and the radio sends and receives; no peer has connected ("Risks and open questions" says what falls if none can).

## Context and requirements

The project owner decided on 24 December 2026 that the Nordic example uses Zephyr and a real Bluetooth app written in the language, with phone connections in 0.1 and a lamp set from a phone as the example, in which a lamp process that crashes leaves the phone connected (section 20, "Decisions recorded"). So the Zephyr port is built first on the nRF54L15-PDK, with Zephyr's own Bluetooth host and open controller beside the engine, and the M55 board follows with the same port.

**What the bare-metal port owns.** The nRF54L15's bare-metal port (section 24) owns the machine: three interrupt priorities, three channels and lines of the real-time counter, the memory protection unit, the reset path and the idle. A port under Zephyr that kept any of them would share it with the kernel or the controller.

**Evidence.** `records:measurements/2026-12-24-zephyr-bluetooth-on-the-nrf54l15.md@a1c20f9`, on the PDK with Engineering B silicon, with Zephyr v4.5.0 [H53] read as data and its samples built unchanged:

- The `peripheral` sample starts, reports that it advertises, and finds its stored identity again after a second load. In an active scan the board received advertisements and got answers to its own scan requests, so packets with a payload leave this silicon whole and are answered within the 150 µs turn-around. **A connection is not shown**: the tool at the other end was refused Bluetooth by its operating system (tracker `zephyr_bluetooth_connection_nrf54l15`).
- The sample takes 196,124 bytes of flash and 30,941 of RAM: pairing, settings, five services and logging, built for size.
- Its lower link layer's handlers run at the core's priority 1 and its upper link layer, the kernel's clock, the UART and the GPIO at 2; the kernel and the controller hold two lines and three channels of the real-time counter; settings are written to RRAM through Zephyr's flash driver while the system runs; the controller asks for constant latency and releases it; the sample is built without the FPU; and Zephyr programs the memory protection unit. Each is a claim the bare-metal port also makes.

**Requirements**, each with what breaks without it:

| Requirement | Without it |
|---|---|
| No program, however it computes, makes the radio miss an event or the host a deadline | A busy app drops the phone |
| What the radio side can cost the engine is stated and measured | A stop bound that is true only with the radio off |
| The engine's contracts of section 14 hold unchanged: one engine thread, the clock, the alarm, the queues, quiescence | A second engine behavior that only one port has |
| The bytes of an admitted image never change while its engine lives (section 14, "Who owns the memory") | A stored bond rewrites flash under the interpreter |
| A fault of a process is confined as on every target, and the link outlives it | The owner's case fails: the phone disconnects when the lamp crashes |
| The core build, the host suites and a firmware user without Zephyr need nothing of Zephyr | Every checkout needs a second build system |
| Nothing of Zephyr's data model reaches programs (section 3's seam rule) | Programs that run on one host only |

Left out: Bluetooth's surface for programs, with its kinds, names, table of services and pairing policy, which the owner decides in a design of its own; a `Store` backend over Zephyr's settings; sleep modes beyond what the kernel's idle does by itself; TrustZone's split; several engines; a second core.

## Overview

### A guest of the kernel

The bare-metal ports own their machine: they write the vector table, choose priorities, read a counter and execute the sleep instruction. Under Zephyr every one of those belongs to the kernel or to a driver of Zephyr's, and two owners of one register is the shape of each clash the measurement found. The port therefore asks the kernel for what it needs and touches no hardware:

| The port needs | It takes |
|---|---|
| A place to run | One thread of its own, statically declared, with its own stack |
| `now` | The kernel's tick count |
| `alarm` | One kernel timer, set to an absolute tick |
| The doorbell and the idle | One kernel semaphore that holds at most one |
| Exclusion between two producers of one queue | The kernel's interrupt lock, for the copy of one record |
| Memory | Sections of Zephyr's link: the arenas, and the interpreter's loop in the kernel's region for code in RAM |
| A console, pins, a radio | Zephyr's drivers and its Bluetooth host, behind drivers of ours (section 13) |

What follows from it:

- **Interrupt priorities.** The port has no handler, so it has no priority to place. The alarm's firing comes from the kernel's timer, in the kernel's clock interrupt, below the lower link layer.
- **Timers.** The port uses no channel or line of a hardware counter. Which counter the kernel's clock runs on, who starts it and who may stop it are Zephyr's.
- **Sub-modes of power and the sleep instruction.** The kernel's idle thread sleeps; the controller asks for constant latency around its events. The port asks for neither, except in a board's own reset sequence (section 24).
- **Memory protection.** The kernel programs the unit. The port places the loop in a region the kernel already maps as code ("Memory").
- **Flash.** Zephyr's flash driver, called by Zephyr's settings, is the one writer ("Flash").

A board's file may hold one thing more: a write that the silicon's errata require and that Zephyr does not make. It is a fact of that silicon, stated in the board's section with its erratum, made once at boot through the vendor's own predicate, and it shares no register with anything Zephyr writes.

### The engine thread and its priority

The host loop of section 14 runs on one thread that the port declares. Its priority is the lowest a thread of the firmware may have above the kernel's idle thread, and it is preemptible. The firmware's configuration, which is ours, places no other thread at that priority or below it, so the kernel's time slicing among equal priorities never applies to it.

So, on one core, every interrupt handler and every other thread stands to the engine as an interrupt handler does on bare metal: it preempts the engine between any two instructions, and when the engine runs again whatever that code published is visible. The engine was built for exactly this (section 14, "Ports"): the interpreter masks no interrupt and holds no lock, the stop flag and the rings are single words exchanged without waiting, and a port function's kernel call locks interrupts only as any Zephyr thread's does, which the controller is built to bear.

In Zephyr v4.5.0 the host's receive thread and the controller's are cooperative, and the work queue for long work, which runs a pairing's key arithmetic, is preemptible at a middle priority [H53, `subsys/bluetooth/host/hci_core.c` line 157, `subsys/bluetooth/controller/hci/hci_driver.c` lines 1025 and 1032, `subsys/bluetooth/common/long_wq.c` line 42]. All of them are above the engine. A program that never waits therefore takes only the processor time that Zephyr leaves, and the radio's deadlines, microseconds in its handlers and seconds in its host, do not depend on any program.

The engine's own slices stay as on bare metal: a run under a grant of fuel and a deadline, then the firmware's work on the engine thread, then the idle. Under Zephyr the slice does not share the processor with native work, which preempts; it bounds how long the engine thread's own duties wait: a host post or take, a health reading, feeding the watchdog, making the arenas quiet.

### The stop bound

Section 16 states the bound for an engine that runs under a kernel: P + (C + J) / (1 − U). On this port:

- **P is zero.** The port has one core; a request stored by a handler or by a thread that preempted the engine is visible to the engine's next poll.
- **C** is `POLL` × R + B + E in cycles of the engine thread, with R, B and E measured in the Zephyr build, since its code lies elsewhere in flash and shares the code cache with Zephyr's. B and E include the port's `now` and `alarm`, which are kernel calls here.
- **U and J** are measured on the board for each load the board's section names, from the kernel's accounting of each thread's run time: the wall time of a window less the engine thread's own time in it is what ran above the engine.

The bound is honest about two things. It is weaker than on bare metal, where nothing but the port's own three handlers preempts the engine and each is measured. And U and J are maxima seen under loads a test produced, at the edge of what the firmware's configuration admits from a peer (the shortest connection interval, the longest packets, the fastest writes), not figures a construction derives: no fuel bounds Zephyr's code. A load at which U reaches one starves the engine; the engine's processes then make no progress, the radio is unharmed, and the firmware's watchdog policy, fed from the engine thread, is what notices.

What waits for a stop is less than on bare metal, since native work preempts the engine and does not wait for it to return. What remains is the engine thread's own duties above and the age of the engine's clock value, from which a program's timeout counts (section 14, "The clock").

### Clock, alarm and idle

**The clock** is the kernel's count of ticks since boot: 64 bits, starting at zero, never set by software, counting through the kernel's sleep. `tick_hz` is the kernel's tick rate, a constant of the build that the board's Zephyr configuration fixes; section 14 admits any rate from 1,000 to 1,000,000,000. A board whose kernel ticks more coarsely than its bare-metal counter gives programs a coarser clock under Zephyr, with every duration rounded up as section 14 states, and the board's section says so.

**The alarm** is one kernel timer set to an absolute tick of that same count; its expiry, which the kernel runs in its clock interrupt [H53, `kernel/timer.c` lines 72 and 129], calls `smlm_request_stop` and nothing else. `SMLM_NEVER` stops the timer. For a time already reached the port requests the stop within the call. One count serves both because the alarm's contract is stated on the clock (section 14, "The alarm"): the engine arms once for a deadline and does not arm again for the same one, so a timer on another count that fired a moment before the clock read the deadline would leave that deadline unserved.

**The doorbell** is a kernel semaphore that holds at most one. Ringing gives it, from a handler or a thread. The loop clears it by taking it without waiting, before each run. **The idle** takes it with the run's wake time as an absolute timeout on the clock's count, or without a timeout for `SMLM_NEVER`. The kernel makes the test and the sleep one step, which is the idle primitive section 14 asks for, and a ring from any context ends the wait. While the engine thread waits and nothing else is ready, the kernel's idle thread runs and decides how the processor sleeps.

In logical time the scripted mode supplies the clock from its schedule, as on every port, and uses none of the three.

### Posting, and drivers in threads

`smlm_post_isr` and `smlm_request_stop` are called from Zephyr's contexts: a callback that one of Zephyr's drivers makes from its interrupt handler, the kernel timer's expiry, or a thread of a driver of ours. Section 14's rule stands: one producer for a ring at a time. A ring fed from one callback of one interrupt, or from one thread, needs nothing; where two contexts feed one queue, the port takes the kernel's interrupt lock for the copy of the record.

A driver of ours that sits on a Zephyr subsystem whose calls can wait, as a Bluetooth host's can, keeps a thread of its own for those calls. Section 13's contract for the driver's functions is unchanged: the engine calls them on the engine thread, they never wait, and what a handler or a thread of the driver writes for the engine is complete before it is published and read at an intake.

### Memory

**Arenas** are ranges that the port's link reserves in Zephyr's RAM and the kernel neither copies nor clears; the engine clears what it hands out (section 14, "Reservation"). They hold no device's buffer.

**Stacks.** The engine thread's stack is the runtime's static bound plus the port's functions, the kernel calls they make and one exception frame with floating-point state. Interrupt handlers run on the kernel's own stack, so their nesting is not in that bound. The kernel's stack limit on each thread turns an overrun into a fatal error ("Concurrency and failure").

**The loop in RAM.** Where a board runs the interpreter's loop from RAM (section 9, "The goto loop in RAM"), the loop and its table are placed in the kernel's region for functions in RAM, through the hook that Zephyr's link gives a module for that region [H53, `cmake/modules/extensions.cmake` line 1800]. The kernel copies the region at boot and maps it for reading and executing and not for writing, and with code executed in place it maps the rest of RAM never to execute [H53, `arch/arm/core/mpu/arm_core_mpu.c` lines 86 to 97; `include/zephyr/arch/arm/mpu/arm_mpu_v8.h` lines 182 to 187 and 247 to 250]. That is the protection the bare-metal port programs itself (section 24, "What RAM may be executed"), obtained without a region of ours. A board whose Zephyr has no such region builds with the loop in flash.

### Floating point

The firmware's configuration turns on Zephyr's FPU support with the hardware ABI and with register sharing among threads, so the engine thread's registers survive every switch and every interrupt (section 14, "Floating-point state") and Zephyr's objects carry the ABI of the archive. The port sets the modes of section 14 on the engine thread before `smlm_init`. The firmware is ours, so its configuration follows the archive; a product whose Zephyr is built for another ABI builds the archive for that ABI, as section 14's rule already says.

Zephyr's toolchain makes the final link, so the compiler's helper routines and the four memory functions resolve to its libraries, not to those the bare-metal link qualified. This build therefore qualifies its floating-point helpers itself, by the float vectors of section 9 on the firmware as linked, and takes the runtime's own routine for any that fails (section 14, "Building the runtime").

### Flash

The firmware's flash has three ranges that share no byte: the firmware with the images linked into it, the range kept for an app slot (section 28), and Zephyr's storage partition. The link fails when the firmware reaches either of the others.

- **Zephyr's settings write the storage partition while an engine lives**: an identity at the first start, a bond at a pairing. They go through Zephyr's flash driver, which on Nordic's chips asks the controller for a time between radio events [H53, `drivers/flash/soc_flash_nrf_rram.c` lines 86 to 103 and 256], so a write waits for the radio and not the radio for a write. The time the driver holds the processor is part of J.
- **No image lies in the storage partition, and nothing of ours writes flash.** What section 14 requires is that the bytes lent to the engine do not change, which is narrower than "flash does not change". It holds because the port's glue references no function of Zephyr's flash interface, which a build check keeps, and because the settings are bound to their partition alone.
- **The app slot is never written while the firmware runs.** Its writer is the debugger's load, which resets the core first (section 24). So a new program ends the connection, and loading over the radio stays left out, as section 28 leaves it.
- **A `Store` backend** (section 14, "Persistent store") on this port binds to Zephyr's settings in a thread of its own and writes the same partition through the same driver. It is not part of this design.

Whether a read elsewhere in RRAM is delayed while a word is written is unread; Zephyr executes from RRAM during its own writes, so the effect is on time, which the measurement of J shows, and not on content.

### Building

The runtime archive is the one the bare-metal port of the core uses: built by the runtime's clang with the core's CPU, floating-point unit and ABI flags, with no Zephyr header in sight. The port is a Zephyr module in `runtime/ports/zephyr`: its glue, which Zephyr's toolchain compiles as plain C (section 14), a board file for each board, and the import of the archive as a prebuilt library. Zephyr's build makes the final link. A check after configuration compares the linked image's symbols with what the firmware must hold, the archive's entry points and the port's clock, console and thread, since a conflict of options can drop a component from a Zephyr image while the build succeeds.

The Zephyr workspace and its toolchain are pinned inputs, fetched in the explicit fetch step and verified, never in the tree, and Zephyr's build runs as a subprocess with a deadline. Only the Zephyr targets of the top-level build invoke it; the core build and the host suites of `make gate` do not know the workspace exists, and a Zephyr target without its workspace refuses by naming the missing input.

### What `make board` runs

The board's runner is the bare-metal port's (section 24, "Unattended control"): it identifies, loads and resets through the debugger and takes its verdict from the console in the run format of `spec/run`. The Zephyr firmware writes that format through Zephyr's UART driver and keeps the execution identifier in memory the kernel neither copies nor clears. On the Zephyr build the suite runs:

- the port's tests: the clock, the alarm, the idle and the doorbell, posting from a handler and from a thread, a second initialization after the port made the arenas quiet, a fault;
- the shared test of compiled programs and the scripted schedules, whose traces equal `smlm`'s;
- the loop in RAM, the stack limit and the float vectors on the firmware as linked;
- the measurements: C, and U and J for each named load, beside the bare-metal figures;
- with a peer, the radio cases of "Verification". The peer is the host's own Bluetooth, driven by a command-line tool that the toolchain table pins and the runner starts as a subprocess. Without a peer, or when the host refuses the tool the radio, those cases report that no peer was there, never a pass.

### What the port offers a radio stack

Bluetooth's kinds and their names are not designed here. This is what any such driver may rely on from this port and must keep:

1. **The stack runs wholly in Zephyr's contexts.** The engine thread never calls a function of Zephyr's host that can wait.
2. **The driver's storage is its own**, outside every arena and bounded. Bytes from a peer are copied into it in a Zephyr context, after their length is checked against the bound that the kind declares.
3. **Toward the engine** the driver publishes as section 14 prescribes: complete, then the ready flag or a record in its ring, then the doorbell.
4. **From the engine** a function accepts into the driver's storage and returns; the driver's thread hands the bytes to Zephyr and reports once for each acceptance (section 13, "A long operation").
5. **The link is the firmware's.** A holder's end and its device's reset end what the holder began and never the link. The driver starts a reset without waiting and reports quiet when no context of Zephyr's can still reach the holder's state.
6. **At the engine's end** (`smlm_reset_devices`) the driver stops advertising, drops the link and reports quiet once no callback of Zephyr's can reach its storage.

## Invariants

1. **The port owns no hardware.** Holds because its glue includes no device header and calls only the kernel and Zephyr's driver interfaces. Broken by a port file that writes a register or connects an interrupt. Checked by the build check that only a board's erratum file may include a device header, with a seeded include that it catches.
2. **Nothing of the firmware runs below the engine thread but the kernel's idle thread, and nothing shares its priority.** Holds because the firmware's configuration is the port's. Broken by a configuration that adds a thread there, such as a deferred logger. Checked by the record of the built image's threads and priorities that the board suite compares with the port's list.
3. **The alarm fires on the clock's own count.** Holds because the timer's time and `now` are the same kernel count. Broken by a timer set in another unit. Checked by the alarm test.
4. **The bytes lent to the engine never change while it lives.** Holds because the port references no flash interface and the three ranges share no byte. Broken by a backend of ours that writes outside the storage partition, or a partition moved over the firmware. Checked by the build check and the link.
5. **A process's end never ends the link.** Holds because the link's state is in Zephyr's host and the driver's own storage, and a reset touches only the holder's state. Broken by a driver whose reset disconnects. Checked by the lamp's fault case.
6. **No Zephyr type or name crosses to programs or to `smlmicro.h`.** Holds because only the module's glue includes Zephyr's headers. Checked by the existing build check on vendor headers, extended to Zephyr's.

## Interfaces

- **To the engine:** the port interface of section 14, unchanged.
- **To Zephyr:** the kernel's threads, timers, semaphores and tick count; its UART, GPIO and Bluetooth host interfaces; the module, devicetree and linker hooks of its build.
- **To the firmware's build:** `runtime/ports/zephyr` as a module, the archive as a prebuilt library, and the top-level targets that build and run it.
- **To the host:** the runner and the run format of section 24, and the peer tool.

## Concurrency and failure

- **Every context above the engine thread** is to the engine what an interrupt handler is on bare metal, and the same rules cover it. A thread of a driver can block halfway through its work, which a handler cannot; the rule that a publication is complete before it is published already covers that.
- **Quiet** (section 14) is made by the port from the engine thread: it stops the timer, after which on one core its expiry is not running; tells each driver to stop publishing and waits, on the doorbell, for each to say so; and clears its copy of the engine pointer. A reset of the system starts Zephyr's own initialization, which leaves no publisher before the port stores the pointer.
- **A program's fault** is confined to its process as on every target.
- **A fault in native code**, Zephyr's host or controller included, or a stack overrun, reaches the kernel's fatal error hook; the port's handler writes the run format's fault block from the frame the kernel hands it and stops. The whole firmware has failed, as on bare metal.
- **The engine starved** by load above it: nothing of the engine is broken; its thread's watchdog feeding stops and the firmware's policy decides.
- **A full ring or a full driver's storage** under a peer that sends faster than a program takes: a counted loss or a refusal, as for any device.
- **A settings write that fails** is Zephyr's host's to report; the engine is unaffected.
- **A missing workspace, toolchain or peer tool** refuses the target that needs it, before any build or load.

## Security

Section 3's trust model is unchanged, and so is section 24's for the board: one image, one trust domain. Two things are added.

**A remote input.** Bytes from the air are untrusted. They are parsed first by Zephyr's controller and host, which are native code with the firmware's whole authority: a defect there is a defect of the firmware, reachable by anyone in radio range, which the bare-metal port does not have. What reaches a program has passed the driver's length check and is parsed by the program's own patterns, in a process that a malformed value can at worst fault. Who may connect, pair or write is the surface design's decision; this port stores bonds only through Zephyr's settings, in flash that a development image leaves readable through the debugger.

**Load from a peer.** A peer can make the firmware spend processor time up to what the configuration admits; that edge is what U and J are measured at, and a configuration is not accepted without those figures. A peer cannot make the engine spend fuel or memory beyond the bounded storage and rings of the driver.

Text from a peer or from the peer tool reaches a terminal or a log only through the runner's escaping funnel, and the runner's reader of the tool's output is bounded and has a fuzz target.

## Verification

Each passing case is paired with a seeded fault that proves the code under test ran.

- **Clock and alarm.** Readings never decrease while the alarm fires and the radio advertises; an alarm for a passed time stops at once; a replaced alarm stops only at the new time; `SMLM_NEVER` never fires. Seed: a port that drops a passed time gets no stop, and the bounded wait fails the case.
- **Idle and doorbell.** A post from a second thread wakes an idle engine; a ring placed between the run's return and the idle is not slept through. Seed: an idle that sleeps for the wake time without the semaphore misses the ring, and the case ends at its deadline.
- **Priority.** With a program that never waits, the peer holds a connection for five minutes with reads, writes and notifications. Seed: the engine thread above the host's threads; the peer loses the link or its requests time out, and the case fails.
- **Stop bound.** Stop request to return under each named load is within the bound evaluated from the measured C, U and J. Seed: one thread above the engine that is busy for a known time lengthens the interval by that time, and the check with J left out fails.
- **Loop in RAM, stack, float.** A store into the loop and a call into data each fault with the kernel's record; an overrun of the engine's stack is a fault and the memory below is intact; the float vectors pass on the firmware as linked. Seeds: the loop placed in ordinary data lets the store pass, and the run says so; a second thread that uses the FPU with register sharing off changes an operand, and the vectors fail.
- **Flash.** A firmware that reaches the slot or the storage partition fails its link; glue that references the flash interface fails the build check; after a pairing that stores a bond while a program runs, each admitted image's digest still equals its catalog entry's. Seeds: an image placed in the storage partition; a seeded reference.
- **The image holds what it must.** Seed: an option that conflicts with the FPU's drops it, and the check after configuration names the missing part.
- **Without Zephyr.** The host suites pass on a gate host that has no workspace. Seed: a Zephyr target run there refuses by name and builds nothing.
- **Radio**, with a peer: the advertisement is seen; a connection is made, read, written and notified through; after a disconnect a second one is made. A peer that is absent is reported as absent.
- **The lamp.** A write from the peer changes the lamp; the lamp's process is made to fault; the peer's next read succeeds on the same link, and the restarted process serves the next write. Seed: a driver whose reset drops the link; the peer sees the disconnect and the case fails.
- **Copies.** A counting test on the host, with Zephyr's side faked, holds a peer's write to the two copies of "Costs". Seed: a driver that copies through a second buffer fails it.

## Costs

- **`now`** is one kernel call, which locks interrupts while it reads the counter; **`alarm`** one start or stop of a kernel timer; **the idle** one take of a semaphore. Each is in the board's figures.
- **A switch away from the engine thread** saves and restores its floating-point registers once it has used them.
- **Time** has the kernel's tick as its resolution.
- **A write from a peer** is copied twice: from Zephyr's buffer into the driver's storage, and from there into the receiving process, which is the copy isolation requires. A notification is copied once from the process into the driver's storage, and Zephyr copies it into its own buffer.
- **Flash and RAM** of Zephyr with its Bluetooth, which the board's section states beside what is left.
- **Processor time** that the radio side takes from programs: U, by load.

## Alternatives considered

- **The engine above Zephyr's threads, yielding by sleeping between slices.** Rejected: how long to sleep is a second scheduler beside the kernel's, and a program that never waits would delay the host by a slice every time.
- **The engine between the host's threads and the work queue for long work.** Rejected: a program that never waits would starve a pairing's key arithmetic for good, so one app could deny pairing to the device.
- **The engine on the main thread or a shared work queue.** The first leaves its stack and priority to the application's defaults; section 14 already excludes the second.
- **The port's own counter channel and interrupt for the clock and the alarm**, as on bare metal, at a priority below the radio's. Rejected: the counter has one reading protocol with state, which Zephyr's driver also runs from its handlers (section 24, "Clocks and time"), so a second reader breaks both; it would be board code in a port that otherwise has none; and it buys microsecond time for programs, which nothing of the example needs.
- **The kernel's cycle counter for `now` with a kernel timer for the alarm.** Rejected: two counts, and the alarm's contract is stated on one ("Clock, alarm and idle").
- **Zephyr's message queue for posted records.** Rejected: the engine's rings already take a record from a handler without waiting, and a kernel queue in front of them would be a second copy of each record and a second place where a loss is counted.
- **A memory protection region of our own for the loop.** Rejected: the kernel's table of regions is not an application's to extend, and its region for functions in RAM is the same protection.
- **A second archive built for Zephyr's default ABI, without the FPU's registers in calls.** Rejected for our firmware: a second set of helper routines to qualify for one core, and `f32` steps that pass their operands through integer registers. It remains what a product with such a Zephyr does.
- **Zephyr and the runtime built by one clang.** Zephyr v4.5.0's `cmake/toolchain` lists no LLVM variant for it, and its releases are tested with its own toolchain. Not taken; it would remove the second helper qualification.
- **Nordic's closed controller.** Not in Zephyr's tree, under a license that limits the firmware to Nordic's chips, and without support for this board revision since its v3.0.0 (`records:research/2026-12-24-bluetooth-on-the-nrf54l15.md@2f0f32b`). The owner's decision if the open controller fails.
- **A bare-metal radio driver of our own that only advertises.** Withdrawn by the owner's decision: it can never accept a connection.
- **Writing the app slot from the firmware, between radio events.** Rejected with section 28's reasons, and here it would also rewrite an image under a live engine unless the engine ended first, which ends the program the phone is talking to anyway.

## Risks and open questions

- **A connection may not hold on Engineering B silicon** (tracker `zephyr_bluetooth_connection_nrf54l15`). What stands if it fails: the port itself, with the engine under Zephyr, the kernel's clock, alarm and idle, memory, the build and the board suite, which the M55 board's Zephyr port needs alike; and advertising, which is shown. What falls: the driver's board cases, the lamp, and U and J under a connection. The next step is then a production nRF54L15 DK, which shows whether the silicon is the cause and needs no change of the port; Nordic's controller is a decision of license and is the owner's.
- **The peer.** The radio cases need the host's Bluetooth, which its operating system grants by a person's hand; the same tracker item holds the question.
- **U and J are unmeasured.** The bound is a form until the board gives its figures (tracker `zephyr_stop_bound_under_radio`).
- **An app slot on this board** is reserved in the flash map and not offered: section 28 names two boards. Whether the Zephyr firmware of this board becomes a ready-made firmware is the owner's (tracker `zephyr_nrf54l15_app_slot`).
- **The toolchain to pin.** Zephyr v4.5.0 names an SDK release that has no build for one of the development hosts (tracker `nrf54l15_zephyr_version`).
- **Helper routines of Zephyr's toolchain** may fail section 9's vectors; the runtime's own routines then stand in, at their cost in cycles.
- **The surface.** Where a program's table of services is stated, how several peers map to processes and what pairing a device asks are open until the surface is designed; requirement 5 of "What the port offers a radio stack" is the only one of them this section fixes.
