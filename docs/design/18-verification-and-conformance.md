# 18 Verification and conformance

## Formal specifications

The rules and protocols on which safety depends are written in a form that a tool can check. Two kinds of tool are used, for two kinds of question.

**[Strata](https://github.com/stass/ruby-strata)**, a stratified Datalog with typed relations, recursion and constraints, is used where the question is what follows from a set of facts, or whether a configuration is consistent: tables, structure, layout, dataflow and budgets. A specification is a set of relations, rules that derive more of them, and `forbid` constraints. Checking it against facts returns the derived model or a list of findings. `spec/README.md` gives the conventions.

**A temporal model checker** is used where the question is about orderings in time: that a loan is always reclaimed, that service work cannot starve an app, that a completion racing a cancellation has one outcome. The checker is TLA+ with TLC. The models and their runner are in `spec/tla/`; every model has configurations that must pass and broken configurations that must each fail with one named property. It checks liveness under stated fairness assumptions and returns an ordered counterexample, which becomes a test script. Two models are planned, at the gates of section 20: the scheduler with service work and observation points, and requests, transfers, scopes and the interrupt handoff. The C that implements them is then checked with a bounded model checker for C.

| Specification | Normative for | State in draft 0.6 |
|---|---|---|
| `spec/isa` | Opcode numbers, the fields of the instruction word, operand forms with the slots each operand names, costs, collection points, each instruction's flow and whether it falls through, the admission rules with their pass and order, the fault names, the results of a call, the status of a process, and the execution contract of section 9: admission function by function, the run of a process and the result of every call under a finite sequence of quanta. The golden program and the vectors of M1's tests come from it. The C dispatch tables, the OCaml encoder, the disassembler and the verifier's decoder are generated from it. | Current for the 16-instruction slice, with every instruction executable and every admission rule of section 9. It has one cost per opcode, and path costs are added with each instruction family. The call family's rows, its two admission rules, its fault and its fifth result enter with that family. |
| `spec/image` | Container header fields and section kinds; the function word, the bounds of the code section and the function table, and the three rules on their form, with their order and the place each refusal names | Current for the directory and for the form of the code section and the function table. The admission of process classes and the rule on a class's entry function come with process classes, the key and the bound of each kind of root map with the root-map section, and a byte-exact container corpus with the loader. |
| `spec/layout` | Representation of datatypes (section 6) | Current for finite monomorphic datatypes. Arrays, closures and descriptors are specified at the memory gate. |
| `spec/locality` | Provenance, function summaries and locality verdicts, and the integrity of the facts they are derived from (section 5) | Derives verdicts from flow facts, with one value for a whole result, states a region captured by a closure as a fact in order to reject it, and states a Basis primitive as an allocation where section 5 calls a native function. The integrity constraints, summaries by result position, the function type of a function value and of a position of a type, the agreement of code with the type it is built at, and the rules for scoped interfaces are not in it; it is aligned with section 5 once, after the locality gate is reviewed (tracker item `locality_spec_lags_g5` lists the changes). |
| `spec/mailbox` | Arrival order and registrations (section 12) | Models the sequence numbers of draft 0.4, which draft 0.5 replaced with markers. It is rewritten at the messaging gate. |
| `spec/ownership` | Requests, transfers and loans (section 13) | Current for the quota charge, for one app and one process. It still lets an input request be released while its observation scope is open, keeps an owned-block operation of the removed transfer interface, and treats a quiet confirmation as immediate. Those, with scopes, two processes and app generations, belong to the ownership gate, in the model checker. |
| `spec/sched` | Turn, round and period accounting (section 11) | Current for that accounting, except that it forbids a period overshoot of exactly Q, which section 11 allows. That, service work, the host's allowance and observation points belong to the scheduling gate, in the model checker. |
| `spec/budget` | Consistency of manifests, routes and the board description; the memory ledger | A draft on stand-in structure sizes. Its policy (selection of optional apps, host routes, schema identity, simple registers only) is aligned at the admission gate, and its sizes when the C build reports real ones. |
| `spec/tla` | The two protocol models | The runner and its smoke models only. The scheduler model is written at the scheduling gate and the ownership model at the ownership gate. |

The specifications are used in three ways.

- **As the single source of a table.** Nothing in `spec/isa` or `spec/image` is typed twice.
- **As a checker of a configuration.** A firmware build's manifests are facts, and an inconsistent configuration is a finding with a location.
- **As a model of a protocol.** A state machine is explored exhaustively over small bounds, ending a process at every transition. Each invariant comes with a deliberately broken variant on which its constraint must fire.

Their limits are stated plainly.

- **A derivation is only as complete as its facts.** A rule that reads facts gives a clean verdict to an unsafe program when a fact about it is missing. `spec/locality` therefore checks the integrity of its facts and gives no verdict on a set that fails: every value has one definition and none depends on itself, every call has all its operands, every use lies in the block of its operand, code has the positions of the type it is built or ascribed at, and a function value has one function type at both ends of every edge that hands it on (section 5). Integrity is not agreement with the source. The facts carry no type but the function type of a function value and of a position that holds one, and a set with a branch of a join, a store or a field of an object left out, or with one operand exchanged for another of the same kind, describes another program. The compiler prints the facts from a validated core program, through the one enumeration of definitions and operands that validation and the checker read, and the evaluator's dynamic lifetime check is the independent one.
- **An exploration is bounded** and says what its bounds are. A constraint that never fires may be true, or may be unreachable in the model. Each model reports which of its constraints some broken variant exercises.
- **The locality rules are specified and tested. They are not proved sound.** [Section 5](05-regions-and-locality.md) ("Invariants" and "Soundness") gives a written soundness argument: the invariants, the induction over the steps of a core program, what each rule contributes, the obligation of a native function, what is assumed of lowering, and where the argument is informal. It runs on the frame stack and the region marks of section 9. It is an argument about what the compiler accepts; the verifier of section 10 does not establish it for an image (see the gate for untrusted images below). Mechanizing it is not planned.
- **A firmware build from a release does not need Strata.** Files generated from a specification are build outputs: a checkout build regenerates them with the Ruby generators, they are never committed, and a release distribution carries them. The checks that a product build runs, in `smlmc plan` and at admission, are implemented in the compiler and tested against `spec/budget`.

Each kind of check establishes something different, and none stands in for another.

| Check | Establishes | Does not establish |
|---|---|---|
| Evaluator against VM | Language results and faults on executed paths | Resource outcomes such as `Full` and `NoSlot`, which are inputs to the evaluator |
| Resource checks | Sizes, copies, quotas and admission, against `spec/layout` and `spec/budget` | Timing |
| Protocol models against C traces | That the C follows the modeled transitions | Properties that the model leaves out |
| Dynamic lifetime check in the evaluator | No operation on a value of a region or a scoped resource that has ended, on executed paths, whether or not the operation reads through the value | Paths that were not executed |
| Validation of the lowered program | That every operation uses the region it names in the core program, the extent of regions and no tail call under an open region, on every path | That lowering computes the values the core program computes, and that it keeps every allocation in a region on the paths that execute it; the differential tests and the resource tests are the evidence for those |
| Byte-level vectors | Wire formats and the container | Anything about behavior |
| A program that reads top-level values, run by the evaluator and the VM | That a value computed at build time reaches the image as the evaluator computed it | That the evaluator computed it correctly, since both sides read the same value; the evaluator's own tests are the check for that |

Exact byte-level examples that are not rules, such as the telemetry frames of section 7, remain plain data files read by both test suites.

## Adversarial cases by layer

| Layer | Required cases and invariants |
|---|---|
| Types, locality, effects | Invalid widths, value restriction, partial matches, captured views, storing into older objects, leaking through abstract functions, a pair hidden behind an abstract type, a function of several arguments used one argument at a time, the same behind an opaque signature, a region value in a list given to `List.map`, a function value returned through a function type, a writer stored or captured, a writer inside a flat datatype stored or returned, a closure over a writer returned in its callback's error, a region named by a partial application, a tuple of units and a chain of function-type abbreviations that double thirty times, hidden allocation in a closure, `receive` reached from a loan callback, an unsendable message type |
| Binary | All offsets and alignments; 1, 7, 8, 9, 31, 32, 63 and 64-bit edges; signed extrema; endianness; truncation at every bit; length overflow; invalid padding; no partial output; cursor restoration on fallback |
| Regions and collection | Region-to-heap references during compaction, cycles, aliased arrays, nested ceilings, faults mid-copy, stale offsets after reset, collection of a process that was woken with open regions, cancellation at every resumable phase |
| Top-level values | Each operation that section 4 refuses at build time, reached through a call and through the Basis; a language fault; the step bound met exactly and exceeded by one; a type variable left free; a closure with captured values; a branch not taken that would be refused; sharing within a value and across bindings; a byte string longer than the largest heap object |
| Loader and verifier | Overlaps, impossible table counts, branch into an extension word, corrupted dead code, bad shape, capability substitution, incompatible cost profile |
| Messages | Every sendable shape, sizes at and over the limit, a full mailbox, send to an ended or restarted process, schema mismatch at bind, coalesced timer and device events, a local view sent from inside a loan |
| Scheduling | Infinite loops, wakeup storms, spawning until no slot is free, fragmented fuel, host interruption, collection under starvation, timer wrap, saturated event queue |
| Host | Completion after restart, racing timeout and cancel, lost wakeup, exhausted pool, generation reuse, full quarantine |

## Methods

- **Differential testing.** Generated well-typed programs run through the reference evaluator and the C VM on the 64-bit host, the 32-bit host build and the emulator, under each dispatch strategy that the platform offers (section 9). Parser and builder pairs are tested against independent reference functions.
- **Fuel-partition invariance.** The requirement is three tests, one for each property of section 11. A replay test runs one schedule twice, with the same observation points and host boundaries, and requires identical results, fuel counts and scheduling decisions. A partition test holds the observations and the pending step costs of a turn fixed, sweeps grants of at least `MAXSTEP`, separately pauses at every step boundary, and requires the same committed prefix. An observation test runs schedules whose observation points differ. It does not require equal outcomes, and each run must still replay identically.
- **Collection stress.** Suites run with a collection forced at every reservation. A process that waits with regions open is covered by waking it and running it to its next reservation.
- **Sanitizers and fuzzing.** Host builds run under ASan and UBSan. Malformed images are generated separately from valid programs and fed to the loader and verifier.
- **Top-level values.** Each check comes with a planted fault that it must catch. The differential tests over programs that read computed values catch a constant written with one tag or field exchanged. Each refusal case names its operation, position and binding, and fails when that operation is let run. The step-bound cases fail when the bound is off by one. The determinism test builds each program twice, and once on a second host in the gate, and compares the images byte for byte; it fails when a run-dependent value is planted in the emission order. The counting tests of section 8 fail when sharing is turned off or a read copies the value.
- **Protocol models.** The mailbox, ownership and scheduler specifications above are written and explored before the code they describe.
- **Hardware in the loop.** A repeatable board suite covers cold boot and warm reset; repeated load, stop and restart; interrupt bursts and full doorbells; DMA cancellation and stale completions; forced low memory; sleep and wake races; watchdog reset during active I/O; and long runs that wrap counters and generations. Each run keeps the firmware build, images, configuration, board revision and failure record.

A failing case is minimized to a seed, an image, an event log and a cost profile, and stays in the release suite.

## Gate for untrusted images (later)

Admitting images from an untrusted source requires a device-side typed verifier or a separately reviewed proof-checking scheme. It must propagate initialized slots, reference kinds, layouts, region depths, owner identities, effects and continuation signatures across every edge; require compatible joins and safe root maps; and exclude capability fabrication and unmetered paths. Its memory and iteration counts are bounded, and it verifies the same immutable bytes that execute. Platform isolation for native components is added where the hardware supports it. Until then only trusted builds are accepted and every update interface says so.

