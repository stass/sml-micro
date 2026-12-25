# 30 The Zephyr port, with a radio stack beside the engine

## Decisions every reader needs

- **Under Zephyr the port is a guest of the kernel and owns no hardware.** It is one thread, a few kernel objects and calls of Zephyr's drivers. It installs no interrupt handler, takes no interrupt priority, claims no timer channel and no peripheral, programs no memory protection region and writes no flash. Each thing the bare-metal port and Zephyr's Bluetooth both claim on the nRF54L15 (section 24, "Under Zephyr") is then Zephyr's alone, and there is no list of clashes to settle one by one.
- **The engine thread is the lowest thread of the firmware above the kernel's idle thread.** A thread of Zephyr's that is ready runs before it, so a program that computes takes only the processor time Zephyr leaves. A program still touches the radio's timing through the kernel calls its work causes, each of which masks interrupts for a short stretch; their length is bounded by the port and measured against what the controller allows.
- **Fuel bounds the engine's own work as on every target; the time on the wall has no guarantee under Zephyr.** Nothing of ours bounds Zephyr's code. The board states, for each load it names, the longest stop it measured, in the form P + (C + J) / (1 − U) of section 16, "Under a kernel".
- **The clock is the kernel's tick count, the alarm one kernel timer on the same count, the idle a wait on the doorbell, which is a kernel semaphore.** The port reads no counter of its own and never puts the processor to sleep: the kernel's idle thread does.
- **No image lies in the flash that changes while an engine lives.** Zephyr's settings write its storage partition, and the port references no flash interface. That the rest of the native code writes nowhere else is a premise, checked on the firmware as built. A program is replaced only in a start that has no engine and no radio: the load mode of the ready-made firmware (section 28), whose writer is the one part of ours that writes flash, and writes the app slot alone.
- **One archive for a core.** The runtime archive that clang builds for the bare-metal port of the same core is the one Zephyr's build links, as a prebuilt library; the firmware's configuration states the same ABI. The core build and `make gate`'s host suites never need Zephyr.
- **A radio stack is a driver that lives in Zephyr's threads and posts to the engine.** The link to a peer belongs to the firmware, not to a process: a process that faults is restarted and the peer stays connected, and the firmware, not a device's reset, ends the link. No type or name of Zephyr reaches a program, `smlmicro.h` or a user. What a program sees of Bluetooth is section 31's and not this section's.
- **Unproven: a connection on the board at hand.** Zephyr's sample starts and advertises and the radio sends and receives; no peer has connected ("Risks and open questions" says what falls if none can).
- **Lights and analog inputs are drivers of ours over Zephyr's PWM, ADC and SPI interfaces.** The firmware's devicetree gives each pad to a block, and nothing is written for a chip. A color strip's frame goes out as one SPI transfer that returns at once; Zephyr's own strip drivers, which copy the frame and return after it, are not used.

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
| No program takes processor time from the radio or its host, and what a program's kernel calls mask is bounded and measured | A busy app drops the phone |
| What the radio side costs the engine is measured and stated for each load, as a measurement | A stop bound that is true only with the radio off |
| The engine's contracts of section 14 hold unchanged: one engine thread, the clock, the alarm, the queues, quiescence | A second engine behavior that only one port has |
| The bytes of an admitted image never change while its engine lives (section 14, "Who owns the memory") | A stored bond rewrites flash under the interpreter |
| A fault of a process is confined as on every target, and the link outlives it | The owner's case fails: the phone disconnects when the lamp crashes |
| The core build, the host suites and a firmware user without Zephyr need nothing of Zephyr | Every checkout needs a second build system |
| Nothing of Zephyr's data model reaches programs (section 3's seam rule) | Programs that run on one host only |

Left out: Bluetooth's surface for programs, with its kinds, names, table of services and pairing policy, which section 31 designs and the owner decides; a `Store` backend over Zephyr's settings; sleep modes beyond what the kernel's idle does by itself; TrustZone's split; several engines; a second core.

## Overview

### A guest of the kernel

The bare-metal ports own their machine: they write the vector table, choose priorities, read a counter and execute the sleep instruction. Under Zephyr every one of those belongs to the kernel or to a driver of Zephyr's, and two owners of one register is the shape of each clash the measurement found. The port therefore asks the kernel for what it needs and touches no hardware:

| The port needs | It takes |
|---|---|
| A place to run | One thread of its own, statically declared, with its own stack |
| `now` | The kernel's tick count |
| `alarm` | One kernel timer, set to an absolute tick |
| The doorbell and the idle | One kernel semaphore that holds at most one |
| Memory | Sections of Zephyr's link: the arenas, and the interpreter's loop in the kernel's region for code in RAM |
| A console, pins, a radio | Zephyr's drivers and its Bluetooth host, behind drivers of ours (section 13) |

What follows from it:

- **Interrupt priorities.** The port has no handler, so it has no priority to place. The alarm's firing comes from the kernel's timer, in the kernel's clock interrupt, below the lower link layer.
- **Timers.** The port uses no channel or line of a hardware counter. Which counter the kernel's clock runs on, who starts it and who may stop it are Zephyr's.
- **Sub-modes of power and the sleep instruction.** The kernel's idle thread sleeps; the controller asks for constant latency around its events. The port asks for neither, except in a board's own reset sequence (section 24).
- **Memory protection.** The kernel programs the unit. The port places the loop in a region the kernel already maps as code ("Memory").

A board's file may hold two things more. One is a write that the silicon's errata require and that Zephyr does not make: a fact of that silicon, stated in the board's section with its erratum, made once at boot through the vendor's own predicate, and sharing no register with anything Zephyr writes. The other is what the run format wants of a boot in the chip's own terms, the reset reasons, read and cleared once, and whether a watchdog runs.

### The engine thread and its priority

The host loop of section 14 runs on one thread that the port declares. Its priority is the lowest a thread of the firmware may have above the kernel's idle thread, and it is preemptible. The firmware's configuration, which is ours, places no other thread at that priority or below it, a deferred logger included, so the kernel's time slicing among equal priorities never applies to it.

**What the priority gives.** A thread of Zephyr's that is ready runs before the engine, and a handler runs at once, except while interrupts are masked. In Zephyr v4.5.0 the host's receive thread and the controller's are cooperative, and the work queue for long work, which runs a pairing's key arithmetic, is preemptible at a middle priority [H53, `subsys/bluetooth/host/hci_core.c` line 157, `subsys/bluetooth/controller/hci/hci_driver.c` lines 1025 and 1032, `subsys/bluetooth/common/long_wq.c` line 42]; all are above the engine. So a program that never waits takes only the processor time that Zephyr leaves. The engine was built to be preempted so (section 14, "Ports"): the stop flag and the rings are single words exchanged without waiting, and what the preempting code published is visible when the engine runs again.

**What it does not give.** The interpreter masks no interrupt and holds no lock, but the kernel calls that the engine thread makes do: the clock's reading, the alarm, the doorbell, a driver's signal to its own thread. Each masks interrupts for a short stretch, the lower link layer's among them, since this build places no interrupt above the kernel's mask. A program decides how often such calls happen and never how long one lasts. Two obligations follow, and the priority alone gives neither:

- **A bound on length.** The longest masked stretch of any call the engine thread makes is measured on the board and must fit what the controller allows ahead of its events; the board's suite runs programs that call drivers and wait in short turns, not only programs that compute (tracker `zephyr_radio_beside_the_engine`).
- **Nothing of Zephyr's waits for the engine.** No thread, callback or work queue of Zephyr's waits for an action of the engine thread or for something held across an engine's wait ("Posting, and drivers in threads").

The engine's own slices stay as on bare metal: a run under a grant of fuel and a deadline, then the firmware's work on the engine thread, then the idle. Under Zephyr the slice does not share the processor with native work, which preempts; it bounds how long the engine thread's own duties wait: a host post or take, a health reading, making the arenas quiet.

### The stop bound

Fuel bounds the engine's own work, C, by construction, as on every target. The time on the wall adds whatever runs above the engine meanwhile, and no construction of ours bounds that: it is Zephyr's code, driven by a peer. Section 16, "Under a kernel", gives the form in which a board states what it measured, P + (C + J) / (1 − U), and what U and J mean. On this port:

- **P is zero** for the publication: one core, so a request stored by a handler or by a thread that preempted the engine is visible to the engine's next poll. How late a handler runs after its hardware event is not in P and is reported apart.
- **C** is `POLL` × R + B + E, with R, B and E measured in the Zephyr build with the radio off, since its code lies elsewhere in flash and shares the code cache with Zephyr's. B and E include the port's `now` and `alarm`, which are kernel calls here.
- **What the board gates is the claim itself**: the time from a stop request to the return, the longest seen under each load the board's section names, mixed loads among them.
- **U and J describe that measurement; they do not prove it.** They are taken from the lengthening of a fixed stretch of engine work whose time with the radio off is known, which counts handlers as well as threads. The kernel's own accounting of a thread's run time cannot be used: it charges a handler's time to the thread it interrupts [H53, `kernel/usage.c` lines 99 to 123; `kernel/thread.c` lines 1371 and 1382].

So the stop bound under Zephyr is weaker than the bare-metal one in kind: a measured envelope for the loads a test produced, at the edge of what the firmware's configuration admits from a peer (the shortest connection interval, the longest packets, the fastest writes), and no promise for a load nobody measured. A load at which U reaches one starves the engine: its processes make no progress while the radio goes on.

What waits for a stop is less than on bare metal, since native work preempts the engine and does not wait for it to return. What remains is the engine thread's own duties above and the age of the engine's clock value, from which a program's timeout counts (section 14, "The clock").

**After a hang the watchdog resets the board**, and the program starts again; a phone has to connect anew. The chip's watchdog, through Zephyr's driver, is fed by the loop on the engine thread, with a limit of about 8 seconds, above the longest stop measured under the radio, so that it sees each of the cases that follow. A firmware without it, the port's tests among them, stays as it is until somebody resets the board. With the engine thread stuck or starved, Zephyr goes on and a phone stays connected to a program that is dead. With interrupts masked for good, or after a fatal error, the radio stops too and the link drops. The feeding makes the watchdog's next decision a wake source beside the engine's wake time (tracker `host_loop_wakes_for_watchdog`). It is built after the lamp (tracker `zephyr_firmware_watchdog`). The ready-made firmware of section 28 is built on that watchdog: it feeds it from its loop in both of its modes, and a start that the watchdog's reset caused is a load mode.

### Clock, alarm and idle

**The clock** is the kernel's count of ticks since boot: 64 bits, starting at zero, never set by software, counting through the kernel's sleep. `tick_hz` is the kernel's tick rate, a constant of the build that the board's Zephyr configuration fixes; section 14 admits any rate from 1,000 to 1,000,000,000. A board whose kernel ticks more coarsely than its bare-metal counter gives programs a coarser clock under Zephyr, with every duration rounded up as section 14 states, and the board's section says so.

**The alarm** is one kernel timer set to an absolute tick of that same count; its expiry, which the kernel runs in its clock interrupt [H53, `kernel/timer.c` lines 72 and 129], calls `smlm_request_stop` and nothing else. `SMLM_NEVER` stops the timer. For a time already reached the port requests the stop within the call. One count serves both because the alarm's contract is stated on the clock (section 14, "The alarm"): the engine arms once for a deadline and does not arm again for the same one, so a timer on another count that fired a moment before the clock read the deadline would leave that deadline unserved.

**The doorbell** is a kernel semaphore that holds at most one. Ringing gives it, from a context in which the kernel permits that. The loop clears it by taking it without waiting, before each run. **The idle** takes it with the run's wake time as an absolute timeout on the clock's count, or without a timeout for `SMLM_NEVER`, and returns without waiting when the wake time is already reached. The kernel makes the test and the sleep one step, which is the idle primitive section 14 asks for, and a ring ends the wait. While the engine thread waits and nothing else is ready, the kernel's idle thread runs and decides how the processor sleeps.

In logical time the scripted mode supplies the clock from its schedule, as on every port, and uses none of the three.

### Posting, and drivers in threads

`smlm_post_isr` and `smlm_request_stop` are called from Zephyr's contexts: a callback that one of Zephyr's drivers makes from its interrupt handler, the kernel timer's expiry, or a thread of a driver of ours. Each context that posts has a ring of its own, which section 14 gives every producer, so the port has no exclusion among producers to provide and masks nothing for a post. The port's post is one call that publishes the record and then rings the doorbell, so no driver can publish and leave the engine asleep; a post that finds the ring full rings nothing, since each record in the ring has rung. The ring masks interrupts for the semaphore's own short stretch and never waits.

A driver of ours that sits on a Zephyr subsystem whose calls can wait, as a Bluetooth host's can, keeps a thread of its own for those calls. Section 13's contract for the driver's functions is unchanged: the engine calls them on the engine thread, they never wait, with the one exception that "Lights and analog inputs" states, and what a handler or a thread of the driver writes for the engine is complete before it is published and read at an intake. The driver as a whole keeps one rule of progress: no callback and no shared work queue of Zephyr's waits for the engine, and no context of the driver holds what a completion needs while it waits for that completion. Without it a reset could never become quiet, and Zephyr's shared queue would stop with it.

### Lights and analog inputs

Section 29's kinds need nothing that invariant 1 does not already give: **each is a driver of ours over one of Zephyr's driver interfaces, and the firmware's devicetree is where a board gives a pad to a block.** The port writes no register of a PWM unit, a converter or a serial controller, so none of this is written for a chip. A board under Zephyr adds devicetree nodes to its firmware and rows to its table (section 13), and a program and its project file are what they are on every other port.

| Kind | Zephyr's interface | What the driver of ours adds |
|---|---|---|
| `Pwm.output` | PWM: a period and a pulse, in nanoseconds, for one channel | Section 29's refusals, its rule that an output has its counter to itself, and the ends |
| `Analog.input` | ADC: one conversion of one channel | The two scales, by the full scale that the board's table states |
| `ColorLed.strip` | SPI: a transfer that returns at once and calls back when it has ended | Section 29's library, whose four port functions are written once for this port |
| The chip's temperature, if section 29 admits the kind | Sensor: the temperature of the die | The unit |

**A PWM output.** Zephyr's call takes section 29's two numbers as they are, and does not wait. A unit of the nRF54L15 has one period for all of its channels [H53, `drivers/pwm/pwm_nrfx.c:107-143`], which is the case section 29's rule of one output to a counter is for, so the firmware's devicetree connects one channel of each unit. A pad that the devicetree gives to a channel is that channel's from the firmware's start. Two things follow. A level on such a pad, which is `Pin.output` under the same name, goes through the channel as a high time of 0 or of the whole period, both of which section 29 makes exact and Zephyr's driver makes by setting the pad [H53, `drivers/pwm/pwm_nrfx.c:239-249`]; the load's rule that a pad has one unit keeps the two kinds from meeting. And where section 29 says that a pad is not driven, before the first `set` and after an end of `release`, the pad is in the state in which Zephyr's driver leaves a channel that makes no wave, a level that the board's table states for the entry.

**An analog input, and the temperature.** Zephyr's plain call returns when the conversion is done [H53, `drivers/adc/adc_nrfx_saadc.c:615`; `drivers/sensor/nordic/temp/temp_nrf5.c:75`], and the engine thread sleeps until then while the kernel runs what else is ready; its other ADC call returns at once and signals the end [H53, `drivers/adc/adc_nrfx_saadc.c:640`]. Which one the driver uses follows the owner's answer on section 29's read (tracker `analog_read_in_one_call`). If a read is one call, it is the plain call, and that is the one wait that a driver's function makes on the engine thread, admitted because **the call's end depends on the chip alone, and its longest time, measured on the board under a connection, fits the step's price.** If a read is a start and a take, it is the call that signals, and no function of ours waits. A call whose end depends on a bus, a peer or a length that a program chooses is in either case a long operation, with a callback or a thread of the driver's ("Posting, and drivers in threads").

**A color strip.** The generator of section 29 is an SPI controller of the devicetree whose data line alone is connected to a pad. Section 29's four port functions are written once over Zephyr's SPI interface and serve every board whose controller transfers from memory without the processor:

- *Store a pixel* expands it into the bytes that the controller sends, several of its bits for one bit of the wire. The frame is in that form and there is no other.
- *Start a frame* is one transfer of the frame's first *n* pixels, which returns at once [H53, `include/zephyr/drivers/spi.h:1234`; `drivers/spi/spi_nrfx_spim.c:188`].
- *Report an end* comes after the transfer's callback and the latch time, which the kernel's timer measures; its expiry posts to the engine from a context that "Posting, and drivers in threads" already has.
- *Turn the frame off* writes the form of a dark pixel.

The radio's handlers, which preempt everything of ours, stretch no pulse, because no pulse is made by the processor; they can only delay the report, and with it the moment the frame is the program's again. A controller that leaves a gap between bytes, cannot run with its clock line unconnected, or rests its data line high makes no generator, and its board's table has no strip; whether the nRF54L15's does is measured before the driver is built ("Risks and open questions").

Zephyr's own drivers of color LEDs are not used. Its interface takes an array of colors, expands it into a second buffer of the driver's, and returns after the transfer and the latch [H53, `drivers/led_strip/ws2812_spi.c:116`, `:184`, `:262`]. Called on the engine thread, a panel of 256 pixels would stop the engine for 8 ms at every frame; behind a thread of ours a strip would be stored three times, as the program's frame, as Zephyr's colors and as its bytes, and the expansion would be work of the strip's length at every `show`. Section 29's contract (a store of constant work, a start that returns, one frame with one owner) is what the SPI interface gives without them.

### Memory

**Arenas** are ranges that the port's link reserves in Zephyr's RAM and the kernel neither copies nor clears; the engine clears what it hands out (section 14, "Reservation"). They hold no device's buffer.

**Stacks.** The engine thread's stack is the runtime's static bound plus the port's functions, the kernel calls they make and one exception frame with floating-point state. Interrupt handlers run on the kernel's own stack, so their nesting is not in that bound. The kernel's stack limit on each thread turns an overrun into a fatal error ("Concurrency and failure").

**The loop in RAM.** Where a board runs the interpreter's loop from RAM (section 9, "The goto loop in RAM"), the loop and its table are placed in the kernel's region for functions in RAM, through the hook that Zephyr's link gives a module for that region [H53, `cmake/modules/extensions.cmake` line 1800]. The kernel copies the region at boot and maps it for reading and executing and not for writing, and with code executed in place it maps the rest of RAM never to execute [H53, `arch/arm/core/mpu/arm_core_mpu.c` lines 86 to 97; `include/zephyr/arch/arm/mpu/arm_mpu_v8.h` lines 182 to 187 and 247 to 250]. That is the protection the bare-metal port programs itself (section 24, "What RAM may be executed"), obtained without a region of ours. A board whose Zephyr has no such region builds with the loop in flash.

### Floating point

The firmware's configuration turns on Zephyr's FPU support with the hardware ABI, which brings register sharing among threads with it [H53, `arch/arm/core/Kconfig` lines 325 to 346], so Zephyr's objects carry the ABI of the archive from the first firmware that links it. The port sets the modes of section 14 on the engine thread before `smlm_init`. The option alone does not establish section 14's contract: the engine's operands and control modes must survive every interrupt and every switch, the compiler's own use of the registers in Zephyr's handlers included, and the board qualifies that under the radio's interrupts. The firmware is ours, so its configuration follows the archive; a product whose Zephyr is built for another ABI builds the archive for that ABI, as section 14's rule already says.

Zephyr's toolchain makes the final link, so the compiler's helper routines and the four memory functions resolve to its libraries, not to those the bare-metal link qualified. This build therefore qualifies its floating-point helpers itself, by the float vectors of section 9 on the firmware as linked, and takes the runtime's own routine for any that fails (section 14, "Building the runtime").

### Flash

The firmware's flash has three ranges that share no byte: the firmware with the images linked into it, the range kept for an app slot (section 28), and Zephyr's storage partition. The link fails when the firmware reaches either of the others.

- **Zephyr's settings write the storage partition while an engine lives**: an identity at the first start, a bond at a pairing, and what a bonded peer changes in its subscriptions. They go through Zephyr's flash driver, which has the controller place the write. The controller makes room by aborting radio activity, and guards against requests so frequent that they starve a connection's events [H53, `drivers/flash/soc_flash_nrf_rram.c` lines 243 to 256; `subsys/bluetooth/controller/flash/soc_flash_nrf_ticker.c` lines 158 and 226 to 239]. A write is therefore interference that the controller coordinates, for the radio as for the engine: whether a connection keeps its service through repeated settings writes is part of the board's qualification, and the time enters the engine's figures.
- **No image lies in the storage partition, and nothing of ours writes flash while an engine lives.** What section 14 requires is that the bytes lent to the engine do not change, which is narrower than "flash does not change". For the port it holds by construction: its glue references no function of Zephyr's flash interface, which a build check keeps. The one reference of ours is the slot's writer in the ready-made firmware, which the check admits by name and which no start with an engine reaches. For the rest of the native code it is a premise: Zephyr's settings are trusted to write their partition alone, and in this configuration the kernel's memory protection does not stop a write to flash [H53, `include/zephyr/arch/arm/mpu/arm_mpu_v8.h` lines 208 to 217]. The integrated firmware's storage mapping is checked, and the digests of the admitted images after writes are independent evidence.
- **The app slot is written only in the load mode of the ready-made firmware** (section 28, "The loader over a serial port"): a start that creates no engine, never opens the controller and starts no settings, so that the slot's writer is the only writer of flash in it. It writes through a flash area that is the slot's range and no other, and Zephyr's flash map refuses a range outside an area [H53, `subsys/storage/flash_map/flash_map.c`, lines 54 to 73]. This memory has no erase of its own: a unit of 4,096 bytes is erased by a fill with the erased value [H53, `drivers/flash/soc_flash_nrf_rram.c`, lines 444 to 460 and 499 to 501; `dts/vendor/nordic/nrf54l_05_10_15.dtsi`, line 778]. A write is of whole blocks of 16 bytes at a multiple of 16 [the same driver, lines 425 to 440], so the load mode fills the last block of an image and of the header with erased bytes, and with the buffer of one block that is the driver's default the driver has committed the memory's buffer when such a write returns [lines 112 to 173; `drivers/flash/Kconfig.nrf_rram`, lines 25 to 33]. The driver has the controller place a write only when the controller's ticker is initialized, which the opening of the controller does [the same driver, line 300; `subsys/bluetooth/controller/flash/soc_flash_nrf_ticker.c`, line 284; `hci/hci_driver.c`, line 1008; `ll_sw/ull.c`, line 647]; a board measurement confirms it. Every reset the load mode makes is this board's sequence of section 24, constant latency before the request, which Zephyr's own reboot does not give. So a new program ends the connection: the reset that enters the load mode drops the link without a disconnect. Loading over the radio stays left out, as section 28 leaves it, and a firmware other than the ready-made one has no load mode and no writer. The slot's range on this board lies in what Zephyr's own map of the chip calls its second image partition, 712 KiB at 0xC2000 [H53, `dts/vendor/nordic/nrf54l15_cpuapp_partition.dtsi`]; `spec/slot` fixes its place and capacity there.
- **A `Store` backend** (section 14, "Persistent store") on this port binds to Zephyr's settings in a thread of its own. It is not part of this design.

Whether a fetch or a read elsewhere in RRAM stalls while a word is written is unverified until measured.

### Building

The runtime archive is the one the bare-metal port of the core uses: built by the runtime's clang with the core's CPU, floating-point unit and ABI flags, with no Zephyr header in sight. The port is a Zephyr module in `runtime/ports/zephyr`: its glue, which Zephyr's toolchain compiles as plain C (section 14), a board file for each board, and the import of the archive as a prebuilt library. The two compilers give an enumerated type different widths, so none crosses between the glue and the rest of the port, which the runtime's compiler builds with the archive; the glue also gives the names under which the Arm run-time ABI calls the four memory functions, which Zephyr's minimal C library lacks. Zephyr's build makes the final link. A missing part fails that link or a test; what neither shows is an option that a conflict changed while the build succeeded. So the port states the options it relies on, the stack limit, the memory protection and the kernel's record of a fault among them, and the build fails when the resolved configuration differs.

The Zephyr workspace and its toolchain are pinned inputs, fetched in the explicit fetch step and verified, never in the tree, and Zephyr's build runs as a subprocess with a deadline. Only the Zephyr targets of the top-level build invoke it; the core build and the host suites of `make gate` do not know the workspace exists, and a Zephyr target without its workspace refuses by naming the missing input.

### What `make board` runs

The board's runner is the bare-metal port's (section 24, "Unattended control"): it identifies, loads and resets through the debugger and takes its verdict from the console in the run format of `spec/run`. The Zephyr firmware writes that format through Zephyr's UART driver, polled, with Zephyr's own log and banner off. On the Zephyr build the suite runs:

- the port's tests: the clock, the alarm, the idle and the doorbell, posting from a handler and from a thread, a second initialization after the port made the arenas quiet, a fault;
- the shared test of compiled programs and the scripted schedules, whose traces equal `smlm`'s;
- the loop in RAM, the stack limit and the float vectors on the firmware as linked;
- the measurements: C, the longest stop under each named load, and the masked stretches of the engine thread's kernel calls, beside the bare-metal figures;
- with a peer, the radio cases of "Verification". The peer is the host's own Bluetooth, driven by a command-line tool that the toolchain table pins and the runner starts as a subprocess. Without a peer, or when the host refuses the tool the radio, those cases report that no peer was there, never a pass.

### What the port offers a radio stack

Bluetooth's kinds and their names are not designed here. This is what any such driver may rely on from this port and must keep:

1. **The stack runs wholly in Zephyr's contexts.** The engine thread never calls a function of Zephyr's host that can wait.
2. **The driver's storage is its own**, outside every arena and bounded. Bytes from a peer are copied into it in a Zephyr context, after their length is checked against the bound that the kind declares.
3. **Toward the engine** the driver publishes as section 14 prescribes: complete, then the ready flag or a record in its ring, then the doorbell.
4. **From the engine** a function accepts into the driver's storage and returns; the driver's thread hands the bytes to Zephyr and reports once for each acceptance (section 13, "A long operation").
5. **A device's reset ends a holder's state and nothing else.** The engine's call is the same whoever ended and for whatever reason (section 13), so it never touches the link, the advertising or Zephyr's callbacks. It ends what the holder began, and the next holder receives nothing of the old one's: no input, outcome or count. The driver starts it without waiting and reports quiet when no context of Zephyr's can still reach the holder's state.
6. **The link is the firmware's, and so is its end.** When the firmware makes the port quiet (section 14, "Quiescence"), it retires the radio service itself, whether or not any app held a device: it stops advertising, drops the link and waits until no callback of Zephyr's can reach the driver's storage or the engine.

## Invariants

1. **The port owns no hardware.** Holds because its glue includes no device header and calls only the kernel and Zephyr's driver interfaces. Broken by a port file that writes a register or connects an interrupt. Checked by the build check that only a board's file may include a device header, with a seeded include that it catches.
2. **Nothing of the firmware runs below the engine thread but the kernel's idle thread, and nothing shares its priority.** Holds because the firmware's configuration is the port's. Broken by a configuration that adds a thread there, such as a deferred logger. Checked by the record of the built image's threads and priorities that the board suite compares with the port's list.
3. **The alarm fires on the clock's own count.** Holds because the timer's time and `now` are the same kernel count. Broken by a timer set in another unit. Checked by the alarm test.
4. **Nothing of ours changes the bytes lent to the engine.** Holds because the port references no flash interface, the slot's writer runs only in a start without an engine, and the three ranges share no byte; that Zephyr's own writers stay in the storage partition is the premise of "Flash". Broken by a backend of ours that writes outside the storage partition, a call of the slot's writer from a start that has an engine, or a partition moved over the firmware. Checked by the build check with its one admitted reference, the link, the storage mapping of the built firmware and the digests after writes.
5. **A process's end never ends the link.** Holds because the link's state is in Zephyr's host and the driver's own storage, a reset touches only the holder's state, and only the firmware's quiet retires the radio. Broken by a driver whose reset disconnects. Checked by the lamp's fault case.
6. **No Zephyr type or name crosses to programs or to `smlmicro.h`.** Holds because only the module's glue includes Zephyr's headers. Checked by the build check that only the glue includes Zephyr's headers, with a seeded include that it catches.

## Interfaces

- **To the engine:** the port interface of section 14, unchanged.
- **To Zephyr:** the kernel's threads, timers, semaphores and tick count; its UART, GPIO, PWM, ADC, SPI, sensor and Bluetooth host interfaces; the module, devicetree and linker hooks of its build.
- **To the firmware's build:** `runtime/ports/zephyr` as a module, the archive as a prebuilt library, and the top-level targets that build and run it.
- **To the host:** the runner and the run format of section 24, and the peer tool.

## Concurrency and failure

- **Every context above the engine thread** is to the engine what an interrupt handler is on bare metal, and the same rules cover it. A thread of a driver can block halfway through its work, which a handler cannot; the rule that a publication is complete before it is published already covers that.
- **Quiet** (section 14) is made by the firmware from the engine thread: it stops the timer, after which on one core its expiry is not running; retires the radio service and every other driver's publishing, and waits, on the doorbell, for each to say so; and clears its copy of the engine pointer. It does so whether or not the apps started. A reset of the system starts Zephyr's own initialization, which leaves no publisher before the port stores the pointer.
- **A fault in native code**, Zephyr's host or controller included, or a stack overrun, reaches the kernel's fatal error hook. The port's hook writes the run format's fault block and says what is missing, as section 24's block does: the kernel may hand no frame, and it has read and cleared the fault status before the hook, so the build keeps the kernel's own record of it. Where no block can be written the run has no result. The hook never returns, since after a return Zephyr may end the faulting thread alone and run on [H53, `kernel/fatal.c` lines 146 to 156]: the whole firmware has failed, as on bare metal, and halts. The ready-made firmware's hook is the same one: it halts, and the watchdog's reset then ends in the load mode (section 28).
- **A full ring or a full driver's storage** under a peer that sends faster than a program takes: a counted loss or a refusal, as for any device.
- **A settings write that fails** is Zephyr's host's to report; the engine is unaffected.

## Security

Section 3's trust model is unchanged, and so is section 24's for the board: one image, one trust domain. Two things are added.

**A remote input.** Bytes from the air are untrusted. They are parsed first by Zephyr's controller and host, which are native code with the firmware's whole authority: a defect there is a defect of the firmware, reachable by anyone in radio range, which the bare-metal port does not have, and the interpreter's isolation does not contain it. What reaches a program has passed the driver's length check and is parsed by the program's own patterns, in a process that a malformed value can at worst fault. Who may connect, pair or write, and what authority outlives a process's restart, is the surface design's decision; this port stores bonds only through Zephyr's settings, in flash that a development image leaves readable through the debugger.

**What a peer can make the firmware spend** is of three kinds, bounded differently. The driver's outstanding storage and rings are bounded by their sizes. The work a write causes in the engine, a process's turns, its allocations and messages, is charged to that app's budgets as any input's is. Native work is outside fuel: the handlers, the host's processing, and the settings writes that a bonded peer causes by changing its subscriptions. Only the firmware's configuration limits it, the board's figures are measured at that limit, and past it the engine starves.

Text from a peer or from the peer tool reaches a terminal or a log only through the runner's escaping funnel, and the runner's reader of the tool's output is bounded and has a fuzz target.

## Verification

Each passing case is paired with a seeded fault that proves the code under test ran.

- **Clock and alarm.** Readings never decrease while the alarm fires and the radio advertises; an alarm for a passed time stops at once; a replaced alarm stops only at the new time; `SMLM_NEVER` never fires. Seed: a port that drops a passed time gets no stop, and the bounded wait fails the case.
- **Idle and doorbell.** A post from a second thread and one from a handler each wake an idle engine; a ring placed between the run's return and the idle is not slept through; a wake time already reached does not wait. The post is moved in small steps over the end of the run and the start of the idle, until some fell on each side of both. Seeds, each of which ends at the runner's deadline: an idle that sleeps for the wake time without the semaphore misses the ring; one that tests a flag and then sleeps, in two steps, misses only a ring that falls between them; and a handler's post that is dropped.
- **Priority and configuration.** The built image's threads and priorities equal the port's list. With a program that never waits, a peer pairs, and then holds its connection for five minutes with reads, writes and notifications. Seeds: a thread placed at the engine's priority fails the comparison; the engine placed above the work queue for long work, and the pairing does not complete; an option that turns the stack limit off, and the build fails naming it.
- **Masked stretches.** The longest masked stretch of each kernel call the engine thread makes, under a program that calls drivers and waits in short turns, is within what the controller tolerates ahead of its events, read from its source; a figure of the port's own is no pass. Seed: a port function that holds the kernel's lock for longer than that.
- **Stop.** The time from a stop request to the return, under each named load and under mixed ones, is within what the board's section states, on windows other than those the figures were taken from. Seeds: a kernel timer's handler that is busy for a known time, and a thread above the engine that is, each lengthen the interval by that time, and the check against the unloaded figure fails for both.
- **Loop in RAM, stack, float.** A store into the loop and a call into data each fault with the kernel's record; an overrun of the engine's stack is a fault and the memory below is intact; the float vectors pass on the firmware as linked, while the radio's interrupts and switches to Zephyr's threads fall between their steps. Seeds: the loop placed in ordinary data lets the store pass, and the run says so; a handler that changes a floating-point register without restoring it makes the vectors fail.
- **Flash.** A firmware that reaches the slot or the storage partition fails its link; glue that references the flash interface fails the build check; the built firmware's settings are bound to the storage partition; repeated settings writes beside a connection's traffic do not drop it, and afterwards it is still served and each admitted image's digest equals its catalog entry's. A load in the load mode leaves every byte of the firmware's range and of the storage partition as it was, and the stored identity is found again after it. Seeds: an image placed in the storage partition; a seeded reference; a slot's flash area declared over the storage partition, which fails the link.
- **Lights and analog inputs.** On a host, against fakes of Zephyr's PWM, ADC and SPI interfaces: section 29's cases of each kind pass through the drivers of this port; a `show` makes one transfer of the frame as it is stored and returns before the transfer ends; `set` and `show` answer `Busy` until the callback and the latch time have both passed. A counting test: a frame is stored once, and a `show` copies and expands nothing. Seeds: a start that waits for its transfer, which the stop case catches; a report at the callback, which frees the frame before the latch; a start that expands, which the count catches. On the board: the wave on an LED's pad has the period and the high time that were set, read from the pad's own input within what the kernel's clock resolves, and a level set on that pad shows no wave (seed: period and pulse exchanged); the longest analog call under a connection is within the price; a strip's pulse widths, measured by an instrument or by a counter of the chip from a board file of the test, are inside the LED's tolerance while the radio holds a connection.
- **Without Zephyr.** The host suites pass on a gate host that has no workspace. Seed: a Zephyr target run there refuses by name and builds nothing.
- **Radio**, with a peer: the advertisement is seen; a connection is made, read, written and notified through; after a disconnect a second one is made. A peer that is absent is reported as absent.
- **The lamp.** A write from the peer changes the lamp; the lamp's process is made to fault with an operation of its own outstanding; the peer's next read succeeds on the same link, and the restarted process serves the next write and receives nothing of the old one's. Seeds: a driver whose reset drops the link, and the peer sees the disconnect; a driver that keeps the old outcome, and the new process receives it.
- **Progress.** With the engine thread held, each callback of the driver's returns and Zephyr's shared work queue runs an item given after it. Seed: a callback that waits for the engine; the item never runs and the case ends at its deadline.
- **The firmware's quiet.** With a notification outstanding and a peer connected, the firmware makes the port quiet: the link ends, no callback runs afterwards, and a second engine initializes. Seed: a quiet that leaves the radio to the devices' resets, with no app started, leaves the peer connected, and the case fails.
- **Copies.** A counting test on the host, with Zephyr's side faked, holds a peer's write to the two copies of "Costs". Seed: a driver that copies through a second buffer fails it.

## Costs

- **`now`** is one kernel call, which masks interrupts while it reads the counter; **`alarm`** one start or stop of a kernel timer; **the idle** one take of a semaphore. Each is in the board's figures, with its masked stretch.
- **A switch away from the engine thread** saves and restores its floating-point registers once it has used them.
- **A write from a peer** is copied twice: from Zephyr's buffer into the driver's storage, and from there into the receiving process, which is the copy isolation requires. A notification is copied once from the process into the driver's storage, and Zephyr copies it into its own buffer.
- **Flash, RAM and processor time** of Zephyr with its Bluetooth, which the board's section states.

## Alternatives considered

- **The engine above Zephyr's threads, yielding by sleeping between slices.** Rejected: how long to sleep is a second scheduler beside the kernel's, and a program that never waits would delay the host by a slice every time.
- **The engine between the host's threads and the work queue for long work.** Rejected: a program that never waits would starve a pairing's key arithmetic for good, so one app could deny pairing to the device.
- **The engine on the main thread or a shared work queue.** The first leaves its stack and priority to the application's defaults; section 14 already excludes the second.
- **The port's own counter channel and interrupt for the clock and the alarm**, as on bare metal, at a priority below the radio's. Rejected: the counter has one reading protocol with state, which Zephyr's driver also runs from its handlers (section 24, "Clocks and time"), so a second reader breaks both; it would be board code in a port that otherwise has none; and it buys microsecond time for programs, which nothing of the example needs.
- **The kernel's cycle counter for `now` with a kernel timer for the alarm.** Rejected: two counts, and the alarm's contract is stated on one ("Clock, alarm and idle").
- **Zephyr's message queue for posted records, or one ring shared by several contexts under the kernel's lock.** Rejected: the engine's rings already take a record from a handler without waiting. A kernel queue in front of them is a second copy of each record and a second place where a loss is counted, and a shared ring needs the lock over the whole post, which is one more masked stretch against the radio.
- **A memory protection region of our own for the loop.** Rejected: the kernel's table of regions is not an application's to extend, and its region for functions in RAM is the same protection.
- **A second archive built for Zephyr's default ABI, without the FPU's registers in calls.** Rejected for our firmware: a second set of helper routines to qualify for one core, and `f32` steps that pass their operands through integer registers. It remains what a product with such a Zephyr does.
- **Zephyr and the runtime built by one clang.** Zephyr v4.5.0's `cmake/toolchain` lists no LLVM variant for it, and its releases are tested with GCC. Not taken; it would remove the second helper qualification.
- **Nordic's closed controller.** Not in Zephyr's tree, under a license that limits the firmware to Nordic's chips, and without support for this board revision since its v3.0.0 (`records:research/2026-12-24-bluetooth-on-the-nrf54l15.md@2f0f32b`). The owner's decision if the open controller fails.

- **Zephyr's WS2812 drivers, the PWM unit's sequence, I2S, and the chip's second core, for a color strip.** Zephyr's SPI strip driver is rejected in "Lights and analog inputs"; its driver that makes each bit with the processor is not offered for this series [H53, `drivers/led_strip/Kconfig.ws2812:53-59`], and the radio's handlers would stretch its pulses. A PWM unit's sequence has the finest timing, a count of 62.5 ns, at 48 bytes for a pixel, but Zephyr's PWM interface plays no sequence, so the port would write the unit's registers and break invariant 1. I2S, of which the chip has one block [H53, `dts/vendor/nordic/nrf54l_05_10_15.dtsi:572`], gives nothing that SPI does not, and fewer boards have it. The second core would need a firmware and a toolchain of its own for a waveform that a serial controller makes.
## Risks and open questions

- **A connection may not hold on Engineering B silicon** (tracker `zephyr_bluetooth_connection_nrf54l15`). What stands if it fails: the port itself, with the engine under Zephyr, the kernel's clock, alarm and idle, memory, the build and the board suite, which the M55 board's Zephyr port needs alike; and advertising, which is shown. What falls: the driver's board cases, the lamp, and the figures under a connection. The next step is then a production nRF54L15 DK, which shows whether the silicon is the cause and needs no change of the port; Nordic's controller is a decision of license and is the owner's.
- **The peer.** The radio cases need the host's Bluetooth, which its operating system grants by a person's hand; the same tracker item holds the question.
- **No stop is guaranteed in time, and none is measured** (tracker `zephyr_stop_bound_under_radio`). The same item holds whether the lengthening of a known stretch separates what runs above the engine well enough to state U and J; until it does, the board states the longest stop alone.
- **What the controller allows a masked stretch to last is unread**, and so is the longest stretch of the kernel calls the engine thread makes (tracker `zephyr_radio_beside_the_engine`). The same item holds whether a connection keeps its service through settings writes, for which the controller aborts radio activity.
- **The ready-made firmware of this board** is section 28's, with its load mode. What is unproven of it is listed there, the write without the controller among it.
- **The surface** is section 31's, and its open questions are the owner's; requirements 5 and 6 of "What the port offers a radio stack" are the only parts of it that this section fixes.
- **Lights and analog inputs, unverified**, each with what settles it (tracker `zephyr_lights_unverified`): that an SPI controller of the nRF54L15 sends a frame at the rates section 24 names with no gap between bytes, with its clock line unconnected and its data line low at rest, and that the radio changes none of it (plan row Z1.N9d, a measurement with Zephyr's own driver and no engine); that Zephyr's PWM driver changes a high time at the end of a period and makes no pulse of another width (the board case above); that a level on a pad of a PWM channel shows no wave; how long the ADC's call takes under a connection; and whether a pad can have a second kind that another of Zephyr's drivers serves, as P1.11 a level beside a strip.
