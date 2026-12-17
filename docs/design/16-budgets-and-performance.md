# 16 Budgets and performance

## RAM

**This is a design envelope, not measured consumption.** Four resident apps run in a 128 KiB runtime arena. The host reserves this RAM separately from firmware globals, kernel objects, native stacks and vendor drivers. A configuration is rejected if measured structure sizes exceed any line.

| Per process | Bytes | Constraint |
|---|---:|---|
| Heap pair | 8,192 | Two spaces of 4,096 bytes, 4,092 usable per active space after the offset-zero reservation |
| Frame stack | 1,536 | Including frame records |
| Scratch | 1,024 | Including a sentinel, 1,020 usable |
| Mailbox ring | 512 | Encoded messages, each padded to four bytes and with 12 bytes of framing. 16 bytes are set aside for the markers of the four registrations. |
| Registrations | 384 | Four × 96: 32 bytes of state, which hold the time of the firing and a timer's deadline and period, plus an encoded message of at most 64 bytes |
| Process control | 448 | Sixteen region marks, the pending operation, turn and wait state, high-water marks |
| **Process total** | **12,096** | |

| Per app | Bytes | Constraint |
|---|---:|---|
| Two processes | 24,192 | Two × 12,096 |
| App control | 1,536 | Handles, routes, process table, fuel accounts |
| Request metadata | 512 | Two × 256 |
| Alignment and guard reserve | 384 | Instrument the actual unused tail |
| **Total** | **26,624** | **26 KiB per app** |

Four apps take 104 KiB. Engine tables, transfer records and the event doorbells take 8 KiB, pools 8 KiB, and diagnostics plus bounded loader scratch 8 KiB, for 128 KiB in total. That total is the sum over the arenas of section 14. A process block is in the arena of its class. Pool blocks and transfer records are in `dma`. Everything else, including app control, request metadata, pool metadata, doorbells, diagnostics and loader scratch, is in `normal`. The example pool is 16 × 256 bytes plus 4 × 768 bytes plus 1,024 bytes of metadata. A 518-byte maximum telemetry frame needs the larger pool class. It does not fit in a message, so the parser sends a summary.

The ledger above is an illustration. The real one is intended to be computed: `spec/budget` is to derive every line from the manifests, the board description and the structure sizes reported by the C build, and to reject a configuration in which any table lacks an explicit maximum or any arena is overcommitted. Today `spec/budget` is a draft on stand-in structure sizes (section 18). The control lines of the illustration stand in for structure sizes that do not exist yet, so those lines, the totals that include them and the checks made against them are illustrative until measured sizes exist. App control is a base plus one entry per handle and per process. Request metadata is one record per `pending_io` slot. The restart history is one time for each allowed restart, at most 16, of each process of a class that restarts, in the engine tables. The guard reserve and the number of region marks are engine configuration. A required app that does not fit is an error. An optional app that does not fit is reported and left out. Native stacks are outside the arenas and are reported from the board's high-water marks. The four apps of this illustration are not the four demo apps of section 1; the demo's own configuration becomes the reference budget case once its drivers exist. The advances of block fuel charging (section 9) are a line computed for each image from its code size: one entry per code unit, a byte while `POLL` is below 256, in `fast` when the host supplies that arena and in `normal` otherwise. The illustration states no code sizes and so shows no such line; four images of 8 KiB of code each would add 16 KiB to it. Two more lines come from section 6 and are not in the tables above. Every process holds start maps of one bit per word of each heap space and of the scratch, 288 bytes for the process above and 2,304 bytes for the eight processes, with which the four apps exceed the 128 KiB envelope by 2.25 KiB. Every image holds the start map of its constant section, one bit per word, 2 KiB for a section of 64 KiB, beside its advances. Admission's working memory, two bits per code unit while an image loads, is part of the loader scratch. The reference budget case is computed with all of them. The loader checks an image against its catalog entry before it reserves anything, so no image reserves more for its advances than its line, and the format's limit of 2²⁴ code units never sizes a reservation.

Sensitivity: an 8 KiB heap pair cannot keep 4.5 KiB alive. If 3 KiB survives a collection, 1,020 usable bytes remain for the next burst. Budgets of separate processes do not pool: free heap in one process cannot serve another, and one more slot in a spawned class reserves that class's whole block. An app that runs as a single process with a 16 KiB heap pair uses 22,656 bytes of the same envelope, 22.1 KiB, a little less than the sum of the lines because app control loses one process entry.

## Flash

Target: at most 64 KiB for the scalar production engine, excluding images, BSP, external libraries and debug tools. Map totals are published separately for each. Nothing is claimed to fit until it is linked. The engine's figure includes the floating-point steps, the runtime's conversions between floats and 64-bit integers, and, for a core with no hardware for a float format, the helper routines or the runtime's own routines that compute it, which the size report shows on a line of their own. The reference kernels of the bulk family and a port's overrides of them (section 22) are each on a line of their own too.

Bytecode saves flash when the application text it replaces exceeds the interpreter and metadata overhead. Illustration only: if the runtime adds 24 KiB and bytecode is 0.4 times the size of the equivalent native code, the break-even point is 40 KiB of native application text.

Top-level values are computed at build time and kept as constant data in the image, read in place (section 8). Their values cost flash, and no copy in RAM and no fuel of a process; what makes reading them in place safe costs RAM and load time: the section's start map, 1/32 of its size, and admission's walk of the section at every load (section 6). The size report lists them binding by binding.

## Planning report

A small source change can turn a latent sizing problem into an intermittent restart, and a new app can disturb the timing of the rest. `smlmc plan` exists so that the first is found at build time and the second in a workload test. It reads the manifests of a firmware build, the board description and, when available, measurements from a run. Its output is machine-readable, and a build can be compared with an accepted one against thresholds.

The memory part reports, per process, app and memory class: the reservation and its placement; the largest single allocation by type and the largest object each heap space can hold; frame cost per call chain, and the sites where recursion makes the stack depth unknown; the maximum of each region and any accumulation warning; the largest message each mailbox can encode and decode; datatypes whose representation changed between flat and boxed; metadata and alignment overhead; observed high-water marks against the configured sizes; and the difference from the previous build. Each line says whether it is measured from the C build, generated from the configuration, or outside the arenas.

The workload part reports measurements. It is not an analysis. From a recorded run it gives, for each event source, the rate seen, the fuel and the time its handling took, the collections it caused and the headroom of its app under its cap, with fuel and time side by side. It says which figures were measured and which are assumptions that the developer supplied. It also makes the checks that need no measurement: a cap below the cost of one declared event, and service budgets and caps that together exceed the host's window. Computing a sustainable rate from source is not attempted, because a handler can loop, allocate and send. That is later work and depends on `@bounded`.

## Optimization order

1. **Remove work at compile time.** Prune unreachable modules and imports, flatten short-lived tuples, specialize loops and closures, fold pure constants into flash. An explicit `at r` or `…In` allocation is excluded from constant folding and lifting, so it is never removed (section 5). Never precompute time, random values, grants or hardware state.
2. **Reduce allocation.** Keep views as owner plus scalars, return small products in slots, use loop-local regions, keep match cursors unboxed, preallocate buffers. Measure peak region retention as well as allocation speed.
3. **Reduce fetch and dispatch.** Each platform builds the dispatch strategy that measures fastest there, of the three that the interpreter offers (section 9), and profile-guided case placement is tried within it. Keep the stored encoding portable and free of host addresses. Track text growth and data wait time.
4. **Amortize fuel checks.** Block fuel charging (section 9) pays for a straight run of steps with one comparison and gives every answer that per-step charging gives, so it changes no price; the cost floor is measured with it on and off, so one cost profile covers both. A fused step must have the same logical costs, interruption states and fault locations as its expansion, or it needs a new cost profile.
5. **Accelerate persistent bottlenecks only (later).** Compare a dedicated instruction, a bounded C import and native code from a back end of the typed SSA program (section 20) for the top kernels. Overflow, aliasing, quota and collection semantics are preserved.

Builds are compared at `-Os`, `-O2` and `-O3`, with and without LTO, with function and data sections and dead-section elimination. The generated assembly of each offered dispatch strategy is inspected for spills and for unexpected division, FP or libc helpers. The floating-point steps are inspected for a fused multiply-add, for a helper call where the core has the instruction, and on 32-bit x86 for x87 arithmetic, which section 9 excludes, and for accesses to the floating-point control state, each of which must be one that section 14 allows. Fast-math is not used. Build flags and linker scripts are recorded with every result.

## Benchmark protocol

Equivalent C and SMLMicro workloads use identical input bytes, overflow semantics, driver boundaries and output checksums. Baselines are the reference evaluator, scalar C, and the same C compiled to WebAssembly and run on the same board by the wasm3 interpreter [V6] and by WAMR's classic and fast interpreters [V7]. WAMR's ahead-of-time mode is reported beside them as the measure of what native code would give (section 20), not as a target. A wasm result records the compiler and its flags, each engine's revision and build options, and the memory that the module and the engine run from. Lua, MicroPython or AtomVM are added only for workloads whose semantics and I/O path can be matched. Cold boot, steady state and contention are reported separately. Every result names the dispatch strategy it ran under, and a platform's default strategy is chosen from these workloads run under each strategy it offers (section 9). The C version of a floating-point workload is built as the runtime is, without contraction or fast-math (section 9), and where a NaN's pattern can reach its output it makes that NaN canonical as section 9 does, which no compiler flag gives and a C compiler's constant folding does not keep; so where the workload uses only the operations of section 9 its output, the evaluator's and the compiled program's agree bit for bit.

| Workload | Vary | Record |
|---|---|---|
| Numeric loop, indirect map, tag dispatch | Dispatch strategy, tail recursion, slot packing | Cycles per iteration, fetches, text size, frame peak |
| Telemetry, invalid prefixes, CRC | 0, 3, 64 and 512 bytes, bit offsets 0…7, fragmentation | Cycles per byte, fixed overhead, bytes copied, allocations |
| List and tree churn, retained graph | Heap survival 10%, 50%, 75%, regions on and off | Total collection work, longest slice, allocation failures, peak live bytes |
| Four apps including an allocator and a busy loop | Weights, quotas, collection, stop and restart, timer bursts | Fuel by owner, CPU time, event-to-handler p50, p99 and max, missed deadlines |
| Bulk movement and CRC | Scalar, native import size | Cache effects, longest atomic duration |
| Bulk kernels: a Q15 dot product of 256 elements, an `f32` FIR of 32 taps over 256 samples, a four-stage biquad, an `i16` to `f32` conversion from a loaned view | Kernels off (the body compiled), the reference kernel, the M55 override | Cycles per element, fuel, worst chunk cycles against the price, interrupt latency with an override running |

Measurements use the core's cycle counter and supported event counters, on the M55 those of its PMU [H8], cross-checked with a timer or a GPIO pulse. Probe overhead is measured and subtracted, counter wrap is handled, and interrupt-inclusive and controlled runs are reported separately. Three latencies are reported for every driver: interrupt to handler entry, handler entry to the doorbell, and doorbell to the first instruction of the handling process. Energy is reported as idle power with the engine quiescent, the cost of one periodic wake, and energy per processed frame. Tail claims need at least 30 independent batches and 100,000 latency observations. Raw samples and extremes are published, not only means; they are kept in the records repository, separate from the source tree, and cited by path and commit.

## Host performance

POSIX hosts are a release target (section 21), and the host test suites run there every day, so speed on a host is a goal in its own right and not a by-product of the board's. Each supported host platform, an operating system on an architecture, is measured with the same `bench/` workloads and protocol as the board, against the same baselines built for that host: scalar C, and the C compiled to WebAssembly and run by wasm3 and by WAMR's interpreters, with WAMR's ahead-of-time mode beside them. A host result states the operating system, the processor model, the compiler and its flags, the dispatch strategy and the revisions of the baselines. It is taken with the host's clock and, where the operating system offers them, its cycle and event counters, with `smlm` as it ships, in the trace profile (sections 17 and 21), and it is kept in the records repository like a board result.

A host number is never a stand-in for a board number. The cost floor, R, `POLL`, the stop bound and the speed target below rest on the E8 alone, and no host result is quoted as evidence for them. A change made for speed, such as a dispatch default, a placement or a helper, is measured on the board and on each host platform, and when it slows one to speed the other its record states both numbers, before and after; neither is traded away without them.

## Benchmark set

Goal 6 is judged on programs that other language implementations also run, so that a result says how SMLMicro compares with them and not only with itself. The benchmark set is standard benchmarks plus the workloads of the protocol table above. [`bench/README.md`](../../bench/README.md) is the one list: each program's source, pinned revision, license, the features it needs, its status and the origin of its C version.

A program belongs to the set when it is:

- **standard**: from a published suite that several language implementations run, Are We Fast Yet [P1], Octane [P2], the SML/NJ suite [P3], MLton's programs [P4] or the Benchmarks Game [P5]. A program of our own enters only for a property that no suite measures;
- **needed**: it measures dispatch, calls, allocation and collection, pattern matching, closures, byte and bit work or message passing in a way no other member already does;
- **expressible**: the 0.1 language runs it, now or after a named feature, in a port that keeps its algorithm;
- **comparable**: a C version exists or can be written faithfully under the suite's rules, and it builds for WebAssembly: one thread, no exceptions, memory from `malloc` and `free` only;
- **small enough**: at some problem size it fits an E8 app's reservation and still does the benchmark's work, and it runs on hosts;
- **licensed**: its source's license permits a derived port in this repository.

The set has five tiers, each for what the others do not measure:

1. **Are We Fast Yet**, the cross-language core. The suite fixes one program shape for every language, objects with fields, polymorphic calls, closures, fixed arrays and strings, so a result compares across implementations [P1].
2. **Allocation and collection**: binary-trees and Splay. A long-lived structure beside short-lived churn, and a large tree changed in place, are retention patterns that load the collector and expose its longest step.
3. **ML style**: programs from the SML/NJ and MLton suites, built on datatypes, pattern matching, higher-order functions and closures, the constructs SMLMicro is built around and that the object core of tier 1 leaves out.
4. **Application workloads**: larger programs from Octane, and a user-interface workload of our own, because no suite measures a microcontroller user interface written in the language under test.
5. **SMLMicro workloads**: the protocol table's workloads, processes and messages, and wire formats, which no outside suite measures.

A member waits for the language feature it needs: floating point, bit syntax, or processes. It is never replaced by a variant that avoids the feature. Every floating-point member of the set is double precision.

The SMLMicro program and the C version are ports of one source program: the same algorithm, the same shape of data, the same input bytes and the same check, under the suite's own porting rules. For tier 1 those are Are We Fast Yet's core-language rules and the memory rules of its C++ port; for binary-trees, the Benchmarks Game's rule of one allocation per node. The equivalence rule of the benchmark protocol applies. Each port uses its own language's idiomatic form of an abstraction, as Are We Fast Yet asks: a polymorphic method is a datatype and a match in SMLMicro and a function table in C. Where the 0.1 language lacks a construct the source uses (exceptions, reference identity, polymorphic equality), the port uses the replacement the language gives (a `result`, an integer id, a written-out equality), and the C version does the same work. A C version from the suite is used when it follows the same algorithm and builds for WebAssembly; otherwise one is written. On the E8 a member runs at a problem size that fits its app; the suite's check value at that size is checked where the suite has one, and otherwise the reference evaluator, the compiled program and the C version must agree on the output checksum.

The set runs on the E8 and on hosts, because host performance matters in its own right. On both, the baselines are those of the benchmark protocol: native C, wasm3 and WAMR's interpreters, with WAMR's ahead-of-time mode as the reference. On hosts the suites' own ports, such as Are We Fast Yet's Lua port and the SML programs under MLton and SML/NJ, may be reported as context, never as targets. Host and board numbers are not compared with each other. Every member that the release's language runs is in the release's measurement report, and a member that loses to a baseline is reported with the leg that loses, as for the speed target below. A run that faults or fails its check is reported as failed and gives no time.

## Release gates and targets

Release 0.1 must pass: byte-for-byte differential tests; constant frame use over a million tail calls; zero heap allocation on the designated receive path; no leaked grant or block after repeated restarts; bounded metadata; correct accounting under every interruption point; every formal specification of section 18 passing, with the implementation tests derived from it; the reference driver run of section 13 on the board; a watchdog recovery driven by the health interface; a crash record decoded off the target after a forced fault; and, on each release host platform, the checks of section 21, from the release archive installed on a clean machine. No time target binds a host.

Initial performance targets, to be tested: at most 10 µs of uninterrupted engine work, and under 1 ms p99 from input to handler under the four-app load. The worst case is recorded too. If a target is missed, chunk sizes are reduced or work moves to native drivers.

Speed target, to be tested: each workload of the benchmark protocol runs in fewer cycles on the E8, with the interpreter under the E8's default dispatch strategy and the optimizing compiler of 0.1, than its C compiled to WebAssembly and run by wasm3 and by WAMR's interpreters. It is measured first at B1, on the hand-assembled programs that the bring-up slice can express, and at every later board checkpoint on compiled ones. A workload that misses is reported with the leg that loses, such as dispatch, fuel, slot traffic, calls or memory, and that leg is what changes (section 20). Chunk sizes are frozen family by family, after each family's first board measurement, and the whole profile is frozen at release. A percentile is never presented as a deadline guarantee.

## Converting work into service bounds

At an illustrative 200 MHz, 10 µs is 2,000 cycles. The time from a stop request to the return of `smlm_run` has three parts that the engine controls (section 11), counted from the moment the request becomes visible to the engine's polls. Before that comes the port's publication delay: zero for an interrupt handler on the engine's core, and for a requester on another core or thread a figure that the port states and the board measures, which the planning report adds to the bound as P. The engine spends at most `POLL` fuel before its next poll, and the cost floor makes a unit of fuel worth at most R cycles. Between two polls it also does one stretch of work that is not charged, and B is the worst case of that stretch. After the poll that finds the flag, the return path disarms the alarm, clears the flag and computes the wake time, and E is its worst case. The path from the entry of `smlm_run` to its first poll, an observation and a `settle`, is within B. The bound is P + `POLL` × R + B + E for every mix of units, and the check is one inequality per instruction and per tranche.

B and E depend on the configuration and on nothing else, and each part of them has a stated maximum.

| Uncharged work | How often between two polls | What bounds it |
|---|---|---|
| Writing back and reloading the interpreter's state | Once | A constant |
| `settle` and `dispatch`: the search for an owner's first ready worker | Once each | The process slots of the app that has the most, or the number of sources |
| The end of a turn and the verdict on one app | Once | A constant |
| An observation: one `port.now`, the allowances at a period boundary, the published index of each queue | Once, and only after a unit | The apps and the queues |
| A dispatch: the first eligible app, and the start of a round | Once | The apps |
| The asking of a cost | Twice | A constant: a call with a quantum of zero |
| The end of a call that runs out of fuel: the check that finds no fuel for the next step or run, and the pricing of the pending step (section 9) | Once | A constant |
| `arm`: the first scope deadline, and the port's `alarm` | Once | A constant |
| The return: `alarm`, the exchange, the wake time | Once in a run, in E | The apps and the sources, each source answering from the head of its order |

So B is a constant plus a measured figure for each app, for each queue and for each worker slot of the largest owner, and E a constant plus a figure for each app and each source. The planning report evaluates both for the board's configuration, states the bound, and reports a configuration for which it exceeds the target; the stop bound of that configuration is then the figure reported and not the target. Nothing in them grows with what is due at one moment or with what a process owns: that work is done in units, which are charged. The figures are those of the production profile. A trace build also hands the sink every record that an observation admits, at most the capacity of every ring, and no stop target is stated for it (section 17). With P = 0, `POLL` = 32, R = 56, B = 150 and E = 50, the bound is 1,992 cycles. These four figures are hypotheses, and at R = 56 a path of 900 cycles would cost 17, above `MAXSTEP`, and so is split. A path that is one operation can raise R instead, and that lowers the largest `POLL` (section 11): at the same B and E, a step of 1,024 cycles priced 16 needs R = 64 and leaves `POLL` at most 28, and one of 1,800 cycles needs R = 113 and leaves at most 15, below `MAXSTEP`, so no profile meets the 2,000-cycle target with it, and the bound reported is the larger one unless the step gets faster. The board measures the worst cycles of every instruction and tranche, with block fuel charging on and off and under each dispatch strategy the board offers (section 9), a chunk of bulk work at its worst bit alignment and a floating-point step at its worst operands among them, of B and E and of the port's functions, with cold flash and under DMA contention, and R and `POLL` are fixed from them; the measurement is repeated after each expensive instruction family. The bound is as good as those measurements. It holds for every mix of units by construction, and it rests on a measured maximum for each unit, not on a proof of worst-case execution time.

Measure the longest interval between stop-flag polls in each optimized build as well, as a check on the bound. A deadline can be overrun by the time its request takes to become visible, P, the work up to the first poll that reads it, and host scheduling and interrupt delays. App response is a separate measurement: an event can wait through other apps' turns, blocked I/O and the receiving app's own collection. A rough bound sums the longest turns ahead of it, the owner's remaining collection work across rounds, the event queue drain and any CPU-window throttling. Without bounded arrivals and bounded native handlers, no finite worst response is stated.

Two apps with equal fuel can consume unequal wall time. The remedies are to recalibrate helper costs, split variable work and enforce the CPU window. Changing every opcode weight does not shorten one indivisible native call.

