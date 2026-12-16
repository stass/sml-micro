# Embedded ML for Cortex-M55

## 01 Architecture in brief

**A statically typed language, a small bytecode machine and a host-managed runtime for several independent applications.**

Design specification · Draft 0.1 · 15 December 2026  
First target · Arm Cortex-M55 · Bare metal, Zephyr and FreeRTOS

### Design decision

Compile on a workstation. Keep type inference, module elaboration, pattern compilation, region analysis and full bytecode verification there. Run immutable bytecode directly from addressable storage on the device. Share one C11 interpreter across applications. Each application owns a fixed memory budget, its own collector and a share of execution time.

Make short-lived data cheap and predictable. A packet handler should be able to match a borrowed frame, update a counter and construct a reply without allocating a single object on the collected heap. The compiler must explain why that holds, or point to the allocation that prevents it.

### The first demonstration

On one M55, run a sensor parser and a reporting app next to a third app that loops, allocates and spawns work. A fourth app timestamps a periodic wakeup and reports jitter. Keep the sensor stream moving while the third app exhausts fuel, collects and eventually restarts. Show a trace of dispatches, measured worst service gap, peak memory by owner and the bytes actually copied.

### Status and scope

This document proposes an implementation. The syntax, instruction encoding and budgets are design choices. The companion Python model checks selected contracts. No firmware, hardware measurements, real-time certification or secure execution of arbitrary native code is claimed. The source notation and image identifier are provisional.

## 02 How to read this design

**Build the resource model before the language grows.** The same operation can use stack, region storage, pool blocks, a kernel request slot and CPU time. Each resource needs an owner, an admission test and a release path.

| Sections | Topic | Start here |
|---|---|---|
| 01–03 | Architecture | [Architecture in brief](#01-architecture-in-brief) |
| 04–06 | Language | [Language core and compatibility](#04-language-core-and-compatibility) |
| 07–10 | Memory management | [Regions as a language feature](#07-regions-as-a-language-feature) |
| 11–14 | Binary protocols | [Bit syntax and wire semantics](#11-bit-syntax-and-wire-semantics) |
| 15–19 | Compiler and VM | [Host compiler and development loop](#15-host-compiler-and-development-loop) |
| 20–24 | Scheduling and hosts | [Fuel, preemption and engine semantics](#20-fuel-preemption-and-engine-semantics) |
| 25–29 | Cortex-M55 and performance | [M55 implementation and memory placement](#25-m55-implementation-and-memory-placement) |
| 30–33 | Verification and rollout | [Verification and conformance plan](#30-verification-and-conformance-plan) |
| 34–35 | Code and licensing | [Source map · compiler and runtime](#34-source-map--compiler-and-runtime) |
| 36–40 | Research and references | [Reading guide · language and execution](#36-reading-guide--language-and-execution) |

### What is fixed for the first implementation

- **P0** is the executable reference slice. It proves packet semantics, region scope and dispatch fairness using compiler-produced images. The companion checks a smaller subset of P0.
- **P1** is the intended first usable system. It adds closures, app-local collection, async I/O, a full source checker for the specified subset and the three host adapters.
- **P2** denotes optional experiments. AOT, richer region inference, untrusted bytecode verification and hardware isolation must earn their complexity through separate tests.

In normative sections **must** describes a conformance requirement. **Target** and **hypothesis** denote quantities to measure. All sizes use binary KiB and MiB. A VM word or slot is 32 bits, a code unit is 16 bits. Unless explicitly marked SML or C, language listings use proposed syntax. Code labeled as lowering or pseudocode describes compiler actions.

## 03 Execution model and trust boundary

### One engine, three units of control

| Unit | Owns | Lifetime |
|---|---|---|
| Runtime | Ready lists, clock, driver adapters, event queues, immutable image registry, global buffer pool | Host boot to shutdown |
| App | Image instance, private globals, heap pair, grants, mailbox, fiber slots, fuel and resource accounts | Admission to completed teardown |
| Fiber | PC, typed frame stack, region stack, wait state, one in-progress operation | Spawn to return, fault or cancellation |

Only one thread mutates an engine. Interrupts and other cores post bounded records. No ML runs in interrupt context. Within one app fibers share state and may interleave at any instruction boundary. Serialize mutation through a mailbox owner or a short intrinsic. A source expression is not atomic. A loaded app has one independent resource account no matter how many fibers it creates.

### Target and startup

Use little-endian Thumb code on one Cortex-M55, with optional FPU, MVE, TCM, caches and performance counters discovered from the board configuration. Start on QEMU `mps3-an547` for architectural checks and an Alif E7 M55-HP class target for measurements. No board-specific feature is required by the bytecode ISA. See [H1](https://documentation-service.arm.com/static/601287a94ccc190e5e6809e1) [H2](https://www.qemu.org/docs/master/system/arm/mps2.html) [H3](https://alifsemi.com/download/ADTS0005).

At boot the host supplies a static aligned arena, board services and an app catalog. Check image bounds and compatibility, intersect requested imports with policy, reserve every fixed allocation, copy writable initializers and enqueue a budgeted entry fiber. Roll back admission on any failure. Share code and constants only when byte-identical and read-only. Never share globals by accident.

### Trust model

P1 accepts images produced by the trusted compiler and verifier, linked into trusted firmware or authenticated by the platform. A signature establishes provenance. It cannot fix a compiler bug. The VM, host C, board support package and drivers are trusted. Separate app arenas contain ordinary exhaustion and language faults. A native memory error can cross all of them. Applications have no instruction for raw addresses, arbitrary C calls or self-modifying bytecode. Do not admit hostile downloads until the independent checker and isolation work in section 30 pass review.

## 04 Language core and compatibility

**Use the Standard ML core as a starting point.** Preserve ordinary SML syntax where practical. Differences below are deliberate. This is a dialect with a small Basis, not a promise that arbitrary SML ’97 projects compile unchanged. See [L1](https://smlfamily.github.io/sml97-defn.pdf).

~~~sml
signature COUNTER =
sig
  type t
  val create : unit -> t
  val record : t -> u32 -> unit
  val value  : t -> u32
end

structure Counter :> COUNTER =
struct
  type t = u32 ref
  fun create () = ref 0w0
  fun record c n = c := U32.addWrap (!c, n)
  fun value c = !c
end
~~~

### Static and dynamic rules

- Call by value, left-to-right evaluation of operands and fields. Use Hindley–Milner inference with the SML value restriction, monomorphic recursion inside a mutually recursive group and ordinary let polymorphism. Require explicit type information where numeric overloads remain ambiguous.
- Support algebraic datatypes, tuples, closed records, lists, pattern matching, functions, ref cells, mutable arrays and fixed byte buffers. Evaluate each match subject once. First successful clause wins. Pure guards may read previously bound scalars. Report redundant clauses. Make non-exhaustive cases build errors in firmware mode.
- P1 adds signatures, structures, opaque sealing, first-order functors and abstract types. Elaborate modules statically. Preserve fresh type identity at generative applications even when machine code is merged. Phantom parameters distinguish input/output pins. Hide constructors of grants, buffers and borrowed views.
- Runtime failure uses explicit `option` and `('ok,'err) result` with `Ok` and `Err`. Omit user exceptions, first-class continuations, GADTs, dynamic field lookup, reflection, finalizers and implicit lazy evaluation in v0.1. Fatal faults bypass user code and unwind through the host.
- Use explicit named operations for deep equality and ordering on variable-sized data. Built-in `=` is restricted to scalar equality types and nullary enums. This prevents an apparently constant operation from hiding an unbounded traversal. General structural comparisons are library routines with fuel checks.

## 05 Numbers, storage and device APIs

### Numeric contract

| Source type | Representation and operations |
|---|---|
| `int`, `i32` | Same signed 32-bit type. Checked addition, subtraction, multiplication and negation. Overflow traps to the app boundary. |
| `u8 u16 u32`, `i8 i16` | One canonical zero- or sign-extended slot. Packed in specialized arrays. No implicit mixed-width arithmetic. Unsigned arithmetic is modular. Checked and saturating variants are named. |
| `word`, `byte` | Aliases of `u32` and `u8`. Decimal integer literals default to `int`, `0w` literals to `word`. Expected type may narrow a fitting literal. |
| `u64 i64` | Two consecutive slots, low word first. Required for host timestamps. General arithmetic can use helper routines charged separately. |
| `f32` | Optional IEEE binary32 profile, round to nearest even, no implicit contraction. Declare denormal behavior in image features. Scalar FP may be emulated under a different cost profile. |
| `bool unit` | Canonical 0/1 and 0. Never interpret as references. |

Use truncated-toward-zero `quot` and `rem`, floor-based `div` and `mod`. Define zero divisor and signed minimum divided by −1 as arithmetic faults for checked quotient operations. Reject negative shifts and counts ≥ width. Implement wrapping with unsigned C operations. Check before signed overflow, invalid shifts or pointer formation. Checked narrowing returns `option`. Explicit `truncate` keeps low bits.

### Embedded Basis

Provide `Array`, `Vector`, `Bytes`, `Bits`, `Buffer`, `Ring`, `Fixed.Q15`, `CRC`, `Time`, `Timer`, `Task`, `Channel`, `Log` and typed board modules. Text is immutable validated UTF-8. Byte strings are separate. Indexing bytes never invokes Unicode processing. Full formatting, Unicode tables and floating point link only on demand.

Use distinct abstract types for elapsed durations and absolute monotonic instants. Expose `sleepUntil` and a periodic timer with an explicit missed-tick policy. Default to coalescing and report the missed count. Advance from the scheduled deadline to avoid drift. Return `Busy`, `Timeout`, `TooLarge` or `Denied` for expected resource failures.

## 06 Effects, hardware access and bounded work

### Check properties after lowering

Infer a conservative summary per function and closure. Track heap allocation, region writes by lifetime, pool acquisition, state mutation, blocking, spawn, retention of arguments, hardware effects and unknown native cost. Join over all possible callees until stable. Export summaries with interfaces. Missing summaries mean the worst case. Recheck the final IR after boxing, closure conversion and instrumentation.

~~~sml
@noalloc @nosuspend @bounded(48)
fun filter (sample : u16, previous : u16) : u16 =
  U16.fromAverage4 (sample, previous, previous, previous)
~~~

`fromAverage4` widens to u32 before summing, then divides by four. The bound is a requested proof obligation in fuel units for the selected profile.

| Annotation | Compiler obligation |
|---|---|
| `@noheap` | No collected allocation, including hidden captures and temporary boxes. Regions permitted. |
| `@noalloc` | Also no region allocation, pool acquisition, dynamic fiber creation or implicit copies to new storage. Fixed frame use is reported separately. |
| `@nosuspend` | No semantic wait or voluntary yield. Scheduler preemption remains possible. |
| `@bounded(n)` | Prove a maximum fuel cost including callees. Require known loop limits and a finite call graph or a checked recursion bound. Reject inconclusive proofs. |

Give an error path such as `rx → decode → List.map → cons allocates`. A fuel limit is a work bound under declared primitive contracts, never a proof of cycles or IRQ latency. See [T3](https://drops.dagstuhl.de/storage/01oasics/oasics-vol072-wcet2019/OASIcs.WCET.2019.5/OASIcs.WCET.2019.5.pdf) [T4](https://www.cs.cmu.edu/~janh/papers/HoffmannW15.pdf).

### Packed layouts and MMIO

Generate read/write accessors for wire records from explicit offsets, widths and endianness. Avoid C bitfields, native struct padding and unaligned pointer casts. For device registers, a privileged board description declares a resource ID, allowed offsets, access width, read/write masks and side effects. Generate typed imports with single volatile operations and board-specified barriers. Reject implicit read-modify-write on write-one-to-clear or read-sensitive registers. No user-supplied integer becomes an address. Keep time-critical ISRs and bus arbitration in native drivers. A future `@native` request selects an audited build-time backend, never arbitrary code in the image.

## 07 Regions as a language feature

**A region is a bounded scope with one reclamation point.** A fiber receives a private contiguous scratch reservation. Entering a region pushes a saved offset and a checked ceiling. Exiting restores the offset. Only objects with no surviving aliases may die there. See [M1](https://www.cs.cmu.edu/afs/cs/academic/class/15745-s06/web/handouts/tofte-popl94.pdf) [M2](https://elsman.com/mlkit/pdf/mlkit-4.7.16.pdf) [M4](https://www.research.ed.ac.uk/files/475247237/LorenzenEtalPACMPL2024OxidizingOCamlWith.pdf).

~~~sml
fun summarize input =
  region r limit 512 in
    let
      val tmp = Array.newIn (r, 16, 0w0 : u32)
      val _ = Histogram.fill (tmp, input)
    in
      Histogram.maximum tmp
    end
  end
~~~

The result is a scalar. `tmp` dies on exit. An ordinary array of 16 words consumes 68 bytes with the proposed header. The original `input` keeps its own lifetime. A limit is an upper bound in bytes including headers and padding. It does not allocate a fresh 512-byte block. Nesting takes the minimum of the parent's ceiling and the new checked ceiling.

### Enforce an outlives relation

A reference stored into an object must refer to storage that lives at least as long as the destination. Immutable image data outlives the app. Live heap objects are traced and may be referenced by any of its regions. An outer region outlives a nested one. Sibling regions and regions on different fibers are incomparable. A region token is a lexical capability. It cannot itself escape. Reserve region marks from a bounded table at function entry or check their capacity at ENTER. Failed allocation leaves the bump cursor unchanged. Checked reservation returns an error. Plain newIn faults the app with RegionLimit. There is no silent heap fallback.

| Operation | Rule |
|---|---|
| Temporary points at app heap | Allowed. Collector must trace this slot. |
| Heap ref, global or spawned closure retains temporary | Reject at compile time, including via arrays and abstract calls. |
| Inner object points at enclosing object | Allowed. Reverse direction rejected. |
| Return local slice, send a region pointer or park a borrowed DMA view in a future | Reject. Explicitly copy into compatible storage. |
| Worker takes local view, returns a scalar | Allowed if summary proves no retention. |

No implicit promotion at an escape. `Bytes.copyHeap` or `Bytes.copyIn (outer, view)` states the destination and charges its cost. P1 restricts promotion to flat data and compiler-derived copying of immutable acyclic records. Reject generic graph promotion, mutable alias duplication and capabilities. Ordinary lexical exit has no destructor walk.

## 08 Placement, suspension and reclamation

### A tractable first inference algorithm

1. Elaborate SML types. Give every allocation, borrow and closure environment a storage variable. Annotate aggregates with the lifetimes reachable through fields. Treat mutable cells as invariant. Track alias sets through stores and closure captures.
2. Build constraints `outlives(source, destination)` for each pointer store, return, argument retained by a callee, callback registration and send. Propagate summaries over strongly connected call groups. A function returning a slice borrowed from argument 1 carries this dependency in its interface.
3. Pin explicit `newIn` and borrowed objects to the named lifetime. For implicit allocations first eliminate scalars, then choose an admissible innermost existing scope dominating all uses. Inferred region placement requires a conservative size and trip bound. Use the heap for an unconstrained ordinary allocation if no safe, bounded local placement is proven. A heap choice cannot rescue an invalid reference to a younger object.
4. Recheck after closure conversion. Reject explicit escapes with origin, retaining operation and suggested copy destination. Emit a placement report listing size, lifetime, reason, maximum live nesting and unknowns. P0 only requires explicit regions. P1 adds conservative inference. Whole-program region polymorphism is a later experiment.

### Example placement summary

For a helper returning a slice, export a lifetime variable tied to its input. For a parser passing a slice to a consumer, require that the consumer neither retains the slice nor suspends. For an opaque type, conservatively include hidden lifetime dependencies in the sealed signature. Reject a callback capture through a ref even if the ref is hidden by a functor. In P1 infer these summaries on the closed program and check imported ones against trusted declarations.

### Keeping tail calls constant-space

A tail transfer first moves live arguments into a bounded staging area. Prove none depends on the disappearing scope, then reset regions and reuse the frame. If an argument depends on it, reject the escaping tail transfer and suggest an enclosing caller region or an explicit copy. Never silently turn a proper tail call into growing recursion. Repeated allocations into an enclosing region can still exhaust it. A loop-local region resets every iteration. Diagnose unbounded accumulation. Recent work explores alternative lifetime models for tail calls and hidden control flow. See [M7](https://icfp26.sigplan.org/details/scheme-2026-papers/3/Regions-as-Continuation-Marks) [M8](https://arxiv.org/abs/2607.15876).

### Preemption differs from suspension

An engine slice ending may interrupt any scope. The region and all its root descriptors stay with the paused fiber. P1 forbids `await`, voluntary yield and reentrant callbacks while a scratch region or borrowed frame is open. Copy or seal needed bytes first. Apply a cumulative open-scope fuel cap and a host deadline for scarce loans, independent of quantum refills. A blocked app cannot keep a driver buffer indefinitely. On fatal teardown discard the app and release host-owned resources separately.

## 09 Values, objects and root maps

### Scalar and reference slots

Use unboxed machine scalars in typed slots. The host compiler specializes polymorphic functions by representation. Keep full-width integers and f32 bit patterns, including odd values and arbitrary high bits. A machine descriptor identifies reference slots. Do not use conservative pointer guessing. P1 does not mix tagged integers and raw pointers in a generic untyped word.

For the portable implementation a managed reference is a checked 32-bit offset. High two bits identify a base. Low 30 bits hold a 4-byte-aligned byte offset to an object header. Reserve offset zero in each store.

| Bits | Meaning |
|---|---|
| `00` | App heap arena including both semispaces. Validate active range during normal execution. |
| `01` | Current fiber's scratch arena. Only legal for that fiber, never in heap or image fields. |
| `10` | Immutable constant segment. Transitive references must stay in that segment. |
| `11` | Reserved, reject. Null is all zero and appears only in declared nullable slots. |

Host handles have a distinct nonpointer slot type. Binary views use a typed owner plus integer bit offset and length. Locations into movable objects never survive a poll as raw C pointers.

### Object layout

A normal header has bit 31 clear, bits 30…16 for a 15-bit shape ID and bits 15…0 for payload words. A forwarded heap header sets bit 31 and encodes the new heap offset in bits 29…0. Shape tables give tag, mutability, payload layout and a reference bitmap or array element description. Variable-length packed objects carry an extra logical count word. Align to four bytes and validate size multiplication before reserving. Round empty objects up to a header. Omit allocated objects for nullary-only enums. Represent mixed sums as references, using image singletons for nullary cases. A list cell costs 12 bytes for one scalar and one link.

Allocate zeroed reference fields before any poll can see an object. Prefer atomic construction from initialized slots for small records. For larger arrays, allocate via a resumable, unpublished operation. Exclude its unfinished tail from the normal scratch walk. Trace the in-progress prefix exactly once through its operation record. Maintain an initialized count and a rooted owner. Only publish the result after initialization. Frames and globals use static slot types plus per-PC liveness maps for references. Dead slots must never keep a closed region alive.

## 10 Collection and region interaction

**First collector** · Cheney copying within one app, paused and resumed by the engine. This buys compacting allocation, predictable work structure and no write barrier while that app is stopped. It costs a second semispace. Other apps may run between collector slices. See [M3](https://bernsteinbear.com/assets/img/cheney.pdf) [M5](https://elsman.com/pdf/gengc-techreport.pdf) [M6](https://link.springer.com/article/10.1007/s10817-025-09721-0).

### Exact collection protocol

1. On an allocation miss, preserve the pre-instruction PC and operands. Freeze all mutators of that app, including completions that would write its heap. Queue their data in separately bounded host storage. Start a collection outside the interpreter's C call stack.
2. Enumerate globals, every live or blocked fiber frame, saved environments, host root slots and partially built managed objects. Enumerate all open scratch objects containing heap references using their descriptors. Follow heap edges and update slots in place. Skip image references. Region-to-region edges need no recursion because all active objects are enumerated once.
3. Evacuate each reachable object once. Reserve destination, copy in bounded word chunks, install forwarding offset, then fix the source slot. Finish an in-flight copy before scanning another source reference. Scan destination objects breadth-first until scan equals free. Persist phase, root iterator, old/new offsets and partially scanned field between slices.
4. Flip active space. Restore waiting state, retry the allocation once, and raise `HeapLimit` if live data plus request still exceeds usable capacity. Do not loop collecting with no progress. App cancellation mid-copy discards both spaces without visiting ML objects.

### Bound the unglamorous work

Charge for visiting even empty frames, skipped scalar objects, pointer scans and root-list traversal. Use ≤16 words per copy/scan substep and ≤8 roots per enumeration substep. Large pointer-free payloads skip tracing, but copying them still costs fuel. Keep packet payloads and DMA outside this heap. External handles belong to explicit host tables, never to GC finalizers.

Closed regions vanish from the root set in constant time. Open regions can conservatively retain dead heap edges until exit. Profile bytes retained through them. If that cost is material, split pointer-free scratch into a separate bump range or restrict hot regions to flat values. A no-heap profile links out the collector only after a whole-app allocation proof. A nonmoving segregated allocator is a candidate when peak live data makes the second space too expensive.

## 11 Bit syntax and wire semantics

Use Erlang-style segment notation inside ordinary constructors and patterns. Protocol widths and byte order must be visible in source. This dialect checks construction ranges and deliberately limits variable widths. See [B1](https://www.erlang.org/doc/system/bit_syntax.html) [B2](https://www.erlang.org/doc/system/binaryhandling.html) [B3](https://erlang.org/workshop/2002/Gustafsson.pdf).

~~~text
binary   ::= "<<" [segment {"," segment}] ">>"
segment  ::= term ":" format
format   ::= ("u" | "i") width ["be" | "le"]
           | "bytes(" size ")" | "bits(" size ")"
           | "bytes" | "bits" | "pad(" size ")"
term     ::= binder | "_" | literal | "(" expression ")"
~~~

In patterns use binders, wildcards and literals only. In builders admit simple variable names, literals and parenthesized expressions. `<<` and `>>` are tokens, shifts use named functions. A size is a bounded, pure expression of earlier numeric binders, constants and checked arithmetic. Reject forward references, underflow, overflow, negative sizes and sizes exceeding app limits. Expressions in construction are evaluated once in source order.

| Form | Wire semantics |
|---|---|
| `x:u3`, `y:i13` | Read bits from bit 7 to bit 0 of each byte, first bit is most significant. Signed fields use two's complement. Bind smallest containing type among 8, 16, 32, 64. |
| `n:u16be`, `t:i16le` | Width 1…64 constant. Default big endian. Little endian requires a multiple of 8 bits and byte-aligned cursor. Reject ambiguous layouts before execution or on checked alignment failure. |
| `p:bytes(n)` | Require byte alignment. Borrow exactly n bytes. `p:bits(n)` permits arbitrary bit offsets. A final unsized field takes the remainder. |
| `_:pad(n)` | Require n zero bits on read and write zeros on build. Use `_:bits(n)` to skip arbitrary input. |
| `0xA7:u8` | Match literal or emit constant. Out-of-range literals are compilation errors. |

A pattern without a rest consumes the entire subject. `bits` records its logical bit length. Unused low bits in the final physical byte of a constructed bitstring are zero. Byte conversion requires exact alignment or explicit padding. Binary floats, UTF segments, variable-width integer codecs and implicit native endianness are outside v0.1.

## 12 Matching complete and fragmented input

### Two different interfaces

In an ordinary `case`, short input, failed literals, invalid field lengths, guard failure and trailing input all reject the current clause. Restore the original cursor and try the next clause. Pattern evaluation has no side effects. A failed match does not consume bytes, allocate output or expose tentative bindings. Exhaustion of a scheduler slice pauses the match. It never selects another clause.

For streams, generate an explicit prefix parser for **one** declared layout with staged validation. Its result is `Done(value, consumedBits)`, `Need(minAdditionalBits)` or `Bad(reason, bitOffset)`. Check each prefix as soon as sufficient input exists. `Need` is the deficit to the next required boundary. It may grow when a length field becomes available. Reject a length over policy immediately, before waiting for the body. A completed zero-length payload still consumes its header. Disallow repeating parsers with zero progress.

### Streaming ownership

For contiguous input use a read-only view. For fragmented input provide a bounded ring or a two-span cursor with a fixed capacity. The transport owns buffered bytes until commit. Refill may change physical addresses. Save offsets and parser state, never stale pointers. Persist incomplete frames by copying needed bytes to an app-owned bounded reassembly slot before waiting, or retain a transport-owned ring reservation with explicit timeout. No borrowed callback view crosses an await.

For multiple formats dispatch on an unambiguous prefix first. If an earlier format needs more bytes, later alternatives do not win unless an explicit disambiguation rule says so. On malformed input report the earliest definitive error and leave resynchronization to a caller with a byte and work budget. Never repeatedly scan the same untrusted suffix without charging.

### Error precedence

A fixed field reports a deficit to its end before checking a literal. For a dynamic count, first validate the count against the declared cap, then check remaining input. A failed prefix never advances the caller’s committed cursor. Input consumption and packet delivery must commit together, even if output backpressure pauses the caller.

### Lowering

Reuse a base, logical length and cursor. Validate `pos <= end` then `n <= (end-pos)/8` before byte reads. Combine adjacent fixed-width checks if diagnostics and staged `Need` behavior are preserved. Compile constant tags into a decision tree. Roll back via saved scalar cursors. Create a view only if used. Do not create a list, boxed integer or subbinary object for each field. Optimize a checked aligned load with `memcpy` and byte reversal as appropriate. The final partial word may never read past the owner's buffer, even when the next RAM page happens to exist. See [L2](https://moscova.inria.fr/~maranget/papers/ml05e-maranget.pdf) [B2](https://www.erlang.org/doc/system/binaryhandling.html).

## 13 Construction and buffer ownership

### Explicit destinations

- `Bytes.buildIn (r, <<…>>)` constructs a byte-aligned value in region r. `Bits.buildIn` accepts non-byte lengths. `Bytes.buildHeap` requests an immutable escaping copy.
- `Buffer.buildInto (dst, <<…>>)` writes to a unique, preallocated output block and returns `Ok written` or `Err reason`. No automatic growth. `Builder.append` is a separate streaming API with explicit partial-progress semantics.
- Compute all sizes with checked arithmetic. Enforce range before storing, including signed bounds. Reject mismatched explicit lengths, insufficient space, inactive owner, alignment failure and input/output overlap. `truncate` is the only opt-in for losing high bits. Never silently wrap a protocol length.

### Atomic visibility

Evaluate operands into bounded slots, pin logical owners and validate the entire plan before modifying `dst`. On ordinary validation error leave the destination unchanged. Source expressions with effects are outside the transaction. A construction plan allows pure, nonblocking operands only in the first implementation. Use a private writer token through resumable copy. No reader, driver or second writer can observe tentative output. Publish length and release ownership once. On fatal cancellation discard an unpublished block and sanitize before cross-app reuse. Do not promise rollback of physical writes after a hardware fault.

### Prevent hidden retention

A view is an owner plus offset and length. In P1 a writer is an opaque handle with a runtime-checked exclusive lease. Consuming it advances the generation, so stale aliases cannot write again. Use static uniqueness later as an optimization. A heap view may retain a large heap owner, so the profiler reports the retained size as well as slice size. Borrowing from an external pool is scoped. For a long-lived 5-byte field of a 1 KiB frame, copy the field. A diagnostic warns when a small escaping slice would keep a large owner alive. Copies for IPC come from a bounded message pool.

Output lengths known at compile time use one reservation. Dynamic plans carry an exact bit count and resumable write position. Separate bit packing from bulk byte moves. Generate shifts and masks for adjacent narrow constants, use scalar loops or optimized library copies for contiguous payloads and validate final length. Read/write once across device register boundaries only through board bindings, never by treating MMIO as ordinary wire bytes.

## 14 Worked example · telemetry frame

The example combines a 3-bit protocol version, five flag bits, a bounded payload and signed little-endian temperature in tenths of a degree. The payload is consumed before returning. `Sink.fold` is a nonretaining, bounded byte consumer.

~~~sml
datatype status = Accepted | WrongVersion | Oversize | Invalid

@noheap @nosuspend
fun receive frame =
  case frame of
    <<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le,
      body:bytes(n)>> =>
        if n > 512 then Oversize
        else (Sink.fold (flags, t, body); Accepted)
  | <<0xA7:u8, v:u3, _:bits>> =>
        if v <> 1 then WrongVersion else Invalid
  | _ => Invalid

fun emit (dst, flags, t, data) =
  let val n = Bytes.length data
  in
    if n > 512 then Err TooLarge
    else Buffer.buildInto (dst,
      <<0xA7:u8, 1:u3, flags:u5, (U16.checked n):u16be,
        t:i16le, data:bytes(n)>>)
  end
~~~

`U16.checked` traps outside the representable range. The preceding bound makes that path unreachable. `receive` is a whole-frame case. A stream decoder checks magic at byte 1, version at byte 2 and maximum length at byte 4, even if the rest is absent. That distinction makes truncated oversized frames deterministic.

| Wire bytes in hex | Prefix result |
|---|---|
| `A7 35 00 03 FE FF 10 20 30` | Done in 72 bits. Version 1, flags 21, length 3, temperature −2. Payload begins at bit 48. |
| `A7 35 00 03 FE FF 10` | Need 16 more bits. |
| `A7 35 02 01` | Bad length at bit 16. Never request 513 bytes. |
| `A7 35 00 00 00 00 EE` | Done in 48 bits, leave EE. Whole-frame case rejects the trailing byte. |
| `A7 55` | Bad version at bit 8. |

For the first row construction emits `(1 << 5) OR 21 = 0x35` and two's complement −2 is `0xFFFE`. The companion model checks these vectors and all split points of the canonical frame.

## 15 Host compiler and development loop

### Pipeline

1. Tokenize and parse the module graph. Preserve source spans for every segment, allocation and function. Expand board descriptions to abstract signatures plus an import manifest. Resolve fixities and reject ambiguous layouts.
2. Elaborate signatures and types. Desugar ref operations, patterns and guards to a typed decision graph. Use a separate slow evaluator with mathematical integers and explicit width checks as a differential oracle. Run neither I/O nor user code in the linker.
3. Remove unreachable declarations, specialize type applications and functors, inline small wrappers, lift known functions and closure-convert the rest. Flatten products that stay local. Preserve observable evaluation order, overflow traps and source-level ownership. See [L2](https://moscova.inria.fr/~maranget/papers/ml05e-maranget.pdf) [L3](https://www.mlton.org/Monomorphise.html).
4. Convert to typed SSA blocks with explicit effects, allocation sites and failure edges. Check lifetimes, place allocations, fuse cursor operations and eliminate dominated range checks. Select tail calls before frame allocation. Assign typed slots, derive liveness maps and verify summaries.
5. Emit a compact image, resource certificate, source map, listings and build ID. Re-decode emitted bytes using an independent verifier. Reject wrong operand types, leaking lifetimes, uncharged cycles or incompatible import declarations. Signing, if used, is outside the compiler.

Specialize by machine representation and share identical code only when layouts and tracing behavior agree. Cap specialization and inlining per app. If a cap is exceeded, report instantiation paths and estimated bytes. P1 fails clearly instead of silently changing allocation or timing through a boxed fallback.

### Fast development without an onboard compiler

Use a host session retaining types and symbol IDs. P0 rebuilds and replaces one app. P1 supports immutable snippets linked to a session namespace, with bounded image slots and explicit reset. Send length-framed commands with sequence numbers. Reject replay of a completed request within a session. Commit new host bindings only on device acknowledgment. On disconnect reconcile generation numbers or restart the session. Never unload a chunk while closures reference it. Disable this path in production.

**Frontend experiment** · Build ten ordinary SML programs through LunarML up to its typed tree, export types and source locations, then lower three with modules to this IR. Measure how much the driver assumes its existing Basis and backends. Reuse only if the extension points preserve lifetime information. A separate small SML parser and typechecker is the fallback.

## 16 Interpreter and calling convention

### Why a slot machine

A register-style interpreter with frame-relative slots avoids pushing, popping and redispatching through an operand stack for each field. The risk is larger code and more flash reads. Choose 16-bit code units and short operand forms first. Compare with a compact stack-machine prototype before freezing the ISA. Prior results on desktop dispatch do not predict the M55 winner. See [V1](https://www.usenix.org/events%2Fvee05%2Ffull_papers/p153-yunhe.pdf) [V2](https://par.nsf.gov/servlets/purl/10403756).

Each function declares 1…256 32-bit slots, argument and result widths, type layouts, maximum local region depth and entry offset. Narrow forms name slots 0…15. P1 uses a `WIDE` prefix for larger A/B indices. Operands are slots, never hardware registers. Consecutive multiword values cannot overlap unrelated live slots. No C recursion implements an ML call.

### Call and return

A direct `CALL A,B,id` copies the callee's declared argument words starting at B to a fresh frame starting at slot 0. A is the result base in the caller. Reserve at most 8 argument and 4 result words per call in P1. Larger interfaces take one explicit aggregate. A closure call additionally checks its function signature and installs an environment reference from a known layout. Capture immutable values by value and mutable cells by reference.

The base frame record uses four words for caller frame offset, continuation PC, caller function/result metadata and saved region depth. A current function, PC, frame base and environment are held in fiber state. A closure's environment occupies an explicit typed hidden slot in the callee. Stack storage includes frame records and padding. Check capacity before writing. No stack growth beyond the app's reservation.

Suspend a caller with a map for the call site **after** arguments are copied, excluding uninitialized return slots. On return copy out results, restore the caller and select the next-PC map. A tail transfer replaces the frame after the lifetime check. It must work for indirect calls and differing argument layouts. Stage overlapping parallel moves before writes.

### Poll invariant

At every point visible to the scheduler, PC identifies the next uncommitted operation or a resumable phase. All live references have a map and a stable owner. Cache PC, slot base and fuel in C locals between checks. Spill before invoking any helper that can allocate, collect, suspend, fault or call back into the host.

## 17 Image format and admission checks

### Proposed container v1

All multibyte integers use little-endian byte order regardless of wire protocols. Decode via checked loads. No runtime structure is serialized as a C struct.

| Offset | Field | Definition |
|---:|---|---|
| 0 | magic[4] | ASCII `EML1`, a format identifier only |
| 4 | major, minor | Two u8. Reject unsupported versions. |
| 6 | header bytes | u16, 32 in v1 |
| 8 | total bytes | u32 including directory and padding |
| 12 | required features | u32 bitset. Unknown set bits reject. |
| 16 | directory offset | u32, 32 in v1 |
| 20 | section count, cost profile | Two u16. At most 32 sections. |
| 24 | entry ID, import ABI | Two u16. Entry takes unit and returns unit. |
| 28 | CRC32 | IEEE reflected CRC-32 of whole image, this field zero, as in Python zlib. Accidental corruption check only. |

Directory records are 12 bytes each, `u16 kind, u16 flags, u32 offset, u32 bytes`. Require four-byte section alignment, disjoint ascending ranges outside header/directory, zero padding and one record per kind. No trailing data. Bounds check by subtraction and reject truncation. Flags zero in v1. Sections 1–7 are code, functions, shapes, constants, globals/init, imports/quotas and root maps. Section 8 is optional debug metadata. Empty tables have a zero count. Persistent identity is the host's cryptographic image digest, distinct from CRC.

Code offsets use code units from the code section. Branches use signed deltas from the end of the instruction. Static tables use zero-based IDs. No executable relocation or pointer patches. Freeze remaining table layouts with a golden emitter and decoder in P0 before shipping binaries. Until then, version 1 is experimental and port tests exchange instruction words directly.

### Two levels of verification

Always perform device-side structural checks including feature, offset, instruction boundaries, branch targets, slot windows, import IDs, shape sizes, quota and stack maxima. Require the trusted build's verification receipt bound to the same immutable bytes. Reject writable or replaceable execute-in-place storage without platform integrity guarantees. Full semantic verification of unauthenticated images is a P2 gate. CRC alone never authorizes execution.

## 18 Instruction reference · initial slice

Encode each first word as `(op << 8) | (A << 4) | B`. Hex opcodes. A trailing `k` is one 16-bit code unit. `s` is its signed interpretation. Unused nibbles and reserved bits must be zero. A destination is written only after all sources are read. Costs are the proposed profile 1, independent of elapsed cycles.

| Op | Mnemonic | Contract | Fuel |
|---|---|---|---:|
| 00 | NOP | Advance only | 1 |
| 01 | LI A,k | Load zero-extended u16 to u32 | 1 |
| 02 | MOV A,B | Copy one same-type slot | 1 |
| 03 | ADD A,B | A ← A + B modulo 2³² | 1 |
| 04 | SUB A,B | A ← A − B modulo 2³² | 1 |
| 05 | JNZ A,s | If u32 A ≠ 0 jump by s | 1 |
| 06 | JMP s | Unconditional branch | 1 |
| 07 | HALT A | Test harness only, return u32 A | 1 |
| 08 | YIELD | Advance then relinquish slice | 1 |
| 09 | ENTER k | Push region ceiling of k bytes | 2 |
| 0A | LEAVE | Restore previous bump offset | 2 |
| 0B | GET8 A,B,k | Load byte k from checked byte view B to u32, fault on bounds | 2 |
| 0C | EQ A,B | Compare u32 values, put 0 or 1 in u32 A | 1 |
| 0D | AND A,B | Bitwise conjunction into A | 1 |
| 0E | SHR A,k | Logical right shift, k < 32 | 1 |
| 0F | OR A,B | Bitwise disjunction into A | 1 |

These words are the P0.1 harness subset. ENTER and LEAVE manage the mark stack only. P0.3 adds direct calls, array operations and checked imports selected from the P1 ranges, with encodings fixed by its emitter tests. HALT cannot appear in an installed app.

P0 does not use WIDE. For P1 reserve `FF AB` as the high A and B nibbles of the following word. Reject double prefixes, redundant prefixes and branch targets into a prefixed instruction. The decoder first builds an instruction-start map, then verifies every control-flow edge and fall-through, including unreachable instructions. An unconditional loop is legal because every executed operation costs positive fuel.

## 19 Trace and full VM instruction families

### Golden test · sum down from three

| PC | Units in hex | Instruction | State after first execution |
|---:|---|---|---|
| 0 | `0100 0003` | LI r0,3 | r0 = 3 |
| 2 | `0110 0000` | LI r1,0 | r1 = 0 |
| 4 | `0120 0001` | LI r2,1 | r2 = 1 |
| 6 | `0310` | ADD r1,r0 | r1 = 3 |
| 7 | `0402` | SUB r0,r2 | r0 = 2 |
| 8 | `0500 FFFC` | JNZ r0,−4 | next PC = 6 |
| 10 | `0710` | HALT r1 | eventually return 6 |

Eleven units, 22 bytes. The three loads, nine loop instructions and final halt cost 13 fuel. Four-unit windows resume at PCs 7, 8 and 10. A final unit completes. The companion checks the exact trace, all budgets from one to sixteen and the little-endian representation.

### P1 reservations and lowering contracts

| Range | Families and required behavior |
|---|---|
| 10–1F | Checked signed math, multiply, divide, compare, wide constants, conversion. Fault before committing an invalid result. |
| 20–2F | Direct call, closure call, tail transfer, return, switch. Calls check signatures and frame bounds. Switch metadata is immutable. |
| 30–3F | Create object in heap or region, load tag/field, store, index and length. Enforce descriptor types, bounds, mutability and lifetime. |
| 40–4F | Begin match, demand bits, read integer, test literal, slice, commit, restore. Mismatch jumps to a verified clause continuation. |
| 50–5F | Reserve builder, emit integer, bulk copy, seal, discard. Track private writer and progress token. |
| 60–6F | Spawn, send, receive, wait, timer, native import and result polling. Reserve host request before publication. |
| 70–7F | Explicit poll, profiling and slow-path operations. Production rejects test-only traps. |

All other opcodes reject. P1 ranges reserve design space, not a frozen encoding. The first parser can lower to ordinary byte operations and imports. Add fused binary instructions only with a comparison against the unfused evaluator.

## 20 Fuel, preemption and engine semantics

**Fuel limits logical work. A board timer limits elapsed service.** Borrow the engine/resume model from Chez, the fairness goal from Erlang reductions and the distinction between deterministic fuel and wall-time interruption from Wasmtime. Do not depend on one particular BEAM reduction count. See [S1](https://legacy.cs.indiana.edu/~dyb/pubs/engines.pdf) [S2](https://cisco.github.io/ChezScheme/csug9.4/csug9_4.pdf) [S3](https://www.erlang.org/doc/apps/erts/erl_nif.html) [S4](https://docs.wasmtime.dev/examples-interrupting-wasm).

~~~text
run(app, grant, deadline):
    while runnable:
        step = preview(pc, phase)        // O(1), no user effects
        if cost(step) > remaining: return OUT_OF_FUEL
        if stop_requested_or_due(): return INTERRUPTED
        remaining -= cost(step)
        commit_one_bounded_step(step)
        if yielded_or_blocked_or_done(): break
    return reason, spent, remaining, saved_state
~~~

Before an observable action, reserve its complete charge. Costs are positive and ≤16 per atomic step. All charges are checked before subtraction. `spent + remaining = grant`, including failures. Record `need` on insufficient fuel. A zero grant is a no-op. Each saved continuation can be consumed only once by the owning engine. No nested VM entry. Counters for lifetime statistics saturate at 64 bits. Budgets cannot wrap into credit.

### Initial cost model

| Work | Fuel rule |
|---|---|
| Narrow operations | Exact P0 table. Other scalar loads or checked operations 1–2, division 6. |
| Call or return | 3 + copied words. At most 8 argument words, 4 result words. |
| Allocation | 2 for reservation, then 1 + words initialized per chunk of ≤12. A failed reservation and a retry are separate charges. |
| Binary | 2 for fixed scalar ≤32 bits, 4 up to 64. Bulk movement 2 + ceil(bytes/8) per ≤64-byte chunk. |
| GC | 1 + ceil(words/2) per ≤16-word chunk. 1 + entries for up to 8 root or metadata entries. Charge copying and scanning separately. |
| Native | 4 for crossing plus a declared bounded step ≤12. Expensive calls submit an async job or provide resumable steps. |

A prepared step stores its next offset after commit. Never repeat a submitted write because fuel expired before completion. Budget resumption, errors, early exit, allocation misses and cleanup. Include all hidden work in metering tests. Large teardown uses a separate capped supervisor queue.

## 21 Fair scheduling across applications

### First scheduler · weighted deficit round robin

The scheduler owns one ready entry per app, independent of fiber count. Within each app rotate ready fibers. An active collector temporarily replaces that app's fibers. This is a work-share policy inspired by deficit round robin [S5](https://pages.cs.wisc.edu/~akella/CS740/S07/740-Papers/SV95.pdf).

1. Choose a base quantum Q = 128 fuel and weight w = 1…8. At the start of a round, replenish each continuously ready app once by Q × w. Carry at most 15 unspent units from a completed round. Start a newly ready app with zero carry and admit it at the next round boundary.
2. Walk the ready ring. Grant at most 128, the remaining app deficit and the remaining period allowance. A fiber that needs more than its grant keeps its PC. If the app deficit cannot pay the next ready fiber’s first step, retire the app for this round and carry the fragment. An expired fiber grant alone does not retire the app.
3. Deduct actual consumption, rotate fibers and move still-eligible apps to the ring tail. Do not replenish on voluntary yield or wakeup. An empty app forfeits remaining round credit. Rotate the first app each round. Persist the cursor across host interrupts. An app that exhausts its period cap sleeps until replenishment.
4. Limit zero-progress dispatches. A blocked fiber leaves the queue. Repeated inability to execute a legal step with ≥16 fuel is a runtime fault. Charge spawn, failed sends and yielding. Event storms have both per-source quotas and a capped event-service budget.

Two continuously running apps of weights 1 and 2 spend 128 and 256 per full round on unit steps, whether the first has one fiber or fifty. If the second collects for 90 units, 166 remain for its code. This is fuel share, not CPU time share.

### A host interrupt is not a new turn

Store the remaining turn credit, deficit, period balance, fiber identity and ready cursor across a host cutoff. A new host grant only increases the host allowance. For example, interrupt a 128-unit turn after 50 units. The same fiber resumes with at most 78, even if the host gives 512. If the host has too little credit for one step, return the required amount and preserve the turn. If the **fiber** has too little, end its turn, debit only work done and rotate. Enforce period limits across every resume.

### Time and overload

Set an optional per-app fuel cap per host period, e.g. 4,096 per 10 ms, with no banking. Require caps ≥16. Retire a fragment too small for the next step until refill. Give the whole engine a host CPU window as well. When overloaded, coalesce periodic timers, reject new work and report missed deadlines. Never drop a completion that owns a resource. No hard real-time promise for an app behind weighted queues. Reserve native time-critical work separately.

## 22 App lifecycle, messages and failure

### Manifest example

~~~toml
[app]
id = "sensor"
abi = 1
weight = 2
fuel_per_10ms = 4096
heap_space_bytes = 8192       # two equal spaces
fibers = 2
stack_per_fiber = 1536
scratch_per_fiber = 1024
mailbox_entries = 16
max_message_bytes = 256
pool_blocks = 2
pending_io = 2
imports = ["sensor.rx", "samples.send", "clock.monotonic"]
~~~

A request is never a grant. The host assigns opaque, typed, generation-checked handles for authorized imports and bound resources. Validate ownership and rights on every host crossing. Each app's stack, scratch, heap pair, messages, timers, callbacks, pending operations, pool pins and diagnostic bytes have enforced ceilings. The example is illustrative and separate from the section 26 budget.

### Messaging

Within an app, a typed channel can share app-heap data with lifetime checks. Across apps, use bounded FIFO endpoints with schema ID, version, maximum size and a host-assigned sender identity. Encode scalars and immutable byte strings in an explicit wire format. Copy by default. Zero-copy transfer moves one sealed, uniquely owned pool block and its charge. Reserve the destination slot and quota before invalidating the sender. On failure the sender retains both. No managed references, closures, region pointers or ambient rights cross the boundary.

`trySend` returns `Full`, `Closed`, `Denied` or success. A waiting send has a deadline, may not hold a borrowed view and rechecks the endpoint generation. A receive consumes only a committed entry. Selective scanning is deferred. Use separate channels for control and data.

### Stop and restart

Admit → instantiate → initialize → run → quiesce → revoke → drain → release. A fatal app error records app/image ID, PC, reason, high-water marks and last operation. Increment generation, reject new submissions, detach routes, cancel timers and park outstanding driver buffers in quarantine until acknowledged. Discard all ML storage as a unit once no host root can access it. Discard stale completions safely. Restart with bounded backoff and a crash limit. A fresh app never inherits a prior handle. Updates use validate-then-switch and a rollback image, with explicit versioned state transfer only.

## 23 Interrupts, buffers and cancellation

### Ownership protocol

Each host request has a unique (app slot, app epoch, request slot, generation) identity. Refuse reuse on generation exhaustion until a global drain. Store the target app and buffer ID in a host-owned table. Issue only after reserving request, completion capacity, charge and buffer. A hardware interrupt acknowledges the device, records status, makes the completion visible with release ordering and wakes the engine. The engine acquires the record and validates identity before delivery. Use a real MPSC queue or one SPSC ring per producer. A lone volatile index is insufficient.

Pool states for input are `Free → DeviceRx → Ready → Borrowed → Free`. Output uses `Free → Writer → Sealed → DeviceTx → Free`. Abandoning a transfer moves the device-owned block to `Quarantined` until hardware quiescence is confirmed. Returning borrowed data to the driver requires that no interpreted cursor or interrupted native step still references it.

### DMA and cache discipline

Place blocks in a DMA-reachable region with explicit cache policy. Align both address and stride to the board's actual cache line and isolate metadata from payload lines. Prefer uncached memory for small rings. For noncoherent transmit, clean before ownership transfer. For receive, prevent dirty lines overwriting device writes, then invalidate before CPU consumption as the platform requires. Use driver-provided synchronization and memory barriers. A CPU memory fence alone does not maintain caches. Never assume DTCM is DMA-visible. Keep device register access out of cached data paths. See [H1](https://documentation-service.arm.com/static/601287a94ccc190e5e6809e1) [H4](https://docs.zephyrproject.org/latest/hardware/cache/guide.html).

### Races that must have one outcome

A timeout and completion compete to transition a pending entry. Serialize the transition on the engine or use one atomic winner. Publish exactly one logical result. A late physical completion still retires the quarantine record even if the app has gone. A full event ring must leave a recoverable pending bit or reserved slot per outstanding request. Optional sensor samples without ownership may be dropped with a count.

Limit outstanding loans per app and enforce expiry on a host timer independent of app fuel. On expiry stop the borrower at the next safe point, invalidate its views and terminate the offending app before recycling storage. Never recycle storage under a running native helper. Escalate a wedged driver to a board-specific recovery policy. Bound quarantine capacity and deny new requests when full.

## 24 C embedding boundary and host ports

### Minimal C11 contract

~~~c
size_t ml_required(const ml_config *cfg);
ml_err ml_init(ml_engine **out, void *ram, size_t bytes,
               const ml_config *cfg, const ml_port *port);
ml_err ml_load(ml_engine *e, const ml_image *image,
               const ml_policy *policy, ml_app_id *out);
ml_result ml_run(ml_engine *e, uint32_t fuel, uint64_t deadline);
bool ml_post_isr(ml_port_queue *q, const ml_event *event);
ml_err ml_stop(ml_engine *e, ml_app_id app);
~~~

Caller owns RAM and image bytes for the engine's lifetime or until confirmed unload. `ml_required` rejects overflowing configurations with `SIZE_MAX`. Initialization validates alignment and never calls malloc. Return reason, fuel spent, next wake time and work-pending flag. `ml_stop` initiates asynchronous drain, with a separate completion event. `ml_post_isr` copies a fixed record and reports saturation. Only that port operation is ISR-safe. The clock uses extended monotonic u64 ticks with a conversion ratio and declared wrap strategy.

Every import declares argument/result layout, capability class, primitive cost, maximum bytes, retention and suspension. A synchronous call may use raw pointers only until return, with collection disabled and no recursive ML entry. Async calls take host IDs or copied data. Persist managed values only in quota-bound registered slots updated by the collector. Never keep a raw movable pointer in C after a poll. Validate all lengths, status and output initialization in generated stubs.

### Host-specific integration

| Host | Event loop and sleep rule |
|---|---|
| Bare metal | Poll completions and timers, run a bounded engine slice, arm next deadline. Atomically recheck queue and sleep via the BSP's race-free idle primitive. Keep interrupt masking out of dispatch. |
| Zephyr | One preemptible engine thread. Fixed `k_msgq` records with `K_NO_WAIT` from permitted ISRs, or a wake signal plus reserved ring. Block only the engine thread when idle. No infinite VM loop on a shared workqueue. |
| FreeRTOS | One statically provisioned engine task. Use an ISR-safe ring and direct task notification as a doorbell. Honor the port's IRQ priority limit, wake flag and ISR exit yield. Keep payload in the ring since notifications can coalesce. |

Wakeups hint that work is available. Always recheck state before sleeping. A platform adapter owns tick conversion, cancellation, low-power clock continuity and watchdog progress. See [H5](https://docs.zephyrproject.org/latest/kernel/services/data_passing/message_queues.html) [H6](https://www.freertos.org/Documentation/02-Kernel/02-Kernel-features/03-Direct-to-task-notifications/01-Task-notifications) [H7](https://freertoswww.freertos.org/Documentation/02-Kernel/03-Supported-devices/04-Demos/ARM-Cortex/RTOS-Cortex-M3-M4).

## 25 M55 implementation and memory placement

### Two targets, one image

Test integer execution, exceptions, interrupt handoff and reset paths in the QEMU MPS3 AN547 model. Establish timing on a real M55 with a recorded board revision, clock tree, compiler, link map, caches, memory wait states, FPU/MVE settings and RTOS configuration. Emulation timing does not validate cycle budgets. The Alif E7 example documents 0.25 MB ITCM and 1 MB DTCM on its HP core. Treat that as silicon capacity, not a claim on storage reserved by the host. See [H1](https://documentation-service.arm.com/static/601287a94ccc190e5e6809e1) [H2](https://www.qemu.org/docs/master/system/arm/mps2.html) [H3](https://alifsemi.com/download/ADTS0005).

| Placement priority | Put here first | Reason to move it |
|---|---|---|
| ITCM | Hot **native** dispatch, checks and common helpers | Code expansion, ISR competition, inadequate benefit over cached flash |
| DTCM | Current fiber frames, hot descriptor tables, active scheduler data, scratch | Pressure from native DSP or measured larger working set |
| Read-only mapped storage | Bytecode, constants, maps and cold helpers | Data-side XIP misses, flash erase stalls or bus contention |
| Shared SRAM | Packet pools, event rings, cold heaps | DMA reachability and cache policy differ by SoC |

The VM fetches opcodes as **data**. Moving dispatch to ITCM cannot eliminate bytecode data stalls. Compare direct flash access with staging a hot function or compacting the bytecode stream in DTCM. Keep persistent PCs as relative offsets. Disable app execution from a flash bank the host is erasing unless the platform explicitly guarantees read-while-write.

### Native acceleration

Build a scalar Thumb baseline with consistent call ABI across objects. Select DSP, FP and MVE kernels only when compiled and enabled for the board. Start with checksum, FIR, Q15 conversion and large copies. Prefer CMSIS-DSP for validated arithmetic and a scalar tail for boundaries. Check actual rounding, saturation and alias contracts against language tests. Never allow vector overread of an exact buffer. Keep vector or FP state out of IRQ paths unless the host saves it correctly. Include lazy-stacking and context-switch costs in results. See [H8](https://arm-software.github.io/CMSIS_5/Core/html/group__pmu8__functions.html) [H9](https://github.com/ARM-software/CMSIS-DSP).

A native kernel must finish within its measured atomic-step budget or split into independently resumable tiles. Vector acceleration of irregular dispatch is low priority. First reduce dispatch count and memory traffic.

## 26 Quantitative RAM and flash budget

**Design envelope, not measured consumption.** Exercise four resident apps in a 128 KiB runtime arena. The host reserves this RAM separately from firmware globals, kernel objects, native thread stacks, interrupt stacks and vendor drivers. Reject the configuration if measured structure sizes exceed any line.

| Per app | Bytes | Constraint |
|---|---:|---|
| Heap pair | 16,384 | Two 8,192-byte spaces, 8,188 usable per active space after offset-zero reservation |
| Fiber frame stacks | 3,072 | Two × 1,536 including frame headers |
| Scratch | 2,048 | Two × 1,024 including sentinel, 1,020 usable per fiber |
| Globals | 1,024 | Include mutable imported roots |
| App and fiber control | 2,048 | Handles, timers, region marks, pending op, collector and fuel state |
| Mailbox descriptors | 512 | 16 × 32, external payload blocks charged separately |
| Request metadata | 512 | Two × 256 including completion records |
| Alignment and guard reserve | 1,024 | Instrument actual unused tail |
| **Total** | **26,624** | **26 KiB per app** |

Four × 26 KiB = 104 KiB. Reserve 8 KiB for engine tables and event service, 8 KiB for pools and 8 KiB for diagnostics and bounded loader scratch. Total 128 KiB. Pool example is 16 × 256 + 4 × 768 + 1,024 bytes metadata. Confirm actual cache line stride. A 518-byte maximum telemetry frame needs the larger class or a ring. A 256-byte IPC limit requires extracting the summary or a separately authorized larger endpoint.

A pool ceiling is not a reservation. The manifest must distinguish guaranteed blocks by class from best-effort maxima. Do not overcommit guaranteed blocks, outstanding completion slots or teardown capacity. Size the loader's largest temporary bitmap from the maximum image, or stream verification in bounded passes.

### Sensitivity

A 16 KiB heap pair cannot keep 9 KiB alive. If 6 KiB survives, only 2,044 usable bytes remain for the next allocation burst. Four apps with one fewer 1,536-byte stack and one fewer 1,024-byte scratch each save 10 KiB. Target ≤64 KiB flash for the scalar production engine, excluding images, BSP, external libraries and debug tools. Publish separate map totals for each. No claim of fit until linked.

## 27 Performance · reduce bytes and cycles

### Optimization order

1. **Remove work at compile time.** Prune unreachable modules and imports per catalog, flatten short-lived tuples, specialize loops and closures, fold pure constants into flash. Never precompute time, random values, grants or hardware state. Prune opcode implementations only for a closed catalog whose feature manifest rejects missing operations.
2. **Reduce allocation.** Split binary views into owner and scalars, return small products in slots, use loop-local region marks, keep match cursors unboxed and preallocate ring buffers. Run a no-heap variant before tuning the collector. Measure peak region retention, not just allocation speed.
3. **Reduce fetch and dispatch.** Compare switch dispatch with guarded compiler-specific computed goto, profile-guided case placement and fused operations. Keep the on-flash encoding portable and free of host addresses. Track text growth, instruction misses and data wait time. Enable superinstructions only when total measured cost improves.
4. **Amortize polling without losing control.** Precompute straight-line block charges ≤16. If credit or deadline slack is inadequate use individual instructions. Split before observable calls, faults, branches, safepoints and variable work. Preserve credits for unexecuted suffixes. A fused step must have the same logical costs, interruption states and fault locations as its reference expansion, or select a new versioned profile.
5. **Accelerate only persistent bottlenecks.** Compare dedicated bytecode, a bounded C import and later AOT for the top kernels. Preserve overflow, alias, quota and GC semantics. Keep a compressed image or hot native code only if the benefit survives worst-case contention.

### The tradeoff to measure

For N operations, approximate cycles by dispatches × cycles per dispatch plus helper cycles, memory stalls, allocation/GC and host transitions. Attribute with controlled variants rather than adding overlapping PMU events. For flash, bytecode wins when saved application text exceeds interpreter and metadata overhead. Example only, 24 KiB extra runtime at 0.4× application size breaks even at 40 KiB of native application text, ignoring other differences.

Use `-Os`, `-O2` and `-O3` builds with and without LTO, function/data sections and dead-section elimination. Inspect generated assembly for spills in the dispatch loop and unexpected division, FP or libc helpers. Reject fast-math in the standard profile. Archive all build flags and layout files.

## 28 Benchmark protocol and release criteria

### Reproducible comparisons

Compile equivalent C and ML workloads with identical input bytes, overflow semantics, driver boundaries and output checksums. Compare against the direct evaluator and scalar C. Add Lua, MicroPython or AtomVM only for workloads where their semantics and I/O path can be matched. Keep cold boot, steady state and contention separate.

| Workload | Vary | Record |
|---|---|---|
| Numeric loop, indirect map, tag dispatch | Dispatch strategy, tail recursion, slot packing | Cycles/iteration, fetches, text and frame peak |
| Telemetry, invalid prefixes, CRC | 0, 3, 64, 512 bytes, offsets 0…7, fragmentation | Cycles/byte, fixed overhead, bytes copied, allocations |
| List/tree churn and retained graph | Heap survival 10%, 50%, 75%, region on/off | Total GC work, maximum slice, allocation failures, peak live bytes |
| Four apps including an allocator and busy loop | Weights, quotas, GC, stop/restart, timer bursts | Fuel by owner, CPU time, event-to-handler p50/p99/max, missed deadlines |
| FIR and bulk movement | Scalar, DSP, MVE, native import size | Energy/sample, cache effects, maximum atomic duration |

Use M55 PMU cycle and supported event counters, with a timer or GPIO pulse cross-check. Subtract measured probe overhead. Handle counter wrap, record frequency and report IRQ-inclusive and controlled runs separately. Measure energy over repeated batches against idle using external instrumentation where available. Record at least 30 independent batches and 100,000 latency observations for tail claims. Publish raw samples and extremes, not only means. See [H8](https://arm-software.github.io/CMSIS_5/Core/html/group__pmu8__functions.html).

### Pass gates and adjustable targets

Must pass byte-for-byte differential tests, constant frame use over a million tail calls, zero GC allocations on the designated RX path, no leaked grants or blocks after repeated restart, bounded metadata, and correct accounting under every interruption. Performance targets to test initially are ≤10 µs of uninterrupted engine work and <1 ms p99 input-to-handler latency under the declared four-app load. Record worst case as well. If unmet, reduce chunk sizes or move work to native drivers. Never use a percentile as a deadline guarantee.

## 29 Calibration, debugging and failure analysis

### Converting work into service bounds

At an illustrative 200 MHz, 10 µs gives 2,000 cycles. Suppose the largest measured atomic step uses 900 cycles, checking and saving state uses 200, and a poll-free run of simple operations costs ≤700. The total is 1,800 cycles or 9 µs. These are hypothetical inputs, not measurements. Repeat under cold flash and DMA contention. A single slow primitive can invalidate the result regardless of the fuel schedule.

Measure the maximum interval between clock reads or stop-flag samples in each optimized build. A deadline can be exceeded by up to the work until the next poll, plus host scheduling and interrupt delays. Measure app response separately. An event can wait through other grants, blocked I/O and its own collection. For a rough bound sum the longest active turns ahead, the owner's remaining collection work across rounds, event queue drain and any CPU-window throttling. Without bounded arrivals and bounded native handlers, do not state a finite worst response.

### Cost profiles and diagnostics

Freeze costs per ABI. Collect per-op counts, p50/p99/max cycles, primitive bytes and time, GC visits, queue losses and app fuel/time ratios. Two apps with equal fuel can consume unequal wall time. Recalibrate helpers, split variable work and apply CPU-window enforcement. Log profile IDs with results. Never adjust costs invisibly during a deterministic replay.

Every build emits a human-readable listing with stable IDs, function slots, image bytes, maximum known stack and scratch, GC roots, effect summaries, inlining cost and native dependencies. An optional bounded flight recorder captures monotonic tick, app epoch, fiber, PC, reason, credits and queue depth. Log lengths and IDs by default, not payloads. On the host replay recorded input and scheduling decisions against both evaluators.

### Debug checks

Poison discarded region storage in debug builds, label owners with generation numbers and compare root maps against a shadow interpreter. Force collection on every eligible allocation and preemption at every legal boundary. Keep heavy diagnostics out of release timing data. Cap trace memory and account for dropped trace entries. A full trace ring must never block host progress.

## 30 Verification and conformance plan

### Test at the boundary where errors survive

| Layer | Required adversarial cases and invariants |
|---|---|
| Types and effects | Invalid widths, value restriction, partial matches, captured views, storing into older refs, leaking across abstract functions, hidden allocation in a closure, forbidden blocking through callbacks |
| Binary | All offsets and alignments, 1/7/8/9/31/32/63/64-bit edges, signed extrema, endianness, truncation at every bit, length overflow, invalid padding, no partial output, fallback cursor restoration |
| Regions and GC | Region-to-heap pointers during compaction, cycles, aliased arrays, nested ceilings, faults mid-copy, stale pointers after reset, blocked fiber root maps, cancellation at every resumable phase |
| Loader | Overlaps, impossible table counts, branch into extension word, dead-code corruption, bad shape, uninitialized read, capability substitution, incompatible cost profile |
| Scheduling | Infinite loops, yield storms, app spawning until quota, fragmented fuel, host interruption, GC starvation, mailbox backpressure, timer wrap, saturated event queue |
| Host | Completion after restart, racing timeout and cancel, lost wakeup, dirty DMA line, exhausted pool, priority inversion, UID reuse and full quarantine |

Run generated well-typed programs through the host evaluator and C VM on 64-bit desktop, 32-bit target and emulator. Use ASan and UBSan in host builds. Differential-test parser/build pairs against independent reference functions. Generate malformed images separately from valid programs. Minimize failing cases to a seed, image, event log and cost profile. Keep these cases in the release suite.

### Gate for untrusted images

Require a device-side independent typed verifier or a separately reviewed proof-checking scheme. Propagate initialized slots, reference kinds, layouts, region depths, owner identities, exact borrow sets, effects and continuation signatures across every edge. Require compatible joins and safe liveness maps, no capability fabrication and no unmetered paths. Bound verification memory and iterations. Reverify the immutable bytes used at execution. Add platform isolation for native components where supported. Until then accept only trusted builds and label all update interfaces accordingly.

Model-check request ownership, app epochs and cancellation with a small state space including queue saturation. Test at least two apps, a shared pool, timeout, completion reorder and one quarantined block. Invariants are no double delivery, no use after release and eventual resource return under explicit driver-progress assumptions.

## 31 Application walkthrough · receive to report

### Program shape

The driver owns the ring. `Rx.next` waits for a complete frame and invokes a nonretaining callback with a scoped loan. Its return value contains no frame references. `Summary.write` builds a flat scalar record in a preallocated slot. `Out.trySend` copies that slot into an authorized FIFO. The counter is the only persistent mutation in the error path.

~~~sml
@noheap @nosuspend
fun consume (frame, slot) =
  case frame of
    <<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le,
      data:bytes(n)>> =>
      if n > 512 then Invalid
      else region r limit 128 in
        let
          val bins = Array.newIn (r, 16, 0w0 : u32)
          val _ = Histogram.fill (bins, data)
          val peak = Histogram.maximum bins
          val _ = Summary.write (slot, flags, t, peak)
        in Accepted end
      end
  | _ => Invalid

fun loop (rx, slot, out, drops) =
  let
    val status = Rx.next (rx, fn frame => consume (frame, slot))
    val _ = case status of
        Accepted => (case Out.trySend (out, slot) of
                       Ok () => ()
                     | Err _ => Counter.record drops 0w1)
      | _ => Counter.record drops 0w1
  in loop (rx, slot, out, drops) end
~~~

The callback is a known local call. The compiler should hoist its environment at startup or pass `slot` as a hidden argument. Verify the resulting loop rather than assuming closure elimination. The upper-level wrapper handles endpoint closure, timeout and stop. `Rx.next` here denotes the configured blocking endpoint that returns a status or terminates the fiber on shutdown.

### Resource trace

Start blocked with no loan. Completion makes the fiber runnable. Borrow exactly one frame, match in place, reserve 68 bytes and increment 16 bins. If preempted, save the loop index and the region mark. A separate app continues on its own stack. Resume, write the summary, reset the mark, release the loan and send. A full channel increments the counter without holding the input block. Once running, this path should allocate zero collected bytes per frame. Check that claim on emitted code and in the high-water trace.

## 32 Bring-up plan and decision gates

| Stage | Implement | Evidence required to proceed |
|---|---|---|
| P0.1 · Desktop | Frozen vectors, assembler, decoder, C11 slot loop, precharge and engine resume | Hand trace matches, invalid branches rejected, identical final state for all fuel partitions |
| P0.2 · Board | M55 startup and clock, cycle harness, serial logs, two static images, QEMU regression | Busy app cannot starve a second app. Capture native baselines and map files. |
| P0.3 · Source | SML core spike, ordinary variants, explicit region checks, binary patterns and construction | Compile the telemetry example. Demonstrate rejected escape, no intermediate heap objects, all prefix results. |
| P1.1 · Memory | Closures, TCO, shape maps, resumable collector, region inference and diagnostics | Heap movement with open regions, pressure and forced cancellation tests pass. |
| P1.2 · Isolation | Policy manifests, message pools, asynchronous ownership and restart | Four-app demo survives exhaustion, timeout and stale completion. Full accounting closes after drain. |
| P1.3 · Hosts | Bare-metal, Zephyr and FreeRTOS adapters, host session, generated bindings | Same image and event traces on all hosts with declared feature profile. Publish high-water and latency report. |
| P2 · Experiments | Alternate GC, small stack encoding, AOT hot functions, independent verifier | One measured improvement per change, preserving differential tests and trust boundary. |

### Early decisions that can change the design

- **Frontend** · If adopting LunarML is more invasive than the small core, implement the specified subset independently. Preserve the IR and test vectors either way.
- **Placement** · If sparse region data dominates collection, split pointer-bearing and flat storage. If half-space loss dominates, compare a bounded nonmoving collector against the same retention workload.
- **Scheduling** · If skewed primitive costs exceed service goals, split the primitives and enforce host windows. Changing all opcode weights will not shorten one indivisible native call.
- **Compatibility** · Stabilize binary layout, update authorization and reproducible builds before versioning distribution artifacts. Defer full SML compatibility, generic dependent types, shared mutable heaps, JIT and native extensions loaded from apps.

The first board milestone should end with a runnable regression. A large language frontend without a working preemption path would leave the highest-risk engineering question unanswered.

## 33 Executable contract checks

The companion `m55_ml_contracts.py` uses only the Python 3 standard library. Run it with Python 3.10 or later, assertions enabled. It requires no device and writes no files.

~~~sh
python3 m55_ml_contracts.py
~~~

### Coverage and limitations

| Check | What it models | What remains |
|---|---|---|
| Bytecode | Word order, instruction starts, invalid targets, exact cost and resume PCs for the sum loop | Full type/data-flow verifier, object ISA and real compiler |
| Wire format | Canonical frame, all legal lengths 0…512, staged shortages, signed bounds, endian order, trailing bytes and bit extraction | General grammar, arbitrary streaming parser and generated code |
| Regions | Parent/child ceilings, alignment, reset, rejection of younger references and stale identities after reuse | Source lifetime inference, collector relocation and alias proof |
| Scheduling | A closed ready set, weighted turns, carry, unequal fiber counts and a host cutoff arithmetic check | Dynamic arrivals, real interrupts, driver work, deadlines and watchdog |
| Memory | Per-app ledger, four-app sum, pool classes and active heap limit | Vendor linker script, actual C struct sizes and interrupts |

The Python code uses checked indices, mathematical integers and debug identities. Production must replace these with explicit overflow checks, static lifetime proofs and fixed storage. A passing run validates only the illustrated examples and arithmetic. It is intentionally independent of the future C implementation. Port the tests before sharing implementation code between the reference and target.

### First release artifacts

Ship a versioned opcode definition and disassembler generated from the same table, an independent decoder for validation, host compiler, size reporter, portable VM library, board bindings, benchmark inputs and reproducible build instructions. Keep golden traces beside examples. Record firmware digest, compiler revision, cost profile and ABI with every run. Publish failed configurations, especially heap pressure and worst latency. A default profile should be chosen from reproducible measurements.

## 34 Source map · compiler and runtime

The source links point to pinned repository snapshots. I checked paths and license declarations, not the correctness of whole implementations. Use the license link for the repository notice and the file links as reading entry points. **Candidate** means a specific adaptation is worth evaluating, not that the sources can be included without review. Check component headers, dependencies, notices and generated output at the exact import revision. Keep target and host dependency inventories separate.

### Frontend and optimizer

**LunarML · candidate · [MIT](https://github.com/minoki/LunarML/blob/ec4e3b3673be4abdaf37962ed6b01c1e36300ac9/LICENSE)**  
Start at [syntax.grm](https://github.com/minoki/LunarML/blob/ec4e3b3673be4abdaf37962ed6b01c1e36300ac9/src/syntax.grm), [typing.sml](https://github.com/minoki/LunarML/blob/ec4e3b3673be4abdaf37962ed6b01c1e36300ac9/src/typing.sml) and [backend.sml](https://github.com/minoki/LunarML/blob/ec4e3b3673be4abdaf37962ed6b01c1e36300ac9/src/backend.sml). Test reuse of type elaboration, module handling and diagnostics. Emit a new IR after elaboration. Lua/JS value representations, tail calls and libraries would impose the wrong MCU contracts.

**SomewhatML · reference · [MIT](https://github.com/SomewhatML/sml-compiler/blob/199e4c85616d207b67189ee4d3eabe48162d02a5/LICENSE)**  
The [tutorial compiler](https://github.com/SomewhatML/sml-compiler/blob/199e4c85616d207b67189ee4d3eabe48162d02a5/README.md) provides a smaller alternative for understanding an SML subset without full module semantics. Use it to estimate an independent frontend. Do not assume correctness or complete SML coverage.

**MLton · candidate for algorithms · [HPND](https://github.com/MLton/mlton/blob/4906345074e3d1c494c6772ca60a0acbcb31493e/LICENSE)**  
Read [packed representation](https://github.com/MLton/mlton/blob/4906345074e3d1c494c6772ca60a0acbcb31493e/mlton/backend/packed-representation.fun), [RSSA liveness](https://github.com/MLton/mlton/blob/4906345074e3d1c494c6772ca60a0acbcb31493e/mlton/backend/rssa-live.fun) and [inserted checks](https://github.com/MLton/mlton/blob/4906345074e3d1c494c6772ca60a0acbcb31493e/mlton/backend/insert-checks.fun). Extract small, testable transformations if interfaces match. Its backend depends on a larger runtime and compiler IR. Reimplement the slot allocator and maps against this project's ABI.

### Memory management

**MLKit · split licenses · [project terms](https://github.com/melsman/mlkit/blob/2f8b74834959cef97e99894516fdbf236f9360b0/doc/license/MLKit-LICENSE)**  
Compiler GPL-2.0-or-later. Much of the runtime and Basis is MIT with listed component exceptions. Check the [runtime MIT notice](https://github.com/melsman/mlkit/blob/2f8b74834959cef97e99894516fdbf236f9360b0/src/Runtime/MIT_LICENSE), [Region.c](https://github.com/melsman/mlkit/blob/2f8b74834959cef97e99894516fdbf236f9360b0/src/Runtime/Region.c) and [Region.h](https://github.com/melsman/mlkit/blob/2f8b74834959cef97e99894516fdbf236f9360b0/src/Runtime/Region.h). Evaluate region descriptors and profiling techniques separately from the compiler. Avoid importing compiler passes into a permissively licensed frontend without resolving the license boundary.

**OMicroB · study · [CeCILL 2.0](https://github.com/stevenvar/OMicroB/blob/9f28463eb7dc2aff784d02625fc6bca84ab80f01/LICENSE-en)**  
Inspect [interpreter](https://github.com/stevenvar/OMicroB/blob/9f28463eb7dc2aff784d02625fc6bca84ab80f01/src/byterun/vm/interp.c) and [mark-and-compact collector](https://github.com/stevenvar/OMicroB/blob/9f28463eb7dc2aff784d02625fc6bca84ab80f01/src/byterun/vm/mark-and-compact.c) for size tradeoffs. Reproduce benchmark ideas, opcode elimination and constant placement independently. Keep source out of the proposed permissive core unless terms are resolved.

## 35 Source map · systems beyond ML

**AtomVM · [Apache-2.0](https://github.com/atomvm/AtomVM/blob/3a9ea46b8cf28066caf126c46119dc58f950de5f/LICENSE)**  
Read the [opcode loop](https://github.com/atomvm/AtomVM/blob/3a9ea46b8cf28066caf126c46119dc58f950de5f/src/libAtomVM/opcodesswitch.h), [scheduler](https://github.com/atomvm/AtomVM/blob/3a9ea46b8cf28066caf126c46119dc58f950de5f/src/libAtomVM/scheduler.c) and [bitstring helpers](https://github.com/atomvm/AtomVM/blob/3a9ea46b8cf28066caf126c46119dc58f950de5f/src/libAtomVM/bitstring.h) together. This is a close MCU analogue for the interaction between process budgets and binary primitives. Consider adapting small independently testable bit operations. Avoid importing a second term ABI.

**Erlang/OTP · [Apache-2.0](https://github.com/erlang/otp/blob/ab174e87f84fa365ce500446fb9f827953912852/LICENSE.txt)**  
Compare [erl_bits.c](https://github.com/erlang/otp/blob/ab174e87f84fa365ce500446fb9f827953912852/erts/emulator/beam/erl_bits.c), [erl_process.c](https://github.com/erlang/otp/blob/ab174e87f84fa365ce500446fb9f827953912852/erts/emulator/beam/erl_process.c) and the compiler's [binary matching pass](https://github.com/erlang/otp/blob/ab174e87f84fa365ce500446fb9f827953912852/lib/compiler/src/beam_ssa_bsm.erl). Use generated wire fixtures where semantics agree. Explicitly test differences in overflow and little-endian bit fields. Adopt the cursor optimization, not ERTS process machinery.

**Chez Scheme · [Apache-2.0](https://github.com/cisco/ChezScheme/blob/36fbf6d10706f088a3df82ad22b5ff713bde65fe/LICENSE)**  
Study [engine.ss](https://github.com/cisco/ChezScheme/blob/36fbf6d10706f088a3df82ad22b5ff713bde65fe/s/engine.ss) and [interrupt handling](https://github.com/cisco/ChezScheme/blob/36fbf6d10706f088a3df82ad22b5ff713bde65fe/c/schsig.c). Model suspension as an explicit resume value with a residual budget. A saved stack and PC are sufficient for a one-shot embedded engine.

**Lua · [MIT](https://www.lua.org/license.html) and MicroPython · [MIT](https://github.com/micropython/micropython/blob/52a96d352d6e8ff8a50bca72203e54b404bf6bbe/LICENSE)**  
Compare Lua's [dispatch](https://github.com/lua/lua/blob/bd1578bdc53afd234e4ad8dd59bc0e99ea3ddc1f/lvm.c), [opcode layout](https://github.com/lua/lua/blob/bd1578bdc53afd234e4ad8dd59bc0e99ea3ddc1f/lopcodes.h) and [collector](https://github.com/lua/lua/blob/bd1578bdc53afd234e4ad8dd59bc0e99ea3ddc1f/lgc.c) with MicroPython's [VM](https://github.com/micropython/micropython/blob/52a96d352d6e8ff8a50bca72203e54b404bf6bbe/py/vm.c), [GC](https://github.com/micropython/micropython/blob/52a96d352d6e8ff8a50bca72203e54b404bf6bbe/py/gc.c) and [scheduler](https://github.com/micropython/micropython/blob/52a96d352d6e8ff8a50bca72203e54b404bf6bbe/py/scheduler.c). Borrow small, reviewed utilities or tests. The dynamic language object systems would defeat unboxed slots and precise maps.

**Toit · [LGPL-2.1 text](https://github.com/toitlang/toit/blob/4dbbc42527cfb9dbf9fa76e6b05f91ebdaddf266/LICENSE)**  
Study its [interpreter](https://github.com/toitlang/toit/blob/4dbbc42527cfb9dbf9fa76e6b05f91ebdaddf266/src/interpreter.cc) and [scheduler](https://github.com/toitlang/toit/blob/4dbbc42527cfb9dbf9fa76e6b05f91ebdaddf266/src/scheduler.cc) for an MCU-oriented multi-program design. Keep direct source reuse separate from the default permissive runtime.

**CMSIS-DSP · [Apache-2.0](https://github.com/ARM-software/CMSIS-DSP/blob/9f64ba31591e527c505951943b4b95b0eb2f834b/LICENSE)**  
Use a linked, pinned library behind typed adapters where possible. Inspect the [Q15 FIR kernel](https://github.com/ARM-software/CMSIS-DSP/blob/9f64ba31591e527c505951943b4b95b0eb2f834b/Source/FilteringFunctions/arm_fir_q15.c) for required state and data layout. Test scalar and accelerated paths at buffer boundaries.

**Zephyr · [Apache-2.0](https://github.com/zephyrproject-rtos/zephyr/blob/a5987829e133cc95f9375320dcdfd53611b95c35/LICENSE) and FreeRTOS kernel · [MIT](https://github.com/FreeRTOS/FreeRTOS-Kernel/blob/c47de1b5fa835d94dca33d393ff0cd9a24fa4945/LICENSE.md)**  
Use public OS interfaces, with [message queue internals](https://github.com/zephyrproject-rtos/zephyr/blob/a5987829e133cc95f9375320dcdfd53611b95c35/kernel/msg_q.c) and [task implementation](https://github.com/FreeRTOS/FreeRTOS-Kernel/blob/c47de1b5fa835d94dca33d393ff0cd9a24fa4945/tasks.c) as behavior references. Verify exact port configuration. Vendor HAL terms are separate.

A reasonable default for newly authored code is MIT or BSD-2-Clause. Preserve origin and applicable notices for every imported file. This is an engineering shortlist, not legal clearance.

## 36 Reading guide · language and execution

These references inform the design choices. The proposed ABI, cost table, placement heuristics and measurements to collect are specific to this project.

**L1** · [Milner, Tofte, Harper and MacQueen · The Definition of Standard ML, Revised](https://smlfamily.github.io/sml97-defn.pdf)  
Use as the baseline for elaboration, generativity and pattern semantics. Maintain a tested list of dialect differences, especially numeric defaults, effects and equality.

**L2** · [Maranget · Compiling Pattern Matching to Good Decision Trees](https://moscova.inria.fr/~maranget/papers/ml05e-maranget.pdf)  
Compare decision-tree test ordering against a simple clause interpreter. Preserve first-match semantics and short-input diagnostics when sharing binary checks.

**L3** · [MLton · Monomorphise](https://www.mlton.org/Monomorphise.html)  
Understand static specialization before committing to a generic boxed representation. Instrument code expansion and sharing independently.

**L4** · [Double-Ended Bit-Stealing for Algebraic Data Types · ICFP 2024](https://icfp24.sigplan.org/details/icfp-2024-papers/5/Double-Ended-Bit-Stealing-for-Algebraic-Data-Types)  
A more aggressive approach to representation packing. Compare against the simple shape header on real M55 memory layouts. High address bits and alignment assumptions are not automatically portable.

**V1** · [Shi and colleagues · Virtual Machine Showdown, Stack Versus Registers](https://www.usenix.org/events%2Fvee05%2Ffull_papers/p153-yunhe.pdf)  
The important measurements are dynamic dispatch count, encoding size and memory traffic. Repeat on M55 with the same workloads and safety checks.

**V2** · [Titzer · A Fast In-Place Interpreter for WebAssembly](https://par.nsf.gov/servlets/purl/10403756)  
Study how immutable byte streams and compact auxiliary metadata can avoid translating an entire module to RAM. Compare against predecoded hot blocks.

**V3** · [Programming microcontrollers through high-level abstractions · OMicroB, 2023](https://www.sciencedirect.com/science/article/pii/S2590118423000382)  
Evidence for a specialized ML bytecode toolchain on constrained targets. Study initialization, linking and board abstractions without assuming identical footprint here.

**V4** · [WARDuino · An embedded WebAssembly virtual machine](https://www.sciencedirect.com/science/article/pii/S259011842400011X)  
Compare remote development, VM state inspection and debugging across a small device boundary. Keep production debug access separate from ordinary app privileges.

**V5** · [WebAssembly on Resource-Constrained IoT Devices · 2025](https://iotw-proceedings.dsg.tuwien.ac.at/article/id/753/print/)  
Useful cross-device methodology for WAMR and wasm3 comparisons. Reproduce footprint, time and energy measurements on the chosen board before ranking interpreters.

## 37 Reading guide · memory and lifetimes

**M1** · [Tofte and Talpin · Implementation of the Typed Call-by-Value Lambda Calculus Using a Stack of Regions, 1994](https://www.cs.cmu.edu/afs/cs/academic/class/15745-s06/web/handouts/tofte-popl94.pdf)  
Foundational treatment of region inference. Separate conceptual region variables from the concrete allocator. The initial implementation uses explicit nested storage first.

**M2** · [Programming with Regions in the MLKit](https://elsman.com/mlkit/pdf/mlkit-4.7.16.pdf)  
Read alongside the allocation reports. Watch for accumulation through recursion, placement of closures and long-lived data that belongs in a different region.

**M3** · [Cheney · A Nonrecursive List Compacting Algorithm, 1970](https://bernsteinbear.com/assets/img/cheney.pdf)  
Basis for the forwarding protocol and implicit breadth-first work queue. The resumable chunk boundaries, root cursor and per-app scheduler are extra design requirements.

**M4** · [Oxidizing OCaml with Modal Memory Management · 2024](https://www.research.ed.ac.uk/files/475247237/LorenzenEtalPACMPL2024OxidizingOCamlWith.pdf)  
Locality, uniqueness and affinity describe different obligations. A short-lived view and a unique packet writer need separate checks. See also the [OxCaml stack allocation reference](https://oxcaml.org/documentation/stack-allocation/reference/).

**M5** · [Elsman and Hallenberg · Combining Region Inference and Generational Garbage Collection](https://elsman.com/pdf/gengc-techreport.pdf)  
Directly relevant to coexistence of regional and traced memory. Start with one stopped app and a simple root policy. Investigate generational techniques only after measuring survival and pointer traffic.

**M6** · [A Mechanically Verified Garbage Collector for OCaml · 2025](https://link.springer.com/article/10.1007/s10817-025-09721-0)  
A useful template for isolating collector invariants and the interface to low-level runtime code. Prioritize forwarding uniqueness, root completeness and heap separation.

**M7** · [Regions as Continuation Marks · Scheme 2026](https://icfp26.sigplan.org/details/scheme-2026-papers/3/Regions-as-Continuation-Marks)  
Explores the interaction of lexical regions with proper tail calls. Use this to challenge any placement rule that accidentally retains one region per iteration.

**M8** · [Yarrow · Reconciling Effects Handlers and Region-Based Memory Management, 2026 preprint](https://arxiv.org/abs/2607.15876)  
Explains why multi-shot continuations complicate one-time reclamation. The first VM supports engine-owned single resumption. Revisit the proof obligations before exposing effect handlers.

**M9** · [Perceus · Garbage Free Reference Counting with Reuse](https://www.microsoft.com/en-us/research/publication/perceus-garbage-free-reference-counting-with-reuse-2/)  
An alternative to tracing for allocation-heavy functional code. Measure update reuse, reference traffic, cycles in mutable graphs and release cascades before considering a change.

## 38 Reading guide · binary data and scheduling

**B1** · [Erlang system documentation · Bit syntax](https://www.erlang.org/doc/system/bit_syntax.html)  
Reference for familiar segment construction, field widths and matching. The proposed checked construction and alignment rules deliberately differ.

**B2** · [Erlang efficiency guide · Constructing and matching binaries](https://www.erlang.org/doc/system/binaryhandling.html)  
Subbinary retention, match contexts and append behavior motivate scalar cursors and unique writers. Inspect generated IR for hidden descriptor allocation.

**B3** · [Gustafsson and Sagonas · Native code compilation of Erlang's bit syntax](https://erlang.org/workshop/2002/Gustafsson.pdf)  
Compare normalized matching operations with direct per-segment interpretation, especially repeated size checks and aligned loads.

**B4** · [LoCalMem · Type-Directed Adaptive Serialization, ICFP 2026](https://icfp26.sigplan.org/details/icfp-2026-icfp-papers/16/LoCalMem-Type-Directed-Adaptive-Serialization-for-Location-and-Content-Addressable-)  
A research direction for typed, packed representations with sharing. Evaluate for immutable app messages or persistent state before adding graph serialization to the runtime.

**S1** · [Dybvig and Hieb · Engines from Continuations, 1988](https://legacy.cs.indiana.edu/~dyb/pubs/engines.pdf)  
Conceptual starting point for limited-time computation and resumable state. This engine deliberately avoids capturing arbitrary native continuations.

**S2** · [Chez Scheme User's Guide · Engines, section 6.4](https://cisco.github.io/ChezScheme/csug9.4/csug9_4.pdf)  
Use completion, expiry and residual fuel as API design precedents. VM costs here are explicit versioned units, not Chez timer ticks.

**S3** · [Erlang runtime · Native implemented functions](https://www.erlang.org/doc/apps/erts/erl_nif.html)  
Study scheduler cooperation, timeslice consumption and continuation scheduling. Native helpers must declare and honor bounded progress even for malformed inputs.

**S4** · [Wasmtime · Interrupting execution](https://docs.wasmtime.dev/examples-interrupting-wasm)  
Compare deterministic fuel with time-driven interruption. Both are needed because primitive costs and memory stalls are hardware dependent.

**S5** · [Shreedhar and Varghese · Efficient Fair Queuing Using Deficit Round Robin](https://pages.cs.wisc.edu/~akella/CS740/S07/740-Papers/SV95.pdf)  
Adapt deficit accounting from packets to atomic VM steps. This proposal adds host periods, app-level accounting, fiber rotation and bounded idle credit.

## 39 Reading guide · timing and open research

**T1** · [Real-time MLton · A Standard ML runtime for real-time functional programs, 2021](https://www.cambridge.org/core/journals/journal-of-functional-programming/article/realtime-mlton-a-standard-ml-runtime-for-realtime-functional-programs/2C7EF6A583AB68662F4DF3BF12844A53)  
Study the interaction of collection and scheduling in an actual SML runtime. An engineering reference for the harder real-time variant, not evidence that the proposed engine already meets deadlines.

**T2** · [Bacon, Cheng and Rajan · A Real-Time Garbage Collector with Low Overhead and Consistent Utilization, 2003](https://d3ccyth396mz21.cloudfront.net/publications/a-real-time-garbage-collector-with-low-overhead-and-consistent-utilization--2)  
Compare time-based collector service with the proposed fuel partition. Track minimum mutator service across short windows and total collector debt.

**T3** · [WCET of OCaml Bytecode on Microcontrollers · 2019](https://drops.dagstuhl.de/storage/01oasics/oasics-vol072-wcet2019/OASIcs.WCET.2019.5/OASIcs.WCET.2019.5.pdf)  
A concrete reference for reasoning about bytecode paths and target costs. Hardware prediction requires a board-specific model of memory and execution behavior.

**T4** · [Towards Automatic Resource Bound Analysis for OCaml](https://www.cs.cmu.edu/~janh/papers/HoffmannW15.pdf)  
Use amortized analysis to improve conservative loop and allocation bounds. Require an explicit proof result for every annotated function. Unknown is a valid diagnostic.

**T5** · [LIR+LVM · Bounded execution of LLM-generated code on microcontrollers, 2026](https://www.sciencedirect.com/science/article/abs/pii/S1383762126003310)  
A recent comparison point for small instruction sets, capability-gated operations and step limits. Its scope and memory model differ from higher-order ML. Compare like-for-like configurations.

### Experiments suggested by the literature

- **Region retention** · For identical event streams compare explicit regions, conservative inference and heap-only placement. Measure bytes scanned through open scopes, total peak RAM and service gaps. Retain the simplest policy that meets the budget.
- **Representation** · Compare specialized full-width slots to tagged immediates and packed ADTs. Include type descriptors, root maps and generated code in the size total. Select layouts per closed program only when app interoperability is unchanged.
- **Execution** · Compare fuel-only, clock-only and combined stopping. Feed a branch loop, a memory-bound copy and a cache-cold import to each. Check that the same work allowance does not mask a latency outlier.
- **Collection** · Drive survival past 75% of active space. Determine at what live fraction reduced copying or a nonmoving allocator beats the second semispace after paying for metadata, fragmentation and bounded traversal.

## 40 Platform references and release checklist

**H1** · [Arm Cortex-M55 processor technical reference manual](https://documentation-service.arm.com/static/601287a94ccc190e5e6809e1)  
Verify implemented TCM, cache, memory and system features against the exact core revision and SoC integration. The reference manual alone does not establish board memory accessibility.

**H2** · [QEMU · Arm MPS2 and MPS3 boards](https://www.qemu.org/docs/master/system/arm/mps2.html)  
Use the AN547 model for regression automation. Document model limitations and keep hardware timing results separate.

**H3** · [Alif Semiconductor · E7 datasheet](https://alifsemi.com/download/ADTS0005)  
Check the HP and HE memory maps separately. Allocate only after subtracting boot, host, inter-core and reserved memory from the selected target.

**H4** · [Zephyr · Caching basics](https://docs.zephyrproject.org/latest/hardware/cache/guide.html)  
Reference for sharing memory with DMA on noncoherent targets. Confirm cache-line sizes, alignment and driver maintenance responsibilities.

**H5** · [Zephyr · Message queues](https://docs.zephyrproject.org/latest/kernel/services/data_passing/message_queues.html)  
Check ISR restrictions and copy costs. Prefer a fixed completion descriptor containing a pool index to queuing whole payloads.

**H6** · [FreeRTOS · Direct-to-task notifications](https://www.freertos.org/Documentation/02-Kernel/02-Kernel-features/03-Direct-to-task-notifications/01-Task-notifications)  
Use notifications for wakeup. Maintain completion identities in a ring so that notification coalescing cannot lose ownership.

**H7** · [FreeRTOS · Running the RTOS on an Arm Cortex-M core](https://freertoswww.freertos.org/Documentation/02-Kernel/03-Supported-devices/04-Demos/ARM-Cortex/RTOS-Cortex-M3-M4)  
Confirm interrupt-priority rules in the exact M55 port and board configuration before enabling ISR-to-kernel calls.

**H8** · [CMSIS-Core · Armv8.1-M PMU functions](https://arm-software.github.io/CMSIS_5/Core/html/group__pmu8__functions.html)  
Probe features, counter access, event support and overflow. Cross-check with an independent board clock.

**H9** · [Arm CMSIS-DSP · library and build notes](https://github.com/ARM-software/CMSIS-DSP)  
Check vector padding, toolchain flags, memory placement and actual data layout. Compare the chosen kernel with scalar reference results at all boundaries.

### Before adopting this draft

Select the exact M55 board, capture its memory map and toolchain, identify the time-critical I/O path and cap the maximum packet. Run the executable checks. Freeze the first cost profile only after collecting cycle distributions. Keep feature claims tied to reproducible builds and publish the limits of each host adapter.
