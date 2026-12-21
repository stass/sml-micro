# 25 Cortex-M55-HP on the Alif DevKit

## Decisions every reader needs

- **The bare-metal Cortex-M55 target of section 15, on a real board, for development and test.** The port runs the same runtime, instruction set, image format and cost profile as every other target, behind the port interface of section 14, on the high-performance Cortex-M55 (the HP core) of an Alif Ensemble part on Alif's DevKit. The board at hand is a DevKit-E7 that carries an Ensemble E3 part, `AE302F80F55D5LE`. It is the M55 board at hand, so what needs an M55 is measured here: double precision, MVE, the caches, the performance counters, tightly coupled memory. Every number it yields is labeled with this board and part and is never merged with another board's. No release names the port; it becomes a supported release target once it is functional and vetted.
- **The core always starts from the image's own vector table at the base of ITCM, whoever put the image there.** The Secure Enclave releases the HP core only when its boot table names an HP image, so the board is set up once with an entry that loads the port's park image, which does nothing. From then on a test run needs the debugger alone: it halts the core, writes the image into ITCM, reads every byte back, and resets the core, which keeps ITCM and starts the image as a boot by the Secure Enclave would. An image that boots at power-on is the same load image, written as the boot entry. So the firmware has one startup, no run sets a stack pointer or a program counter by hand, and no core is started on bytes that were not read back.
- **Alif's Security Toolkit is an external program at a configured path, used for board setup only.** It writes the boot entry, over the Secure Enclave's UART. Nothing of it is in the tree, in the build or in a record, and no run starts it or opens that UART.
- **No Alif-licensed file is an input of the bare-metal port.** The port states the few addresses and interrupt numbers it uses, from the E3 hardware reference manual, and takes the core's registers from Arm's CMSIS-Core. Alif's device pack is not used.
- **Code in ITCM, data in DTCM.** A core that reads data from ITCM is slower there and cannot use vector operations on it, so ITCM holds code, by default with no data among it, the vector table, and the load image of what startup copies to DTCM. DTCM holds the read-only data, the images, the stacks and the arenas. Bulk SRAM holds only what a measurement configuration or a DMA buffer places there.
- **The console carries the verdict; the debugger loads and starts.** The console is UART4 on the second channel of the board's USB bridge, at 115200 baud, speaking the run format of `spec/run`. Every debugger process has exited before the runner sends the start line. Which board a probe is cabled to is declared by the host, because nothing the debugger reads names one chip; each run then shows that probe and console are on one board, and each setup shows that probe and Secure Enclave are.
- **No connect can move the reset line.** The runner refuses to run until a connect to an unreachable core has been shown, attended, to leave the line alone with the tools the host has. It pulses the line, a cold boot of the whole chip, only as an explicit recovery step that its report names.
- **Every decision about time is taken on the 64-bit time; a timer event only causes the decision to be taken again.** The clock is the 64-bit system counter if the Secure Enclave leaves it counting, which a probe at bring-up settles before the clock is built. Otherwise it is one universal timer channel, 32 bits extended by its overflow, with one deadline that the engine's alarm owns inside a run and the idle's wake owns outside it. Because no event means anything by itself, a wrap, two events at once and an event left from an earlier deadline are not cases.

## Context and requirements

The project owner's decisions of 21 December 2026 that bind this section:

- **Boards.** No board is the reference: device numbers come from any board, labeled by board, and what needs an M55 waits for an M55 board. This is the M55 board at hand. A board port is for development and test until it is functional and vetted. The policy across boards is the architecture section's; this section answers for this port's abilities and limits.
- **Time figures.** No time figure fixed in advance is a commitment. Each board's section states its own stop bound and latency, measured on that board, and the board's suite keeps them from regressing ("Measurements").
- **Alif's material.** The Security Toolkit is Alif's proprietary program and may be run but never incorporated; no Alif-licensed file or excerpt enters the tree; Alif's own Zephyr may be used for the Zephyr port.
- **The boot entry.** The one-time setup replaces the board's boot table with an entry for the port's own park image, in place of the toolkit's sample.
- **The reset line.** The runner may pulse it as an explicit, reported recovery step when the HP cannot be reached otherwise, never as a silent fallback of a connect.

The coordinator decided to port to the HP core first.

The facts this section rests on were read from the sources in appendix C: the E3 datasheet [H41], the E3 hardware reference manual [H42], the DevKit's user guide [H43], the Ensemble software reference manual [H44], the Security Toolkit's user guide [H45], Alif's Zephyr at the commit its SDK pins [H46], the Cortex-M55 TRM [H1], the Armv8-M Architecture Reference Manual [H35] and CMSIS-Core [H40]; and from four records of sessions with the board: `records:measurements/2026-12-21-alif-e7-board-state.md@993ced8`, `records:measurements/2026-12-21-alif-e7-jlink-probe.md@bc1791b`, `records:measurements/2026-12-21-alif-e7-hp-boot.md@5760aa9` and `records:measurements/2026-12-21-alif-e7-hp-attach.md@ddb3797`, called the board-state, probe, boot and attach records below. A fact no source states is marked unverified, with the probe that settles it, in "Risks and open questions".

**The part.** `AE302F80F55D5LE`: two Cortex-M55 cores and no application core, 5.5 MB of MRAM and 13.5 MB of SRAM [H41, Tables 2-1, 7-1 and 7-2]. The E3 manual is the source for its address map, timers, UART, watchdog and resets; nothing here rests on the E7's manual.

**The core.** The HP core is a Cortex-M55 r1p0, up to 400 MHz, with MVE for integers and for half and single precision, a scalar FPU with double precision, 32 KB instruction and data caches with 32-byte lines, the security extension, a DWT with a cycle counter and a PMU with eight event counters and a cycle counter; the debugger read these from the core's identification registers (attach record). So section 15's question of which floating-point configuration the core has is answered for this board: double precision on the hardware.

**Memory.** The HP core has 256 KB of ITCM and 1 MB of DTCM, single-cycle with no wait state for reads [H41, 3.11.3; H42, 9.3.1]. The core sees them at address 0 and at `0x2000_0000`; every other bus master, a DMA controller included, sees the same memory at a second, global address, which the HP core itself cannot use [H42, Table 9-1]. A core may keep data in ITCM or fetch code from DTCM, but access is then slower and vector operations are not supported [H42, 9.3.1]. Two banks of bulk SRAM, 4 MB and 2.5 MB, are shared by all masters at one address each, and MRAM is mapped for reading in place [H42, Table 9-1; H41, Table 7-2].

**Boot.** The Secure Enclave, a separate processor with its own ROM and firmware, boots first. It applies the device configuration, loads the images that its boot table in MRAM names, and releases the cores the table says to boot [H44, 2.9.1]. A core no entry boots stays unreachable: with a table that booted only the other core, the HP's debug access port did not answer (probe record). The board's life-cycle state is the development one, in which the Secure Enclave accepts an unsigned entry and debug is open (boot and attach records). The toolkit writes the table as a whole, replacing every entry that was there, an application device configuration included, which the toolkit at hand cannot build again (boot record).

**Resets.** A reset of the HP subsystem is a warm reset the Secure Enclave performs. A status register names the cause of the subsystem's last reset among four: power-on or the Secure Enclave, the reset pin, a system reset the Secure Enclave was asked for, a reset of the power domain. Hardware sets its bits and software clears them, so it says nothing of how many resets there were [H42, Table 7-7, 7.3.6.3.2]. A core reset requested through AIRCR, after the debugger's setup has turned off a reset handshake of the HP's power controller, restarts the HP from the vector table in ITCM, keeps ITCM's contents and does not disturb the Secure Enclave (attach record). The reset line of the debug connector cold-boots the whole chip, Secure Enclave included, and the debugger software pulses it on its own when a connect fails: seven logged assertions made twelve starts of the Secure Enclave's boot in one session (probe record).

**Debug.** The DevKit has no on-board probe; an external one attaches to connector J16 [H43, pages 3 and 9]. SWD works at the board's 1.8 V; JTAG does not answer (probe record). SEGGER's J-Link software names the part's two cores as devices, and with a setup file that names the HP's access port it connects to the HP at the first attempt, with no reset (attach record). Three things about a connect bind the runner. Its setup writes one register of the SoC, the one that turns the reset handshake off, before the runner sees anything of the connect. What it reads, the debug port's identification, its target identifier and the core's identification registers, names a debug implementation and a core configuration, not a part and not a chip: the part number was read by the toolkit, through the Secure Enclave (boot record). And the first use of a debugger release started an update of the probe's firmware unasked (probe record). No released open tool carries a description of the part.

**Console.** The board's USB bridge is one USB device with two serial channels: the first is the Secure Enclave's UART, on which the toolkit talks to it, and the second is UART4 or UART2 as jumper J26 selects, UART4 by default [H43, pages 6, 9, 10 and 15]. Alif's Zephyr uses UART4 as the HP's console at 115200 baud [H46, `alif_e7_dk_ae722f80f55d5xx_rtss_hp.dts`].

**What the port must give.** The port contract of section 14; the scripted logical-time mode of section 15; and what `make board` needs: load, start, capture the console and decide each run's result, with no hand on the board once it is set up and its host is qualified.

## Overview

### What the port takes from outside

- **CMSIS-Core** [H40], the pinned input the nRF54L15 port already uses: its Cortex-M55 header gives the core's registers. The port supplies the small device header that CMSIS-Core asks of its user.
- **The manual's facts.** The addresses and interrupt numbers of what the port drives, UART4, one universal timer channel, the pin and clock controls they need, and the two memories, are stated once in the port's own header, each from the table of the E3 manual that gives it. Nothing of Alif's device pack is used: not its headers, its startup, its linker scripts or its drivers. That costs a few dozen constants written by hand, and the risk that one is wrong, which shows at bring-up as a console that stays silent; it removes an Alif-licensed build input. A build check keeps it so ("Verification").
- **The debugger software**, SEGGER's J-Link, as an external program, with its device description of the part and a setup file. No version orders its behavior at a failed connect, so the runner accepts exactly the release that was qualified on the host ("Qualification"); the plan's toolchain table records the dependency. The setup file is the port's own: it names the HP's access port, reads the identification, ends the connect when that is not the configured kind of target, and only then turns the reset handshake off.
- **The toolkit**, for board setup only ("Board setup").

The Zephyr port of this board builds against Alif's Zephyr SDK as a pinned external input; it is section 14's Zephyr port and not this section's subject.

### Starting from the vector table

While the boot entry is one that loads to ITCM, the HP core's vector table register is zero after every reset, the Secure Enclave's release and a core reset alike, so the core takes its stack pointer and entry from the table at the base of ITCM (attach record). The port's firmware is linked with its vector table there. Three ways of putting it there follow, and the startup code cannot tell them apart:

- **A test run.** The debugger halts the core, writes the load image into ITCM, reads it back, and resets the core. The reset keeps ITCM, so the core starts the image just written. A halted core executes nothing, so no reset is needed before the write, and the one after it gives the start state.
- **Power-on.** A boot entry that loads the same load image to the HP's ITCM and boots it: the Secure Enclave copies it from MRAM at every cold boot.
- **The park image**, the boot entry of a board set up for test runs: a vector table and a loop with interrupts masked. It exists so that the Secure Enclave releases the core, and it turns nothing on, so nothing it could leave running needs to be listed or stopped.

The sessions showed the parts of the test run's sequence and not the whole: a core reset kept ITCM and restarted the table the Secure Enclave had loaded, and code the debugger wrote beside that table ran when the debugger set its registers. A table the debugger replaced, started by a reset alone, is qualified at bring-up ("Verification").

The load image is one contiguous range of ITCM: the vector table, the code, and the initial contents of everything that lives in DTCM. Startup copies those to DTCM with a scalar loop of its own; no library memory function and no vector instruction reads ITCM.

### Startup

The reset path is the bare-metal M-profile ports' own, with what this core adds. It sets the main stack's limit register, so a stack that outgrows its static bound faults instead of writing below it; masks interrupts; makes the machine quiet (section 14, "Quiescence"), which here means stopping UART4 and the timer channel, disabling and clearing every interrupt line, and assuming nothing about the state a core reset leaves in a device; copies and clears DTCM's contents; gives access to the floating-point and vector registers and sets the floating-point modes as section 15 states; invalidates and enables both caches; starts the engine's clock; and runs the firmware. The port asks nothing of the Secure Enclave at run time: it calls no service and changes no clock.

The caches do not serve tightly coupled memory, so they matter only to what a configuration places in bulk SRAM or MRAM. They are enabled in every configuration, so one startup serves all; each measurement record states their state, and one record of the default placement with the caches off beside on shows what they cost where nothing is cached. MVE is enabled at startup, and nothing uses it until section 15's conditions for an override hold; this board is where that section's preservation test runs.

### Placement

| Memory | Holds | Why |
|---|---|---|
| ITCM | The vector table, all code, the load image of DTCM's initial contents | Single-cycle fetch. No vector operation reads it; by default code is built with no data among it, no literal pools and no jump tables, so nothing but the core's vector fetch and startup's copy reads ITCM as data |
| DTCM | Read-only data, the linked images and schedule, initialized and zeroed data, the main stack and the fault handler's stack, the port's buffers, the `fast` and `normal` arenas | Single-cycle data, and the one place vector operations on data are supported. The interpreter fetches opcodes as data (section 15), so bytecode belongs with data |
| Bulk SRAM | The `dma` arena, when a configuration reserves one; the `normal` arena or the bytecode in a measurement configuration | One address for the core and for a DMA controller; cached, so a driver that shares it with DMA owns the cache maintenance (section 14) |
| MRAM | Nothing in a test run. The boot entry; and, in a measurement configuration, bytecode read in place | Section 15's read-only mapped storage. Written only by the toolkit, between engines |

The default puts everything in tightly coupled memory because that is what the debugger loads and what needs no setting of the Secure Enclave's. Section 15's comparisons, the dispatch loop's fetch against the bytecode's, tightly coupled against cached memory, are measurement configurations that move one thing at a time and state the placement in their records. A DMA buffer never lies in DTCM: a controller would need its global address, a second name for the same bytes, and the port offers none. The port itself uses no DMA.

**Data among code** is two rules of different strength. That no vector operation reads ITCM is fixed, because the manual says such an operation is not supported: the objects that hold vector instructions are built with no data among their code, and startup's copy is scalar. That scalar code carries no literal pools and no jump tables is the default and a measured choice, not a fixed rule: the manual says only that a scalar read of ITCM is slower, so the board measures the dispatch loop built each way, and the setting follows the measurement.

The link fails when a placement leaves its memory, when two share a byte, when a section holding data is placed in ITCM outside the load image, or when the stacks' sizes are below the whole-program bound of tracker `static_stack_check`, which covers startup, the deepest nesting of the port's interrupt priorities and the floating-point state that lazy preservation can stack. `smlm_init` refuses arenas smaller than the configuration needs, and the firmware reports that refusal as a failed test.

### Clock and alarm

The clock is the system counter when the probe of "Risks and open questions" finds it counting; then `now` is its 64-bit count, the alarm and the idle's wake are two of its timer modules with their 64-bit compares, as on the AN547, and nothing of the extension below is built. What follows is the clock when that counter stands still.

The clock is then one channel of the universal timer: a 32-bit counter that the port runs upward over its whole range, clocked by the system bus clock and not by the core's own, with compare registers [H42, 12.2.1, Table 12-9]. The channel has eight interrupt requests, each a line of its own to the HP, one for each of its events. A status register holds an event until software clears it, and a mask register gates each request [H42, 12.2.4.2, Table 12-10, 12.2.6.3.54 and 12.2.6.3.55]. The port uses two events, the overflow and one compare, and leaves the other six masked and their lines disabled. `tick_hz` is the counter's clock rate, a constant of the build. The Secure Enclave sets the clock tree before it releases a core [H44, 2.9.1], and the port never changes it.

At 400 MHz the counter wraps every 10.7 s, so the port extends it (section 14, "The clock"). The timer's state is the count of overflows and one deadline with its owner.

**Every decision is taken on the 64-bit time, and an event only causes the decision to be taken again.** One critical section holds everything that reads or changes the timer's state. The two lines have one priority and one handler, so neither preempts the other, and the engine thread enters the section with interrupts masked at the core. Every entry does the same two things:

- **It forms the time:** the counter joined to the count of overflows, after counting an overflow whose event is waiting and reading the counter again. The join is a pure function of what was read.
- **It settles the deadline against that time.** A deadline the time has reached is taken: the compare goes off, and the owner's action follows. A deadline less than one counter period ahead is held by the compare: when the compare does not hold it already, its low half is written with the compare on and the time is formed again, so a deadline reached while it was being written is taken, not left to an event that may never come. A deadline further ahead leaves the compare off. The choice is a pure function of the time and the deadline.

The entries are `now`, `alarm(at)`, the idle's setting of its wake time, and the handler, which clears the events it finds and has nothing else of its own to do. On leaving the section, the deadline has been taken, or lies ahead of a time formed after the compare's last write, with the compare on when it is within a period; and the overflow's line brings another entry within a period in any case. The rest follows from that:

- **A wrap is not a case.** A deadline within a period is one compare value whether or not the counter wraps before reaching it. An overflow on the way is one more entry, which finds the compare already right. A wrap while a deadline is being written is seen by the time formed after the write, which counts the waiting overflow.
- **Events together, or left over, are not cases.** An overflow and a compare that wait together are one entry. A compare event left by a replaced deadline, or by the deadline's last owner, is an entry that finds nothing reached and takes nothing, so it does not even stop a run early.
- **A passed time** is taken inside `alarm` itself, which is section 14's "at once".
- **`SMLM_NEVER`**, and every time the clock cannot reach, is a deadline that is never within a period: the compare stays off, which is section 14's disarm. No time is cut to its low half before it is compared.

**The deadline has one owner at a time.** Inside `smlm_run` it is the engine's alarm, and taking it calls `smlm_request_stop`. The engine disarms before a run returns (section 14, "The alarm"), so outside a run the idle primitive owns it: the idle sets it to the wake time, and taking it does nothing, because the compare's interrupt has already ended the sleep. The idle sets the deadline, masks interrupts, tests the doorbell and the time against the wake time, and executes WFI only if neither has fired. A pending interrupt that would preempt if interrupts were not masked ends WFI [H35, B2.1.2], so a post, a compare or an overflow that lands after the tests cannot be slept through; a wake time further than a period ahead is reached through the overflows, each of which sends the idle round. The idle disarms before it returns. The handoff between the owners has no step of its own: whatever event one leaves is an entry that settles the other's deadline.

**What the extension needs.** One waiting overflow is counted at the next entry; a second before that entry is lost. So the count is right while no interval with interrupts masked at the core reaches one period after an overflow, 10.7 s at 400 MHz. The port masks them for the section, for the idle's tests and in startup before the clock starts, each a few register accesses whose longest the board measures as part of its stop bound. A firmware that kept them masked for seconds would break the clock as it breaks every stop. The count stays below 2⁶² − 1 for 365 years at 400 MHz.

The port checks at startup that the counter advances, and the board's clock test checks its rate against the host's clock across an interval long enough for the console's jitter not to matter. A measurement firmware also reports the core's cycles per tick, so a record states the core frequency it measured, not one it assumed.

### Console

UART4 is a 16550-style UART with a 32-byte FIFO [H46, `e1.dtsi`]. The port programs it for 115200 baud, eight data bits, no parity and no flow control, and routes its two pins. It uses no interrupt and no DMA. The writer puts bytes into the FIFO and waits for room for no longer than the line time of the FIFO and a margin; a wait that ends otherwise ends the test as failed. The transmitter never waits for the host, so a host that does not read loses bytes and the target never stalls; the runner refuses the result that lost them.

Everything a test reports is the run format of `spec/run`, which the RP2040's and nRF54L15's runners and firmware share: the ready line of each boot, the runner's start line, and one result block that opens with the build and execution identifiers and closes with the result and a CRC-32 of the block. This section adds no line, no field and no word. The firmware reads and writes the lines with one port-neutral C source for the format, which names no board and is built for the host as well. The ready line's reset reasons are the HP subsystem's reset status word as the firmware read and then cleared it; the runner reports the word and concludes nothing from it. In the scripted mode the trace goes out as hex lines within the block (section 15); in real time the trace sink is section 17's ring, which never waits for the line.

**The receive direction is untrusted input.** Each boot of a test firmware takes at most one line, the start line, of the run format's fixed length. The firmware polls the receiver while it waits and has nothing else to do, takes exactly that many bytes into a buffer its startup cleared, and checks the line's form and CRC-32 before acting. The receive is bounded in time as in length: from its first byte the line has the line time of its length and a margin, on the engine's clock, to complete. A receive that the bound ends, or during which the receiver reports an overrun, a framing error or a break, is refused with the run format's `form`; a complete line whose checksum differs, with `checksum`. After a refusal the boot takes no line, so bytes that arrive later complete nothing. Received bytes reach only that buffer: they never enter a result block and never reach the scripted mode, which takes its intakes from the linked schedule alone. The decision on a line is a pure function of the bytes and the receiver's reports, which is what the format's fuzz target on the host drives. A firmware built for a product takes no line unless its configuration asks for it.

### Faults

The configurable fault exceptions stay disabled, so every fault escalates to HardFault and the fault status registers keep its cause [H35, B3.31]. The HardFault handler moves to a stack of its own, so it needs no byte of the stack that faulted, and writes a fault block: the status registers; the fault address registers only where their valid bits are set; and the return address from the exception frame, only when the frame lies wholly within the main stack's linked range and the status records no fault while it was stacked, the stack limit's included. Otherwise it says the frame is missing. The block ends with the execution identifier when the boot had accepted a start line, and is then the run's result; before that it is evidence only. The handler then waits. A fault inside the handler is a lockup, which the runner sees as silence.

An NMI is unexpected in a test firmware, which starts no watchdog; its handler writes a fault block that says so.

### The watchdog

The HP's watchdog raises an NMI when its period ends and resets nothing: the manual leaves any reset on its expiry to the NMI handler's firmware [H42, 12.3.1]. So the watchdog of section 14 is, on this board, the watchdog's NMI and then a reset the handler requests. What that reset can be is open: a core reset through AIRCR was seen only with the debugger's setup applied, and a reset of the subsystem or the chip is the Secure Enclave's to perform ("Risks and open questions"). No test firmware starts the watchdog: the runner's deadline sees every hang, and the next run's load starts from any state the debugger can reach. The health scenarios that need a watchdog wait for the probe that settles the reset.

### One board

Three paths reach a board: the probe on J16, the console on the bridge's second channel, and the Secure Enclave's UART on its first. The host's board configuration names the probe by its serial number and the bridge as one USB device, from which both channels are derived, so the console and the Secure Enclave's UART are one board's by construction.

That the probe is cabled to the board that carries that bridge is the host's declaration. Nothing the debugger reads can prove it at a connect: the identification names a kind of target, so its comparison keeps the runner off a probe that sits on something else and says nothing about which DevKit it sits on. The association is shown afterward, by evidence that crosses from one path to the other:

- **A run** shows it by the ready line: after the reset that starts the image, the console must give the ready line of the build the probe just wrote. A bench with two boards that hold the same build rests on the declaration alone (tracker `board_firmware_identity`).
- **A setup** shows it by reading through the probe what the toolkit wrote through the UART ("Board setup").

A run or a setup holds the board's lock, one per board configuration, from before its first operation to its end, and a second command on the same board refuses. So no setup writes MRAM under a run, and no two debugger sessions meet.

### Qualification

What a debugger release does when a connect fails, what its connect writes, and whether it updates a probe unasked are facts of the release, the probe's firmware and the setup file, and no run can establish them safely. They are established once per host, attended, at bring-up, and again when any of the three changes:

- **No fallback.** Connects to an HP made unreachable, by a boot table that does not boot it, with the Secure Enclave's UART watched receive-only: no connect makes a cold boot.
- **The connect's writes.** The debugger's log of a connect shows one write, the handshake register's, after the identification was read; and a connect to a target of another kind ends with no write.
- **No update.** The invocations a run makes start no update of the probe's firmware.

The result is a record in the records repository that names the debugger release, the probe's firmware, the setup file's SHA-256 and the connect mode. The board configuration cites it. Updating a probe's firmware is part of qualifying and never of a run.

### Board setup

Setting a board up is a separate command that a person starts and attends, never part of a run. It installs one boot entry: the park image, or, given a firmware's load image, that image, which is how an image that boots at power-on is installed.

- **Before the write** it takes the board's lock and shows, when it can, that probe and bridge are on one board: if the HP answers, it makes a run of a test firmware and requires its ready line. If the HP does not answer, as on a board whose table boots no HP image, nothing can show the association; the command then refuses when the host has more than one bridge of the DevKit's kind, and otherwise goes on with the association unproven and says so.
- **The confirmation** is for one board and one replacement. The command names the bridge and the probe, whether their association was shown, the entry it will write, and what the write replaces: the whole application boot table, with an application device configuration that this toolkit cannot build again. It proceeds only when told to, and the answer serves that invocation alone.
- **The write** is the toolkit's: the command writes a description of one boot entry (load to the HP's ITCM, boot on the HP, unsigned) and runs the toolkit's table generator and its MRAM writer as subprocesses from argument vectors, at the path the board configuration names, each under a deadline. The image it hands over carries a token the command drew for this setup, in a word the load image reserves and no code reads.
- **Success is the entry read back through the probe.** After the Secure Enclave has booted the new table, the command connects, as a run does and with the same qualified tools, and reads the load image's range of ITCM. Only those bytes equal to the image it built, token included, are success: they show that the entry was installed, that the Secure Enclave loads and boots it, and that the board on the probe is the board the toolkit wrote. An HP that merely answers shows none of the three. Anything else is a failed setup, reported with which of the two it was: no read-back, or bytes of another image.

The toolkit talks to the Secure Enclave over the bridge's first channel, and the setup command is the only thing of ours that causes traffic there. The command uses the toolkit's two programs named above and no other: nothing that updates the Secure Enclave's firmware, changes the life-cycle state, or provisions a key. The toolkit's own files and outputs, its log included, stay in its directory; the tree, the build tree, the reports and the records hold none of them.

### Unattended control

`make board` on this board is a Ruby runner that drives the debugger software as a subprocess, from an argument vector, with a deadline on each step. Every debugger invocation names the configured probe.

**What the debugger may do.** Each authority has its precondition, and the runner has no other:

| Authority | What it is | When |
|---|---|---|
| Identify | Reads of the debug port's and the core's identification | In every connect, first |
| Configure debug | The setup file's one write, the handshake register | In the connect, after the setup file found the configured kind of target |
| Halt and reset the core | Through the core's debug registers and AIRCR | After the runner compared the identification |
| Program | Writes to the HP's ITCM, within the load image's range | The same |
| Read back | Reads of the range just written | The same |
| Pulse the reset line | The recovery step | Only when the HP does not answer |

**One run.**

1. **Refuse** before touching the board if the board's lock is held; the debugger software is missing or is not the qualified release; the setup file is absent or its hash is not the qualified one; the board configuration cites no qualification; the configured probe or bridge is absent; or the ELF has a loadable segment outside the HP's ITCM.
2. **Connect** to the HP over SWD in the qualified mode, and compare the identification read with the configured one. A mismatch ends the run. A core that does not answer is "Recovery" below.
3. **Open the console**, and drop what it held.
4. **Load.** Halt the core, write the load image into ITCM by memory writes, read the whole range back, and compare the bytes read with the image. The comparison is the runner's own, on the bytes, not a reading of what the debugger says about them.
5. **Start**, only on a read-back that is complete and equal: reset the core, let it run, and wait until every debugger process the runner started has exited. This is the run's last debugger operation. On anything else the core stays halted and the run ends: programming failed on a write error or a byte that differs; unknown on a read-back that is short or missing, a tool that exits early, or a deadline. A halted core runs nothing, the next run's load overwrites what was left, and a cold boot restores the boot entry.
6. **Send the start line**, with a fresh execution identifier, on the ready line that names the loaded build and arrives after the start. Any other ready line, or none by the deadline, ends the run with no result.
7. **Capture** the console until the end line of the first block after the start line, or the run's deadline.
8. **Report**, after storing the transcript outside the tree, and leave the board running the firmware's end wait.

**What the runner promises.**

- **One probe, one declared board.** Every operation goes to the configured probe; the identification is compared before the runner writes, halts or resets anything; and a pass needs the ready line that shows probe and console on one board ("One board").
- **The reset line is never a silent fallback.** No connect can pulse it, by qualification. The runner pulses it in one place, the recovery step, and its report says so.
- **The Secure Enclave's UART is not opened.** A run neither writes nor reads the bridge's first channel, and starts no toolkit program.
- **Its writes are the table above.** One register by the setup file and the HP's ITCM by the load. The runner writes no MRAM and reads no memory at an address the target supplies.
- **Nothing unverified starts.** The core is released only on the complete, equal read-back; a ready line's build identifier correlates a run and proves no byte.
- **No debugger operation after the start.** The verdict comes from the console alone, never from a reading of the core.
- **Nothing is retried within a run**, the recovery step apart, so the first failure is the one reported.
- **No run changes a tool.** A run updates no probe firmware and accepts no release but the qualified one.

**Recovery.** When the HP cannot be reached, because the chip is in a state no core reset leaves, the runner pulses the reset line once, without connecting, waits for the Secure Enclave's boot for a bounded time, and connects once more. The report names the pulse whether or not the second connect succeeds, and a run that needed it is not thereby failed. The report says what the runner did, one pulse; how often the chip booted is not something it can know, and it does not say. If the core still does not answer, the board needs a hand: no boot entry releases the HP, which the setup command fixes, or the probe's cable or the board's power is at fault.

**What the runner reports.** Three things apart, as the other boards' runners do:

- **The result:** passed, failed with the firmware's status, faulted with the fault block's record, or none with its reason, as `spec/run` orders the reasons. Only a complete block saying passed, with this run's build and execution identifiers and a matching checksum, is a pass.
- **What the board showed:** each ready line with the reset status word it reported, as read. A silent board is reported as silent.
- **The board session:** ready for the next run; refused (the lock, a tool, the qualification, the setup file, the probe, the bridge, the identification, the ELF); recovered by a pulse of the reset line; or needs a hand; with the programming reported as verified, failed or unknown, and whether the core was started, which only verified allows.

A report holds the runner's own words: the step, the tool's exit status, the deadline that ended it, the values the runner validated. What the debugger software printed goes whole to a log outside the tree and into no report, transcript or record; the bytes read back are compared and dropped.

### Measurements

Cycles come from the DWT cycle counter, cross-checked against the engine's clock; a window that disagrees with the clock beyond its resolution, or that is longer than the counter's wrap, is refused, never adjusted. A debugger session may leave the trace enable in any state, so a measurement firmware sets it in the boot that runs its test and checks at each window that the counter advances. The PMU's event counters are there for cache and branch events [H8].

Each record states the board and part, the Secure Enclave's firmware version, the core frequency measured, the cache state, the placement of code, data and bytecode, the bytes of ITCM the load image takes and the bytes startup copies, the compiler and its flags. Which rows of the plan accept this board's records is the plan's to say. What this board cannot give is anything about another part's memories or clocks.

**Stop bound and latency.** This board's stop bound is constructed from measured worst durations of what stands between a deadline and the run's return: the longest interval with interrupts masked, the timer's handler, the port's functions and the longest step. This section states that bound and the 99th percentile of the measured stop latency, each with its record, and states none that no record of this board supports. The board's suite fails when a run exceeds the stated bound or the percentile worsens, so neither regresses unseen. The fuel figures the boards share are not this board's to set.

## Invariants

1. **A number from this board names this board.** Holds because every measurement record states the board and the part. Broken by a figure quoted without them. Checked by review of each record and each plan item that cites one.
2. **A run's result belongs to that run.** Holds because the runner accepts only a complete block with the execution identifier it sent, and the firmware takes one identifier from one start line into memory its startup clears. Broken by a firmware that keeps an identifier across a reset, or a reader that accepts a block it has not checked whole. Checked by the run frame and console tests.
3. **No vector operation reads ITCM.** Holds because the objects with vector instructions are built with no data among their code, the link places every data section in DTCM, and startup's copy is scalar. Broken by such an object built with literal pools, or a section placed by hand. Checked by the link check and its seed.
4. **MRAM does not change while an engine lives.** Holds because no firmware path writes MRAM and the runner never does; only the setup command writes it, through the toolkit, holding the lock a run would hold. Broken by a store backend that writes MRAM, or a toolkit started outside the setup command. Checked by a build check that fails on a store to the MRAM range in the runtime or the port, and by the chokepoint check on the toolkit's start.
5. **The reset line moves only in the recovery step.** Holds because the runner connects only in a mode qualified not to fall back, with exactly the qualified tools, and one function of the runner pulses the line and records it. Broken by a connect in another mode or with another release. Checked by the qualification, by the runner's refusal cases, and by the chokepoint check on the line's one site. A reset status word is evidence beside these and checks nothing.
6. **No Alif-licensed file is read by the bare-metal build.** Holds because the port's include path is the runtime's interface, CMSIS-Core and the port's own directory. Broken by an include of a pack header. Checked by the build check.
7. **A fault block reports the hardware's record or says what is missing.** As section 24's invariant 6, by the same handler.
8. **A deadline is never left behind the clock.** Holds because every entry to the timer's section settles the deadline against the 64-bit time, formed again after any compare write, and the overflow's line forces an entry each period. Broken by a decision on the counter's low half, by an event trusted for what it seems to say, or by interrupts masked for a period. Checked by the decision's host cases at the wrap and by the board's alarm and idle tests across a wrap.
9. **The core starts only bytes that were read back.** Holds because the start follows the runner's own comparison of the whole range and nothing else leads to it. Broken by a start on the debugger's word, or on a partial read-back. Checked by the runner's programming cases.

## Interfaces

- **To the engine:** the port interface of section 14, unchanged. `now` and `alarm` are the timer's critical section; the trace sink is the scripted mode's console writer or section 17's ring.
- **To the firmware:** the port's own functions, as the other bare-metal ports have them: initialize, make quiet, post from a handler, the doorbell and idle, the scripted mode, the console writer, and the run's frame.
- **To the host:** the debug connector through the configured probe; the bridge's second channel as the console; and the host's board configuration, which names the probe, the bridge, the kind of target, the setup file, the qualification and the toolkit's path.
- **To the Secure Enclave:** none at run time. At setup, the boot table, through the toolkit.

## Failure handling

The runner's three reports are the failure table of a run. Beyond them:

- **The HP does not answer.** The recovery step, once, reported; then needs a hand.
- **The load is not verified.** The core stays halted and nothing starts; the run ends with the programming failed or unknown.
- **Arenas too small.** `smlm_init` refuses; the test ends failed, with the refusal in its block.
- **A fault before the start line.** A fault block with no execution identifier: evidence, and no result.
- **A lockup, or a firmware that never reaches its ready line.** No block by the deadline: no result. The next run's load recovers the board.
- **A start line that never completes.** The firmware's bound ends the receive, the boot refuses with `form` and takes no other line; the run ends with no result.
- **A chip reset during a run.** The Secure Enclave reloads the boot entry, so the park image runs and the console stays silent: no result.
- **The toolkit fails at setup,** or gets no answer from the Secure Enclave. The setup command reports the step, the toolkit's exit status and where its log is, changes nothing else, and does not retry a write on its own.
- **A setup's read-back does not show the entry.** A failed setup, never success: the table may have been replaced on a board the probe does not reach, and the report says so.

## Security

The trust model of section 3 holds unchanged: images are linked into trusted firmware, and the loader treats every image as untrusted input.

**A development board.** The part is in its development life-cycle state with no customer key provisioned: the Secure Enclave boots an unsigned entry, and every kind of debug is open (boot and attach records). Anyone with the debug connector or the USB cable can replace the firmware. That suits a test board that holds no secret, and `make board` needs it. The port never moves the part toward a secured state: it changes no life-cycle state, key or one-time-programmable setting, and the setup command cannot. A release configuration, signed entries, debug closed, the Secure Enclave's services, is designed before the port becomes a release target.

**One secure image.** The core starts in Secure state and the port never leaves it, so this is not section 14's deployment for a TrustZone-M target; it is the board's development and test configuration, in which the HP subsystem is one trust domain.

**The console's authority.** The serial peer can start the linked test, once per boot, and nothing else: no choice of program, schedule, address or operation. That is accepted on test firmware only. The execution identifier and the CRC-32 give correlation and detection of accidental damage, not authentication: a peer that can replace the console's traffic can forge a result, which this dedicated bench accepts.

**The board association** is a declaration that evidence confirms after the fact ("One board"), not an identity the runner proves before it acts. A probe moved to another DevKit is written to: the handshake register and ITCM, both lost at the next cold boot. A setup aimed at the wrong board can replace that board's boot table before its read-back fails; the refusal of an ambiguous bench, the run before the write and the confirmation are what stand before that.

**Host side.** Text from the board reaches a terminal or a log only through the runner's escaping funnel for target output. Escaping keeps control characters out of a terminal and keeps nothing confidential, so what external programs print is held apart by a second rule: the debugger's and the toolkit's output never enters a report, a transcript or a record. The debugger's goes to a log outside the tree and the toolkit's stays in the toolkit's directory; reports carry the runner's and the setup command's own bounded diagnostics. The console reader is the shared untrusted-input reader of the run format, with its bounds and its fuzz target. What the runner parses of the debugger's output, the identification, is bounded in size, lines and time and validated the same way; the load's verdict is not parsed from it at all.

**External programs.** The debugger software and the toolkit are trusted tools of the host that this project does not build, run from configured paths. The toolkit has the Secure Enclave's maintenance authority over the chip, so only the setup command runs it, with two fixed programs and arguments the command builds itself. Each of these authorities has one site in the tools, kept by a build check: starting the toolkit, opening the bridge's first channel, and driving the reset line.

## Verification

Each passing case is paired with a seeded fault that proves the code under test ran. Cases marked host run without the board; the rest run on the board through `make board`.

- **The port's tests on the board.** The AN547 port's tests carried over, one firmware each: the clock, the alarm, posting, the host loop, quiescence, a fault; their seeds as on the AN547.
- **The timer's decision** (host). The join of counter and overflow count with an overflow waiting and with none, at the wrap. The settling of a deadline: reached; one tick ahead; within a period on each side of the wrap; exactly at the wrap; several periods ahead; `SMLM_NEVER`; a deadline a few ticks ahead when the counter wraps between the compare's write and the time formed after it; an overflow and a compare waiting together; a compare event left by a replaced deadline. Seeds: a join that ignores the waiting overflow returns a time 2³² ticks behind; a check after the write that compares the counter with the compare's low half reports the wrapped case as not reached; a handler that takes the deadline on a compare event without settling stops a run on the stale event. Each fails its case.
- **Clock and alarm on the board.** The test firmware starts the counter just below its wrap, so each case crosses one. Successive readings never decrease across several overflows while the alarm fires. A passed time stops at once; a time within the period, on each side of the wrap, stops then; a time several overflows away stops then and at no overflow before; a replaced alarm stops only at the new time; `SMLM_NEVER` never fires; deadlines one to a few ticks ahead each stop within the bound. Seeds, each in a run that reads no clock while it waits: a port that enables only the overflow's line stops a near deadline at the next overflow, and the bounded wait fails; a port that enables only the compare's line never brings a deadline several periods away within reach, and the run does not stop at it.
- **Idle.** With no source posting and the doorbell clear, an idle with a wake time a millisecond ahead returns within the bound of it, with the counter started so that no overflow falls in the test; and an idle with a wake time past a wrap returns at it. Seed: an idle that does not set the deadline sleeps to the overflow, and the elapsed time fails the case.
- **Clock rate.** Two marks a known number of ticks apart reach the host within the tolerance of its clock; the core's cycles per tick are reported. Seed: a build with `tick_hz` halved is off by a factor of two, and the test fails.
- **Startup quiescence.** The AN547 port's reset test: a first life leaves the timer's compare pending and enabled and the UART's interrupts enabled, masks interrupts and re-enters the reset path; the second life finds, before it unmasks, that no handler ran and every source is disabled and clear. Seed: a reset path without the timer's stop finds the compare pending, and the test fails.
- **Starting from the vector table.** Two images whose reset entries and initial stack locations differ are run in a row; each reports, in its block, the stack pointer it found at its first instruction and that instruction's address, and the runner compares both with the vector table of the ELF it loaded. Seeds: a runner that sets the stack pointer and program counter itself makes the reported stack differ from the table's, and the case fails; a runner that skips the reset leaves the core halted, no ready line arrives, and the run gives no result.
- **Faults.** A permanently undefined instruction: the result is faulted, the status shows the escalated fault, and the return address is the instruction's address from the ELF. Seed: a handler that reads the frame from its own stack reports another address, and the comparison fails.
- **Stack limit.** A firmware that overruns its stack: faulted, with the stack-limit status, and the data below the stack intact. Seed: without the limit register set, the overrun writes below the stack, and the check of that data fails.
- **Run frame.** The firmware's line cases, with the runner's line replaced: a line that stops partway, with its remainder sent after the bound; a wrong CRC-32; a second line in the same boot; stale bytes ahead of the line; a line with a framing error. Each is refused with its word or never read, within the bound, and the test does not run. Seeds: a firmware that skips the line's check runs its test on the damaged line; a firmware without the time bound completes the split line and runs. Each fails its case. The line's decision has the format's fuzz target (host), and the runner's cases are the shared reader's, from recorded transcripts (host).
- **Each runner report** (host, with a stand-in debugger). A case per report: each result and each reason for none; the refusals for a held lock, a missing tool, a release or a setup file that is not the qualified one, no qualification, an absent probe, an absent bridge, a wrong identification and an ELF with a segment outside ITCM; recovered, and needs a hand. Programming: failed on a byte that differs, unknown on a short read-back, on a missing one and on a stand-in that exits without one, and in each the stand-in sees no start. Seeds: a runner that starts on the stand-in's exit status alone starts on the short read-back; a runner that connects in the debugger's default mode makes the stand-in pulse the line outside the recovery step; a runner that leaves the recovery pulse out of its report fails the recovered case; a runner that copies the stand-in's output into its report fails the case whose stand-in prints a marker.
- **Qualification and recovery,** attended, at bring-up: the three findings of "Qualification", the first with the HP made unreachable and the Secure Enclave's UART watched; then a run on that board reports needs a hand after one reported pulse, and after setup the next run connects with no pulse. Seed: a connect in the debugger's default mode to the unreachable HP shows cold boots on the watched UART, which proves the watch sees one.
- **Scripted mode.** The schedules the AN547 runs give a trace byte-equal to `smlm`'s, leaving out `init`'s build identifier as section 15 does. Seed: one changed record in the firmware's schedule makes the comparison fail.
- **Link and build checks.** The archive links no floating-point helper, as section 15 states for a core with double precision, and holds no MVE instruction outside the override objects; the link fails on a placement outside its memory or on data in ITCM; the build fails on an include from Alif's pack; the tools' check fails on a second site that starts the toolkit, opens the bridge's first channel or drives the reset line. Seeds: a constant table placed in ITCM fails the link; a vector object built with literal pools fails the check; an include of a pack header fails the build; a second site of each of the three fails the tools' check.
- **Measurement windows.** A window whose cycle count disagrees with the clock is refused. Seed: a firmware that disables the cycle counter inside a window has the window refused, not reported.
- **Setup** (host, with a stand-in toolkit and a stand-in debugger). The command passes the fixed programs and its own arguments, stops without the confirmation, refuses a held lock and a bench with two bridges when the HP does not answer, and reports a failing toolkit without retrying or quoting it. Success needs the read-back: a stand-in debugger that returns another image's bytes, the same image with another token, or nothing, each gives a failed setup. Seeds: a command that takes an answering HP for success passes the other-token case; a stand-in toolkit that exits nonzero after the generator makes the command report failure, not success.

## Costs

- **A run.** One connect, one core reset, one load of at most 256 KB over SWD and its read-back; no MRAM write, no toolkit, no boot of the Secure Enclave. A cold boot costs seconds and happens only in recovery.
- **Setup.** One run when the HP answers, one MRAM write through the toolkit, about ten to twenty seconds (attach record), one boot of the Secure Enclave and one read-back; once per board and once per power-on image.
- **Read-only data twice.** Its load image in ITCM and its home in DTCM; startup copies it once per boot, with a scalar loop. Each record states both sizes.
- **Code without data.** Constants that a literal pool would hold are built by instructions or read from DTCM. The cost in cycles per dispatch is measured on this board, against the same code with pools, and the default follows it.
- **The clock.** A reading is one entry to the timer's section: interrupts masked at the core for two or three register reads. Setting a deadline is one entry: at most one compare write, and the time formed twice. The handler is one entry per event, every 10.7 s at 400 MHz for the overflow. The host cases count the register accesses of each entry and fail above these.
- **Console.** No copy: bytes go from the caller to the FIFO. At 115200 baud a trace record of the scripted mode takes milliseconds of real time, in logical time.

## Alternatives considered

- **The toolkit in every run:** write each test image as the boot entry and reset the chip. Rejected: an MRAM write and a boot of the Secure Enclave per run, ten to twenty seconds, traffic on its UART in every run, and the toolkit's first command after an idle period often gets no answer (boot record). The debugger load needs none of these. The toolkit stays for what only it can do, the boot entry.
- **Setting the stack pointer and program counter by hand** after a load at any address, with the park image left in place. Rejected: the startup would differ from a power-on boot's, with a vector table register to set and a stack the debugger chose; a reset from the image's own table has no such step.
- **A reset before the load as well as after it.** Rejected: a halt stops the core as surely, and the state a reset would give is the state the reset after the load gives anyway.
- **The toolkit's sample image as the park image.** Rejected: it is Alif's binary, and what it turns on is not ours to list. A loop of our own turns nothing on.
- **The high-efficiency core first.** It is the same core configuration with a quarter of the DTCM and at most 160 MHz, its console needs a jumper moved, and it is the core the chip wakes first from its low-power modes. It is the natural second core.
- **Zephyr first.** Rejected as the first step: the bare-metal port is the one that shows what the board needs, and Alif's Zephyr brings Alif's SDK and its services with it. The Zephyr port follows as section 14 plans.
- **Alif's device pack** for the headers, startup and linker scripts. Rejected: it is Alif-licensed, so it could only be a pinned external input, and the port needs a few dozen of its facts, which the manual states.
- **The system counter as the clock,** the AN547 port's construction: 64 bits of count and compare, no extension, no state. It is the better clock and the port takes it if it counts. Only the Secure Enclave may write its control block [H42, Table 9-1, 12.5.4.1], so the port cannot start it. Whether it counts under the port's boot entry is not known: the one reading, zeros, was taken from the other core under the factory boot table, at offsets the record leaves unsettled (probe record). The probe comes before the clock is built.
- **A timer decision per event:** the overflow's handler advances the count, the compare's handler stops the run, and arming picks among cases by where the deadline lies in the period. Rejected: each pairing of a wrap, a pending event and a write in progress is then a case to get right, and the channel's events arrive on separate lines that can wait together.
- **A second compare, or a second channel, for the idle's wake.** Not needed: the alarm is disarmed whenever the idle runs, so one deadline serves both, and a second would be a second thing to settle.
- **SysTick as the clock.** Rejected: 24 bits of the core's own clock wrap every 42 ms at 400 MHz, it has no compare, and it counts the core's clock, which section 14 excludes. Alif's Zephyr uses it [H46], with a tick the engine does not want.
- **A low-power timer** on the 32.768 kHz crystal. Rejected: a tick of 30 microseconds is coarse beside the stop bounds the board measures.
- **The debugger's reading of the core as the verdict,** or a start word it writes into memory. Rejected for section 24's reasons: the console gives a verdict with no debugger session open, and nothing a console line authorizes survives a reset.
- **The debugger's own verify as the evidence of a load.** Rejected: its verdict would be text to parse, and silence would have to mean something. The runner compares bytes.
- **The reset status word as the check on the reset line.** Rejected: it names the last reset's cause and counts nothing, and an HP that cannot be reached writes no ready line to carry it. The qualified connect is the check.
- **An answering HP as the success of a setup.** Rejected: a board that already ran an HP image answers whether or not the write reached it.
- **Listening to the Secure Enclave's UART during a run** to see a cold boot. Not needed in a run, where a cold boot shows as a silent console; the watch belongs to qualification, attended.
- **An open debug tool.** None of the released ones describes the part; SEGGER's does, and the owner accepted its terms.

## Risks and open questions

**The owner's:**

- **A release configuration** is not designed: signed entries, debug closed, the life-cycle state, the Secure Enclave's services. It is owed before the port becomes a release target.

**Unverified facts, each with its probe:**

- **The system counter under the port's boot entry.** Probe, before the clock is built: the HP reads the counter's value twice, and a timer module's compare interrupts the HP. If it counts, the clock is that counter and the extension is not built.
- **The timer's events and lines.** Which of a channel's eight requests carries the overflow and which the compare; that the status register holds an event whose request is masked; and that a compare written before the counter reaches it gives its event when the counter does, with no delay of its own. Probes: the board's alarm cases, each event alone and deadlines a few ticks ahead. If a write takes effect late, a deadline nearer than that delay is taken at once.
- **The timer across WFI.** That it counts while the core sleeps. Probe: the idle test.
- **A connect that cannot fall back to the reset line.** The debugger software falls back on its own when an attach fails, and a setup file that names the access port avoided it only while the core answered. It is the first finding of "Qualification", and no unattended run happens before it.
- **The setup file.** That the debugger's setup language can read the identification and end the connect before it writes; and which register the handshake's write is, which the manual does not name. The file at hand, the owner's copy of one whose origin and license are not established, is a stopgap: it writes before the runner sees the identification.
- **Updates of the probe's firmware.** How a run's invocations are kept from starting one. The third finding of "Qualification".
- **What the identification distinguishes.** Whether the debug port's target identifier differs among Alif's parts, and whether any identifier the debugger can read names one chip. The association rests on the declaration and the evidence of "One board" either way.
- **The bridge's identity.** Whether the bridge has a USB serial number, how the host maps its two channels to serial devices, and whether the second channel needs a modem line asserted. The first channel was shown to be the Secure Enclave's by the toolkit; the second is the console by elimination.
- **Replacing the live vector table and resetting.** Probe: the vector-table case of "Verification".
- **A halt from every end state:** the end wait, the fault handler's wait, a lockup, the park image's loop. Probe: the run that follows each in the suite.
- **The boot after a setup's write.** Whether the toolkit's own reset of the Secure Enclave boots the new table, or a cold boot is needed, which is then the recovery step, reported. Probe: the first setup.
- **What a core reset leaves running.** Whether a reset through AIRCR restores the HP's peripherals and clocks was not checked; only the core's state was. The startup assumes nothing; the quiescence test is the probe.
- **The reset handshake.** A core reset was seen only with the debugger's setup applied, which turns a handshake off. Whether the firmware's own request completes without it, and so what reset a watchdog's NMI handler can make, is open. Probe: a firmware that requests a reset in a boot no debugger session preceded.
- **What a lockup does** on this part. Probe: the lockup case, which reports what the board shows.
- **The reset status word** after a core reset, a pulse of the reset line and a power-on. Probe: the ready lines of each. It is evidence in any case.
- **Clocks without the Secure Enclave's services.** Whether UART4 and the timer channel are clocked, and at what rates, under the boot table's default device configuration, and the frequency the Secure Enclave gives the HP core. Probe: the first console byte, the clock rate test, the reported cycles per tick. If a clock needs a service call, the port needs a client for the Secure Enclave's mailbox, which is a revision of this section.
- **Data in ITCM.** What "not supported" means for a vector operation on data in ITCM, a fault or a wrong result, and how much slower a scalar read is. Nothing depends on the first while invariant 3 holds; the second is the measurement of "Placement".
- **The pins J26 routes** for UART4, from the guide and the schematic. Probe: the first console byte.
- **JTAG** does not answer on J16; nothing here needs it.
- **Silicon revision.** The marking and the toolkit's revision names are not reconciled, and no errata document was found. A defect of this revision would show as a failure on this board alone, which stays a bug until explained.
- **Toolkit versions.** The guide read is a later release than the toolkit that talks to this board; the setup command's use is limited to what the sessions exercised.

**Carried from section 15:** whether MVE's float instructions follow FPSCR, and whether lazy preservation stacks VPR, stay open there; this board runs the test that section asks for before any override is enabled.
