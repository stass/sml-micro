# 25 Cortex-M55-HP on the Alif DevKit

## Decisions every reader needs

- **The bare-metal Cortex-M55 target of section 15, on a real board, for development and test.** The port runs the same runtime, instruction set, image format and cost profile as every other target, behind the port interface of section 14, on the high-performance Cortex-M55 (the HP core) of an Alif Ensemble part on Alif's DevKit. The board at hand is a DevKit-E7 that carries an Ensemble E3 part, `AE302F80F55D5LE`. It is the M55 board at hand, so what needs an M55 is measured here: double precision, MVE, the caches, the performance counters, tightly coupled memory. Every number it yields is labeled with this board and part and is never merged with another board's. No release names the port; it becomes a supported release target once it is functional and vetted.
- **The core always starts from the image's own vector table at the base of ITCM, whoever put the image there.** The Secure Enclave releases the HP core only when its boot table names an HP image, so the board is set up once with an entry that loads the port's park image, which does nothing. From then on a test run needs the debugger alone: it resets the core, writes the image into ITCM, and resets the core again, which keeps ITCM and starts the image as a boot by the Secure Enclave would. An image that boots at power-on is the same load image, written as the boot entry. So the firmware has one startup, and no run sets a stack pointer or a program counter by hand.
- **Alif's Security Toolkit is an external program at a configured path, used for board setup only.** It writes the boot entry, over the Secure Enclave's UART. Nothing of it is in the tree, in the build or in a record, and no run starts it or opens that UART.
- **No Alif-licensed file is an input of the bare-metal port.** The port states the few addresses and interrupt numbers it uses, from the E3 hardware reference manual, and takes the core's registers from Arm's CMSIS-Core. Alif's device pack is not used.
- **Code in ITCM, every byte of data in DTCM.** A core that reads data from ITCM is slower there and cannot use vector operations on it, so ITCM holds code built with no data in it, the vector table, and the load image of what startup copies to DTCM. DTCM holds the read-only data, the images, the stacks and the arenas. Bulk SRAM holds only what a measurement configuration or a DMA buffer places there.
- **The console carries the verdict; the debugger loads and starts.** The console is UART4 on the second channel of the board's USB bridge, at 115200 baud, speaking the run format of `spec/run`. Every debugger process has exited before the runner sends the start line. The runner drives one board, named by its probe's serial number, with connects that never fall back to the reset line. It may pulse that line, a cold boot of the whole chip, only as an explicit recovery step that its report names.
- **The engine's clock is one universal timer channel, 32 bits extended to 64 by its overflow.** The 64-bit system counter would need no extension, but only the Secure Enclave can start it, and on this board it stands at zero.

## Context and requirements

The project owner decided on 21 December 2026 that no board is the reference: device numbers come from any board, labeled by board, and what needs an M55 waits for an M55 board. This is the M55 board at hand. A board port is for development and test until it is functional and vetted (section 20, "Decisions recorded", "Board ports as release targets"). The owner's decisions about Alif's material, of the same day: the Security Toolkit is Alif's proprietary program and may be run but never incorporated; no Alif-licensed file or excerpt enters the tree; Alif's own Zephyr may be used for the Zephyr port. The coordinator decided to port to the HP core first.

The facts this section rests on were read from the sources in appendix C: the E3 datasheet [H41], the E3 hardware reference manual [H42], the DevKit's user guide [H43], the Ensemble software reference manual [H44], the Security Toolkit's user guide [H45], Alif's Zephyr at the commit its SDK pins [H46], the Cortex-M55 TRM [H1], the Armv8-M Architecture Reference Manual [H35] and CMSIS-Core [H40]; and from four records of sessions with the board: `records:measurements/2026-12-21-alif-e7-board-state.md@993ced8`, `records:measurements/2026-12-21-alif-e7-jlink-probe.md@bc1791b`, `records:measurements/2026-12-21-alif-e7-hp-boot.md@5760aa9` and `records:measurements/2026-12-21-alif-e7-hp-attach.md@ddb3797`, called the board-state, probe, boot and attach records below. A fact no source states is marked unverified, with the probe that settles it, in "Risks and open questions".

**The part.** `AE302F80F55D5LE`: two Cortex-M55 cores and no application core, 5.5 MB of MRAM and 13.5 MB of SRAM [H41, Tables 2-1, 7-1 and 7-2]. The E3 manual is the source for its address map, timers, UART, watchdog and resets; nothing here rests on the E7's manual.

**The core.** The HP core is a Cortex-M55 r1p0, up to 400 MHz, with MVE for integers and for half and single precision, a scalar FPU with double precision, 32 KB instruction and data caches with 32-byte lines, the security extension, a DWT with a cycle counter and a PMU with eight event counters and a cycle counter; the debugger read these from the core's identification registers (attach record). So section 15's question of which floating-point configuration the core has is answered for this board: double precision on the hardware.

**Memory.** The HP core has 256 KB of ITCM and 1 MB of DTCM, single-cycle with no wait state for reads [H41, 3.11.3; H42, 9.3.1]. The core sees them at address 0 and at `0x2000_0000`; every other bus master, a DMA controller included, sees the same memory at a second, global address, which the HP core itself cannot use [H42, Table 9-1]. A core may keep data in ITCM or fetch code from DTCM, but access is then slower and vector operations are not supported [H42, 9.3.1]. Two banks of bulk SRAM, 4 MB and 2.5 MB, are shared by all masters at one address each, and MRAM is mapped for reading in place [H42, Table 9-1; H41, Table 7-2].

**Boot.** The Secure Enclave, a separate processor with its own ROM and firmware, boots first. It applies the device configuration, loads the images that its boot table in MRAM names, and releases the cores the table says to boot [H44, 2.9.1]. A core no entry boots stays unreachable: with a table that booted only the other core, the HP's debug access port did not answer (probe record). The board's life-cycle state is the development one, in which the Secure Enclave accepts an unsigned entry and debug is open (boot and attach records). The toolkit writes the table as a whole, replacing every entry that was there (boot record).

**Resets.** A reset of the HP subsystem is a warm reset the Secure Enclave performs, and the manual gives a register of its reasons [H42, Table 7-7, 7.3.6.3.2]. A core reset requested through AIRCR, after the debugger's setup has turned off a reset handshake of the HP's power controller, restarts the HP from the vector table in ITCM, keeps ITCM's contents and does not disturb the Secure Enclave (attach record). The reset line of the debug connector cold-boots the whole chip, Secure Enclave included, and the debugger software pulses it on its own when a connect fails (probe record).

**Debug.** The DevKit has no on-board probe; an external one attaches to connector J16 [H43, pages 3 and 9]. SWD works at the board's 1.8 V; JTAG does not answer (probe record). SEGGER's J-Link software names the part's two cores as devices, and with a setup file that names the HP's access port it connects to the HP at the first attempt, with no reset (attach record). No released open tool carries a description of the part.

**Console.** The board's USB bridge has two serial channels: the first is the Secure Enclave's UART, on which the toolkit talks to it, and the second is UART4 or UART2 as jumper J26 selects, UART4 by default [H43, pages 6, 9, 10 and 15]. Alif's Zephyr uses UART4 as the HP's console at 115200 baud [H46, `alif_e7_dk_ae722f80f55d5xx_rtss_hp.dts`].

**What the port must give.** The port contract of section 14; the scripted logical-time mode of section 15; and what `make board` needs: identify the board, load, start, capture the console and decide each run's result, with no hand on the board once it is set up.

## Overview

### What the port takes from outside

- **CMSIS-Core** [H40], the pinned input the nRF54L15 port already uses: its Cortex-M55 header gives the core's registers. The port supplies the small device header that CMSIS-Core asks of its user.
- **The manual's facts.** The addresses and interrupt numbers of what the port drives, UART4, one universal timer channel, the pin and clock controls they need, and the two memories, are stated once in the port's own header, each from the table of the E3 manual that gives it. Nothing of Alif's device pack is used: not its headers, its startup, its linker scripts or its drivers. That costs a few dozen constants written by hand, and the risk that one is wrong, which shows at bring-up as a console that stays silent; it removes an Alif-licensed build input. A build check keeps it so ("Verification").
- **The debugger software**, SEGGER's J-Link, as an external program at the version the plan's toolchain table names, with its device description of the part. The connect needs a setup file that names the HP's access port and turns off the reset handshake. It is a configured external input of the host, like the toolkit, until the port's own replaces it.
- **The toolkit**, for board setup only ("Board setup").

The Zephyr port of this board builds against Alif's Zephyr SDK as a pinned external input; it is section 14's Zephyr port and not this section's subject.

### Starting from the vector table

While the boot entry is one that loads to ITCM, the HP core's vector table register is zero after every reset, the Secure Enclave's release and a core reset alike, so the core takes its stack pointer and entry from the table at the base of ITCM (attach record). The port's firmware is linked with its vector table there. Three ways of putting it there follow, and the startup code cannot tell them apart:

- **A test run.** The debugger resets the core and holds it at the reset vector, writes the load image into ITCM, reads it back, and resets the core again. The second reset keeps ITCM, so the core starts the image just written.
- **Power-on.** A boot entry that loads the same load image to the HP's ITCM and boots it: the Secure Enclave copies it from MRAM at every cold boot.
- **The park image**, the boot entry of a board set up for test runs: a vector table and a loop with interrupts masked. It exists so that the Secure Enclave releases the core, and it turns nothing on, so nothing it could leave running needs to be listed or stopped.

The load image is one contiguous range of ITCM: the vector table, the code, and the initial contents of everything that lives in DTCM. Startup copies those to DTCM with a scalar loop of its own; no library memory function and no vector instruction reads ITCM.

### Startup

The reset path is the bare-metal M-profile ports' own, with what this core adds. It sets the main stack's limit register, so a stack that outgrows its static bound faults instead of writing below it; masks interrupts; makes the machine quiet (section 14, "Quiescence"), which here means stopping UART4 and the timer channel, disabling and clearing every interrupt line, and assuming nothing about the state a core reset leaves in a device; copies and clears DTCM's contents; gives access to the floating-point and vector registers and sets the floating-point modes as section 15 states; invalidates and enables both caches; starts the engine's clock; and runs the firmware. The port asks nothing of the Secure Enclave at run time: it calls no service and changes no clock.

The caches do not serve tightly coupled memory, so they matter only to what a configuration places in bulk SRAM or MRAM. They are enabled in every configuration, so one startup serves all, and each measurement record states their state. MVE is enabled at startup, and nothing uses it until section 15's conditions for an override hold; this board is where that section's preservation test runs.

### Placement

| Memory | Holds | Why |
|---|---|---|
| ITCM | The vector table, all code, the load image of DTCM's initial contents | Single-cycle fetch. Code is built with no data among it, no literal pools and no jump tables, so nothing but the core's vector fetch and startup's copy reads ITCM as data |
| DTCM | Read-only data, the linked images and schedule, initialized and zeroed data, the main stack and the fault handler's stack, the port's buffers, the `fast` and `normal` arenas | Single-cycle data, and the one place vector operations on data are supported. The interpreter fetches opcodes as data (section 15), so bytecode belongs with data |
| Bulk SRAM | The `dma` arena, when a configuration reserves one; the `normal` arena or the bytecode in a measurement configuration | One address for the core and for a DMA controller; cached, so a driver that shares it with DMA owns the cache maintenance (section 14) |
| MRAM | Nothing in a test run. The boot entry; and, in a measurement configuration, bytecode read in place | Section 15's read-only mapped storage. Written only by the toolkit, between engines |

The default puts everything in tightly coupled memory because that is what the debugger loads and what needs no setting of the Secure Enclave's. Section 15's comparisons, the dispatch loop's fetch against the bytecode's, tightly coupled against cached memory, are measurement configurations that move one thing at a time and state the placement in their records. A DMA buffer never lies in DTCM: a controller would need its global address, a second name for the same bytes, and the port offers none. The port itself uses no DMA.

The link fails when a placement leaves its memory, when two share a byte, when a section holding data is placed in ITCM outside the load image, or when the stacks' sizes are below the whole-program bound of tracker `static_stack_check`, which covers startup, the deepest nesting of the port's interrupt priorities and the floating-point state that lazy preservation can stack. `smlm_init` refuses arenas smaller than the configuration needs, and the firmware reports that refusal as a failed test.

### Clock and alarm

The engine's clock is one channel of the universal timer: a 32-bit counter with compare registers, clocked by the system bus clock and not by the core's own, with one interrupt line to the HP for its overflow and its compare [H42, 12.2.1, Table 12-9, and the M55-HP interrupt map]. `tick_hz` is that clock's rate, a constant of the build. The Secure Enclave sets the clock tree before it releases a core [H44, 2.9.1], and the port never changes it.

At 400 MHz the counter wraps every 10.7 s, so the port extends it (section 14, "The clock"). The extension has one word of state, the count of overflows, written only by the channel's handler. Three rules keep it right:

- **Reading.** Only the engine thread reads the clock. A reading masks the channel's interrupt, reads the counter and the overflow indication, and, when an overflow is waiting for the handler, reads the counter again and counts that overflow. The combination is a pure function of what was read, tested on the host.
- **Arming.** `alarm(at)` runs with the channel's interrupt masked and decides one of three things from the time, the overflow count and the counter: the time has passed, and the port requests the stop at once; the time lies before the next overflow, and the port writes the compare, enables it, and reads the counter once more, requesting the stop itself if the counter has reached the time, so nothing depends on whether a compare fires for a value already passed; or the time lies after the next overflow, and the compare stays disabled. `SMLM_NEVER` and every time beyond the clock's range disarm. The decision is a pure function, tested on the host at each boundary.
- **The handler.** On an overflow it advances the count and, when the armed time now lies before the next overflow, enables the compare with the same check. On a compare it disables the compare and requests the stop. It is the one handler that touches the alarm, so arming and firing never interleave except at the mask.

The count stays below 2⁶² − 1 for 365 years at 400 MHz. The idle primitive masks interrupts, tests the doorbell and the wake time, and executes WFI only if neither has fired; the overflow interrupt ends a WFI like any other, and the idle goes round again.

The port checks at startup that the counter advances, and the board's clock test checks its rate against the host's clock across an interval long enough for the console's jitter not to matter. A measurement firmware also reports the core's cycles per tick, so a record states the core frequency it measured, not one it assumed.

### Console

UART4 is a 16550-style UART with a 32-byte FIFO [H46, `e1.dtsi`]. The port programs it for 115200 baud, eight data bits, no parity and no flow control, and routes its two pins. It uses no interrupt and no DMA. The writer puts bytes into the FIFO and waits for room for no longer than the line time of the FIFO and a margin; a wait that ends otherwise ends the test as failed. The transmitter never waits for the host, so a host that does not read loses bytes and the target never stalls; the runner refuses the result that lost them.

Everything a test reports is the run format of `spec/run`, which the RP2040's and nRF54L15's runners and firmware share: the ready line of each boot, the runner's start line, and one result block that opens with the build and execution identifiers and closes with the result and a CRC-32 of the block. This section adds no line and no field. The ready line's reset reasons are the HP subsystem's reset status word as the firmware read and then cleared it; the runner treats them as evidence. In the scripted mode the trace goes out as hex lines within the block (section 15); in real time the trace sink is section 17's ring, which never waits for the line.

**The receive direction is untrusted input.** Each boot of a test firmware takes one line, the start line, of the run format's fixed length. The firmware polls the receiver while it waits and has nothing else to do, takes exactly that many bytes into a buffer its startup cleared, and checks the line's form and CRC-32 before acting. A line that fails the check, or a receiver that reports an overrun, a framing error or a break while the line arrives, is refused with a line that says so, and the boot takes no other. Received bytes reach only that buffer: they never enter a result block and never reach the scripted mode, which takes its intakes from the linked schedule alone. A firmware built for a product takes no line unless its configuration asks for it.

### Faults

The configurable fault exceptions stay disabled, so every fault escalates to HardFault and the fault status registers keep its cause [H35, B3.31]. The HardFault handler moves to a stack of its own, so it needs no byte of the stack that faulted, and writes a fault block: the status registers; the fault address registers only where their valid bits are set; and the return address from the exception frame, only when the frame lies wholly within the main stack's linked range and the status records no fault while it was stacked, the stack limit's included. Otherwise it says the frame is missing. The block ends with the execution identifier when the boot had accepted a start line, and is then the run's result; before that it is evidence only. The handler then waits. A fault inside the handler is a lockup, which the runner sees as silence.

An NMI is unexpected in a test firmware, which starts no watchdog; its handler writes a fault block that says so.

### The watchdog

The HP's watchdog raises an NMI when its period ends and resets nothing: the manual leaves any reset on its expiry to the NMI handler's firmware [H42, 12.3.1]. So the watchdog of section 14 is, on this board, the watchdog's NMI and then a reset the handler requests. What that reset can be is open: a core reset through AIRCR was seen only with the debugger's setup applied, and a reset of the subsystem or the chip is the Secure Enclave's to perform ("Risks and open questions"). No test firmware starts the watchdog: the runner's deadline sees every hang, and the next run's load starts from any state the debugger can reach. The health scenarios that need a watchdog wait for the probe that settles the reset.

### Board setup

Setting a board up is a separate command that a person starts, never part of a run. It builds the park image, writes a description of one boot entry for the toolkit (load to the HP's ITCM, boot on the HP, unsigned), and runs the toolkit's table generator and its MRAM writer as subprocesses from argument vectors, at the path the host's board configuration names, each under a deadline. It says first what the write replaces, the whole application boot table, and proceeds only when told to. It then checks the result the way a run does: a connect to the HP that needs no reset.

The toolkit talks to the Secure Enclave over the bridge's first channel, and the setup command is the only thing of ours that causes traffic there. The command uses the toolkit's two programs named above and no other: nothing that updates the Secure Enclave's firmware, changes the life-cycle state, or provisions a key. The toolkit's own files and outputs stay in its directory; the tree, the build tree and the records hold none of them. The same command, given a firmware's load image, writes it as the boot entry: that is how an image that boots at power-on is installed.

### Unattended control

`make board` on this board is a Ruby runner that drives the debugger software as a subprocess, from an argument vector, with a deadline on each step. It drives one board, which the host's board configuration names by the probe's serial number, the two serial devices of the bridge, and the part's identification as the debug port and the core report it. Every debugger invocation names that probe.

**One run.**

1. **Refuse** before touching the board if the debugger software is missing or older than the toolchain table's floor, the setup file or the configured probe is absent, the console's device is absent, or the ELF has a loadable segment outside the HP's ITCM.
2. **Connect** to the HP over SWD, in a mode that cannot fall back to the reset line, and compare the identification read with the configured one. A mismatch ends the run. A core that does not answer is "Recovery" below.
3. **Open the console.**
4. **Load.** Reset the core and hold it at the reset vector, write the load image into ITCM by memory writes, and read it back. A difference ends the run as programming failed.
5. **Start.** Reset the core, let it run, and wait until every debugger process the runner started has exited. This is the run's last debugger operation.
6. **Send the start line**, with a fresh execution identifier, on the ready line that names the loaded build. Any other ready line, or none by the deadline, ends the run with no result.
7. **Capture** the console until the end line of the first block after the start line, or the run's deadline.
8. **Report**, after storing the transcript outside the tree, and leave the board running the firmware's end wait.

**What the runner promises.**

- **One board.** Every operation goes to the configured probe, and the identification is compared before anything is written.
- **The reset line is never a silent fallback.** No connect may pulse it. The runner pulses it in one place, the recovery step, and its report says so.
- **The Secure Enclave's UART is not opened.** A run neither writes nor reads the bridge's first channel, and starts no toolkit program.
- **Writes go to the HP's tightly coupled memory only**, by the load. The runner writes no MRAM and reads no memory at an address the target supplies.
- **No debugger operation after the start.** The verdict comes from the console alone, never from a reading of the core.
- **Nothing is retried within a run**, the recovery step apart, so the first failure is the one reported.

**Recovery.** When the HP cannot be reached, because the chip is in a state no core reset leaves, the runner pulses the reset line once, without connecting, waits for the Secure Enclave's boot for a bounded time, and connects once more. The owner allowed this on 21 December 2026 as an explicit step that is reported. The report names the pulse whether or not the second connect succeeds, and a run that needed it is not thereby failed. If the core still does not answer, the board needs a hand: no boot entry releases the HP, which the setup command fixes, or the probe's cable or the board's power is at fault.

**What the runner reports.** Three things apart, as the other boards' runners do:

- **The result:** passed, failed with the firmware's status, faulted with the fault block's record, or none with its reason, as `spec/run` orders the reasons. Only a complete block saying passed, with this run's build and execution identifiers and a matching checksum, is a pass.
- **What the board showed:** each ready line with the reset status it reported. A status that shows a reset of the chip the runner did not make is reported as that. A silent board is reported as silent.
- **The board session:** ready for the next run; refused (a tool, the setup file, the probe, the console, the identification, the ELF); recovered by a pulse of the reset line; or needs a hand; with the programming reported as verified, failed or unknown.

### Measurements

Cycles come from the DWT cycle counter, cross-checked against the engine's clock; a window that disagrees with the clock beyond its resolution, or that is longer than the counter's wrap, is refused, never adjusted. A debugger session may leave the trace enable in any state, so a measurement firmware sets it in the boot that runs its test and checks at each window that the counter advances. The PMU's event counters are there for cache and branch events [H8].

Each record states the board and part, the Secure Enclave's firmware version, the core frequency measured, the cache state, the placement of code, data and bytecode, the compiler and its flags. Which rows of the plan accept this board's records is the plan's to say. What this board cannot give is anything about another part's memories or clocks.

## Invariants

1. **A number from this board names this board.** Holds because every measurement record states the board and the part. Broken by a figure quoted without them. Checked by review of each record and each plan item that cites one.
2. **A run's result belongs to that run.** Holds because the runner accepts only a complete block with the execution identifier it sent, and the firmware takes one identifier from one start line into memory its startup clears. Broken by a firmware that keeps an identifier across a reset, or a reader that accepts a block it has not checked whole. Checked by the run frame and console tests.
3. **Nothing reads ITCM as data but the vector fetch and startup's copy.** Holds because code is built with no data among it and the link places every data section in DTCM. Broken by an object built with literal pools, or a section placed by hand. Checked by the link check and its seed.
4. **MRAM does not change while an engine lives.** Holds because no firmware path writes MRAM and the runner never does; only the setup command writes it, through the toolkit, with no engine running. Broken by a store backend that writes MRAM. Checked by a build check that fails on a store to the MRAM range in the runtime or the port.
5. **The reset line moves only in the recovery step.** Holds because every connect uses the mode that cannot fall back, and one function of the runner pulses the line and records it. Broken by a connect in the debugger's default mode. Checked by the runner's cases with a stand-in debugger, and on the board by the reset status of the next ready line.
6. **No Alif-licensed file is read by the bare-metal build.** Holds because the port's include path is the runtime's interface, CMSIS-Core and the port's own directory. Broken by an include of a pack header. Checked by the build check.
7. **A fault block reports the hardware's record or says what is missing.** As section 24's invariant 6, by the same handler.

## Interfaces

- **To the engine:** the port interface of section 14, unchanged. `now` and `alarm` are the extended timer channel; the trace sink is the scripted mode's console writer or section 17's ring.
- **To the firmware:** the port's own functions, as the other bare-metal ports have them: initialize, make quiet, post from a handler, the doorbell and idle, the scripted mode, the console writer, and the run's frame.
- **To the host:** the debug connector through the configured probe; the bridge's second channel as the console; and the host's board configuration, which names the probe, the serial devices, the part's identification, the setup file and the toolkit's path.
- **To the Secure Enclave:** none at run time. At setup, the boot table, through the toolkit.

## Failure handling

The runner's three reports are the failure table of a run. Beyond them:

- **The HP does not answer.** The recovery step, once, reported; then needs a hand.
- **Arenas too small.** `smlm_init` refuses; the test ends failed, with the refusal in its block.
- **A fault before the start line.** A fault block with no execution identifier: evidence, and no result.
- **A lockup, or a firmware that never reaches its ready line.** No block by the deadline: no result. The next run's load recovers the board.
- **A chip reset during a run.** The Secure Enclave reloads the boot entry, so the park image runs and the console stays silent: no result, and the next ready line's reset status shows the reset.
- **The toolkit fails at setup,** or gets no answer from the Secure Enclave. The setup command reports the toolkit's exit and its escaped output, changes nothing else, and does not retry a write on its own.

## Security

The trust model of section 3 holds unchanged: images are linked into trusted firmware, and the loader treats every image as untrusted input.

**A development board.** The part is in its development life-cycle state with no customer key provisioned: the Secure Enclave boots an unsigned entry, and every kind of debug is open (boot and attach records). Anyone with the debug connector or the USB cable can replace the firmware. That suits a test board that holds no secret, and `make board` needs it. The port never moves the part toward a secured state: it changes no life-cycle state, key or one-time-programmable setting, and the setup command cannot. A release configuration, signed entries, debug closed, the Secure Enclave's services, is designed before the port becomes a release target.

**One secure image.** The core starts in Secure state and the port never leaves it, so this is not section 14's deployment for a TrustZone-M target; it is the board's development and test configuration, in which the HP subsystem is one trust domain.

**The console's authority.** The serial peer can start the linked test, once per boot, and nothing else: no choice of program, schedule, address or operation. That is accepted on test firmware only. The execution identifier and the CRC-32 give correlation and detection of accidental damage, not authentication.

**Host side.** Text from the board reaches a terminal or a log only through the runner's escaping funnel for target output; so does every line the debugger software or the toolkit prints. The console reader is the shared untrusted-input reader of the run format, with its bounds and its fuzz target. What the runner parses of the debugger's output, the identification and the outcome of the read-back, is bounded in size, lines and time and validated the same way; anything else it prints is evidence, never a verdict.

**External programs.** The debugger software, its setup file and the toolkit are trusted tools of the host that this project does not build, run from configured paths. The toolkit has the Secure Enclave's maintenance authority over the chip, so only the setup command runs it, with two fixed programs and arguments the command builds itself.

## Verification

Each passing case is paired with a seeded fault that proves the code under test ran. Cases marked host run without the board; the rest run on the board through `make board`.

- **The port's tests on the board.** The AN547 port's tests carried over, one firmware each: the clock, the alarm, posting, the host loop, quiescence, a fault; their seeds as on the AN547.
- **Clock** (host). The combination of counter and overflow count with an overflow waiting and with none, at the wrap. Seed: a combination that ignores the waiting overflow returns a time 2³² ticks behind, and the test fails. On the board, successive readings never decrease across several overflows while the alarm fires.
- **Clock rate.** Two marks a known number of ticks apart reach the host within the tolerance of its clock; the core's cycles per tick are reported. Seed: a build with `tick_hz` halved is off by a factor of two, and the test fails.
- **Alarm.** A passed time stops at once; a time within the current period stops then; a time several overflows away stops then and not at an earlier overflow; a replaced alarm stops only at the new time; `SMLM_NEVER` never fires. The arming decision's boundaries on the host. Seeds: an arming without the check after the compare is written misses a time one tick ahead, and the bounded wait ends the test failed; a port that arms the low 32 bits of a distant time fires in the current period, and the test fails.
- **Startup quiescence.** The AN547 port's reset test: a first life leaves the timer's compare pending and enabled and the UART's interrupts enabled, masks interrupts and re-enters the reset path; the second life finds, before it unmasks, that no handler ran and every source is disabled and clear. Seed: a reset path without the timer's stop finds the compare pending, and the test fails.
- **Starting from the vector table.** Two runs of different builds in a row each pass with their own build identifier, so each started from the table just loaded. Seed: a runner that skips the second reset leaves the core held, no ready line arrives, and the run gives no result.
- **Faults.** A permanently undefined instruction: the result is faulted, the status shows the escalated fault, and the return address is the instruction's address from the ELF. Seed: a handler that reads the frame from its own stack reports another address, and the comparison fails.
- **Stack limit.** A firmware that overruns its stack: faulted, with the stack-limit status, and the data below the stack intact. Seed: without the limit register set, the overrun writes below the stack, and the check of that data fails.
- **Run frame.** The firmware's line cases, with the runner's line replaced: a truncated line, a wrong CRC-32, a second line in the same boot, stale bytes ahead of the line, a line with a framing error; each is refused or never read, and the test does not run. Seed: a firmware that skips the line's check runs its test on the damaged line, and the case fails. The runner's cases are the shared reader's, from recorded transcripts (host).
- **Each runner report** (host, with a stand-in debugger). A case per report: each result and each reason for none; the refusals for a missing tool, an absent probe, an absent console, a wrong identification and an ELF with a segment outside ITCM; programming failed on a read-back that differs, and unknown on a tool that exits without evidence; recovered, and needs a hand. Seeds for the reset line: a runner that connects in the debugger's default mode makes the stand-in pulse the line outside the recovery step, and the case fails; a runner that leaves the recovery pulse out of its report fails the recovered case.
- **Recovery,** at bring-up: with the HP made unreachable, by a boot table that does not boot it, the run reports needs a hand after one reported pulse; after setup, the next run connects with no pulse. Seed: a configuration naming another part's identification is refused before any write.
- **Scripted mode.** The schedules the AN547 runs give a trace byte-equal to `smlm`'s, leaving out `init`'s build identifier as section 15 does. Seed: one changed record in the firmware's schedule makes the comparison fail.
- **Link and build checks.** The archive links no floating-point helper, as section 15 states for a core with double precision, and holds no MVE instruction outside the override objects; the link fails on a placement outside its memory or on data in ITCM; the build fails on an include from Alif's pack. Seeds: a constant table placed in ITCM fails the link; an object built with literal pools fails the check; an include of a pack header fails the build.
- **Measurement windows.** A window whose cycle count disagrees with the clock is refused. Seed: a firmware that disables the cycle counter inside a window has the window refused, not reported.
- **Setup** (host, with a stand-in toolkit). The command passes the fixed programs and its own arguments, stops without the confirmation, and reports a failing toolkit without retrying. Seed: a stand-in that exits nonzero after the generator makes the command report failure, not success.

## Costs

- **A run.** Two core resets, one load of at most 256 KB over SWD and its read-back; no MRAM write, no toolkit, no boot of the Secure Enclave. A cold boot costs seconds and happens only in recovery.
- **Setup.** One MRAM write through the toolkit, about ten to twenty seconds, once per board and once per power-on image (attach record).
- **Read-only data twice.** Its load image in ITCM and its home in DTCM; startup copies it once per boot, with a scalar loop.
- **Code without data.** Constants that a literal pool would hold are built by instructions or read from DTCM. The cost in cycles per dispatch is measured on this board, against the same code with pools, before any figure depends on the choice.
- **The clock.** A reading masks one interrupt line for two or three register reads. The overflow handler runs every 10.7 s at 400 MHz. Arming is one decision and at most three register writes.
- **Console.** No copy: bytes go from the caller to the FIFO. At 115200 baud a trace record of the scripted mode takes milliseconds of real time, in logical time.

## Alternatives considered

- **The toolkit in every run:** write each test image as the boot entry and reset the chip. Rejected: an MRAM write and a boot of the Secure Enclave per run, ten to twenty seconds, traffic on its UART in every run, and the toolkit's first command after an idle period often gets no answer (boot record). The debugger load needs none of these. The toolkit stays for what only it can do, the boot entry.
- **Setting the stack pointer and program counter by hand** after a load at any address, with the park image left in place. Rejected: the startup would differ from a power-on boot's, with a vector table register to set and a stack the debugger chose; a reset from the image's own table has no such step.
- **The toolkit's sample image as the park image.** Rejected as the design: it is Alif's binary, and what it turns on is not ours to list. A loop of our own turns nothing on.
- **The high-efficiency core first.** It is the same core configuration with a quarter of the DTCM and at most 160 MHz, its console needs a jumper moved, and it is the core the chip wakes first from its low-power modes. It is the natural second core.
- **Zephyr first.** Rejected as the first step: the bare-metal port is the one that shows what the board needs, and Alif's Zephyr brings Alif's SDK and its services with it. The Zephyr port follows as section 14 plans.
- **Alif's device pack** for the headers, startup and linker scripts. Rejected: it is Alif-licensed, so it could only be a pinned external input, and the port needs a few dozen of its facts, which the manual states.
- **The system counter as the clock,** the AN547 port's construction: 64 bits of count and compare, no extension, no state. It is the better clock, and it is not available: only the Secure Enclave may write its control block [H42, Table 9-1, 12.5.4.1], and its count read zero twice on this board (probe record; the registers read are the count's, [H42, 12.5.5.2]). If the Secure Enclave can be made to start it, the port takes it and the extension is deleted.
- **SysTick as the clock.** Rejected: 24 bits of the core's own clock wrap every 42 ms at 400 MHz, it has no compare, and it counts the core's clock, which section 14 excludes. Alif's Zephyr uses it [H46], with a tick the engine does not want.
- **A low-power timer** on the 32.768 kHz crystal. Rejected: a tick of 30 microseconds is coarse beside the stop bounds the board measures.
- **The debugger's reading of the core as the verdict,** or a start word it writes into memory. Rejected for section 24's reasons: the console gives a verdict with no debugger session open, and nothing a console line authorizes survives a reset.
- **Listening to the Secure Enclave's UART during a run** to see a cold boot. Not needed: the reset status of the next ready line shows it, and an unopened device cannot be disturbed.
- **An open debug tool.** None of the released ones describes the part; SEGGER's does, and the owner accepted its terms.

## Risks and open questions

**The owner's:**

- **Rewriting the board's boot table with the park image.** The setup command replaces the entry the board holds, the toolkit's sample. Recommendation: do it at bring-up, so that nothing of unknown behavior runs before a test.
- **A release configuration** is not designed: signed entries, debug closed, the life-cycle state, the Secure Enclave's services. It is owed before the port becomes a release target.

**Unverified facts, each with its probe:**

- **What a core reset leaves running.** Whether a reset through AIRCR restores the HP's peripherals and clocks was not checked; only the core's state was. The startup assumes nothing; the quiescence test is the probe.
- **The reset handshake.** A core reset was seen only with the debugger's setup applied, which turns a handshake off. Whether the firmware's own request completes without it, and so what reset a watchdog's NMI handler can make, is open. Probe: a firmware that requests a reset in a boot no debugger session preceded.
- **What a lockup does** on this part. Probe: the lockup case, which reports what the board shows.
- **The reset status word** after a core reset, a pulse of the reset line and a power-on. Probe: the ready lines of each.
- **Clocks without the Secure Enclave's services.** Whether UART4 and the timer channel are clocked, and at what rates, under the boot table's default device configuration, and the frequency the Secure Enclave gives the HP core. Probe: the first console byte, the clock rate test, the reported cycles per tick. If a clock needs a service call, the port needs a client for the Secure Enclave's mailbox, which is a revision of this section.
- **The clock across WFI.** That the timer counts while the core sleeps. Probe: the clock test with the idle.
- **Compare semantics** of the timer. The arming rule assumes only that a compare fires when the counter equals it.
- **Data in ITCM.** What "not supported" means for a vector operation on data in ITCM, a fault or a wrong result. Nothing depends on it while invariant 3 holds. Probe: a test firmware that makes one such load.
- **A connect that cannot fall back to the reset line.** The debugger software falls back on its own when an attach fails, and a setup file that names the access port avoided it only while the core answered. Probe: a connect to an unreachable core with the candidate mode, watched for a cold boot. Until one is shown, invariant 5 is checked by the reset status alone.
- **The setup file.** Its origin and license are not established, and the register it writes is not identified in the manual. The port's own replacement is owed.
- **A chip identifier** the debugger can read. The identification compared is the part's, not one chip's; the probe's serial number names the board.
- **Which serial device is which,** and whether the bridge's second channel needs a modem line asserted. The first was shown to be the Secure Enclave's by the toolkit; the second is the console by elimination.
- **The pins J26 routes** for UART4, from the guide and the schematic. Probe: the first console byte.
- **JTAG** does not answer on J16; nothing here needs it.
- **Silicon revision.** The marking and the toolkit's revision names are not reconciled, and no errata document was found. A defect of this revision would show as a failure on this board alone, which stays a bug until explained.
- **Toolkit versions.** The guide read is a later release than the toolkit that talks to this board; the setup command's use is limited to what the sessions exercised.

**Carried from section 15:** whether MVE's float instructions follow FPSCR, and whether lazy preservation stacks VPR, stay open there; this board runs the test that section asks for before any override is enabled.
