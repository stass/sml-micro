# Appendix A · Changes from draft 0.1

| Topic | Draft 0.1 | This draft | Why |
|---|---|---|---|
| Name | Embedded ML, `EML1`, `ml_` | SMLMicro, `SMLM`, `smlm_` | Owner decision |
| License | MIT or BSD-2-Clause suggested | BSD-2-Clause | Owner decision |
| Compiler | Language unstated; reuse LunarML if practical | OCaml, own front end | The dialect diverges from SML in syntax and typing, and LunarML's IR carries no lifetime information |
| Staging | P0, P1, P2 | 0.1 and later, with milestones in the plan | One usable release with a smaller scope |
| Region typing | Lifetime variables and `outlives` constraints inferred across functions, modules and closures | Innermost-region allocation, a provenance set per value and an inferred summary per function | Decidable, explainable in an error message, and specified in Datalog |
| Region allocation | Any named open region | Innermost open region only | Scratch is one bump stack; allocating into an outer region while an inner one is open was unimplementable as specified |
| Region inference | Conservative inference in P1 | Explicit placement in 0.1, automatic placement later | Predictability first |
| Tail calls | Stage arguments and prove independence from the dying scope | A call inside a `region` block is not a tail call | A syntactic rule the programmer can see |
| Concurrency | Fibers that share an app's heap; channels inside an app and byte FIFOs between apps | Erlang-style processes with private heaps, typed mailboxes and copied messages | Owner direction. One unit of concurrency, one messaging mechanism, no shared state, independent collection and failure |
| Global state | Mutable globals with initializers | Top-level bindings are immutable values computed at build time and kept in the image | Processes share nothing; state belongs to a process. Owner decision: a value computed at build time costs no RAM or start-up work |
| Root maps | Per-PC liveness | At reservations and suspended calls only | A heap is collected only when its own process reserves; less flash |
| Waiting | Several blocking operations; forbidden with an open region or a loan | `receive` is the only wait; forbidden while holding a loan | One way to wait; timers and device events are messages |
| Async style | `await` and futures mentioned | Completion messages | Follows from the process model |
| References | Two base bits: heap, scratch, image | One base bit: process memory or image | One base per process; a reference cannot denote another process's memory |
| Sum types | "Mixed sums as references" | Flat sums defined precisely | `result` values on a no-heap path must not allocate |
| Heap objects | Unbounded, resumable copy | Bounded by the limit of its shape, the same in every location (section 6); created and copied in chunks | Every step of creating or copying an object is bounded, with no limit that only the heap has |
| Host roots | Registered root slots updated by the collector | The host holds no managed references | Buffers live in pools; removes an interface and a class of bugs |
| Stop and deadline | Checked before every step | Stop flag every 32 fuel, clock between turns | Per-instruction clock reads are too expensive |
| Verifier | Independent decoder; device-side structural check always | One C verifier, run at build time, optional on device | Independent of the OCaml compiler by construction; saves flash for trusted images |
| Prefix parser | Described without syntax | `parse` with `Done`, `Need` and `Bad` arms, and `max` bounds | Needed to write the telemetry example |
| Match guards | Pure guards allowed | Any `bool` expression, `p if e` | Owner decision: guards as OCaml and Rust have them, with no purity rule to explain; `if` adds no reserved word |
| Hardware access | Generated MMIO accessors | Imports only: native operations and generated register accessors | No integer in a program becomes an address |
| Hosts | Bare metal, Zephyr and FreeRTOS together | Simulator and bare metal first | Owner decision |
| Deferred features | Functors, `@bounded`, `f32`, live session, zero-copy IPC in P1 | Later, except floating point: 0.1 has `f32` and the 64-bit `real` (section 4) | Owner decisions on 0.1 scope (section 20) |
| ISA choice | Compare with a stack machine before freezing | Table-generated encoding, frozen at 0.1; comparison is a later experiment | Does not block bring-up |
| Companion model | `m55_ml_contracts.py` in Python | Strata specifications in `spec/`, and data files for byte-level examples | One source of truth, and the protocols are explored, not only illustrated |
| Failure model | Faults mentioned in passing | Fault table and supervision stated | Needed by every later section |

## Changes in draft 0.4

Draft 0.4 answers the external review of draft 0.3 (`records:reviews/2026-12-15-gpt-6.3-astra.md@346fb88`). Finding numbers are the review's.

| Findings | Change |
|---|---|
| R1, R4, R5 | Depths are replaced by provenance sets and inferred function summaries. A call result borrows from the closure called. Aggregates, joins, function types and signatures have stated rules. |
| R2 | A region name cannot be captured by any closure. |
| R3, G4, H5 | A loan is a region opened by a scoped call that the VM runs. A loaned view's owner is a loan descriptor in that region. |
| R6 | The mutation rule is kept and listed as an open question. |
| R7 | A recursive call that keeps a region open is a build error. Region marks have a limit. `Process.serve` is the standard loop. |
| R8, G8 | Retention through open regions is part of the memory model. Resource faults are outside the reference semantics. |
| R9, P2 | `send`, `receive` and `spawn` are atomic steps over messages of at most 256 bytes. |
| G1, G7 | Collection starts only at `RESERVE`. Memory is well formed at every step boundary. |
| G2, G3 | The collector is an explicit state machine. Calls and returns are atomic, with maps keyed by continuation PC. |
| G5 | One representation algorithm, with vectors, in `spec/layout`. |
| G6 | `ObjectTooLarge`, with the limit of each kind of shape stated in payload words. |
| P1 | Only scalar-only messages are received without allocation. |
| P3, P4, P5 | Sequence numbers give arrival order. Registrations have two states and exact count transfer. `origin` identifies the source of a message. |
| P6, P7, P8 | Spawn arguments are sendable and spawned classes do not restart. Services name endpoints across restarts. Monitors are in 0.1. |
| P9, P10 | Routes bind on a canonical schema and on size. Send, restart and cleanup semantics are stated. |
| S1, S7 | Determinism is claimed for logical time under a schedule. Physical runs are recorded and replayed. |
| S2 | An offer below `MAXSTEP` is not dispatched. |
| S3, S4 | Step boundary, collection point and stop poll are separate. The stop flag is polled every 32 fuel. |
| S5, S6, S8 | Canonical chunks, a service account, declared import durations, and a table of what is and is not guaranteed. |
| H1, H2, H3, H7 | Six-part submission identity. Logical requests and physical transfers have separate state machines. Completion status lives in the transfer record, which is also the quarantine record. |
| H4 | Loan expiry is engine service work and ends a paused borrower without running it. |
| H6 | Host resources are scoped or slotted. |
| D1 | Section kinds are a numbered table. The review read "imports and quotas" as two sections; it is one. |
| D2, D4 | `parse` commits nothing. A view is defined by offset and length. |
| D3 | Calls pass up to 12 words each way and never invent an aggregate. |
| D5, D6 | Process blocks are contiguous within an arena of a memory class. The ledger is computed. |
| D7 | One naming rule for conversions. `Denied` is no longer a fault. |
| D8, D9, D10 | In the implementation plan: specifications first, interfaces reviewed before use, and a board milestone after the scheduler. |
| Embedded 1–7 | Driver tiers and a reference driver; C endpoints; the DMA contract; the planning report; memory classes; snapshot, crash record and logging profiles; the health interface. |
| Embedded 8–18 | Sleep information, a board test suite, boot and recovery start, `Store`, sealed blocks, register imports, the TrustZone reference deployment, `Result` combinators, standalone tool binaries and fixed point are in 0.1 in limited form. A Zephyr port stays after 0.1. |

## Found while writing the specifications

Writing the rules as Datalog and exploring the protocols exposed errors that the prose of this draft still contained. Each is corrected in the text above, and each specification's README keeps its full list of findings, resolved and open.

| Specification | Error in the prose | Correction |
|---|---|---|
| `spec/locality` | A closure built in a region could store a captured local value into the heap when called through a parameter that promised not to retain it | A closure whose body may retain its environment captures global values only |
| `spec/locality` | With every parameter an origin, the rules read literally rejected any store of a parameter | Strict and open origins, and a definition of what retaining means |
| `spec/locality` | The direct-call rule and the indirect-call rule gave different verdicts for one closure | A result borrows from what the closure captured, not from the closure |
| `spec/layout` | `option` of a recursive datatype was boxed instead of being a nullable reference | The recursion step exempts every declaration that reaches datatypes only through its type parameters and boxes every other datatype that reaches itself, so `option`, `result` and other such wrappers around the declared datatype stay unboxed, whatever the order or grouping of declarations |
| `spec/sched` | A turn that was cut off and resumed executed fewer steps than an uncut one, so replay was not deterministic | A turn ends only when its next step does not fit in the credit |
| `spec/sched` | The accounting of a turn that crossed a period boundary was undefined, and the first correction made it depend on where the host cut the turn | A turn is charged to the period that dispatched it, cut or not, and the cap's overshoot of at most Q is stated |
| `spec/mailbox` | Sequence numbers had no width, and the comparison was claimed exact without condition | 32-bit serial comparison with its condition stated |
| `spec/mailbox` | Registrations had no end of life | One-shot release, cancellation, and discard at process end |
| `spec/ownership` | Several transitions and owners were unstated; a filled input block could be held outside any quota | Section 13 states them, and blocks are charged until they return to the pool |
| `spec/budget` | The single-process sensitivity figure was wrong, and several ledger lines had no source | The figure is corrected and each line names its source |
| `spec/isa` | The stop-poll bound was loose | The bound is `POLL` |

One further error was found while reconciling: 16-bit request generations that retired their slot on wrap would have stopped a long-running process from doing I/O. They are 32 bits and wrap past any value that an outstanding transfer still names.

## Changes in draft 0.5

Draft 0.5 answers the second external review (`records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`). It corrects what was wrong, cuts 0.1, and sends the remaining interface questions to the design gates of section 20. Finding numbers are that review's.

| Findings | Change |
|---|---|
| N01, X01 | Provenance is tracked by component for tuples and records. `at` applies only to expressions that build an object. |
| N02, N03 | Marks are compared at every depth of a type and wherever a value enters or leaves it. Partial application is a closure and cannot capture a region. `region` never instantiates a type variable. |
| N05 | The tail-call error is described as the syntactic rule it is. |
| N06 | Root maps are keyed by function, PC and kind. The environment's authoritative place is the hidden frame slot. |
| N07, X03 | Objects above 12 words are under construction, beyond the visible offset, until their last chunk. |
| N08, N09, N10, X26 | Recursive datatypes must be regular. Arrays of zero-slot elements carry a count. The limit of each kind of shape is stated. A reservation ends at the next call, wait, scoped call or reservation. A heap may be smaller than the largest object. |
| N11, X07 | The poll bound is stated for bytecode only. The clock is read at entry, between turns and at a signaled stop. |
| N12, N13, X11 | The share guarantee names its conditions. Service work has three classes, and mandatory work is never deferred. |
| N14, N15 | Observation points are defined and the claim about dividing fuel is narrowed. A lossless replay trace is separate from the diagnostic recorder. |
| N16 | Sequence numbers are replaced by markers in the ring. The dequeue step checks the item against the reservation. |
| N17 | A message type has bounds on decoded size and object count as well as on encoded size. |
| N18, N19 | Registrations return tokens. Cancellation, reuse and second firings are defined. `monitor` returns its token. |
| N20 | `whereis` is for the app's own services. A route can only be sent to. |
| N21 | Transfer of blocks between processes is removed from 0.1. |
| N22, N23 | Restart history lives outside the app generation. `receiveBy` has one rule for a late message. |
| N24 | The VM owns a writer's length. A callback returns no length. |
| N25 | Everything a scoped call needs is checked before the resource is acquired. A callback's last call is not a tail call. |
| N26, N27 | A stale handle's reach is stated correctly. App slots retire at wrap. The acquire side and the overflow exchange are stated. The rest goes to the driver gate. |
| N28, N29, N30 | A borrowed block still counts against its driver's queue. Every scope has an identity and a deadline. 0.1 receive copies into a pool block. |
| N31 | Posting from the engine thread and enqueueing from another task are separate functions. |
| N33, N34, X12 | A heartbeat bounds the age of the oldest waiting item. The wake sources are complete. |
| N35, N36 | Quiescence before initialization; validate and reserve before activating. The store is an interface with distinct outcomes, and its flash backend is later work. |
| N38, N39 | The ledger marks each line's source. The workload report gives measurements and makes no analysis. |
| N40, X15 | A cooperative snapshot and a continuously kept crash record are separate. Debug files are indexed by build ID. |
| N41, F01–F10 | Section 18 states what each specification covers today, what each kind of check establishes, and where a model checker is used. |
| X04, X05, X06, X08, X09, X10, X28 | Contradictions between sections are removed. |

## Changes in draft 0.6

Draft 0.6 follows the third external review (`records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`), which approved starting the first two milestones. It is a text alignment and two owner decisions, not a new design round.

| Subject | Change |
|---|---|
| Owner decisions | TLA+ with TLC is the model checker (section 18). A Zephyr port on the Alif E7 joins 0.1 (sections 2 and 14). |
| Design gates | The device and admission parts of two gates move ahead of their first consumers, a gate for binary data and writers is added, and each gate's list gains the third review's findings (section 20). |
| Statements that draft 0.5 left inconsistent | `unit` has no slots. Period accounting, not the clock, changes only between turns. Import timing belongs to the trace profile. `Process.progress` is in the signature. `notify` returns a token. The contradictions listed in section 6.1 of the review are removed, except those that a gate decides. |

## Changes in draft 0.7

Draft 0.7 records owner decisions made after draft 0.6. Nothing in the design's mechanisms changes.

| Subject | Change |
|---|---|
| Reference board | The Alif E8 on the E8-AK board, attached by its USB UART, replaces the Alif E7 (sections 2 and 20). Reference H3 still describes the E7; the E8's documents are read at the first board checkpoint. |
| Release name | The first release is numbered 0.1. The text said v1 before. Image version 1 and cost profile 1 keep their own numbering. |
| Build | Ruby is a build tool. Files generated from a specification are build outputs and are not committed; a release distribution carries them (sections 8 and 18). |
| C interface | Struct types carry a `_t` typedef, after the C style adopted from the owner's erXos project (section 14). |
| Smaller decisions | External reviews move out of the tree into the records repository. Third-party OCaml packages of good quality may be used. The file extensions `.smlm` and `.smlb` are accepted. |

