# SMLMicro implementation plan

Plan 0.6 · 15 December 2026 · implements [design specification](design/README.md) draft 0.7

This plan takes SMLMicro from an empty repository to the 0.1 release defined in section 2 of the design. Each milestone ends in a gate: evidence that must exist before the next one builds on it. Each milestone is divided into work items meant to be implemented, tested and reviewed as one commit.

Plan 0.5 follows the third external review, which approved starting M0, and M1 once gate G1 is closed. Against plan 0.4:

- **Gates sit before their first consumer.** Arena placement, the clock contract and boot quiescence are settled with the engine (G2). Cleanup records are settled with the frame and the collector (G3, G4). Admission and activation are settled before processes exist (G8a), device identity before imports (G7a), and binary evaluation order and the writer interface before binary data (G9).
- **Zephyr on the Alif E8 is in 0.1.** A small exercise runs at the first board checkpoint, and the port is a milestone of its own (Z1).
- **TLA+ with TLC is the model checker.** Its runner is in `spec/tla/`.
- **The evaluator leads in every milestone,** as principle 6 says. Plan 0.4 had several evaluator items after the code they check.
- **The integrated demo runs on the board before the release milestone,** and the cost profile is frozen family by family.
- **More items are marked L.**

## 1 Principles

1. **Highest risk first.** The interpreter, fuel accounting and preemption are proven with hand-assembled images before the compiler can emit anything.
2. **A gate before its subsystem.** A subsystem whose interface is still open has a design gate: the decisions its design file makes, with the model and cases they need, are reviewed before the first line of that subsystem is written.
3. **Specification before code.** A rule or protocol that has a specification is specified and reviewed before its implementation starts, and the implementation's tests are derived from it.
4. **Two tracks that meet at the image format.** The runtime (C23) and the compiler (OCaml) are developed in parallel. Until milestone M4 they share only the specifications.
5. **One source of truth.** The instruction table, the image layout and every other exact table are Strata facts. Generators and tests read them. Nothing is typed twice.
6. **The oracle comes before the optimizer.** The reference evaluator gains each language feature before the compiler does, so every compiled feature arrives with a differential test.
7. **Vertical slices.** Each language feature lands as parser, typing, evaluator, lowering, VM support and tests, in that order, inside one milestone.
8. **Stress modes from the start.** Every interpreter suite also runs under the single-step schedule, in which each call is granted exactly the fuel the previous call reported as needed, so the interpreter pauses at every step boundary with nothing to build for it. Collecting at every reservation is a build option of the first collector.
9. **Evidence from the board, early and repeated.** `make board` exists from the first board checkpoint and gains tests at every later one. The release milestone repeats measurements; it does not make them for the first time.

## 2 Repository and toolchain

```text
smlmicro/
  docs/            design/ (one file per subsystem), implementation-plan.md,
                   track/ (the work tracker's facts), language/ (reference notes)
  spec/            Strata specifications, tla/ (TLA+ models and their runner),
                   and data files for byte-level examples
  compiler/        OCaml, dune: bin/smlmc, lib/{syntax,typing,eval,core,ssa,emit}, test/
  runtime/         C23, CMake: include/smlmicro.h, src/, ports/{posix,an547,e8,zephyr}, test/
  basis/           the Basis library in SMLMicro
  examples/        telemetry, the four demo apps, board manifests, the reference driver,
                   host programs and embedding examples
  tools/           smlm, smlm-verify, smlm-inspect, generators, reports,
                   track, strata/ and strata-track/ (imported, with ORIGIN.md)
  bench/           benchmark sources and C baselines (results live elsewhere)
```

| Purpose | Tool | Needed by |
|---|---|---|
| Compiler | OCaml 5, dune, Menhir (its table back end links MenhirLib into `smlmc`: LGPL-2 with a static-linking exception, the same terms as the OCaml standard library every OCaml program links; accepted by the owner; permanent), Alcotest, QCheck | Compiler contributors |
| Specifications and tracker | Ruby 3.2 or later. Strata and strata-track are carried in `tools/strata/` and `tools/strata-track/`, each with an `ORIGIN.md` | Every build from a checkout, and every work session |
| Protocol models | A JVM and the TLA+ tools (`tla2tools.jar`, MIT; permanent), driven by `spec/tla/run.sh`. Release 1.8.0 or later: earlier releases can die while printing a liveness counterexample, two threads reading the liveness graph's file unsynchronized (upstream issue #597), and do not name the violated temporal property the runner matches. The runner reads the version from TLC's banner and refuses an older jar. Fetched from `https://github.com/tlaplus/tlaplus/releases/download/v1.8.0/tla2tools.jar`, SHA-256 `b6cd3c359d6b9f5ee8af6699fb8e0e87606cbbff644954fbe79fd8f4b68da6f7` | Anyone changing a protocol model |
| Conformance oracle | SML/NJ (BSD-3-Clause; permanent), run as a subprocess from an argument vector and never linked: the independent implementation of SML with which design §18 compares the Basis and the evaluator. Release 110.99.6 or later: the oldest release a gate host installs (FreeBSD's port `lang/smlnj` is 110.99.6.1, for amd64 and i386 only; Homebrew's formula on macOS is 2026.3). The oracle needs the capabilities design §18 "Qualifying an installation" lists (`Int32`, `Int64`, `Word8`, `Word32` and `Word64`, a default `int` of at least 32 bits, `real` as binary64 with its bits readable), which 2026.3 has (design reference L17) and 110.99.6 is unverified to have until the FreeBSD gate first qualifies it. Before each run one bounded step reads the version from SML/NJ's banner, refuses an older release and probes each capability | `make gate` (level 1), `make soak` and milestone gates (level 2) |
| Runtime | C23, built with clang 20 or later and no other compiler: clang 20 is the first release with every C23 feature the runtime uses (enumerations with a fixed underlying type), and the configuration refuses gcc, an older clang and any clang that fails its C23 probe ([C style](c-style.md#language-and-compiler)). CMake 3.20 or later (for `ctest --test-dir`) and Ninja, the host's clang with ASan and UBSan, the toolchain's `objdump` for the runtime's link check, CBMC for bounded checks of the runtime's pure arithmetic | Everyone |
| Fuzzing | libFuzzer (LLVM, Apache-2.0 with LLVM exception; permanent), from a clang 20 or later that ships it: the runtime's own floor, since every flag `make soak` uses is older than clang 20. On macOS Homebrew's `llvm` (Apple's clang has none), on FreeBSD an LLVM port's clang (`clang23`). The fuzzing build refuses at configure a compiler that cannot link a libFuzzer binary. Never linked into firmware or a release | `make soak` |
| Device | clang 20 or later targeting `thumbv8.1m.main-none-eabi` (`-mcpu=cortex-m55`) for the runtime and the bare-metal ports; a linker for bare-metal firmware (lld, or the GNU linker of another toolchain; unverified which); the Arm run-time ABI helper routines (`__aeabi_`) at the final link, from compiler-rt's builtins for the target or the linking toolchain's libgcc (unverified per port); QEMU with the `mps3-an547` machine; the Alif E8 board. Later targets: Espressif's esp-clang for Xtensa (ESP32-S3) and upstream clang for RISC-V (ESP32-P4), unverified | Everyone |
| Zephyr port | Alif's Zephyr SDK (v2.4.0: Zephyr 4.1 with Zephyr SDK 0.17.0, GCC 12.2; the release to pin is an input below) builds Zephyr, the port's glue and the firmware, and links the runtime as a static library that the runtime's clang builds outside Zephyr's toolchain, for the same CPU and ABI (design §14 "Building the runtime") | Z1, and `make board` for the Zephyr build |
| Speed baselines | A C compiler with the `wasm32` target; wasm3 and WAMR, built for the E8 and for each host platform from pinned sources | Board and host measurements, from B1 |
| Host platforms | The release platforms of design §21: macOS on arm64 and x86-64, Linux on x86-64 and arm64, FreeBSD on amd64, each with clang 20 or later for the runtime and the POSIX port, and its own default C and C++ compilers for the embedding tests (GCC on Linux, Apple's clang on macOS, the base system's clang on FreeBSD; unverified which versions). The oldest release of each operating system the binaries support is chosen with packaging (M10.4) | M2.5, M2.10, H1, M10.4 |
| Continuous integration | Disposable hosted machines of each release platform that run the host suites for each pushed batch of landings (design §21, M2.10); the project's shared FreeBSD build host runs no CI job. GitHub Actions provides them (owner, 17 December 2026) | M2.10 onward |
| Orchestration | A top-level `Makefile` with the targets below | Everyone |

Files generated from a specification are build outputs. The build runs the Ruby generators, regenerates a file when its specification or generator changes, and never commits one, so a build from a checkout needs Ruby. A release distribution carries the generated sources: a user who builds firmware from one needs clang 20 or later for the runtime, the C toolchain of their firmware for the rest, and the released `smlmc` binary, and neither OCaml, Ruby nor Java.

| Target | Runs | When |
|---|---|---|
| `make check C=<component>` | Unit tests of one component, or one specification or model | While developing an item |
| `make spec` | Every Strata specification with its cases and broken variants, and every TLA+ model with its passing and broken configurations | After changing one |
| `make spec-deep` | The extended explorations: the opt-in ownership cases and the larger model configurations | At the gate of a milestone that implements a modeled protocol, and before a release |
| `make gate` | Every suite that exists so far: both test suites, `make spec`, sanitizer builds, the POSIX port's suites under ThreadSanitizer on 64-bit hosts, differential tests with fixed seeds, the Basis comparison with SML/NJ, the QEMU suite, the size report | Once, before each commit |
| `make soak` | Long random differential and fuzz runs, the three-way differential with SML/NJ among them | Before a milestone gate |
| `make board` | The hardware-in-the-loop suite on the reference board, unattended, with reset and power under script control, for the bare-metal build and from Z1 for the Zephyr build | At board checkpoints, in M9b to M9d and Z1, and before a release |

Each milestone adds its suites to `make gate` and `make soak`; the first item of a milestone says which.

Build output is out of tree and its location is configurable. Test logs are written there, and model-checker logs to a temporary directory. The model runner's cache of met expectations stays beside it and is ignored. External reviews, benchmark results and raw samples go to a separate records repository (`microml-records`, beside the checkout) and are cited from documents as `records:PATH@COMMIT`, that is by path and commit. Small files that a test reads as input are fixtures and stay in the source tree.

A 32-bit host build is part of the gate on Linux. macOS has no 32-bit host target, so on macOS the 32-bit coverage comes from the QEMU suite and from a Linux container. The 32-bit build is a test build, which shows that behavior does not depend on the width of a pointer or a `size_t`; it is not a release target. From M2.10, continuous integration runs the host suites of `make gate` on each release platform for each pushed batch of landings, and each landing passes `make gate` locally first (design §21).

## 3 Milestones

| | Milestone | Track | Gate |
|---|---|---|---|
| M0 | Foundations | both | The repository builds. Generators produce the opcode tables from `spec/isa` and the container layout from `spec/image`. Design gate G1 is closed. |
| M1 | Interpreter slice | runtime | The golden trace matches `spec/isa`. Committed execution prefixes are equal for every quantum schedule, with block fuel charging on and off and under each of the three dispatch strategies, and a quantum smaller than the next step changes nothing and reports the fuel needed. Invalid code is rejected, including bad prefixes. |
| M2 | Engine, scheduler, hosts | runtime | G2 is closed. The scheduler, run over synthetic processes, follows the traces of its model. In logical time on a POSIX host and on QEMU, a busy app cannot starve a second app, and the dispatch traces are identical. In real time on each release host platform, a busy run returns through the alarm, and continuous integration runs the host suites there. |
| B1 | First board contact | runtime | `make board` runs unattended. Cycles per dispatch, the longest poll-to-poll interval, interrupt to native dispatch, a synthetic process wake and one DMA transfer are measured on the E8, and the interpreter against wasm3 and WAMR under each dispatch strategy, on the E8 and on each host platform. The engine has run in a Zephyr thread on the E8. |
| M3 | Front end and reference evaluator | compiler | The evaluator runs the core corpus. A generator of well-typed programs exists. |
| M4 | First compiled programs | both | G3 is closed. Generated first-order programs agree between evaluator and VM, their float results bit for bit on the 64-bit and 32-bit hosts and on QEMU, and agree with SML/NJ on the subset the two languages share (design §18). A million tail calls use constant stack. |
| M5 | Heap, closures, collection | both | G4 and G5 are closed. Churn tests pass with a collection at every reservation and a pause at every collector sub-step. A collecting process does not stall another. Layouts equal `spec/layout`. |
| B2 | Collector on the board | runtime | The longest collector step and its effect on a second app are measured. The collector's chunk sizes are fixed here. |
| M6 | Regions, locality, effects | both | The compiler's verdicts equal those of `spec/locality` on the whole case matrix, and the emitted facts pass the completeness check. Region-to-heap references survive compaction. |
| M7 | Binary data | both | G9 is closed. The named parser and builder corpus compiles. Every wire vector passes at every split point. The parser is `@noheap`. |
| B3 | Parser on the board | both | Cycles per byte of the telemetry parser against the C baseline. The builder's chunk sizes are fixed here. |
| M8 | Processes and messages | both | G8a and G6 are closed. Mailbox tests derived from the rewritten model pass. Encoders and decoders pass the byte corpus. A multi-process app survives faults and restarts on a POSIX host, and its resource outcomes equal those of the reference ledger. |
| M9a | Imports, ports, service work | both | G7a is closed. Synchronous imports and handles work on a POSIX host and AN547. Timers and synthetic completions run as ordinary service work within their budget. |
| M9b | Scoped calls, pools, one asynchronous driver | both | G7b is closed. Tests derived from the ownership model pass. The reference driver runs on the E8 with DMA through timeout, late completion and process restart. |
| M9c | Routes, C endpoints, health, sleep, boot | both | G8b is closed. A C host enqueues to a service from a second task and takes the replies. The watchdog and sleep scenarios pass on a POSIX host and on the board. |
| Z1 | Zephyr on the E8 | runtime | The board suite passes on the Zephyr build. The reference driver, over Zephyr's UART interface, survives the same failure tests as on bare metal. |
| H1 | Host target | both | Host programs read their arguments, console and files under the grants of design §21 on each release platform, and every refusal of a path has its test. A C program and a C++ program, built by each platform's own compilers, embed the runtime. A trace recorded in real time on each platform replays on every other. |
| M9d | Diagnostics, replay, planning, demo | both | A crash record is decoded after a forced reset on the board. A replay trace from the board replays on a POSIX host. The four-app demo survives its failure scenarios on a POSIX host and in a rehearsal on the E8. |
| M10 | Release | both | The release gates of design §16 pass on the candidate build, those of the host platforms from each release archive installed on a clean machine. The measurement report is published. 0.1 is tagged. |

```text
runtime    M0 ─ M1 ─ M2 ─ B1 ────┐                  B2          B3                       Z1 ──┐
                                 ├─ M4 ─ M5 ─ M6 ─ M7 ─ M8 ─ M9a ─ M9b ─ M9c ─ M9d ────────────┼─ M10
compiler   M0 ─ M3 ──────────────┘                                                             │
                                                                                          H1 ──┘
```

M1 to B1 and M3 run in parallel. From M4 on, each milestone has runtime items and compiler items that proceed side by side and meet in that milestone's differential tests. A board checkpoint is a few days of measurement by one person and does not block the compiler track. Z1 and H1 start after M9c and run beside M9d. The POSIX host is a release target from the start: its port and `smlm` come with the engine (M2.5), continuous integration on every release platform follows at once (M2.10), the console is the host's form of the reference driver (M9b.7), `smlm`'s exit statuses come with routes and health (M9c.7), and H1 adds files, the remaining services and embedding.

## 4 Work items

Size is a rough guide: **S** is a few hours of focused work, **M** about a day, **L** is more than one commit and is split into S and M items, in a commit that updates this plan, before work on it starts. "Design §n" points at the section of the design that specifies the item.

### Design gates

A gate is a set of decisions a subsystem's design file makes before that subsystem is built: each decision with its reasons and the options rejected, plus the model or specification changes it needs. Measurements a gate rests on go to the records repository. The project owner reviews the design file. A gate with a model also delivers ordered witness traces in a form the implementation's tests can replay. The questions each gate must settle, with the review findings behind them, are listed in design §20; the table below is a summary in the order the gates fall due.

| ID | Gate | Before | Size |
|---|---|---|---|
| G1 | Execution contract. An outcome for every program and every finite sequence of quanta: halt, yield, fault, quantum too small, unsupported. Host grants and resumed turns, the complete prefix decoder, frame extent and initial slot values, empty functions, unit numbering, operand spans. `spec/isa` gains semantics for all sixteen instructions. Decided in design §9, "Execution contract" and "Bring-up instruction slice". | M1 | L |
| G2 | Engine, ports and scheduling. Service classes with minimum guarantees, funding of mandatory work at an exhausted grant, grants too small for a step, observation coordinates, the three replay properties, stop publication, one alarm for several deadlines, the clock contract, arena placement, quiescence at boot and reset, the evaluator's view of a VM trace, the replay trace format. A TLA+ model with service work, three apps and the host's allowance; liveness under stated fairness. `spec/sched` aligned. | M2 | L |
| G3 | Memory ABI, calls. Frame record and frame states, root-map keys, the environment slot, tail-call replacement, the activation that carries cleanup records. | M4.2 and M4.5 | L |
| G4 | Memory ABI, allocation. Construction state, reservation balance, limits for heap, scratch and image objects, recursive closure groups, cleanup records as the collector sees them, collector sub-steps with exact chunk counts. Array, vector, closure and descriptor layouts in `spec/layout`, and the freeze that makes an array a vector. | M5.1 | L |
| G5 | Locality. The intermediate language that flow facts come from, a check that emitted facts are complete, marks at every depth, every arrow of a curried function, result summaries by component, scoped capabilities as strict origins. `spec/locality` aligned, with cases that remove a required fact. A written soundness argument for the calculus. | M5.4 | L |
| G9 | Binary data and writers. Availability of size-expression inputs, precedence of competing errors, the free variables of a builder, the result types of `Buffer.buildInto` and of a writer callback, what a failed append leaves behind. | M7 | M |
| G8a | Admission and activation. The selected catalog and its dependency rule, reservation at load, activation at start and on restart, the admission checks that hold before real sizes exist. `spec/budget` aligned on policy, not on sizes. | M8 | M |
| G6 | Messaging. Wire encoding and canonical schema, decoded bounds, the marker ring as a physical queue, the reservation for each receive form's complete result, construction of large decoded objects, arrival time for the health interface, token generations, a receive that returns its origin, spawn preflight, the restart state machine. `spec/mailbox` rewritten. | M8 | L |
| G7a | Devices and handles. Device identity, exhaustion of handles, arbitration with native clients. | M9a | M |
| G7b | Asynchronous ownership. The transfer record under C11, cancellation racing completion with delayed confirmations and handlers in flight, identity reuse, release of an input request, a stable source during a copying receive, scope deadlines, fair use of shared records, sanitizing. A TLA+ model with two processes, two app generations and the interrupt handoff. `spec/ownership` aligned. | M9b | L |
| G8b | Firmware integration. The inbound queue, the health policy, wake sources, the store contract, the secure crossing, classes of engine fault, publication of the crash record, the unit of work of the workload report. | M9c | L |

### M0 · Foundations

| ID | Item | Size |
|---|---|---|
| M0.1 | The repository exists; its first commit keeps design draft 0.1, which `docs/` replaced, and it carries the BSD-2-Clause license. Add the README, ignore rules, the item brief template and the top-level `Makefile` with the targets of section 2. | S |
| M0.2 | Runtime skeleton: CMake project, `smlmicro.h` with the types of design §14, a C unit-test runner, host builds with and without sanitizers. | S |
| M0.3 | Compiler skeleton: dune project, `smlmc` command with subcommand stubs, Alcotest and QCheck wired into `make check`. | S |
| M0.4 | `make spec` and `make spec-deep`: run every specification's test file on the Strata in `tools/strata/`, then `spec/tla/run.sh`, then `tools/track`. | S |
| M0.5 | Generators that emit, from `spec/isa`, the C header (opcode enumeration, operand forms, cost table, collection-point marks) and the OCaml module, and from `spec/image` the header and directory declarations for C and OCaml. Generated files are build outputs in directories the generators own, and are not committed. | M |
| M0.6 | Byte-level fixtures: the telemetry frames already decided in design §7, with every split point; a structurally valid empty container (116 bytes) with its CRC and version pair; a minimal runnable image with one function. | S |

### M1 · Interpreter slice

M1 is interpreter-level only. Nothing in it needs the engine.

| ID | Item | Size |
|---|---|---|
| M1.1 | Checked code-unit decoder. It takes a role and the bytes of a function table and of a code section, and returns admitted code or one refusal, a rule and the place it is about, by the admission rules of design §9. It applies G3's three rules on the form of its input in full, then admits each function with its own units and its last slot, in the order of the table. The instruction-start map is built by one sequential pass that ignores control flow; edges and fall-through are checked in a second pass. Reserved bits, the `WIDE` prefix rules, operand spans, `HALT` policy (design §9, §10). Too little scratch is an error that comes before any verdict. A unit and a function word are read by one load function each. Its tests are generated from the programs of `spec/isa` and the images of `spec/image`. | M |
| M1.2 | Interpreter loop for the sixteen instructions: slot frame, fuel charged before commit, a step runs only if its cost fits the quantum, saved and resumed state, `YIELD`, the region mark stack for `ENTER` and `LEAVE`, `GET8` on the one test byte object of design §9. Split before work starts, and not by subsets of the sixteen instructions: the interpreter has a step for every row of the table, and a row enters the table in the change that implements its step. The per-step path stays whole: it takes M1.6's runs that do not fit and runs code under its off switch. Split into M1.2a to M1.2d. | L |
| M1.2a | Start of a process: a process type opaque outside the interpreter's module, in storage the caller lends, with a stack of W words; the start from admitted code, an entry function, W, a scratch size and at most one test byte object, bound to the process for its life; `entry_function_missing` and G3's `entry_frame_exceeds_stack`; sixteen region marks; readers of the saved state. Tested against the start of every process of `spec/isa`. | S |
| M1.2b | Removed. The runtime's recursion rule and its stack bound are checked by a whole-program static stack check in the first Arm build, M2.6 (tracker `static_stack_check`). | - |
| M1.2c | The per-step path: a step for every row of the table, each charging its cost, a constant of the step, before it commits and running only if the cost fits; the four results; `YIELD`; `ENTER` and `LEAVE` on the mark stack; `GET8` through the owner lookup over the test byte object. Tested against every process of the `spec/isa` cases under every schedule the specification states: each call, and the saved state after it. | M |
| M1.2d | The run part of the admission fuzz target: admitted code started and run under quanta taken from the input. | S |
| M1.3 | `smlmc asm` and `smlmc dis` generated from `spec/isa`. Text to units to text must round-trip. | S |
| M1.4 | Tests: the golden trace at every quantum from 1 to 16 (all its steps cost one); the finite schedules of `spec/isa`; a quantum smaller than the pending step leaves the state unchanged and reports the fuel needed; random straight-line and loop programs under random quantum schedules, compared on equal committed prefixes by fuel spent, not by waiting for termination, with bounds on code units, quanta, calls and total fuel; progress under any schedule that eventually funds the pending step, a step that changes nothing, and quanta up to 2³² − 1; fault and `YIELD` boundaries. Every test also runs under the single-step schedule. Run under ASan and UBSan. | S |
| M1.5 | Fuzz harness for the decoder and verifier with malformed code. The fuzz target takes a function table as well as code, both as bytes, with a total decoding of its input and bounds on its size, the count of calls and the fuel of each. | S |
| M1.6 | Block fuel charging (design §9): admission derives the advances into storage its caller lends; the interpreter pays a run at once when it fits and runs the rest of the call on the per-step path otherwise; the off switch. Every M1.4 test runs with it on and off, with design §9's counting test and seeded failures. Needs M1.2 and M1.4. | M |
| M1.7 | Computed-goto and tail-call (`musttail`) dispatch beside the `switch` loop of M1.2c, from the same step definitions (design §9, "Dispatch strategies"): the strategy as a build option; each platform's offered strategies and its default, `switch` until a measurement is recorded; the refusal of a strategy the platform does not offer; the build check that keeps opcode names in the step definitions and the generated tables. Every M1.4 and M1.6 test under each strategy, the call-by-call comparison of the three and design §9's seeded failures. Host defaults are chosen at B1.6. Needs M1.6. | M |

### M2 · Engine, scheduler, hosts

The scheduler is written against a small process abstraction, so that it can be tested with synthetic processes long before real ones exist in M8.

| ID | Item | Size |
|---|---|---|
| M2.1 | Engine core: arenas by memory class from `smlm_config_t`, placed as G2 decided, `smlm_required`, `smlm_init`, the app table, `smlm_run` with the host's allowance, returning reason, fuel spent and fuel needed (design §11, §14). | M |
| M2.2 | Scheduler over the process abstraction: weighted deficit round robin, carry, period caps, the `MAXSTEP` dispatch rule, turns saved across a host cutoff, rotation among the processes of an app. Synthetic processes are scripts of step costs, waits and ends. Tests replay the vectors of `spec/sched` and the traces of the G2 model. Split before work starts into M2.2a and M2.2b. | L |
| M2.2a | The app scheduler as pure decisions over its state, with the loop that applies them to workers: the books, rounds, the offer and the `MAXSTEP` rule, dispatch, the turn loop with its polls and the single-step mode, settling, period caps at observations, a turn saved across a host cutoff, the cursor of each app. Synthetic processes are scripts of step costs, waits, yields and ends. A generator exports the reachable states of `spec/sched`'s worked examples; the tests run each example's configuration under seeded schedules of the events it allows, in both modes, and every state the scheduler passes through is a state of the specification. The starvation property in logical time; seeded faults. | M |
| M2.2b | Replay beyond the worked examples: the explorations of `spec/sched`, with the collector's units and ends from outside, and the exported traces of the G2 model, each step of which the scheduler takes the same way. | M |
| M2.3 | Service work skeleton: the two classes (mandatory and ordinary), the funding of mandatory work from grants, the ordinary budget, rotation between sources, driven by synthetic service work. | M |
| M2.4 | Container and loader, first version: header, directory, CRC, the seven required sections with empty tables allowed. `smlm_load` validates and reserves, the advances of design §9 included, with complete rollback on failure; `smlm_start` activates. A test descriptor makes a function of a hand-assembled image the body of a process. Tests use the fixtures of M0.6. The compiler's half: the container around the code section and the function table that M4.6a writes, with the header values of version 1 from `spec/image`, so that `smlmc build` writes one image file. | M |
| M2.5 | POSIX port and `smlm`, the command that runs an image on a POSIX host, on macOS, Linux and FreeBSD (design §21). Split before work starts into M2.5a and M2.5b. | L |
| M2.5a | The POSIX port: real time by default, with the operating system's monotonic clock and the alarm on a port thread, in the clock and alarm contract of G2; logical time, in which every intake comes from a schedule; the trace sink to a file; the idle wait on the doorbell. Its suites run under ThreadSanitizer, with design §21's seeded failures for the alarm. | M |
| M2.5b | `smlm`: the image files its command line names, read once from regular files under a size bound into its own memory, checked by the verifier as M2.4 leaves it, and loaded; the host loop; schedule input and dispatch trace output in logical time, with no grant bound to anything real; ending on a refusal at load, on a signal that wakes the loop, and on an idle engine with nothing outstanding, with the port made quiet first (design §11, §14, §21). The exit statuses that need process outcomes come with M9c.7. | M |
| M2.6 | Bare-metal AN547 port: startup code, vector table, linker script, UART, the clock and the one alarm of G2, a stop flag set from the alarm armed before the slice it limits, `smlm_post_isr` over a per-producer ring, quiescence at reset. A scripted logical-time mode, in which occurrences come from a schedule. A script runs an ELF under QEMU and captures its output. | L |
| M2.7 | Two hand-assembled apps, a busy loop and a counter, and the starvation test on a POSIX host and on QEMU in logical time; the dispatch traces must be identical. The same test in real time on each release host platform. | S |
| M2.8 | Size report from the linker map, tracked against the 64 KiB flash target from now on. | S |
| M2.9 | Bounded checks with CBMC of pure arithmetic only: the checked-arithmetic wrappers, the scheduler's fuel, credit, deficit and allowance arithmetic, and the index arithmetic of the interrupt ring taken single-threaded (wrap, full against empty). Interleavings are checked by the G2 model and the tests that replay its traces. | S |
| M2.10 | Continuous integration on the five release host platforms (design §21): the host suites of `make gate` for each pushed batch of landings, with logs kept outside the tree; the local `make gate` stays the gate of each landing. Disposable hosted machines: macOS arm64; Linux x86-64, which also runs the 32-bit Linux build, the QEMU suite and the specs that depend on no platform; Linux arm64; FreeBSD amd64 in a virtual machine of its oldest supported release on a hosted Linux machine. macOS x86-64 runs on a hosted Intel machine while the service offers one, and every landing passes `make gate` on the project's Intel Mac. The shared FreeBSD build host keeps the second-system gate of each batch, the MemorySanitizer runs, `make soak`, `make spec-deep` and profiling, and runs no CI job. The service is the owner's choice (tracker `host_ci_platforms`). | M |

### B1 · First board contact

| ID | Item | Size |
|---|---|---|
| B1.1 | Bare-metal E8 port: startup, clocks, UART, the clock and alarm, the same engine build as AN547. Record board revision, memory map and toolchain. | M |
| B1.2 | `make board`: build, flash, reset and power under script control, capture of output and reset cause, a timeout that recovers a hung board. The board is attached by its USB UART; flashing and reset go over it where the vendor's tools allow. The PMU cycle counter with a timer or GPIO cross-check (design §16). | M |
| B1.3 | Measure with the hand-assembled apps, under each of the three dispatch strategies: cycles per dispatch from flash and from tightly coupled memory, with block fuel charging on and off under quanta of at most `POLL`, as the engine hands out (a larger direct quantum leaves a run whose advance is not kept on the per-step path to the end of the call, design §9), and the share of fuel the per-step path runs; the worst cycles of every path for the cost floor, in both modes and under each strategy (design §11); the longest complete poll-to-poll interval over mixes of step costs, in both modes; time between stop request and return; interrupt to native dispatch for a UART interrupt; a synthetic process wake; native stack high-water marks. Block fuel charging is deleted if it saves less than 10% of cycles on the E8 benchmarks against the per-step path (tracker `block_fuel_charging`). | M |
| B1.4 | One DMA receive and transmit through a minimal native driver, with its timing and cache handling recorded. | M |
| B1.5 | Zephyr exercise on the E8: the same engine build in one Zephyr thread with the hand-assembled apps, the clock and alarm from Zephyr kernel timers, one interrupt source posting, a second thread as an outside producer, idle and wake. Record the SDK version and everything the port interface assumed that Zephyr does not provide. | M |
| B1.6 | Speed baselines (design §16): the workloads of the benchmark set (`bench/README.md`) that the bring-up slice can express, written in C, compiled to wasm and run on the E8 by wasm3, by WAMR's interpreters and in WAMR's ahead-of-time mode, and as native C, beside the hand-assembled programs under each of the three dispatch strategies. The same workloads, baselines and strategies on each host platform (design §16, "Host performance"). Each platform's default strategy is set from these numbers, with the citation of their record. | M |
| B1.7 | Write the findings and their consequences into the records repository and, where they change a rule, a target or the port interface, into the design. | S |

### M3 · Front end and reference evaluator

Runs in parallel with M1, M2 and B1.

| ID | Item | Size |
|---|---|---|
| M3.1 | Lexer and Menhir grammar for core expressions, declarations, patterns and types, with source spans. Pretty-printer and a parse/print round-trip test (design §4). | M |
| M3.2a | Type inference core: Hindley–Milner with unification and the occurs check, let polymorphism, the value restriction, monomorphic recursion inside a recursive group; functions, tuples, `fn`, `case`, `let`, `local` and their patterns; operators resolved to their fixed meanings (design §4 "What each operator means"), with arithmetic and ordering left to M3.3. The typed tree with spans, and type errors as diagnostics with spans (design §4, §8). | M |
| M3.2b | Datatypes, parameterized and mutually recursive, `withtype` and type abbreviations, constructors in expressions and patterns, closed records with field selectors and `...` patterns whose record type their top-level declaration fixes, and type annotations. | M |
| M3.2c | The typed tree keeps what G5 will need: marks on arrows and component positions, carried by inference and not yet checked (design §5). | S |
| M3.3 | Integer types and `char`, literal typing (character literals included), operator overloading with defaulting to `int`, and the conversion naming rule. | S |
| M3.4 | Exhaustiveness and redundancy checking. | S |
| M3.5 | Structures and qualified names, without signatures. The initial basis: `bool`, `option`, `result`, `list`. The order of top-level declarations that build-time evaluation follows (design §8). | M |
| M3.6 | Reference evaluator over the typed tree for first-order code, including enumerations, tuples and first-order datatypes: mathematical integers with explicit width checks, language faults as outcomes, no resource limits (design §5, §8). | M |
| M3.7 | Basis, part 1, written in SMLMicro: the integer structures, `Char`, `Option` and `Result` with their combinators, `List`. | S |
| M3.8 | QCheck generator of well-typed first-order integer programs, with evaluator smoke properties. | M |

### M4 · First compiled programs

| ID | Item | Track | Size |
|---|---|---|---|
| M4.1a | Operands and the integers on words (design §9 "Operands and prices", "Integers"): the role and width of each operand, the immediate in B with its range and `immediate_out_of_range` (the count of `SHR` moves into B), writes named by destination and each instruction's condition for committing stated positively; the operations on words, the two width operations and the load of a high half (ranges 10–1F and C0–DF). Added to `spec/isa` first, with one price per opcode. The family lands with its steps, admission rules with forbidden samples, asm and disasm, a byte fixture, the independent decoder check and a fuzz corpus entry. | runtime | M |
| M4.1b | The integer family's 64-bit forms on pairs (design §9 "Integers"), the count of a shift and the result of a comparison in one slot, landing as M4.1a's operations did; the integer vectors on the 64-bit and 32-bit hosts and on QEMU. | runtime | M |
| M4.2 | Calls, returns and tail calls (range 20–2F), as G3 decided (design §9 "Call and return"): atomic call and return, frame records, up to 12 words each way, `StackLimit`. The pricing kind of a price plus a count, with one price function for the advances, the per-step charge and the give-back of a fault; the call's own flow; `function_id_out_of_range` and the entry rules of a class. Lands with its admission rules and forbidden samples, asm and disasm, a byte fixture, the decoder check and a fuzz corpus entry. A switch waits for a measured consumer (tracker `switch_jump_table`). | runtime | M |
| M4.3 | Core IR definition. Monomorphization and lowering of first-order code from the typed tree. Split by stage, each part tested on its own output: the IR and its checker first, so that the two later parts are each tested by validating what they produce. Split into M4.3a to M4.3c. | compiler | L |
| M4.3a | The core IR of first-order code (design §5 "What the rules are checked on", §8 "Core IR"): leaf types, variables with their type and span, scalar constants, known functions, direct calls, constructors and matches over leaves; the checker of its invariants (one definition, scope within the function and block, operand types, exact call operands, constants in range), whose result is the only way to a validated program; a printer for listings and tests. Tested with hand-built programs: accepted ones, and each invariant violated once and refused with its reason. Function values, captures, regions and marks join the IR with their milestones. | compiler | S |
| M4.3b | Monomorphization (design §5, §6, §8): the monomorphic types of the typed tree spread into leaves, with the two bounds of design §5 (256 leaves, 4,096 nodes) refused before anything walks a type; datatype instances in dependency order; the function instances reached from the program's declarations, collected by a work list in a deterministic order, under the per-app specialization cap with its diagnostic naming the instantiation paths. Tested on types and instance sets. | compiler | M |
| M4.3c | Lowering of first-order code from the typed tree at an instance to the core program (design §5, §8): literals, operations, tuples and records spread into leaves, `let`, sequences, `if`, `andalso`, `orelse` and `case` as matches over leaves, `while` as a known loop function, constructors, known functions of every nesting depth with the variables of enclosing functions they use added as parameters and the 12-word refusal of design §5, direct calls, top-level values as the evaluator's constants. No allocation the program did not write. Every program of M3.8's generator lowers to a program the checker of M4.3a accepts; printed goldens for one program of each construct. | compiler | M |
| M4.4 | Match compilation to decision trees for scalar, enum and tuple patterns. | compiler | M |
| M4.5 | SSA construction, tail-call selection and slot assignment, against the frame record of G3. Split by stage, each part tested on its own output: the SSA form, its checker and its construction first, so that slot assignment is tested by checking what it assigns. Split into M4.5a to M4.5d. | compiler | L |
| M4.5a | The SSA form of first-order code (design §8 "SSA and slots"): blocks with parameters, the core IR's leaf computations as instructions, jumps, switches, returns and tail calls; the checker of its invariants (one definition, dominance, declared names, edges that pass exactly their targets' parameters, exact leaves, operand and operation types, constant ranges, total switches, reachable blocks), whose result is the only way to a validated SSA program; a printer. Construction from the program match compilation leaves, with tail calls selected as it walks, and a self tail call as a jump to the entry under an off switch. Tested with hand-built programs, accepted and each invariant violated once; every program of M3.8's generator through lowering, match compilation and construction is accepted, with the switch on and off; determinism; counting tests that the instructions are exactly the core program's computations, each join body once and no copy. | compiler | M |
| M4.5b | Layout of the leaves the first compiled programs hold (design §6, `spec/layout`): the words of each leaf type and which of them are references, which slot assignment and the 12-word limits of a call (design §9) take, with the refusal of a call over them before slots are assigned (tracker `capture_words_before_layout`). | compiler | M |
| M4.5c | Slot assignment (design §8 "SSA and slots", §9 "Call and return", §6 root maps), after the contification of `while` loop functions that keeps a loop's variables in place (tracker `while_contification`): consecutive slots for each value, call windows above the record slot with the values live across a call below it, the moves of edges, calls, returns and tail calls, the frame size with its 256-slot refusal, and the root map at each collection point and call continuation from liveness and layout. An independent check of the assignment (no two live values share a word, nothing live across a call at or above its record slot); counting tests of moves and frame sizes on fixed programs against hand-derived least figures; the generator's programs assigned and checked. | compiler | M |
| M4.5d | Contification of every function with one continuation (design §8 "One continuation", §5): the fact read from the dominators of the graph of calls and continuations, on the core program of §5 and again on the program step 3 hands to step 4, recorded nowhere, with tail position defined once for matches and decisions and kept by every pass of step 3 for each function over the limits; the limits of a call checked once on the core program of §5, after the locality check, for every function without one continuation, in place of lowering's check at each declaration, the diagnostic still naming each enclosing variable with its words; construction's one rule for every call of such a function, and any other call in it a tail call only where it is in tail position as written and the function returns to its host's return. Deletes the loop mark of a `while` function, the core checker's invariant that a loop function is called once and construction's error for a loop called inside itself. Design §8's tests of one continuation with their seeded faults; every program of M3.8's generator accepted and agreeing with the evaluator. Tracker `while_contification`. | compiler | M |
| M4.6 | Image emission by `smlmc build`: code and functions. A scalar constant, a literal or a top-level value written back as one, is loaded by the integer family's constants (design §8, §9), so no section holds scalars. Constant objects wait for M5. The loader accepts the new sections. Split into M4.6a to M4.6c; the container and its loader are M2.4's: the loader hands the code section and the function table to the admission that M4.1a to M4.2 built, which already accepts them, and the compiler wraps M4.6a's sections in the container. | both | M |
| M4.6a | The writer of the code section and the function table (design §10 "Container version 1") in the form the runtime's admission takes (`smlm_sections_t`, runtime/src/admission.h): from the functions, each its code units and its last slot, the code one after another and a function word for each, so that the entries tile the code by construction, with a refusal by the rule of `spec/image` that a list of functions over the bounds would break. The container around them (header, directory, the other sections, CRC) waits for M2.4. | compiler | S |
| M4.6b | Emission (design §8 "SSA and slots", §9): each function's instructions from the checked slot assignment and `Select`, through the generated encoder, with scalar constants loaded by the integer family's constants, the moves and conversion steps that slot assignment placed (trackers `select_conversion_steps`, `construct_and_tag_slots`), and each frame's last slot. Counting tests of the instructions of fixed programs; every program of M3.8's generator emitted, and decoded back by the disassembler to the instructions it selected. | compiler | M |
| M4.6c | `smlmc build`: the driver from source to the function table and the code section, written as the two files `smlm-verify` (M4.7) reads, through one funnel from the evaluator's answer to lowering (tracker `write_back_one_funnel`); `smlmc` runs `smlm-verify` on what it writes (tracker `smlmc_runs_smlm_verify`); end-to-end tests that build each test program twice and compare the output. | compiler | S |
| M4.7 | `smlm-verify` built as a host tool over the admission that each family brought with it (M1.1, M4.1a, M4.1b, M4.2, M4.12), and run by `smlmc` on every image. | runtime | S |
| M4.8 | Differential harness: generator to evaluator and to `smlm`, compared on results, language faults and output, with a sweep of quantum and grant sizes, under each dispatch strategy the host offers. A QEMU job runs a fixed-seed subset. Split into M4.8a and M4.8b (tracker `lowering_differential_check`). | both | M |
| M4.8a | The permanent harness and a private test runner (tracker `differential_runner_stopgap`): M3.8's generator to the evaluator, applying `main ()`, and to `Driver.program`; the sections run by a runner in `runtime/test`, a host-test program never installed, under each dispatch strategy with block fuel charging off and on, a fixed quantum sweep, single steps and a schedule derived from its input, checking the VM against itself; the returned words decoded by `main`'s result type through `Layout` and compared with the evaluator's value, non-canonical words refused, language faults compared by kind; no-verdict cases counted under a stated share; fixed seeds. | both | M |
| M4.8b | After M2.5b: `smlm` in the runner's place, compared on results, faults and output, with the sweep of grant sizes and the QEMU job on a fixed-seed subset; the runner deleted once `smlm` gives the same verdicts over the corpus. Reading `smlm`'s trace needs the harness of M8.4. | both | S |
| M4.9 | Listing, source map with inlining chains, and size report from `smlmc`. | compiler | S |
| M4.10 | Build-time evaluation of top-level values (design §4, §8), in two parts. | compiler | M |
| M4.10a | The build-time step bound: one budget of steps for the evaluation of all top-level values of the program, each step of bounded work and allocation, so an untrusted source cannot make `smlmc build` run forever or exhaust memory; the step bound, language faults and a free type variable refused by `smlmc build` with their diagnostics; a top-level value computed at build time loaded as a constant by the code; the endless loop and the endless list refused within a deadline end to end; the determinism test over a computed value. | compiler | S |
| M4.10b | The value written back as a constant and emitted by the one constant path, replacing lowering's second serializer (tracker `lowering_value_constants_stopgap`); the allow-list's refusal tested on the first primitive it refuses; a size-report line per binding. Constant objects and sharing join with M5.1, and each later milestone adds the refusals of its operations (tracker `build_time_evaluation_refusals`). | compiler | M |
| M4.11 | Floating point in the front end and the evaluator (design §4, §8): `real` (also `f64`) and `f32`, SML's float literals rounded once into their format by the compiler's own decimal conversion, overloading of arithmetic and ordering over floats, `=` and float literal patterns refused with their diagnostics, the conversion rules and SML's top-level conversions. The evaluator holds floats as bit patterns, rounds every arithmetic step once into its format and makes its NaN results canonical, and computes negation, absolute value and copying a sign on the pattern (design §9, the two kinds of operation). The generator of M3.8 gains float expressions. Split by what a program can do with a float, each part tested on its own: literals first, since every later test writes its operands as literals. Split into M4.11a to M4.11c. | compiler | M |
| M4.11a | Float types and literals (design §4 "Floating point", §8 "Reference evaluator"): a float literal is `real` unless its expected type is `f32`, rounded once directly into its format by the compiler's own exact decimal conversion, never through the other format or a host's C library; a literal that rounds to an infinity refused; the evaluator holds a float as its bit pattern and shows it exactly; `=` on floats and float literal patterns refused with their diagnostics. Conversion vectors with hand-checked patterns: halfway cases, subnormals, the largest finite values, and `f32` literals that round differently through binary64. | compiler | S |
| M4.11b | Float arithmetic and ordering in the evaluator (design §4, §8, §9 "the two kinds of operation"): `+`, `-`, `*`, `/`, `~`, `abs`, `<` and its siblings over `real` and `f32`, each arithmetic step rounded once into its format with a canonical NaN result, negation and absolute value on the pattern; results checked against patterns written independently of the evaluator. The generator of M3.8 gains float expressions. | compiler | S |
| M4.11c | Float conversions and the float structures (design §4 "Conversions are explicit", "Basis"): SML's top-level `real`, `floor`, `ceil`, `trunc` and `round`, conversions between the formats and to and from the integer types under the integer naming rule, `Real` (also `F64`) and `F32` with `==`, `!=`, `toBits`, `fromBits`, `compareReal`, the constants and classification, and `compare` and `sign` refused with diagnostics that name their replacements. | compiler | S |
| M4.12 | The floating-point instruction family (design §9 "Floating point"), with the runtime's own routine for conversions between floats and 64-bit integers, added to `spec/isa` with forms and one price per opcode first: the steps in C under the build rules of `docs/c-style.md`, the canonical NaN, `Overflow` on conversions to integers; verifier rules with forbidden samples, asm and disasm, a byte fixture and a fuzz corpus entry. The bare-metal ports enable the FPU at reset and set its control state (design §14, §15); the 32-bit host build computes with SSE; the runtime's symbol check admits only the floating-point helpers its build qualified (design §14). Split by what a step computes, each part landing as an integer family did: the arithmetic first, since every later vector writes its operands through it. Split into M4.12a to M4.12e. | runtime | M |
| M4.12a | The float arithmetic and comparisons (design §9 "Floating point"): addition, subtraction, multiplication, division and square root, and equality, less-than and less-or-equal, in `f32` and `real`, each an opcode of its own in 80-BF with its form, span and one price in `spec/isa`, its comparisons computed there and its arithmetic results stated there as the float vectors (Strata's integers stop below 2^64: `spec/isa` finding 31, tracker `float_results_computed_in_spec`); the canonical NaN of each format as named facts the C table is generated from; the steps in C under the build rules of `docs/c-style.md`, with the evaluation method asserted at compile time; the float vectors, hand-written patterns at ties, subnormals, overflow, NaN operands and signed zeros, checked against the specification, run by the evaluator and by every dispatch strategy; verifier rules with forbidden samples, asm and disasm, a byte fixture and fuzz seeds. | runtime | S |
| M4.12b | The float conversions into a float (design §9 "Floating point", §4 "Conversions are explicit"): between `f32` and `real`, and from `i32`, `i64` and `u64` (the sources the decided Basis names lower to: an unsigned source goes through `toLarge`, tracker `float_conversion_names`) into each format, each rounding once to nearest with ties to even and never faulting, each an opcode of its own with its form, span and one price in `spec/isa`, its results computed there by one rounding rule (every operand and pattern fits Strata's integers); the runtime's own integer routine for a conversion from a 64-bit integer; the evaluator's canonical NaNs read from the generated OCaml table; the vectors at ties, at each edge of each integer type, at the overflow boundary and the subnormals of `real` to `f32`, landing as M4.12a's operations did. | runtime | S |
| M4.12c | The float conversions to `i32` and `i64` with a named rounding (floor, ceiling, truncation, to nearest with ties to even) and `Overflow` on a NaN, an infinity or a rounded value outside the type, tested before any C conversion (design §9, §4 "Failure model"), with the runtime's own integer routine for a conversion to a 64-bit integer, results computed in `spec/isa`, the vectors at each side of each range edge, landing as M4.12a's operations did. | runtime | S |
| M4.12d | Rounding to an integral value in each format (design §9 "Floating point"), with the four roundings of M4.12c, an arithmetic step whose NaN result is canonical, landing as M4.12a's operations did. | runtime | S |
| M4.12e | The 32-bit host build computes with SSE and carries the x87 seeded failures (tracker `runtime_32bit_host_build`); the runtime's symbol check admits only the floating-point helpers its build qualified (design §14); the bare-metal ports enable the FPU at reset and set its control state (design §14, §15) in the change that brings each port up. | runtime | S |
| M4.13 | Lowering of floats: `f32` in one slot and `real` in two, constants as bit patterns through the wide constants, optimizer rules that keep every pattern (design §8), sign operations as the integer family's bit operations (design §9). Basis structures `Real` and `F32` in SMLMicro. The float vectors of design §9, run by the evaluator, constant folding and the VM on the 64-bit and 32-bit hosts and on QEMU and compared bit for bit with their expected patterns, with their seeded failures. | both | M |
| M4.14 | Basis conformance with SML/NJ, level 1 of design §18 "An independent implementation of SML": the shim (`Primitive`, the sized types, `result`) that loads `basis/` into SML/NJ as written; the classification, derived from the Basis's public bindings, that pairs each binding with an adapted SML/NJ expression or excludes it with its reason, shared with M4.15; the one fault mapping of design §4 "Where SML raises", shared with M4.15; inputs generated from a fixed seed with each type's edges, each side on its own copy of equal initial state; outcomes, callbacks and the resulting state of refs and arrays compared with their sharing, floats by exact encoding; answers framed per case, exactly one each; the bounded qualifying step (version against plan 2's floor, capability probe); in `make gate`. The seeded failures of design §18: `partition` right to left, `nth` at the length, `Subscript` unmapped, a binding left unclassified (one bound by a tuple pattern among them), a store into an aliased location dropped, an SML/NJ that exits without output or drops the last answer, an installation without `Int64`. Owner questions: tracker `smlnj_oracle_owner_choices`. | compiler | M |
| M4.15 | After M4.8a and M4.14: the three-way differential, level 2 of design §18. M3.8's generator writes each program in the shared subset by construction, with every integer type fixed, calling only bindings M4.14's classification pairs and no reader of a float's sign or bits, and with it a printer of the result type; a refusal of a generated program by either side fails the run; hand-written source fixtures where spelling matters (`10 - 3 - 2`), run and replayed as written; a prelude binds exactly the paired bindings under M4.14's fault mapping; answers of the evaluator, the compiled image and SML/NJ compared as bytes, floats by exact encoding with NaNs equal only against SML/NJ, one SML/NJ process per batch, under a deadline and an output bound; a disagreement found stays in the differential corpus with its outcome and its text. In `make soak`, with fixed seeds at the milestone gate. Seeded failures: the front end reading `-` as associating to the right, rounding a `real` literal up by its last bit, or refusing `local`, each failing it while the evaluator-against-VM suite passes. | compiler | M |

### M5 · Heap, closures, collection

| ID | Item | Track | Size |
|---|---|---|---|
| M5.1 | Object model, as G4 decided: shape section, headers, `RESERVE` with the verifier's balance check, small objects in one step, large objects under construction, field and array instructions (range 30–3F), the immutable vector shape of an array's element and the freeze instruction with its forbidden samples (design §6), constant objects in the image, `Bounds`, `ObjectTooLarge`. | runtime | L |
| M5.2 | Evaluator: recursive datatypes, refs, arrays, vectors and closures. Vectors are a value of the evaluator, with `Vector.fromList`, `tabulate`, `sub` and `length` as its own entries on the build-time allow-list, and a computed vector is written back as a vector constant (design §8). | compiler | M |
| M5.3 | The representation algorithm in the compiler: flat and boxed datatypes, nullable references and null constructors (`option`, lists, trees), refs, arrays and vectors, with shape emission. The check that recursive datatypes are regular and within the representation limits. The compiler dumps its layouts as facts and they must equal `spec/layout`. | compiler | M |
| M5.4 | Arity raising, lambda lifting and closure conversion, with the marks and capture rules of G5 and the recursive-group representation of G4. The closure call instruction. Combinators of `Result` and `Option` inline without closures. | both | L |
| M5.5 | Root maps: liveness in the compiler, reservation grouping, the two map tables keyed by function, PC and kind, verifier checks, and a debug check against a shadow interpreter. | both | L |
| M5.6 | Collector, run to completion in one step: the state machine of design §6 driven without interruption, roots from frames, forwarding, `HeapLimit`. Include the collect-at-every-reservation option. | runtime | M |
| M5.7 | Collector slicing: the state kept between steps, fuel charging, a collecting process spending its turns on the collector. Tests stop it after every sub-step, including a `CALL` followed directly by a `RESERVE`. | runtime | M |
| M5.8 | Generator extended with datatypes, closures, lists, arrays and vectors; the datatypes, closures, lists and refs of design §18's shared subset carried into the three-way differential of M4.15. Churn and retained-graph stress suites. | compiler | M |
| M5.9 | Basis, part 2: `Array`, `Vector` and the top-level `vector` (design §4, built through an array and the freeze of §6, with its two counting tests), heap `Bytes`, whose allocations succeed or fault, with no checked form (design §6; the checked forms are the region's `tryNewIn` forms of §5), the rest of `List`, deep equality and ordering routines that charge fuel. The negative tests of `=` on a vector and of `Vector.maxLen`, and the build-time refusal of an array proposing a vector. Each function classified in M4.14's classification, the state of an array after the call among the observations; seeded failure: `Array.update` with its store dropped fails level 1 (design §18). | compiler | M |
| M5.10 | Basis, floats part 2, in SMLMicro for `real` and `f32`: `sin`, `cos`, `atan2`, `exp`, `ln` and `pow`, and formatting a float to text (reading one from text comes later), with their constant tables as image constants, ported by redesign from a permissively licensed source recorded in design appendix B, checked against reference vectors and through the differential suite. | compiler | M |
| M5.11 | After M5.3 and M5.5: merging equal functions (design §8 "Merging equal functions"): the key of each function's assigned form with its parameter and result layout, root maps, the source attribution of each instruction with its inline chain, and the shapes, constants and callees it names, built callees first and looked up once; the merged functions' callers naming the one kept; the off switch, with the differential suite run off and on; the duplicate function bytes in the size report (design §17), every member but one of each class of equal keys, classes computed alike with merging off and on, zero over the test corpus with merging on, and with merging off measured over the M4 and M5 corpora. Design §8's fixed programs with their seeded faults. Tracker `function_merging_home`. | compiler | S |

### B2 · Collector on the board

| ID | Item | Size |
|---|---|---|
| B2.1 | Run the churn benchmarks on the E8. Measure the longest collector step, total collection time against live bytes, and the delay seen by a second app. Fix the collector's chunk sizes of cost profile 1. The chunk sizes of later instruction families are fixed at their own first board measurement, and the whole profile is frozen in M10. Add the runs to `make board`. | M |
| B2.2 | The floating-point family on the E8: the worst cycles of each step at its worst operands (subnormal, NaN, infinite), with block charging on and off and under each offered dispatch strategy; its prices in cost profile 1 set under the floor; the float vectors added to `make board`. Settles tracker `fp_step_fits_maxstep`. | S |

### M6 · Regions, locality, effects

| ID | Item | Track | Size |
|---|---|---|---|
| M6.1 | Language reference note for locality, written from `spec/locality` and design section 5. | docs | S |
| M6.2 | Parsing and typing of `region` blocks, `at`, the `region` type and the `local` mark. The innermost rule. The bans on capturing a region and on instantiating a type variable with one. | compiler | M |
| M6.3 | Region semantics in the evaluator. Every allocation gets a fresh identity, every local value is tagged with its origins, and a use after an origin has ended is an evaluator error. This is the dynamic check of the static rules on the executions it sees, and generated programs are run through it. | compiler | M |
| M6.4 | Minimal signatures: opaque ascription and abstract types, with marks checked at ascription. | compiler | L |
| M6.5 | Provenance and function summaries on the monomorphic typed program, with fact emission from the intermediate language of G5. Verdicts must equal `spec/locality` on the whole matrix. | compiler | L |
| M6.6 | The completeness check on emitted facts, and the same locality check on SSA after lowering. | compiler | L |
| M6.7 | Locality diagnostics: origin, retaining operation, suggested copy destination. The tail-call build error and the accumulation warning. | compiler | S |
| M6.8 | Scratch allocator, region marks with their limit, `RegionLimit`, `tryNewIn`, region allocation instructions, poisoning in debug builds. `Vector.tabulateIn` and `Vector.fromListIn`, with the negative test of a vector of local values (design §5). | both | M |
| M6.9 | Collector walks the open regions of the process's scratch. Tests with region-to-heap references under forced collection. | runtime | S |
| M6.10 | Effect summaries on SSA, the three annotations, violation paths. A test primitive that waits and a test scoped call stand in for `receive` and loans until M8 and M9b. | compiler | L |
| M6.11 | Placement report. | compiler | S |

### M7 · Binary data

The corpus for this milestone's gate is the telemetry parser, the frame builder into a region and into the heap, and the same builder into a preallocated test writer with the interface G9 decided. The device writer arrives in M9b.

| ID | Item | Track | Size |
|---|---|---|---|
| M7.1 | Parsing and typing of bit patterns, builders and `parse`, including the size expression rules and the order in which dependent sizes are validated (design §7, G9). | compiler | M |
| M7.2 | Bit-exact evaluator semantics for matching, prefix parsing and building, with the error precedence of G9. | compiler | M |
| M7.3 | Views as three-slot values with owner shapes. Lowering of whole-value patterns to scalar cursor operations and decision trees. | both | L |
| M7.4 | Lowering of `parse`: staged checks, `Need` and `Bad`. | compiler | M |
| M7.5 | Builders into regions, the heap and the test writer: plan validation, exact reservation, the resumable bulk copy instruction with canonical chunks. | both | L |
| M7.6 | Basis: `Bytes`, `Bits`, `Buffer`, UTF-8 validation and the text operations of design §4, and the basic `Fixed.Q15` and `Fixed.Q31` operations with their reference vectors. | both | M |
| M7.7 | Property tests for the edge cases listed in design §18, and differential tests against independent reference functions. The telemetry parser and its vectors. | both | M |

### B3 · Parser on the board

| ID | Item | Size |
|---|---|---|
| B3.1 | Run the telemetry parser and a C baseline on the E8 over the benchmark sizes. Record cycles per byte and fixed overhead, from flash and from tightly coupled memory. Fix the builder's chunk sizes. Add the runs to `make board`. | S |

### M8 · Processes and messages

| ID | Item | Track | Size |
|---|---|---|---|
| M8.1 | The rest of the module language that the Basis needs: transparent ascription and nested structures. | compiler | S |
| M8.2 | Real processes behind the scheduler's abstraction: a contiguous block per process in an arena of its memory class, process classes, the adapter to the scheduler. | runtime | M |
| M8.3 | App manifest and catalog, as G8a decided: `smlmc` reads `app.toml`, emits the quota section and generates the structures of classes and services; the build-time catalog with its dependency rule; processes reserved at load and activated at start, with rollback. | both | L |
| M8.4 | The evaluator models processes, mailboxes, timers and restarts in logical time, driven by a schedule, and is compared with the VM on the projection G2 defined. | compiler | L |
| M8.5 | Wire encoding and schema, as G6 decided: the sendable check with its bounds, vectors of flat elements among the sendable types and a vector of byte strings refused (design §12), generated encoders and decoders, the canonical schema. A byte corpus and an independent decoder test. | both | L |
| M8.6 | The mailbox ring with messages and ordinary receive: capacity set aside per configured registration slot, atomic `send` with its three errors, reserve-then-dequeue `receive` with the size check on the decoded result, messages without references received into slots. | runtime | L |
| M8.7 | Registrations and tokens: markers and their removal, merging, one-shot release, cancellation and reuse, timers with the missed-tick rule, `receiveBy`, `origin` and `missed`, the age of the oldest live occurrence. Tests replay the traces of the rewritten `spec/mailbox`. | runtime | L |
| M8.8 | `spawn` from a class with free slots, with preflight and sendable arguments, pids with generations, monitors, services and `whereis` for the app's own services. | both | M |
| M8.9 | Failure and supervision: fault report, release of a process, `on_fault` and `on_exit`, backoff, restart history outside the app generation, escalation to the app. | runtime | L |
| M8.10 | A reference ledger of mailbox occupancy and quotas that replays a trace and predicts every `Full`, `Closed`, `TooLarge` and `NoSlot`. The differential harness covers multi-process programs and compares resource outcomes with the ledger. | both | M |
| M8.11 | `Process.serve`, the documented protocol patterns, and a small library for framed streams and reassembly with offset tables. | compiler | M |

### M9a · Imports, ports, service work

| ID | Item | Track | Size |
|---|---|---|---|
| M9a.1 | The evaluator models synchronous imports: their results are inputs of the schedule, observed at the crossing. | compiler | S |
| M9a.2 | Board manifest and synchronous imports for the 0.1 declaration forms, with device identity as G7a decided: generated signature and C stubs, declared durations with timing in trace and debug builds, handles with generations. Tests of the generated ABI on every supported host, including an image and firmware pair that must be rejected as incompatible. The host manifest's synchronous imports, the arguments and calendar time, are the first imports on a POSIX host (design §21). | both | L |
| M9a.3 | Generated accessors for simple registers. | both | S |
| M9a.4 | Ordinary service work for real: timers and synthetic completions under the budget, rotation between sources, the overrun counter. Completions of real transfers arrive in M9b. | runtime | M |

### M9b · Scoped calls, pools, one asynchronous driver

| ID | Item | Track | Size |
|---|---|---|---|
| M9b.1 | The evaluator models requests, completions and scopes, with their resource outcomes as schedule inputs. | compiler | M |
| M9b.2 | Scoped calls as an instruction, with the frame and collector layout of G3 and G4 and the ownership rules of G7b: preflight, the region and descriptor, cleanup records, release in reverse order on return and on process end, the nesting limit, the protected callback boundary. | runtime | L |
| M9b.3 | Pools and loans: block states, loan descriptors and generation checks, quotas charged until a block is back in the pool, return at process end, sanitizing on reuse. | both | L |
| M9b.4 | Requests and transfers: the two state machines, transfer records with durable status, the doorbell with the overflow exchange and rescan, identity and generation reuse, completion messages. Tests replay the traces of the G7b model. | runtime | L |
| M9b.5 | Scope expiry as mandatory service work: identities and deadlines, the alarm, ending a paused borrower, discarding a stale expiry. | runtime | M |
| M9b.6 | Output path: `Tx.send` with a writer whose length the VM owns, and `Buffer.buildInto`. Native `CRC`. | both | M |
| M9b.7 | The reference driver on a POSIX host and AN547: UART with the three tiers on AN547, copying receive from a stable source, a stream adapter, backpressure and loss counting. On a POSIX host the driver is the console: standard input, output and error as byte streams on descriptors the host program names, whose system calls run on port threads with their native resources reserved at admission; cancellation of a waiting read that consumes nothing; whole-block writes with partial completion; a reader that has gone; and the stalled-input test of design §21, under ThreadSanitizer. | runtime | L |
| M9b.8 | The reference driver on the E8 with DMA: continuous receive and transmit, DMA wrap during a copy, forced timeout, late completion, DMA error, device reset, exhausted pool class, repeated restarts with reuse of the same record (design §13). Added to `make board`. | runtime | L |

### M9c · Routes, C endpoints, health, sleep, boot

| ID | Item | Track | Size |
|---|---|---|---|
| M9c.1 | Routes between apps and to host endpoints: binding on schema and size, sender identity. | both | M |
| M9c.2 | Generated C endpoints: `post` on the engine thread, `enqueue` from any task through the inbound queue, `take`. A test host with a second thread, run under ThreadSanitizer, with the interleavings of the inbound queue taken from the G8b note. | both | L |
| M9c.3 | Health interface: mailbox ages, heartbeat bounds, progress counters, service ages, restart counters. A scenario in logical time on a POSIX host for each row of the situation table of design §14, including a busy sibling that hides a stalled process, and the stalled-process scenario on the board. | runtime | L |
| M9c.4 | Sleep: the wake sources, driver sleep constraints, the rules for time across sleep. One retained low-power mode demonstrated on the E8. | runtime | L |
| M9c.5 | Boot: recovery start with a subset of the catalog that satisfies the dependency rule, the boot report, production handling of an engine invariant failure. Host lifecycle calls for stopping an app and reading its drain status. Tests replace the firmware under an older catalog. | runtime | L |
| M9c.6 | `Store`: the interface, the request protocol with its outcomes, and the file backend of POSIX hosts, durable as design §14 requires on each release platform, in a directory that the host program gives it and that no program's grant reaches (design §21), with interruption at every commit point in tests and a record written by an older version. | both | L |
| M9c.7 | `smlm`'s ends (design §21): the exit endpoint as the first host endpoint, granted to one app, the first message setting the status; the statuses from how each process last ended, which the health report gives; the orderly end, which stops every app, runs the engine until the halts are carried out and nothing is outstanding, then makes the port quiet, and reports a write that fails meanwhile. Needs M9c.1, M9c.3 and M9c.5. | runtime | M |

### Z1 · Zephyr on the E8

Runs beside M9d. The engine, the generated code and the images are the ones of the bare-metal build; only the port differs.

| ID | Item | Size |
|---|---|---|
| Z1.1 | The port as a Zephyr module: build integration (Zephyr's toolchain builds the module's glue and links the runtime as the static library that the runtime's clang builds, design §14 "Building the runtime"), the engine thread, arenas placed through Zephyr's linker sections, the clock and alarm from kernel timers, idle by blocking the engine thread (design §14). | M |
| Z1.2 | Interrupt posting from permitted ISRs and `enqueue` from other threads. Health wired to Zephyr's watchdog interface, and the retained sleep mode through Zephyr's power management. | M |
| Z1.3 | The reference driver over Zephyr's asynchronous UART interface on the E8, as the adapter for an asynchronous vendor HAL. It passes the failure tests of M9b.8. | L |
| Z1.4 | `make board` builds, flashes and runs the board suite on the Zephyr build. Dispatch cost, stop interval and the driver latencies are recorded beside the bare-metal figures. | M |

### H1 · Host target

Runs beside M9d and Z1. The runtime, the images and the port interface are those of every target; H1 adds the host manifest's files, the services that remain, and embedding (design §21).

| ID | Item | Track | Size |
|---|---|---|---|
| H1.1 | Files and grants: directory and file grants declared in the app manifest, bound by host policy and opened at admission, with their native resources reserved; the refusal of a policy that reaches the host's own files, by the identity of directories, and of a store directory that another account can reach; resolution that only descends, follows no link and crosses no mount, and the checks on the held descriptor (a regular file, not the trace file, one link for writing) before any effect, with every refusal of design §21; open in its four modes, read, write and close as requests, the open-file quota, a descriptor owned by its slot from submission to retirement. One test per refusal, with the seeded failures of design §21. Starts once each platform's facts it relies on are read and cited (tracker `host_os_facts_unverified`). | both | L |
| H1.2 | The evaluator models the host manifest's services as it models any import and request (M9a.1, M9b.1), and the differential suite covers programs that read arguments, console and files. | compiler | M |
| H1.3 | Embedding: the POSIX port as a library with its own header; a C example and a C++ example built by each platform's own compilers against the installed build of the libraries (M10.4 tests the release archives); the header alone compiled as C99, C11 and C++11; two engines on two threads under ThreadSanitizer, one handed between threads. With design §21's seeded failures. | runtime | M |
| H1.4 | The host suite on each release platform in continuous integration, and replay of a trace recorded in real time on each platform on every other, compared on everything but the native build identifier. Needs M9d.2 and M9d.5. | both | M |

### M9d · Diagnostics, replay, planning, demo

| ID | Item | Track | Size |
|---|---|---|---|
| M9d.1 | The three build profiles, and binary logging with off-target formatting from debug files indexed by build ID. | both | M |
| M9d.2 | The diagnostic recorder, and the replay trace written from boot over a debug link. | runtime | L |
| M9d.3 | `smlm_snapshot` and `smlm-inspect`: decoding of a snapshot and of a raw arena dump, tolerant of damage. The GDB script. | both | L |
| M9d.4 | The crash record in retained memory, published as G8b decided so that a torn update keeps the previous record. A forced watchdog reset on the board at each phase of publication, and decoding on the next boot. | runtime | L |
| M9d.5 | Replay: a trace recorded on the E8 replayed by `smlm` in logical time on a POSIX host, with scheduling decisions compared. | both | M |
| M9d.6 | `smlmc plan`, memory part: the ledger from manifests, board description and structure sizes, each line marked with its source, compared with the link map and the initialized arena offsets, with native stacks and driver-owned buffers attributed. `spec/budget` completed on real sizes. The checks a product build runs are implemented in the compiler and tested against the specification. | compiler | L |
| M9d.7 | `smlmc plan`, workload part: the report format, the unit of work, measured rates and costs from a recorded run, the checks that need no measurement, thresholds against an accepted build. Production figures and diagnostic attribution are labeled by build profile. | compiler | L |
| M9d.8 | The four demo apps, their budget case, a scenario in logical time on a POSIX host for each failure, and the trace report: dispatches, peak memory by owner, bytes copied. | both | L |
| M9d.9 | Rehearsal on the E8, bare metal and Zephyr: the demo with the largest frame, an exhausted mailbox, expiry of a paused loan, a late completion, reset, watchdog recovery and a lossless replay interval. First measurements of energy and of the three latencies per driver. Added to `make board`. | both | L |

### M10 · Release

M10 repeats on the candidate build what M9d.9 and the board checkpoints already ran.

| ID | Item | Size |
|---|---|---|
| M10.1 | The demo on the E8 under the combined conditions of the release gate (design §16), run from `make board` on both builds. The bare-metal build carries the release targets. | M |
| M10.2 | The benchmark set of `bench/README.md` with its C baselines, the three latencies per driver, energy, native and VM stack peaks; the benchmark set also on each host platform against its own baselines. Results go to the records repository. | L |
| M10.3 | Tuning inside the contracts already fixed: each platform's default dispatch strategy, measured again on compiled programs, and memory placement. Check the RAM and flash budgets against measured sizes. Freeze the port interface and the part of the native kernel interface that `CRC` and copy exercise. | L |
| M10.4 | Packaging: for each release host platform of design §21, standalone binaries of `smlmc`, `smlm-verify`, `smlm` and `smlm-inspect`, the runtime library and the POSIX port library with their headers, built from a clean checkout in continuous integration, the FreeBSD archive on the oldest supported FreeBSD release in a virtual machine or jail, never on a development branch; offline installation, tested by installing each archive on a clean machine of its platform, each supported FreeBSD release among them, and running the examples and the embedding examples; the oldest release of each operating system the binaries support; `smlm` in the trace profile, with the cost of that profile measured on intake-heavy workloads before the release (tracker `smlm_build_profile`); a runtime source distribution that carries the generated files, the CMake module and the Zephyr module, dependency files, machine-readable diagnostics, compatibility identifiers, retention of debug files with each released build. | L |
| M10.5 | Hardening: fuzz corpus for the loader and verifier, the full sanitizer gate, `make spec-deep`, a soak run. | M |
| M10.6 | Documents: the language reference, the embedding guide for firmware, with the TrustZone reference deployment, and for host programs, with the POSIX port library and the threading rules of design §21; the `smlm` guide, with its command line, grants and exit statuses; the driver guide with the Zephyr adapter as its worked example. | L |
| M10.7 | Freeze `spec/isa`, image version 1 and cost profile 1. | S |
| M10.8 | Write the measurement report and review the evidence of every release gate against it. | M |
| M10.9 | Tag 0.1. | S |

## 5 Working method

[CLAUDE.md](../CLAUDE.md) is the working agreement for every change. This section states the part of it that is specific to the plan's items.

**One item, one commit.** An item is implemented, tested, reviewed and committed before the next item that depends on it starts. An L item is split first, in a commit that updates this plan. An item that grows past its size during work is split the same way.

**A written brief per item.** Each item is handed over with: the goal in one sentence; the design files and specifications that govern it; the files to read, as file and line; what is out of scope; the tests to run while developing; and the condition that ends the work. The brief template lives in `docs/` from M0.1.

**Tests.** While developing, run only the tests the change can affect (`make check`). Run `make gate` once when the change is complete. If the gate fails, fix and rerun what failed; repeat the whole gate only if the fix could affect other suites. When several items land together, the gate runs once on the combined tree.

**Review.** Every commit is reviewed against the design file and the specification it implements, and the rules of this section, before it is accepted. A reviewer looks at one commit.

**A new instruction family or image section** lands with its facts in `spec/isa` or `spec/image`, its verifier rules, its assembler and disassembler support, a byte fixture, an independent decoder check and an entry in the fuzz corpus, in the commit that first emits it.

**Design changes.** When implementation contradicts the design, the design changes first, in its own commit, with the reason. A rule that has a specification changes in the specification first, with a case that shows the difference, and the derived tests follow in the same commit.

**Design revisions.** While the design itself is under revision, for example after a review or at a design gate, the design text is settled first and the affected specifications are aligned once, at the end of the revision. They are not re-aligned after each edit.

**Specification findings.** Each specification's README has a Findings list: places where the design was ambiguous, incomplete or wrong. A finding is closed by a change to the design or by a recorded decision, never by adjusting the specification quietly.

**Models.** A TLA+ model states its environment assumptions apart from the properties it checks, has an explicit action vocabulary, and exports ordered traces. Each broken configuration must fail with the one property it was written to expose. The scheduler model and the ownership model share the traces in which a scope expires.

**Tracker.** Open work outside this plan's items is in `docs/track/`, one file per item: the design gates, questions for the owner, hypotheses and ideas with their verdicts and evidence, and specifications that lag. `tools/track` checks the facts and prints what is ready, what waits on the owner and what holds up each milestone. A session starts by reading it. A commit that adds, closes or re-plans tracked work edits the tracker in the same commit.

**Syntax.** The project owner accepted the surface syntax of design draft 0.2 on 15 December 2026. Later syntax changes follow the design-change rule above.

## 6 Decisions and remaining inputs

Decided by the project owner on 15 December 2026: the name SMLMicro; the BSD-2-Clause license; the Alif E8 as reference board; `f32` out of 0.1 (reversed on 16 December 2026, below); the surface syntax of draft 0.2; Erlang-style processes in place of fibers; formal specifications in Strata; after the second review, the cuts to 0.1 and design gates in place of another complete draft; after the third review, TLA+ with TLC as the model checker, with the runner taken from the owner's OpenBDB project, and a Zephyr port on the Alif E8 in 0.1; Ruby as a build tool, with generated files not committed; C in the style of the owner's erXos project ([docs/c-style.md](c-style.md)); the Alif E8 on the E8-AK board in place of the E7; the first release numbered 0.1; third-party OCaml packages where they are of good quality; the file extensions `.smlm` and `.smlb`; external reviews kept in the records repository, not in the tree; CBMC used for pure arithmetic only (M2.9), with interleavings and heap-shaped code left to the models, the tests derived from them, differential tests and fuzzing under sanitizers. On 16 December 2026: the Espressif ESP32-S3 (Xtensa) and ESP32-P4 (RISC-V) are in scope as later targets, while the Cortex-M55 stays the first; the design keeps the runtime, image format, instruction set and compiler portable to them (design §3), and no milestone of this plan builds their ports. What a port to them still needs decided is in the tracker under the tag `portability`. Also on 16 December 2026: the runtime is C23 and is built with clang 20 or later and no other compiler, since GCC 12 is too old and the owner judges GCC too slow for the virtual machine (unmeasured: tracker `beats_wasm_interpreters`); Zephyr keeps its own GCC and links the runtime as a static library, so the interface header and the port's glue stay plain C that compiles as C99 and C11 (design §14 "Building the runtime"). The runtime is built with clang only; the interpreter has three dispatch strategies, `switch`, computed goto and `musttail` tail calls, from one definition of each step, with a default per platform chosen by measurement (design §9); speed on a POSIX host is measured against its own baselines beside the board's (design §16). Also on 16 December 2026, reversing the decision of 15 December that kept `f32` out of 0.1: 0.1 has floating point, in `f32` and the 64-bit `real` (design §4, §9, §20); it lands as one vertical slice in M4 (M4.11 to M4.13), with its board costs in B2.2 and the library functions of design section 4 in M5.10. Also on 16 December 2026: MenhirLib, under the LGPL-2 with a static-linking exception, may be linked into the released `smlmc`. The command that runs an image on a host is named `smlm`: it is the runtime hosted by the POSIX port, and logical time is one of its modes, not its identity. Also on 16 December 2026: `char` is SML's 8-bit character, represented as `u8`, with `Char` in the Basis and Unicode code points after 0.1; and `@noheap`, `@noalloc` and `@nosuspend` written with no blank after `@` are annotations whose names are reserved, while every other `@` is list append (design §4). On 16 December 2026: running programs on macOS, Linux and FreeBSD is a supported target of 0.1, not a development feature, with console streams, arguments and exit status, the real clock and timers, and files (sockets after 0.1); a C or C++ host program embeds the runtime through `include/smlmicro.h`, the interface firmware uses, with the POSIX port offered as a library and `smlm` a small program over it; and the release platforms are macOS on arm64 and x86-64, Linux on x86-64 and arm64 and FreeBSD on amd64, with prebuilt `smlm`, `smlmc` and runtime library tested in continuous integration, while the 32-bit Linux build stays a test build (design §21; items M2.5, M2.10, M9b.7, M9c.7, H1, M10.4).

| Input still needed | By |
|---|---|
| The E8-AK board's revision, memory map and toolchain, read from the board and Alif's documents (tracker item `reference_board_details`) | B1.1 |
| The release of Alif's Zephyr SDK for the E8 to pin (`alif_zephyr_sdk_version`) | B1.5 |
| Whether the Zephyr build carries the release targets (`zephyr_build_release_targets`) | Z1 |
| Review of each gate's decisions in its design file | Each gate |

## 7 After 0.1

In suggested order. Each item needs a measurement or a use case from 0.1 before it starts.

1. FreeRTOS port, and Zephyr on a second board, behind the existing port interface.
2. Transfer of single-owner blocks between processes, with its ownership protocol and model.
3. A flash backend for the store.
4. Direct loans of DMA spans for drivers that can pin them.
5. The full import description language and a general register generator.
6. Automatic local placement of non-escaping allocations, reported in the placement report.
7. A pointer-free scratch range, and mutable region objects that may hold older references.
8. Selective receive, then links and supervisors written in the language.
9. Functors and sharing constraints.
10. DSP, vector floating-point and MVE kernels through the native kernel interface, which is frozen with the first numerical kernel.
11. A service interface for the Ethos-U NPU.
12. `@bounded` for acyclic code with constant-cost primitives, and timing analysis built on it.
13. Superinstructions, under a new cost profile.
14. Independent app update with rollback, then a device-side typed verifier and untrusted images.
15. VM-level breakpoints and the live host session.
16. Sleep modes that lose memory.
17. A nonmoving collector, if the semispace cost justifies it.
18. A host-side Thumb-2 back end from the typed SSA program, with the change to the trust model it needs (design §20).
19. Sockets on POSIX hosts, through the same requests and grants as files, and the file operations that 0.1 leaves out (design §21).
20. Confinement of `smlm` by each operating system's own sandbox (tracker `host_os_sandbox`).
