# 17 Diagnostics and debugging

## Build output

A build writes, to the file that `smlmc build --listing` names, a readable listing with stable IDs, function slots, image bytes, maximum known stack and scratch, root maps, effect summaries, inlining cost and native dependencies, next to the placement report of section 5 and the planning report of section 16. The listing is text for a reader and not an interface, so no tool reads it back. It writes each instruction with its PC, its code units and its source chain, which is the readable form of the source map, and it ends with the size report: the code units of each function, and the units, words and bytes of each section. Asking for the listing changes no byte of the image, and a build written twice writes the same listing.

The debug section of an image maps every PC to source locations, including the chain of inlined functions: the location of the construct the instruction computes, then each call site at which its function was inlined, outward to the function whose code holds the instruction. The debug section is the source map that tools read, so its layout is a fact of the image specification (`spec/image`), read as untrusted input by every tool that takes it. A production image may leave the section out. The build then keeps it as a separate file indexed by the build ID, and `smlm-inspect` and the log formatter read it from there.

## Three runtime profiles

Diagnostics change timing, so they are separated into builds, and the timing data of a board always comes from the first. A POSIX host's speed figures come from the profile that `smlm` ships in, the trace profile, because that is the speed its users get (sections 16 and 21).

| Profile | Contains |
|---|---|
| Production | Counters only: high-water marks, fault records, restart counts, losses, the health report, the crash record |
| Trace | Production plus the diagnostic recorder, the replay trace, binary logging and import timing |
| Debug | Trace plus per-opcode counts, poisoned region storage, owner labels, root-map checks against a shadow interpreter, and the stress mode that collects at every reservation |

The trace profile adds no work per instruction: no step of the interpreter has code of that profile, which a build check of the step definitions enforces. Its work is one write to the recorder's ring for each intake and each decision, and the two clock readings that time each synchronous import; with a trace sink attached it also copies each trace record once more (section 11, "Costs"), and with none it writes no trace record. A counting test runs one workload in the trace profile and fails when the recorder's writes exceed one per intake and decision or the clock readings two per synchronous import; the build check fails when a step definition gains code of the profile.

Pausing at every step boundary is not a property of a build. It is the single-step option of the engine's configuration (section 11), and every profile has it.

## Logging

`Log` writes a fixed event identifier and typed binary arguments. Formatting happens off the target, from the image's debug section. A full log buffer drops the newest record and counts it, and never blocks. Payload capture is opt-in. `Log` is a diagnostic: a program's own output on a POSIX host goes to its console streams (section 21).

## The recorder and the replay trace

The recorder is a diagnostic ring in trace builds that overwrites its oldest entries. It holds every external occurrence with the fuel count at which it was observed, and the scheduler's decisions. It records lengths and identifiers, and payloads only when capture is on. It shows what led up to a failure. It cannot drive a replay, because it has lost the beginning of the run and most of the data.

A replay trace is the lossless product that section 11 defines: the ordered record of every intake, with its data, and of every decision. Intakes are the inputs of a replay. Decisions are its outputs and are compared. The engine hands each record to the port's trace sink, which writes it to host storage or over a debug link. When the sink has no room, the engine hands it one `overflow` record, for which a sink keeps room, and writes nothing more, so a trace never overwrites. A replay trace holds every byte that the apps received, so a port supplies a sink only where that is acceptable, and no build writes a trace without one. The replay gate of the release uses a replay trace.

A record is a header of sixteen bytes followed by its payload, with no padding. Every field of a header and of a payload is an unsigned integer of fixed width, written little-endian field by field, never as the memory of a C object. The header is one byte of kind, one byte that is zero, two of payload length, four of sequence number, which is the position of the record in the trace from zero, modulo 2³², and eight of the engine's fuel count when the record was written. The payload of a kind is a fixed sequence of fields, each of a stated width, followed for a kind that carries bytes by those bytes, to the length the header gives. Fields are 32 bits wide unless the table says otherwise, and a member of a C structure is written at its declared width, so the period of the configuration is 64 bits. The build asserts that the longest payload, an event record with its queue number, fits the sixteen bits of the length.

| Kind | Role | Payload |
|---|---|---|
| `init` | Input | Format version; cost profile; `tick_hz`; the size of an event record; the members of the configuration in the order of their declaration; the set of arena classes the host supplied; the build identifier |
| `load` | Input | App slot; the image's digest; the policy the app was loaded under, member by member |
| `start` | Input | None |
| `stop_app` | Input | App |
| `result` | Output | The code that a call other than `smlm_run` returned; and each value the call wrote to an output of its caller, or zero where it wrote none. For `load` that is the app identifier, and zero when the code is not `SMLM_OK`. |
| `run` | Input | Fuel; deadline, 64 bits |
| `observe` | Input | The clock reading, 64 bits |
| `admit` | Input | Queue; the number of records newly admitted. One for each queue that has any, after its `observe`, in the order of the queues. |
| `record` | Input | Queue; the bytes of one admitted record. As many records as its `admit` states follow it, in order. |
| `stop` | Input | None. The poll that found the flag set is the one at the fuel count of the header. |
| `return` | Output | Reason; spent; needed; wake, 64 bits |
| `period` | Output | The period entered, 64 bits |
| `round` | Output | The round's first position |
| `verdict` | Output | App; retired, asleep, or without a ready process |
| `dispatch` | Output | Owner; worker; credit |
| `pass` | Output | Worker |
| `turn_end` | Output | Cause: credit, yield or no worker; the credit returned |
| `tranche` | Output | Class; source; account; cost; the subject: the scope, the process, the app or the record that the tranche acts on |
| A process event (below) | Output | One kind for each form of event, with a layout that the gate defining the operation states |
| `overflow` | End | None. The last record of a trace whose storage filled. |

Each instruction family and each interface that adds an intake or a decision adds its kind, among them the return of an import with its results, the host's posts and takes on a route, and whatever an interrupt handler writes that a decision uses (section 14). Steps are not recorded: the fuel counts of the records around them locate them. The sequence number of a record is its position in the trace, and nothing else is called a position. An observation is one intake of several records: its `observe` and the `admit` and `record` records that follow it. A poll that found nothing has no record. The number of a run is the count of `run` records up to it, and the fuel a run had spent at a `stop` is the fuel count of the `stop` less that of its `run`; a reader computes both, and neither is stored. `init` holds the configuration and not the sizes of the arenas. What a load reserves within the three capacities of the configuration is counted in the same bytes on every host; the engine's own structure and tables are not, and a replay sizes its arenas with its own `smlm_required`. The format above is that of a trace that starts when the engine is initialized. A trace that starts at a checkpoint needs a snapshot of the engine that does not depend on addresses, and none is defined.

**Reading a trace.** A trace is untrusted input. A reader holds one record at a time and checks it before it uses it. It refuses, with the sequence number of the record: a kind it does not know, or a format version it does not support; a length that is not the kind's; a sequence number that does not follow the one before; a record after `overflow`; an input record of a kind the engine did not ask for at that point; an `admit` that is not followed by the records it states; an identifier or a count outside the configuration that `init` states; a trace that ends inside a record; and one that ends inside a call, after a `run` with no `return` or a host call with no `result`, unless its last record is `overflow`. The trace sets none of the reader's limits. The tool that reads has limits of its own, with defaults and an option for each: the bytes and the records of a trace, the length of a line of the text form, the memory that the configuration of `init` requires, and the total fuel of the `run` records. It checks each count and each sum, with checked arithmetic, before it allocates or runs anything for it, and it refuses a trace that exceeds one. A reading ends in one of three ways, and the tool reports which: **complete**, when the trace ends after a `return` or a `result`; **partial**, when it ends with `overflow`, and the comparison then covers the calls that are whole; or refused. A refusal carries numbers only, and bytes of a trace reach a terminal or a report through the escaping funnel alone. The binary reader and the reader of the text form each have a fuzz target, and a decoder written independently of the engine's writer checks the bytes.

**Replaying.** `smlm`, in logical time on a POSIX host (section 21), makes the host calls of the trace in order, with their recorded arguments, on an engine of the same sources and cost profile, built for any target, with the configuration, images and policies that the trace names; on a host the recorded policies bind no grant to anything real, because a trace is untrusted input and confers no authority (section 21). Its port answers each observation from the `observe`, `admit` and `record` records that follow it: inside `port.now` it posts the recorded records through `smlm_post_isr`, which always finds room, because every record that the recorded run consumed before this observation has been released in the replay too. It requests the stop of a `stop` record from inside `port.poll`, when the fuel that the run has spent is the fuel the record names. A replay loses no record, so its health report counts no losses; those of the recorded run are in that run's own reports. The trace that the replay writes is compared with the original record for record, with nothing skipped and every run given its recorded grant, and the first difference is the divergence. The build identifier of `init` names the native build that wrote each trace, so it is the one field that the comparison leaves out, and the replay reports both. A **schedule** is the input records of a trace, written by hand or taken from a run. In one written by hand every occurrence falls between two runs, and the clock is constant inside a run. `smlm`'s text form of a schedule and of a trace carries the same fields, one record a line.

**Process events and the evaluator.** A process event is an action of a process that takes something from outside it or gives something to it: its start with its argument, its end with its result or fault, and each operation that has such an effect, among them a send, a receive, a spawn, an import call and a log record. A trace carries each as a record of the kind for its form, with the identity of the process and its count of events so far. The projection of a trace is its sequence of process events, in order. Preemption, turns, rounds, collections and fuel are not in it; processes share nothing, so where a process was paused between two of its events cannot change either. The reference evaluator has no fuel and is compared with the VM on the projection and on nothing else. It performs the events in the trace's order. What the outside supplied is an input taken from the trace: resource outcomes such as `Full` and `NoSlot`, clock readings, the results of imports, and an end imposed from outside such as `LoanExpired` or a resource fault, after which the process is compared as a prefix. What the process produced is compared in full: which process acts, the kind of event, every argument it passes, the destination and the parameters of the operation included, the bytes it sends, and its result or language fault.

The projection checks what a program computes, given the outcomes it was handed. It does not check those outcomes: an engine that wrongly answers `Full` hands the same answer to the evaluator, and replaying the same engine repeats it. Each supplied outcome has an oracle of its own, which the gate that defines the outcome names: the scheduler model and `spec/sched` for the scheduling decisions, `spec/mailbox` for the outcomes of a mailbox, and `spec/ownership` with the ownership model for those of requests and loans. Replaying a trace on the engine checks one more thing, that the engine is deterministic.

## Snapshot and crash record

When a target stops responding, a hardware debugger sees a C interpreter, while the state that matters is in VM frames, mailboxes and request tables. `smlm_snapshot` writes a bounded, self-describing snapshot of that state:

- firmware and image build identifiers and the cost profile;
- for each process: state, stop reason, last operation, PC, the chain of frames as function and PC, and high-water marks of heap, scratch and stack;
- for each mailbox: item count, bytes used and pending registrations;
- outstanding requests, transfer records and their states, open scopes and the blocks they hold;
- collector phase and progress;
- the most recent fault records and the health report.

A snapshot is cooperative. The engine thread writes it, on a fault that stops an app and on request, at a moment when its own state is consistent. If the buffer is too small, the sections are written in the order above and the snapshot says where it was cut.

A watchdog reset is a different case, because an engine that has stopped responding cannot be asked for anything. For it the engine keeps a small **crash record** current while it runs: the build identifiers, and for the running process its app, its generation, its last committed PC and its current operation, with the last fault records. The record is updated at turn boundaries and before each native crossing. It is written with a sequence number and a checksum, so a half-written record is recognized, and it can live in memory that survives a reset. The port adds the reset cause and, where it can, the native registers. Payloads are never included unless capture is on.

`smlm-inspect` decodes a snapshot, a crash record or a raw dump of the arenas against the debug files of the build named in the record, and prints processes, source-level call stacks, mailboxes and ownership. It checks every offset before it follows it, and reports what is missing or damaged instead of failing. A GDB script gives the same view of a live target.

Breakpoints and single-stepping at the VM level are later work. Pausing one process in a debugger does not stop a DMA controller, so that feature needs its own policy for loans and deadlines.

