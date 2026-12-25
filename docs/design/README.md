# SMLMicro design specification

**A statically typed functional language, a small bytecode machine and a host-managed runtime for several independent applications on a microcontroller.**

Draft 0.7 · 15 December 2026 · supersedes "Embedded ML for Cortex-M55", draft 0.1  
Device targets · Arm Cortex-M boards, each a port with a section of its own: the Cortex-M55 (15), the RP2040 (23), the nRF54L15 (24), the nRF52840 under Zephyr (32) · bare metal and Zephyr in 0.1; FreeRTOS later  
Host targets · macOS, Linux and FreeBSD on 64-bit processors in 0.1  
Later targets · Espressif ESP32-S3 (Xtensa) and ESP32-P4 (RISC-V)  
Companion · [implementation plan](../implementation-plan.md)

SMLMicro is Standard ML for microcontrollers: a dialect of SML with Erlang-style processes, not a complete Standard ML '97 implementation. Newly written code is licensed under BSD-2-Clause.

Each section of the design is its own file; this file holds sections 1-3 and the index.

## Sections

- [4 Language](04-language.md)
- [5 Regions and locality](05-regions-and-locality.md)
- [6 Values, objects and collection](06-values-objects-and-collection.md)
- [7 Binary data](07-binary-data.md)
- [8 Compiler](08-compiler.md)
- [9 Virtual machine](09-virtual-machine.md)
- [10 Image format and admission](10-image-format-and-admission.md)
- [11 Fuel and scheduling](11-fuel-and-scheduling.md)
- [12 Applications and processes](12-applications-and-processes.md)
- [13 Devices](13-devices.md)
- [14 Firmware integration](14-firmware-integration.md)
- [15 Cortex-M55](15-cortex-m55.md)
- [16 Budgets and performance](16-budgets-and-performance.md)
- [17 Diagnostics and debugging](17-diagnostics-and-debugging.md)
- [18 Verification and conformance](18-verification-and-conformance.md)
- [19 Walkthrough · receive to report](19-walkthrough.md)
- [20 Risks and open questions](20-risks-and-open-questions.md)
- [21 POSIX hosts](21-posix-hosts.md)
- [22 Bulk kernels](22-bulk-kernels.md)
- [23 RP2040](23-rp2040.md)
- [24 nRF54L15](24-nrf54l15.md)
- [25 Cortex-M55-HP on the Alif DevKit](25-alif-devkit.md)
- [26 Instruction search](26-instruction-search.md)
- [27 Avoidable work](27-avoidable-work.md)
- [28 The app slot and the ready-made firmware](28-app-slot.md)
- [29 Color LEDs, analog inputs and PWM outputs](29-color-leds-analog-pwm.md)
- [30 The Zephyr port, with a radio stack beside the engine](30-zephyr-port.md)
- [31 Bluetooth for programs: services, characteristics and the advertisement](31-bluetooth.md)
- [32 nRF52840 Dongle](32-nrf52840-dongle.md)
- [Appendix A · Changes from draft 0.1](appendix-a-changes-from-draft-0-1.md)
- [Appendix B · Prior art and source map](appendix-b-prior-art-and-source-map.md)
- [Appendix C · References](appendix-c-references.md)

## 1 Summary

Programs are compiled on a workstation. Type inference, module elaboration, pattern compilation, locality checking and bytecode verification all happen there. The device runs immutable bytecode directly from addressable storage. One C23 interpreter serves every application. The same runtime runs programs on macOS, Linux and FreeBSD, as the `smlm` command or inside a host program that embeds it, with console streams, arguments, time and files (section 21).

An application (app) is a group of isolated processes in the Erlang style. Each process has its own fixed-size heap, its own garbage collector and a mailbox. Processes share no memory and interact only by sending copied messages. An app owns a fixed memory budget and a share of execution time measured in fuel.

Short-lived data must be cheap and predictable. A packet handler can match a borrowed frame, update a counter and build a reply without allocating one object on the collected heap. The compiler either confirms that property for an annotated function or points to the allocation that breaks it.

**The first demonstration.** On one M55, a sensor parser and a reporting app run next to a third app that loops, allocates and spawns processes. A fourth app timestamps a periodic wakeup and reports jitter. The sensor stream keeps moving while the third app exhausts fuel, collects and is eventually restarted. The run produces a trace of dispatches, the measured worst service gap, peak memory by owner and the bytes actually copied.

**Status.** This document specifies an implementation that does not exist yet. Syntax, instruction encoding and budgets are design choices that the implementation plan tests in order. No firmware, hardware measurement, real-time certification or secure execution of hostile code is claimed.

**Scope of use.** 0.1 is a runtime for supervisory logic, protocol processing, configuration, application state machines and the orchestration of native data processing. High-rate data paths and tight control loops stay in native code (section 13).

**Review.** The design has been through three external reviews, kept in the project's records repository under `reviews/` and cited as `records:PATH@COMMIT`. Appendix A lists what each draft changed. Draft 0.5 corrects what the second review found wrong, reduces the scope of 0.1, and turns the interface questions that remain open into design gates (section 20). Each gate is settled, with a short design note and a model, before the milestone that depends on it. The first interpreter slice waits only for the first gate. Draft 0.6 aligns the text with the third review, which approved that start, and gives that review's findings to the gates. Formal specifications are in `spec/` (section 18).

### Conventions

**Must** states a conformance requirement. **Target** and **hypothesis** mark quantities to measure. **0.1** is the first usable release. **Later** marks work that is designed for but deferred; section 2 lists it. Sizes use binary KiB and MiB. A VM word or slot is 32 bits. A code unit is one byte. Listings are SMLMicro unless marked C, TOML or text.

| Sections | Topic |
|---|---|
| 1–3 | Summary, scope, architecture |
| 4–5 | Language, regions and locality |
| 6 | Values, objects and collection |
| 7 | Binary data |
| 8–10 | Compiler, virtual machine, image format |
| 11–13 | Fuel and scheduling, apps and processes, devices |
| 14–15 | Firmware integration, Cortex-M55 |
| 16–18 | Budgets and performance, diagnostics, verification |
| 19–20 | Walkthrough, risks and open questions |
| 21 | POSIX hosts |
| 22 | Bulk kernels |
| 23 | RP2040 |
| 24 | nRF54L15 |
| 25 | Cortex-M55-HP on the Alif DevKit |
| 26 | Instruction search |
| 27 | Avoidable work |
| 28 | The app slot and the ready-made firmware |
| 30 | The Zephyr port, with a radio stack beside the engine |
| 31 | Bluetooth for programs: services, characteristics and the advertisement |
| 32 | nRF52840 Dongle |
| A–C | Changes from draft 0.1, prior art, references |

## 2 Goals and scope

### Goals

1. **A typed functional language for device applications.** An SML-flavored dialect with sized integers, algebraic data, pattern matching, modules, explicit regions and a bit syntax for wire formats.
2. **Isolated processes, several apps on one engine.** Processes share no memory and communicate by messages. A looping, leaking or crashing process cannot corrupt another process, and a misbehaving app cannot starve another app. Isolation is enforced by the language and the VM, not by hardware.
3. **Explained allocation.** Every allocation has a stated destination: frame slot, region, heap or room that a driver lends. Annotations turn "this path does not touch the heap" into a build error when false.
4. **Deterministic replay.** The same image and the same logical schedule of external occurrences produce the same results, fuel counts and scheduling decisions on a POSIX host, on QEMU and on a board. A run on a board or on a host can be recorded and replayed (section 11).
5. **Small footprint.** Targets: at most 64 KiB of flash for the scalar engine and a 128 KiB RAM arena for four resident apps.
6. **Speed.** Target: with the interpreter and the optimizing compiler, workloads run faster on each device target's board than the same C compiled to WebAssembly and run by the wasm3 and WAMR interpreters (section 16). Speed on a POSIX host, which is a release target and where the test suites run, is a goal too: it is measured with the same workloads against the same baselines built for the host, reported beside the board's and never in place of them, and not given up for a gain on the board without both numbers stated.

### Non-goals

- Hard real-time guarantees for interpreted code. Time-critical work stays in native drivers.
- Running hostile images. 0.1 accepts images from the trusted compiler only, on a board and on a host.
- Compiling arbitrary Standard ML '97 programs unchanged.
- An on-device compiler, a JIT, or native code loaded by an app. A host-side native back end is later work, and the change to the trust model it needs is decided with it (section 20).
- Hardware isolation between apps or from native code.

### Release scope

| Area | 0.1 | Later |
|---|---|---|
| Language core | Hindley–Milner core, datatypes, records, patterns, refs, arrays, immutable vectors, closures, `while`, floating point (`real`, `f32`), scalar fixed point (`Fixed.Q15`, `Fixed.Q31`) | User `infix` declarations |
| Modules | Structures, signatures, transparent and opaque ascription | Functors, sharing constraints |
| Failure | `option`, `result`, uncatchable faults that stop the process | — |
| Memory | Explicit regions, locality checking, per-process sliding mark-compact collector run in slices | Automatic local placement, collection that skips settled data, no-heap profile that links the collector out |
| Effects | `@noheap`, `@noalloc`, `@nosuspend` | `@bounded(n)` fuel proofs |
| Binary data | Patterns, builders with explicit destinations, generated prefix parser | UTF segments, variable-width integer codecs |
| Concurrency | Isolated processes, typed bounded mailboxes, atomic copied messages, arrival-order `receive` with a timeout, services, monitors, spawn from declared process classes, restart policies in the manifest | Passing lent bytes between processes, selective receive, links, supervisors written in the language |
| Scheduling | Fuel, weighted round robin across apps, period caps, rotation of processes inside an app | Priorities, deadline scheduling |
| Devices | Devices handed to a process at its start, in a record that policy binds to the board's table; kinds declared once, with calls, bytes lent to read and to fill, watches and end policies; pins, I2C, and byte streams with one complete reference driver that receives by copy; timers; on POSIX hosts, console streams, program arguments and exit status, calendar time, and files opened beneath granted directories (section 21) | A full description language for kinds, direct loans of DMA spans, a service interface for the NPU; sockets and further file operations on POSIX hosts |
| Firmware integration | Arenas by memory class, typed C endpoints into services, health interface for the watchdog, next-wake and sleep information, crash record and snapshot decoder, typed store interface with a file backend on POSIX hosts; the same C interface embedding the runtime in a host program, with the POSIX port as a library | A flash backend for the store, sleep modes that lose memory, independent app update, VM-level breakpoints |
| Hosts | macOS on arm64 and x86-64, Linux on x86-64 and arm64, FreeBSD on amd64; bare metal on QEMU `mps3-an547`; bare metal and Zephyr on one measured M55 board; Zephyr with its Bluetooth on the nRF54L15, for the example of section 30, and on the nRF52840 Dongle, for the lamp of section 31 | FreeRTOS, Zephyr on other boards, ports to the ESP32-S3 and the ESP32-P4 |
| Tooling | `smlmc` compiler as a standalone binary, listings, placement and size reports, memory planning report, measured workload report, disassembler, `smlm` to run images on a host in real time or under a schedule and to replay traces, CMake integration, prebuilt for each host platform | Automatic timing analysis, live host session |
| Trust | Trusted compiler, structural verifier run at build time, formal specifications of the rules and protocols | Device-side typed verifier, untrusted images, updates with rollback |
| Performance | Three dispatch strategies (`switch`, computed goto, `musttail` tail calls) from one definition of each step, with a measured default per platform; scalar C helpers; the bulk kernel family with the two `CRC` rows as its first rows, and scalar rows for `Math` and the shortest digits, each priced by measurement on the boards (section 22) | Superinstructions, the numeric bulk kernels with the `Dsp` structures and their MVE overrides, each override on a measured gain (section 22), a native Thumb-2 back end from the typed SSA program |

The 0.1 column is what the implementation plan builds. A later item moves into a release only with a measurement or a use case that justifies its complexity.

## 3 Architecture

### One engine, three units of control

| Unit | Owns | Lifetime |
|---|---|---|
| Runtime | Ready ring, the last clock reading, the tables of kinds and devices, event queues, image registry | Host boot to shutdown |
| App | Image instance, grants, routes, process slots, fuel and resource accounts | Admission to completed teardown |
| Process | A private memory block (heap, frame stack, scratch), a mailbox, PC, wait state, one in-progress operation | Start or spawn to return or fault |

Only one thread mutates an engine. Interrupts and other cores post bounded records and set a stop flag. No SMLMicro code runs in interrupt context. All of an engine's state is in the arenas that the host gave it: the runtime keeps no static state, reads no clock and touches no device except through the port (section 14), so the engine is a function of its state and of what it takes in at defined points (section 11).

**Processes share nothing.** The engine can stop a process at any instruction boundary, when its fuel grant runs out or the host requests a stop. That is safe because no other process can observe its memory. Processes interact only through copied messages, and a process waits in exactly one way: `receive` on its own mailbox. Timers and device events arrive as messages. The app, not the process, holds the fuel account, so an app gets the same share of the engine whether it runs one process or fifty.

### Targets

The device targets of 0.1 are little-endian Thumb code on Arm Cortex-M cores, on many boards: each board is a port with a target section of its own, which states the board's figures. No board is the reference for another. The Cortex-M55 (section 15), on Alif's boards, the RP2040 (section 23) and the nRF54L15 (section 24) are the first. Device numbers come from any board, each labeled by its board and never compared with a simulator's; which figures are a board's own and which every target shares is the rule of section 16, "Own figures and shared figures". What needs a Cortex-M55, MVE and the figures of section 15, comes from an M55 board. FPU, MVE, TCM, caches and performance counters are optional and discovered from the board configuration. The bytecode ISA requires no board-specific feature: floating point runs on the FPU where the core has one and in the compiler's helper routines where it does not, with the same results (section 9).

The Espressif ESP32-S3, whose cores are Xtensa LX7, and the ESP32-P4, whose high-performance cores are RISC-V, are later targets [H10] [H11]. The language, the compiler, the instruction set, the image format and the portable runtime stay portable to them: what depends on a core, a board or an operating system sits behind the port interface of section 14 or in a target's own section, as section 15 does for the M55. Their ports and their board evidence are outside 0.1. The RP2040, two Cortex-M0+ cores implementing Armv6-M, is a supported port with its own section (section 23), and the portable runtime meets that architecture's limits: no unaligned access, no divide instruction, no exclusive access. The nRF54L15, one Cortex-M33 implementing Armv8-M Mainline with a single-precision FPU, is a supported port with its own section (section 24): the portable runtime builds for it unchanged, and `make board` runs on its board through the on-board debugger.

macOS, Linux and FreeBSD on 64-bit processors are targets of 0.1 as well, through the POSIX port (section 21). A host runs images of the same format under the same rules as a board, offers console streams, arguments, time and files as devices of its own table (section 13), and makes no timing claim.

| Host | Role | Release |
|---|---|---|
| POSIX hosts: macOS on arm64 and x86-64, Linux on x86-64 and arm64, FreeBSD on amd64 | Running programs with `smlm` or embedded in a host program, in real time; differential tests, sanitizers, schedules and trace replay in logical time. No timing claims. | 0.1 |
| 32-bit Linux | A test build: the same behavior with 32-bit pointers and sizes, as on the M55 | Tests only |
| Bare metal on QEMU `mps3-an547` | Architectural checks: integer execution, interrupt handoff, reset paths. No timing claims. [H2] | 0.1 |
| Bare metal on a Cortex-M55 board (the Alif DevKit with the E3 part, section 25; the E8 on the E8-AK board among others) | A supported port: `make board`, functional checks, and the M55's own timing, memory and energy measurements, MVE among them, labeled by board (section 15) | 0.1 |
| Bare metal on the RP2040 (Adafruit KB2040) | A supported port: `make board`, functional checks, and the Cortex-M0+'s own measurements, labeled RP2040 (section 23) | Development and test; a supported release target once functional and vetted (section 23) |
| Bare metal on the nRF54L15 (Nordic nRF54L15-PDK) | A supported port: `make board` through the on-board debugger, functional checks, and the Cortex-M33's own measurements, labeled nRF54L15 (section 24) | Development and test; a supported release target once functional and vetted (section 24) |
| Zephyr on Alif's M55 boards and on the nRF54L15 | Same engine behind the port interface of section 14, in one engine thread, as a guest of the kernel (section 30). Functional parity with bare metal; its timings are reported beside the bare-metal ones. | 0.1 on an M55 board; on the nRF54L15, where the port is built first, development and test as its bare-metal port (section 24), with Zephyr's Bluetooth beside the engine for the example |
| FreeRTOS | Same engine behind the port interface of section 14. | Later |

### Startup and admission

At boot the host supplies an arena for each memory class it uses, a port and the selected part of its app catalog, in one call (sections 10 and 14). A route whose receiving app was not admitted is closed: its sends return `Closed`, as they would for a stopped app, so leaving an optional app out refuses nothing else. For each app the engine checks image bounds and compatibility, admits its code (section 9), compares its needs of devices and its quotas with policy and reserves every fixed allocation, including the processes that the manifest declares. Loading starts nothing. The reserved processes are activated when the host starts the engine (section 14). A refusal of a required app rolls the whole load back; a refusal of an optional app leaves that app out. In 0.1 every image is self-contained. Sharing byte-identical code and constants between images is a later size optimization.

### Trust model

Release 0.1 accepts images produced by the trusted compiler, checked by the verifier at build time, and linked into trusted firmware or authenticated by the platform. One more way exists, on hobby and development boards alone: the ready-made firmware of a board runs the image that lies in its app slot, and nobody signed that image (section 28). Unsigned means one thing here: whoever can reach the board's USB, or can write to its serial port, can replace its program, as they can already replace its whole firmware through the chip's loader or the board's debugger. It does not mean trusted. The image is untrusted input as every image is, and the verifier at build, the loader's checks on the board, quotas and isolation hold for it unchanged, no more and no less than for a signed one. No build of a product gets the slot by default: the slot is the ready-made firmware's own part, which no other firmware links, and the link check refuses it anywhere else. A signature establishes provenance. It cannot fix a compiler bug. The VM, host C code, board support package and drivers are trusted. The runtime relies on two promises of the host it cannot check: the arenas are the engine's alone while it owns them, and the bytes of a loaded image stay readable and unchanged until the engine ends, in storage the host designates in the catalog; the loader accepts only storage so designated (sections 10 and 14). Separate process memory blocks contain ordinary exhaustion and language faults. A native memory error can cross all of them. Apps have no instruction for raw addresses, arbitrary C calls or self-modifying bytecode. Hostile downloads must not be admitted until the device-side typed verifier of section 18 exists and has been reviewed. On a POSIX host the same model holds: the host program authorizes each image, as firmware's catalog does, and for `smlm` that is the user who names the image file, as for any program they run; the verifier checks every image whole before it is loaded, which validates it and authorizes nothing; and a native memory error reaches whatever the user's account can (section 21).

