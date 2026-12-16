# SMLMicro design specification

**A statically typed functional language, a small bytecode machine and a host-managed runtime for several independent applications on a microcontroller.**

Draft 0.7 · 15 December 2026 · supersedes "Embedded ML for Cortex-M55", draft 0.1  
First target · Arm Cortex-M55 · desktop simulator, bare metal, and Zephyr on the Alif E8 in 0.1; FreeRTOS later  
Companion · [implementation plan](implementation-plan.md)

SMLMicro is Standard ML for microcontrollers: a dialect of SML with Erlang-style processes, not a complete Standard ML '97 implementation. Newly written code is licensed under BSD-2-Clause.

## 1 Summary

Programs are compiled on a workstation. Type inference, module elaboration, pattern compilation, locality checking and bytecode verification all happen there. The device runs immutable bytecode directly from addressable storage. One C11 interpreter serves every application.

An application (app) is a group of isolated processes in the Erlang style. Each process has its own fixed-size heap, its own garbage collector and a mailbox. Processes share no memory and interact only by sending copied messages. An app owns a fixed memory budget and a share of execution time measured in fuel.

Short-lived data must be cheap and predictable. A packet handler can match a borrowed frame, update a counter and build a reply without allocating one object on the collected heap. The compiler either confirms that property for an annotated function or points to the allocation that breaks it.

**The first demonstration.** On one M55, a sensor parser and a reporting app run next to a third app that loops, allocates and spawns processes. A fourth app timestamps a periodic wakeup and reports jitter. The sensor stream keeps moving while the third app exhausts fuel, collects and is eventually restarted. The run produces a trace of dispatches, the measured worst service gap, peak memory by owner and the bytes actually copied.

**Status.** This document specifies an implementation that does not exist yet. Syntax, instruction encoding and budgets are design choices that the implementation plan tests in order. No firmware, hardware measurement, real-time certification or secure execution of hostile code is claimed.

**Scope of use.** 0.1 is a runtime for supervisory logic, protocol processing, configuration, application state machines and the orchestration of native data processing. High-rate data paths and tight control loops stay in native code (section 13).

**Review.** The design has been through three external reviews, kept in the project's records repository under `reviews/` and cited as `records:PATH@COMMIT`. Appendix A lists what each draft changed. Draft 0.5 corrects what the second review found wrong, reduces the scope of 0.1, and turns the interface questions that remain open into design gates (section 20). Each gate is settled, with a short design note and a model, before the milestone that depends on it. The first interpreter slice waits only for the first gate. Draft 0.6 aligns the text with the third review, which approved that start, and gives that review's findings to the gates. Formal specifications are in `spec/` (section 18).

### Conventions

**Must** states a conformance requirement. **Target** and **hypothesis** mark quantities to measure. **0.1** is the first usable release. **Later** marks work that is designed for but deferred; section 2 lists it. Sizes use binary KiB and MiB. A VM word or slot is 32 bits. A code unit is 16 bits. Listings are SMLMicro unless marked C, TOML or text.

| Sections | Topic |
|---|---|
| 1–3 | Summary, scope, architecture |
| 4–5 | Language, regions and locality |
| 6 | Values, objects and collection |
| 7 | Binary data |
| 8–10 | Compiler, virtual machine, image format |
| 11–13 | Fuel and scheduling, apps and processes, host I/O |
| 14–15 | Firmware integration, Cortex-M55 |
| 16–18 | Budgets and performance, diagnostics, verification |
| 19–20 | Walkthrough, risks and open questions |
| A–C | Changes from draft 0.1, prior art, references |

## 2 Goals and scope

### Goals

1. **A typed functional language for device applications.** An SML-flavored dialect with sized integers, algebraic data, pattern matching, modules, explicit regions and a bit syntax for wire formats.
2. **Isolated processes, several apps on one engine.** Processes share no memory and communicate by messages. A looping, leaking or crashing process cannot corrupt another process, and a misbehaving app cannot starve another app. Isolation is enforced by the language and the VM, not by hardware.
3. **Explained allocation.** Every allocation has a stated destination: frame slot, region, heap or pool block. Annotations turn "this path does not touch the heap" into a build error when false.
4. **Deterministic replay.** The same image and the same logical schedule of external occurrences produce the same results, fuel counts and scheduling decisions on the desktop simulator, on QEMU and on a board. A run on a board can be recorded and replayed (section 11).
5. **Small footprint.** Targets: at most 64 KiB of flash for the scalar engine and a 128 KiB RAM arena for four resident apps.

### Non-goals

- Hard real-time guarantees for interpreted code. Time-critical work stays in native drivers.
- Running hostile images. 0.1 accepts images from the trusted compiler only.
- Compiling arbitrary Standard ML '97 programs unchanged.
- An on-device compiler, a JIT, or native code loaded by an app.
- Hardware isolation between apps or from native code.

### Release scope

| Area | 0.1 | Later |
|---|---|---|
| Language core | Hindley–Milner core, datatypes, records, patterns, refs, arrays, closures, `while`, scalar fixed point (`Fixed.Q15`, `Fixed.Q31`) | User `infix` declarations, `f32` |
| Modules | Structures, signatures, transparent and opaque ascription | Functors, sharing constraints |
| Failure | `option`, `result`, uncatchable faults that stop the process | — |
| Memory | Explicit regions, locality checking, per-process copying collector run in slices | Automatic local placement, nonmoving collector, no-heap profile that links the collector out |
| Effects | `@noheap`, `@noalloc`, `@nosuspend` | `@bounded(n)` fuel proofs |
| Binary data | Patterns, builders with explicit destinations, generated prefix parser | Binary floats, UTF segments, variable-width integer codecs |
| Concurrency | Isolated processes, typed bounded mailboxes, atomic copied messages, arrival-order `receive` with a timeout, services, monitors, spawn from declared process classes, restart policies in the manifest | Transfer of pool blocks between processes, selective receive, links, supervisors written in the language |
| Scheduling | Fuel, weighted round robin across apps, period caps, rotation of processes inside an app | Priorities, deadline scheduling |
| Host I/O | Native imports from a board manifest over a small set of declaration forms, generated accessors for simple registers, asynchronous requests with separate transfer records, loans, timers, one complete reference driver with copying receive | The full import description language, a general register generator, direct loans of DMA spans, typed pin modules, service interfaces for DSP kernels and the NPU |
| Firmware integration | Arenas by memory class, typed C endpoints into services, health interface for the watchdog, next-wake and sleep information, crash record and snapshot decoder, typed store interface with a simulator backend | A flash backend for the store, sleep modes that lose memory, independent app update, VM-level breakpoints |
| Hosts | POSIX simulator, bare metal on QEMU `mps3-an547`, bare metal and Zephyr on one measured M55 board | FreeRTOS, Zephyr on other boards |
| Tooling | `smlmc` compiler as a standalone binary, listings, placement and size reports, memory planning report, measured workload report, disassembler, simulator with schedule replay, CMake integration | Automatic timing analysis, live host session |
| Trust | Trusted compiler, structural verifier run at build time, formal specifications of the rules and protocols | Device-side typed verifier, untrusted images, updates with rollback |
| Performance | Switch or computed-goto dispatch, scalar C helpers | Superinstructions, block fuel charging, DSP and MVE kernels, AOT of hot functions |

The 0.1 column is what the implementation plan builds. A later item moves into a release only with a measurement or a use case that justifies its complexity.

## 3 Architecture

### One engine, three units of control

| Unit | Owns | Lifetime |
|---|---|---|
| Runtime | Ready ring, the last clock reading, driver adapters, event queues, image registry, global buffer pool | Host boot to shutdown |
| App | Image instance, grants, routes, process slots, fuel and resource accounts | Admission to completed teardown |
| Process | A private memory block (heap pair, frame stack, scratch), a mailbox, PC, wait state, one in-progress operation | Start or spawn to return or fault |

Only one thread mutates an engine. Interrupts and other cores post bounded records and set a stop flag. No SMLMicro code runs in interrupt context. All of an engine's state is in the arenas that the host gave it: the runtime keeps no static state, reads no clock and touches no device except through the port (section 14), so the engine is a function of its state and of what it takes in at defined points (section 11).

**Processes share nothing.** The engine can stop a process at any instruction boundary, when its fuel grant runs out or the host requests a stop. That is safe because no other process can observe its memory. Processes interact only through copied messages, and a process waits in exactly one way: `receive` on its own mailbox. Timers and device events arrive as messages. The app, not the process, holds the fuel account, so an app gets the same share of the engine whether it runs one process or fifty.

### Targets

The device target is little-endian Thumb code on one Cortex-M55. FPU, MVE, TCM, caches and performance counters are optional and discovered from the board configuration. The bytecode ISA requires no board-specific feature.

| Host | Role | Release |
|---|---|---|
| POSIX simulator | Development, differential tests, sanitizers, deterministic trace replay. Builds as 64-bit and 32-bit. | 0.1 |
| Bare metal on QEMU `mps3-an547` | Architectural checks: integer execution, interrupt handoff, reset paths. No timing claims. [H2] | 0.1 |
| Bare metal on a physical M55 board | All timing, memory and energy measurements. Reference: Alif E8 on the E8-AK board. | 0.1 |
| Zephyr on the Alif E8 | Same engine behind the port interface of section 14, in one engine thread. Functional parity with bare metal; its timings are reported beside the bare-metal ones. | 0.1 |
| FreeRTOS | Same engine behind the port interface of section 14. | Later |

### Startup and admission

At boot the host supplies an arena for each memory class it uses, a port and an app catalog (section 14). For each app the engine checks image bounds and compatibility, intersects the requested imports with policy and reserves every fixed allocation, including the processes that the manifest declares. Loading starts nothing. The reserved processes are activated when the host starts the engine (section 14). Any failure rolls the admission back completely. In 0.1 every image is self-contained. Sharing byte-identical code and constants between images is a later size optimization.

### Trust model

Release 0.1 accepts images produced by the trusted compiler, checked by the verifier at build time, and linked into trusted firmware or authenticated by the platform. A signature establishes provenance. It cannot fix a compiler bug. The VM, host C code, board support package and drivers are trusted. Separate process memory blocks contain ordinary exhaustion and language faults. A native memory error can cross all of them. Apps have no instruction for raw addresses, arbitrary C calls or self-modifying bytecode. Hostile downloads must not be admitted until the device-side typed verifier of section 18 exists and has been reviewed.

## 4 Language

The language starts from the Standard ML core [L1] and keeps its syntax where it fits. It is a dialect with a small Basis. The differences below are deliberate.

```sml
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
```

### Differences from Standard ML '97

| | Items |
|---|---|
| Added | Sized integer types. The `result` datatype in the initial basis. `region` blocks, `at` placement and the `local` type qualifier (section 5). Bit syntax `<<…>>` and `parse` (section 7). Function annotations `@noheap`, `@noalloc`, `@nosuspend`. Processes and typed mailboxes in the Basis (section 12). |
| Removed | Exceptions (`exception`, `raise`, `handle`). Polymorphic equality and equality type variables. `real`. `abstype`. Functors and sharing constraints (later). User fixity declarations (later). |
| Changed | `int` is 32-bit and overflow is a fault. `=` and `<>` apply to scalars and nullary enums only. A non-exhaustive match is a build error. `<<` and `>>` are tokens; shifts are named functions. Record field selectors need a statically known record type. A top-level `val` binds a constant. |

### Static and dynamic rules

- Call by value. Operands and fields are evaluated left to right.
- Hindley–Milner inference with the SML value restriction, let polymorphism and monomorphic recursion inside a recursive group. Arithmetic operators are overloaded over the integer types and default to `int`. A numeric overload that stays ambiguous needs an annotation.
- Algebraic datatypes, tuples, closed records, lists, pattern matching, first-class functions, ref cells, mutable arrays and fixed byte buffers. A match subject is evaluated once and the first successful clause wins. Guards are not part of the language; use `if` in the clause body. Redundant clauses are reported.
- Functions are curried as in SML. A call that supplies every argument of a known function compiles to a direct multi-argument call. A partial application allocates a closure in the heap by default, and `@noheap` reports it. To place the closure in a region, it is written as a `fn` with `at r` (section 5).
- Structures, signatures and opaque ascription are elaborated statically and leave no runtime trace. Abstract types hide the constructors of grants, buffers and views, so an app cannot forge them.
- Deep equality and ordering on variable-sized data are named library routines that charge fuel as they traverse. An apparently constant `=` therefore never hides an unbounded traversal.
- A top-level `val` binds a constant expression: literals, constructors, tuples, records and byte-string literals over other constants, and functions. Constants live in the image. There is no mutable global state. A process creates its state and passes it along its loop, as an Erlang process does.
- There are no first-class continuations, GADTs, dynamic field lookup, reflection, finalizers or implicit lazy evaluation.

### Failure model

Expected failures are values. `option` and `('ok, 'err) result` with `Ok` and `Err` carry them, and resource operations return `Busy`, `Timeout`, `TooLarge`, `Full`, `Closed` or `Stale` as appropriate. There is no one error type. The signature of each operation declares a datatype that lists exactly the errors the operation returns, such as `sendError` (section 12) and `Buffer.buildError` (section 7), so a match on a result names that operation's cases and no others. A handle that has gone stale or been revoked is an ordinary error, because recovering a device is normal operation.

Everything else is a **fault**. A fault cannot be caught by SMLMicro code. It stops the process, records a report and hands control to the supervisor policy of section 12, which may restart the process or its whole app. This is Erlang's "let it crash" discipline.

| Fault | Raised when |
|---|---|
| `Overflow` | Checked signed arithmetic or a faulting conversion leaves its range. Includes the signed minimum divided by −1 and a shift count outside the width. |
| `DivideByZero` | Zero divisor |
| `Bounds` | Index or slice outside an array, buffer or view. In a bit builder: a size that is negative or above its `max`, a value whose length differs from its size, a little-endian integer or a `bytes` field that does not start on a byte boundary, a value for a destination of whole bytes that does not end on one (section 7). |
| `RegionLimit` | A region allocation exceeds the region ceiling or the process scratch, or more regions are open than the process has region marks |
| `HeapLimit` | Live data plus the request exceeds the heap space after a collection |
| `ObjectTooLarge` | A heap object would exceed the object size cap (section 6) |
| `StackLimit` | A call needs more frame stack than the process reservation |
| `LoanExpired` | A loaned buffer was held past its host deadline |
| `Quota` | A fixed table (timers, pending requests) is exhausted by an operation with no error result |

### Numbers

| Source type | Representation and operations |
|---|---|
| `int`, `i32` | The same signed 32-bit type. Addition, subtraction, multiplication and negation are checked. Overflow is a fault. |
| `u8 u16 u32`, `i8 i16` | One canonical zero- or sign-extended slot. Packed in specialized arrays. No implicit mixed-width arithmetic. Unsigned arithmetic is modular. Checked and saturating variants are named. |
| `word`, `byte` | Aliases of `u32` and `u8`. Decimal literals default to `int`, `0w` literals to `word`. The expected type may narrow a literal that fits. |
| `u64 i64` | Two consecutive slots, low word first. Required for host timestamps. Addition, subtraction, comparison and conversion are instructions. Multiplication and division are helper routines with their own charge. |
| `bool` | Canonical 0 or 1. Never interpreted as a reference. |
| `unit` | One value and no slots (section 6). |
| `f32` | Later. An optional IEEE binary32 profile behind an image feature bit. |

`quot` and `rem` truncate toward zero. `div` and `mod` floor. Shift counts that are negative or not less than the width are rejected at compile time when constant and fault otherwise. Conversions follow one naming rule in every integer structure: `toU16` and its siblings return `option`, `fromInt` faults with `Overflow` when the value does not fit, and `truncate` keeps the low bits and is the only way to drop high bits. The C implementation performs wrapping arithmetic on unsigned types and tests before any operation that would be undefined in C.

### Effect annotations

The compiler infers a conservative effect summary for every function and closure after lowering, when boxing, closure conversion and instrumentation have made every allocation visible. Summaries join over all possible callees until stable. An annotation is a build-time obligation on that summary.

```sml
@noalloc @nosuspend
fun filter (sample : u16, previous : u16) : u16 =
  U16.fromAverage4 (sample, previous, previous, previous)
```

| Annotation | Obligation |
|---|---|
| `@noheap` | No collected allocation, including hidden closures and temporary boxes. Region allocation is permitted. |
| `@noalloc` | Also no region allocation, pool acquisition, process creation or implicit copy into new storage. Fixed frame use is reported separately. |
| `@nosuspend` | No `receive`, which is the only operation that waits. Fuel preemption remains possible. |

A violation prints the path, for example `rx → decode → List.map → cons allocates on the heap`. An import with no declared summary counts as the worst case.

`@bounded(n)`, a proved maximum fuel cost, is later work. Its first form covers only functions whose call graph is acyclic and whose primitives have constant cost. Even then a fuel bound is a bound on logical work under declared primitive costs, never a proof of cycles or interrupt latency. [T3] [T4]

### Hardware access

No integer in a program becomes an address. Every hardware effect goes through an import generated from the board manifest (section 13). There are two kinds: native operations written in C, and, for simple registers, accessors that the build generates from a reviewed register description. Time-critical interrupt handling and bus arbitration stay in native drivers. Wire records never use C bitfields, native struct padding or unaligned pointer casts.

### Basis

Release 0.1 provides `Int`, `U8` to `U64`, `I8` to `I64`, `Fixed.Q15`, `Fixed.Q31`, `Bool`, `Option`, `Result`, `List`, `Array`, `Bytes`, `Bits`, `Buffer`, `CRC`, `Time`, `Timer`, `Process`, `Service`, `Store` and `Log`, plus the structures generated from the board manifest and the app manifest. `Vector` and `Ring` follow later.

`Result` and `Option` have the usual combinators (`map`, `bind`, `mapErr`, `withDefault`). The compiler inlines them, so they add no closure and are usable on `@noheap` paths; a use that would allocate is reported like any other. Fixed-point types define saturating addition and subtraction, widening multiplication, multiply-accumulate, explicit rounding modes and saturating narrowing, with reference vectors for the boundary values: Q15 −1 times −1 saturates to the largest positive value.

Text is immutable validated UTF-8. Byte strings are a separate type, and indexing bytes never invokes Unicode processing. Formatting and Unicode tables link only on demand.

Elapsed durations and absolute monotonic instants are distinct abstract types. A timer delivers a message to its owner's mailbox (section 12). A periodic timer coalesces missed ticks and reports the count (section 12). That is the only policy in 0.1. A periodic timer advances from the scheduled deadline, not from the wakeup time, so it does not drift.

## 5 Regions and locality

**A region is a bounded scope with one reclamation point.** Each process has a private contiguous scratch reservation that is used as a stack of regions. Entering a region saves the bump offset and installs a checked ceiling. Leaving restores the offset. Nothing is traced or finalized on exit. [M1] [M2] [M4]

```sml
fun summarize input =
  region r limit 512 in
    let
      val tmp = Array.newIn (r, 16, 0w0 : u32)
      val _ = Histogram.fill (tmp, input)
    in
      Histogram.maximum tmp
    end
  end
```

The result is a scalar. `tmp` dies on exit. An array of 16 words occupies 68 bytes including its header. `limit` is an upper bound in bytes, including headers and padding. It reserves nothing. A nested region takes the minimum of its parent's ceiling and its own. A process has a fixed number of region marks, 16 in 0.1 as an engine configuration value, and opening one more is a `RegionLimit` fault.

This section states the rules in prose. Their normative form is the Strata specification `spec/locality` (section 18), which derives the verdicts below from facts about a program and is the reference that the compiler's checker is tested against. The rules are checked on the core program, described under "What the rules are checked on" below, and the facts are a print of it. The scope of region names is a rule of the type checker and is not in the specification. The gate note `docs/gates/g5-locality.md` gives the reasons for the rules, the contract on the facts and a written argument that the rules are sound.

### Placing an allocation

An allocation goes to the collected heap unless the source says otherwise. There are two ways to say otherwise.

- `e at r`, where `e` builds an object, allocates that object in region `r`. Objects are built by applying a constructor of a boxed datatype, by `ref` and by a `fn` expression. A bit builder reaches a region only through a build function such as `Bytes.buildIn` (section 7), so `at` does not apply to one. A tuple or record is not an object (section 6), so `at` on one is an error that says so. To place a group of values, declare a datatype for it.
- A library function whose name ends in `In` takes a region as its first argument and allocates its result there, for example `Array.newIn (r, n, init)` and `Bytes.copyIn (r, view)`.

**The innermost rule.** The region named in an allocation must be the innermost region open at that point. Inside a function body that is either the nearest enclosing `region` block of that same body or, when the body has no block open at that point, the function's region parameter. The body of a `fn` is a function body of its own and does not see the regions of the function that contains it. A region passed in a call must be the caller's innermost region by the same rule, and a function has at most one region parameter. It follows that every local value a function receives lives in the region it was handed or in an older one, so an object allocated in the region parameter may hold any local argument. The rule is checked statically. It exists because scratch is one bump stack: an object placed in an outer region while an inner region is open would sit above the inner mark and be freed with it.

**A region is not a value.** A name of type `region` is a compile-time capability with no runtime representation. It is used only after `at` and as an argument of a call, and it is in scope only in the function body that binds it: not in a `fn` written in that body and not in a `fun` declared in it. So it cannot be stored, returned, or captured by any closure, whether the closure lives in the heap or in a region. The type checker reports a use that would need it, with the advice to pass the region at the call that allocates. A closure that needs to allocate takes a region parameter and is handed the caller's innermost region at each call. Without this rule a closure created under an outer region could be called while an inner region is open and would allocate above the inner mark. A partial application is a closure like any other. For `fun copy r x = …`, the expression `copy r` stands for `fn x => copy r x`, which names `r` inside a `fn`, and is rejected, whether or not an optimizer could remove the closure. `copy r input` and `(copy r) input` are the same call with all its arguments and are accepted. `choose tmp` with a region value `tmp` is a heap closure and is rejected too, unless it is written as a `fn` with `at r`. A type variable is never instantiated with `region`.

Allocation that would pass the ceiling faults with `RegionLimit`. `tryNewIn` variants return `option` instead. A failed allocation leaves the bump offset unchanged. There is no silent fallback to the heap.

### What a value may borrow from

Every value of a borrowing type has a **provenance**: the set of origins whose storage it may point into, directly or through its fields. A value with empty provenance is **global**; it reaches only the heap and the image.

One predicate decides which types are tracked. A type **borrows**, and is a **borrowing type**, when a value of it can hold a managed reference or a capability. Byte strings and views, arrays, refs, functions and boxed datatypes borrow, because their values are references. A capability borrows. A tuple, a record or a flat datatype borrows when a component or a constructor argument does, at any depth, and an abstract type or a type abbreviation when its definition does. The predicate is applied to monomorphic types, so a type parameter counts as what it is instantiated with. Every other type is a **data type**: the integer types, `bool`, `unit`, enumerations, slotted handles (section 13), and tuples, records and flat datatypes made only of these. A value of a data type has no provenance, whatever it was computed from, and a `local` mark on it has no effect. A **capability** is the resource that a scoped operation (section 13) hands to its callback when that resource is not a reference already, such as a writer. It borrows whatever its representation, so `writer option` borrows even where section 6 represents it as a tag and a scalar. A type that holds a capability is not sendable. Which types are capabilities follows from the scoped operations of the Basis and of the generated signatures.

| Origin | Kind | Its storage lives |
|---|---|---|
| A `region` block of the current function | Strict | Until the block exits |
| The function's region parameter | Strict | At least as long as the call |
| A parameter marked `local`, including the resource of a scoped operation: a loaned buffer, a writer | Strict | At least as long as the call |
| An unmarked parameter | Open | At least as long as the call |
| The environment of the closure being executed | Open | At least as long as the call |

Every parameter is an origin, so that a summary can say which arguments a result points into. The origins are of two kinds. A value with a **strict** origin in its provenance is **local**. An **open** origin stands for something the caller supplies, which may be global or local, so inside the function the value is as global as the argument turns out to be.

Several operations need a global value: storing into the heap or into any mutable field, capture by a heap closure, and passing to a parameter that is retained. Given a local value, such an operation is rejected. Given a value whose provenance holds only open origins, it is allowed, and the function's summary records that it **retains** those parameters, or the environment. A caller may then pass only global arguments there. A `local` mark on a parameter of a function definition makes the parameter strict, and so is a promise that the compiler checks against the body: the function does not retain that argument.

The invariant that the rules maintain: **every reference reachable through a live value denotes storage that outlives every permitted use of that value.**

Provenance is tracked for each component of a tuple or record, at any depth, because those are aggregates and never objects (section 6). Binding `(a, b)` to a name and projecting the first component again gives exactly the provenance of `a`. A function whose parameter is a tuple or record has one parameter position for each component, however the argument is written at the call, and a function whose result is a tuple or record has one result position for each component in the same way. The positions are the **leaves** of the type: what is left when abstract types and type abbreviations are replaced by their definitions, type parameters by what they are instantiated with, and tuples and records by their components in the order of section 6. `unit` is the empty tuple and has no leaf. A mark written on a tuple, a record, a type parameter or an abstract type applies to every leaf it expands to. This one expansion numbers positions wherever they are numbered: in a definition, a call, a function type and an ascription. A datatype value, flat or boxed, is one value: it has the union of the provenances of its fields, and a field taken from it has the provenance of the whole. Where control-flow paths join, the provenances are united, component by component.

1. **Allocation.** A value built `at r` has the origin of `r` together with the provenance of every part stored in it. An object allocated in the heap may contain global values only. An `…In (r, …)` function is called like any function that takes a region, and its result has the origin of `r` by the rule of that call: rule 3 when the function is written in SMLMicro, rule 8 when it is a Basis primitive.
2. **Closures.** A closure has the provenance of everything it captures, plus the origin of `r` if it is built `at r`. A heap closure captures global values only. The summary of a closure's body says whether a call may retain something from the environment. If it may, every capture must be global wherever the closure is built. Otherwise `(fn () => cell := tmp) at r` could be passed to a parameter that promises not to retain it, and would still store `tmp` in the heap when called. The environment is one origin: a body that may retain any capture makes every capture global, and a result that may be any capture borrows from all of them. A closure whose body mentions the closure itself counts itself among its captures, and the members of a recursive group count each other. So a recursive closure built in a region can retain nothing from its environment; that is conservative and accepted for 0.1.
3. **Direct calls.** The compiler infers a summary for every function, as a fixpoint over the whole program. The summary says, for each parameter and for the environment, whether the function may **retain** it, in the sense just defined. It also gives, for each result position, its **borrow set**: the parameters, the environment and the region parameter that this component of the result may point into. So `fun swap (x, y) = (y, x)` has a first result that borrows from its second parameter only. A local argument may be passed only to a parameter that is not retained. Each result position of a call has the provenances of the arguments in its borrow set, where the environment stands for what the called closure captured, a recursive closure counting itself among its captures, and the region parameter for the region passed. So a call of `(fn () => banner) at r` with a global `banner` gives a global result.
4. **Indirect calls.** A function type carries a `local` mark on each parameter position and each result position, and says whether a call through it passes a region. A call through a value of that type treats the marked parameters as not retained, and a result position marked `local` as borrowing from every argument at a parameter marked `local`, from the closure itself and from the region argument. A function may be used at a function type only when its summary is at least as strict: it retains no parameter that the type marks `local`, and if its result can borrow from a parameter that the type marks `local`, from the environment of a region closure that holds a local value or a value with an open origin, or from the region parameter, the type marks that result position `local`. A heap closure's captures are global already, the enclosing function having retained them, so `fun const x = fn () => x` fits `unit -> bytes`; the same holds, by rule 2, for a region closure whose body retains its environment. A parameter that the type leaves unmarked receives global values only, so a result that borrows from it is still global: `fn x => x` fits `bytes -> bytes`. So a function that accepts local arguments can stand in for one that expects global arguments, and never the reverse. A `fn` expression takes its marks from the type expected of it and is checked against them. Between two function types that already carry marks, the marks must be equal in 0.1. A name bound by `val` directly to a `fn` expression is a known function, as a name declared by `fun` is: each call of it is a direct call under rule 3, whatever type is written for it, and the type of the `fn` governs its closure where that is used as a value. An alias of a known function, `val g = f`, is a function value, and a call of it goes through its type. Marks are part of a function type, and two types are equal only when their marks are equal at every depth: a function type inside a datatype field, a tuple, an `option`, a ref, an array or another function type must match exactly. A mark on a position of a data type is not compared. No separate comparison of marks is made, so none can be left out: types are compared wherever a value enters or leaves a type, at constructor application and pattern matching, at stores and loads of refs and arrays, at the instantiation of a polymorphic binding, and at ascription. A summary meets a type in two places only: where a `fn` expression builds a function value, and where a structure is ascribed a signature. So `Thunk f` is rejected when `Thunk` carries `unit -> bytes` and `f` returns a region value.
5. **Leaving a scope.** No component of the result of a `region` block may have that block in its provenance. An escape is reported once for each block that the value borrows from and would outlive. The language has no exceptions, so a block is left only through its result or by a fault, and a fault ends the process with all its regions. Each result position of a function may have only parameters, the environment and the region parameter in its provenance, and those become its borrow set.
6. **Mutation.** A mutable field, that is an array element or the contents of a ref, holds global values only, wherever the object lives. This rule, not rule 1, decides what a ref or an array may hold: `ref v at r` needs a global `v`. Comparing origins would not make a weaker rule sound: two local parameters can have different lifetimes in the caller.
7. **Sending.** A local value of a sendable type may be sent. `send` copies it in one atomic step (section 12), and its message parameter is marked `local`, so this is rule 3 and no exception to it.
8. **Types and signatures.** Polymorphic functions are checked on each monomorphic instance. A signature used for opaque ascription states the `local` marks, and an unmarked parameter is taken as retained and an unmarked result as global. Ascription checks the implementation's summary against the marks by the rule for indirect calls, leaf by leaf of the implementation's types: an abstract type in the signature stands for its definition, so with `type t = int * bytes` the signature `val pack : local bytes -> t` leaves the second result position unmarked, and a `pack` that returns its argument there is rejected. A signature hides types and not the number of arguments a function is declared with. A function declared with `n` arguments is called with `n` arguments in one direct call by every client, and its specification is read as one contract for that call: the parameter positions are the leaves of its first `n` argument types and the result positions the leaves of what remains. A use with fewer arguments builds its closure on the client's side and is checked there. A binding that is not a known function is a function value through the signature as well, and its type is compared by type equality. Marks cannot say that a result lives in the region argument without also borrowing from the other local arguments, so a call through a signature is conservative on that point. A Basis function written in SMLMicro is checked through its body like any other function, so `List.map`, which passes each element of its list to the function it is given, retains the list when that function may retain its argument. A Basis primitive and an import are native functions. Each is called like any function and its marks are its summary, read as for a call through a function type with one difference: a marked result of a native function that takes a region borrows from that region alone, because such a function returns storage that it allocates there and nothing of its arguments. So `Bytes.copyIn (r, view)` is local to `r` and does not borrow from `view`, and the summaries of the `…In` primitives are exact. The marks stand for an obligation on the native code, which is to keep what every step of a program keeps, at every point where the process can be observed. It allocates only in the heap and in the region passed, what it builds in the region refers only to the heap, the image and open regions, and what it puts in a heap object or a mutable field is global. When it returns, no native state refers into a region, to an argument or to anything the function allocated. Its result reaches what the marks say: nothing local at an unmarked position, and at a marked position the region passed, or what the marked arguments reach when it takes no region. Every other object is as it was. And it runs program code only as a scoped operation (section 13). A notation for summaries in signatures is later work.

```sml
val fill    : local u32 array * local bytes -> unit      (* neither argument is retained *)
val newIn   : region * int * 'a -> local 'a array        (* result lives in the given region *)
val slice   : local bytes * int * int -> local bytes     (* result borrows from the argument *)
```

| Program | Verdict |
|---|---|
| A region object points at a heap object | Allowed. The collector traces that field. |
| A heap ref or heap closure retains a region object | Rejected, including through arrays and abstract functions. |
| An inner object points at an object of an enclosing region | Allowed. The reverse cannot be constructed. |
| A region block returns a slice of its own allocation | Rejected. Copy first. |
| `first (outer, tmp)` returns its first argument, and `tmp` is in the current region | Allowed to leave the region: the borrow set of `first` is its first parameter only. |
| A closure built in a region captures a region value and returns it when called, and the result of the call leaves the region | Rejected where the result leaves: it borrows from what the closure captured, which belongs to the region. The call itself is allowed, and its result may be used inside the region. |
| `val (_, a) = swap (outer, tmp)` with `fun swap (x, y) = (y, x)`, and `tmp` is in the current region | `a` is allowed to leave the region: the second result of `swap` borrows from its first parameter only. |
| A closure captures the name of a region | Rejected. |
| `fun lengthLater x () = Bytes.length x` is passed where `local bytes -> (unit -> int)` is expected | Rejected: used one argument at a time, it builds a heap closure that holds its first argument. |
| A writer is stored in a ref, captured by a heap closure or returned by its callback, by itself or inside a datatype, as in `SOME w` and `Err w` | Rejected, whatever the representation of a writer. |
| `val pack : local bytes -> t` is ascribed to a `pack` that returns its argument inside the abstract `t` | Rejected at the ascription: the result position that holds the argument is unmarked. |
| `fun later b () = …` behind `val later : local bytes -> unit -> int`, used as `M.later tmp` with a region value `tmp` | Rejected: the function is declared with two arguments, so the use builds a heap closure in the client that holds `tmp`. `M.later tmp ()` is one call and is allowed. |
| `List.map (fn x => x) xs`, with `xs` a list in the current region that holds region values | Rejected: `List.map` is checked through its body, and it retains a list whose elements it passes to a function that may retain them. Over a region list of integers it is allowed, and its result is global. |
| A loan callback returns a slice of the loaned frame | Rejected: every loan interface gives its callback a global result. |
| A local value is stored into an array, in any region | Rejected. Store an offset into a retained owner instead. |
| A local value of a sendable type is sent in a message | Allowed. The message is a copy. |

A violation is reported with the origin of the value, the operation that retains it and a suggested copy destination.

**No implicit promotion.** `Bytes.copyHeap view` and `Bytes.copyIn (r, view)` name the destination and pay for the copy. 0.1 copies flat data only.

### What the rules are checked on

The verdict is taken once, on the **core program**: the program in the core IR (section 8) as monomorphization leaves it, before any optimization. Four properties of the core program are what let the rules above be stated without special cases.

- **Every function value is built by a `fn` expression, at one type.** `fun f p1 … pn = e` defines known code of `n` arguments, and `f a1 … an` is one direct call that builds nothing and is checked with the summary of `f`. Parentheses do not end an application, so `(f a1) a2` is the call `f a1 a2`; a type constraint or any other expression between the name and an argument does. Every other use of the name stands for the `fn` expressions that Standard ML defines it to be: `f a1 … ak`, with fewer arguments, evaluates them and is then `fn x => …`, one `fn` for each argument still missing, the last of which makes the call. Each is a closure like any other, in the heap by default, and rules 2 and 4 apply to it where it is written. A function of several arguments is thus checked one arrow at a time wherever it is used one argument at a time, and its summary is used for nothing but a call with all its arguments. The combinators of `Result` and `Option` (section 4) are expanded where they are called before the check, and an argument that is a `fn` expression becomes part of the calling function: it builds no closure and captures nothing. An argument written `(fn …) at r` is an explicit allocation and is built. A region name inside a `fn` given to a combinator is out of scope as in any `fn`, because the type checker reads the program as it is written.
- **A value is a leaf.** Tuples and records are spread into their leaves by the expansion above, and the leaves of a parameter list or of a result are numbered in the component order of section 6. Parameters, results, captures, joins and the results of `region` blocks are leaves, which is all that provenance by component means. A leaf of a data type takes no part. A type has at most 256 leaves, the number of slots in a frame (section 9), counting a leaf that occupies no slot as one, and at most 4,096 nodes: its tuples, records, arrows, applied type constructors and type names, `unit` included, once abbreviations and abstract types stand for their definitions. The second bound is there because a tuple of `unit` has no leaf and a function type is one leaf, whatever their size. Both counts are computed from the counts of the parts with checked arithmetic, and a type over either bound is rejected with a diagnostic before anything walks, expands or compares it.
- **Every value has exactly one definition**, which names everything the value is made from: a parameter, a slot of the environment, an allocation with its parts, a value made from no value of a borrowing type (an image constant, or a flat datatype value whose fields are all data), a copy, projection or join of other values, a result of a call, or a result of a `region` block. The allocations are those of the language: a constructor of a boxed datatype, `ref` and `fn`. A Basis primitive is called, and what it returns is the result of a call. The closures of a recursive group are built in one step. No value is global for want of a statement about it.
- **Types are explicit, marks included.** A function value is therefore called only at the type it was built at.

The compiler validates the core program on every build, before the check reads it: every use of a value follows its one definition and lies in its scope, in the same function and inside the `region` block the definition lies in; a region named by an allocation or passed in a call belongs to the same function; every operand has the type its position requires; a closure captures exactly what its body uses; a call passes exactly what its callee takes; and code has the positions of the type it is built or ascribed at. A failure is a compiler error, not a diagnostic about the program.

The facts that `spec/locality` takes are a print of the validated core program, one row for each definition and each operand. The specification checks the integrity of a set of facts before it gives a verdict. It refuses a value with no definition, with two, or whose definition depends on the value itself other than through the captures of a recursive group; a call with an operand missing or one too many, or with the environment of another code; a value, a block or a region of another function; a value used outside the `region` block it lies in; code whose positions are not those of the type it is built or ascribed at; and a function value whose function type is not the same at both ends of an edge that hands it on, a call through a type and a call of a native function among them. Such a set gets a finding and no verdict. Integrity is not agreement with the source. The facts carry marks and the function type of a function value, and no other type, and a set with one branch of a join, one store or one field of an object left out is the print of another program. That the facts describe the program that was written rests on three things outside them: validation, which compares every type; one enumeration of the definitions and operands of the core IR, which validation, the checker and the printer all read; and the reference evaluator, which runs the typed tree, shares nothing with the core program, and reports an operation on a value of a region or of a scoped resource that has ended (section 18).

**After the verdict.** The verdict is taken once, and the rules are not run again on the lowered program. A correct transformation can make them stricter: a call through an unmarked type makes its caller retain the argument, which is what makes the argument global, and the same call made direct after inlining retains nothing. What the verdict relied on is which region each operation uses and how long each region lasts, and lowering keeps both. The emitted code has no region operand: an allocation in scratch is taken in the innermost region open. So a region stays a name in the lowered program, as it is in the core program: an allocation `at r` and a call that passes a region carry it as an operand, no pass makes or changes such an operand, and inlining replaces a callee's region parameter by the region the call passed, as it replaces every parameter. Lowering then keeps four properties, and the lowered program is validated for the first three (section 8). *Region identity:* the region an operation names is the innermost one open where the operation stands. A position alone would not show this: an allocation moved into an inner region still stands in an open region, and its result still has the right length after that region is released. *Extent:* region entries and exits are paired and nested on every path, and a value of a borrowing type defined between an entry and its exit is used after the exit only as a result that the exit names. *Frame replacement:* a call becomes a tail call only where the function has left every region it entered; region marks belong to the process and no call touches them (section 9), so this is what makes a block be entered and left by one activation. *Effects:* an allocation in a region and a call that passes a region are executed on the paths on which the core program executes them, once and in order; no allocation is added, none is moved between the heap and a region, and an allocation in a region is never removed. A failure of the validation is a compiler error. The fourth property is a property of paths and is tested: the bytes a region uses are those of its explicit allocations, and every test program gives the same results with every optimization off and on. That lowering computes the values the core program computes is the business of the differential tests (section 18).

### A loan is a region

A loan is a buffer borrowed from a driver or a pool for the duration of one callback. The VM implements it as a region that the program did not write (section 13): it opens a region, places a small loan descriptor in it, calls the callback with a view whose owner is that descriptor, leaves the region, and returns the buffer.

The lifetime of a loan therefore follows from the rules above with nothing added. The loaned view is a local parameter of the callback. Every loan interface declares a callback whose result is global or scalar, so by rule 4 a callback that returns something borrowed from the loan does not fit the interface. By rule 6 nothing borrowed from it is stored in an older object. By the innermost rule everything the callback allocates in scratch lies above the loan's mark and is released with it. What it allocates in the heap holds global values only, and so nothing of the loan. A loan callback must also be `@nosuspend`, which is a separate obligation checked from its effect summary.

**Every scoped operation is confined the same way.** A writer (sections 7 and 13) is a capability that a scoped operation hands to its callback at a parameter marked `local`. It is a strict origin of the callback, as a loaned view is, and rules 1 to 6 keep it inside the callback with nothing added: it cannot be placed in a heap object, captured by a heap closure, passed to a parameter that retains it, stored in a ref or an array, or returned. A type that holds a capability is not sendable, so rule 7 does not reach it. This holds whatever slot represents a writer, and for a writer inside a flat datatype as for the writer itself: `SOME w` and `Err w` have the provenance of `w`. A function that takes a capability marks that parameter `local`; an unmarked parameter would be taken as retained, and no caller could pass a writer to it. Three properties of every scoped interface are checked when the compiler reads it, because the argument rests on them: every parameter of its callback that has a borrowing type is marked `local`, since whatever a scoped operation hands to its callback lives in the region of the scope; no result position of the callback is marked `local`; and the callback takes no region, the program having no name for the region of a scope. Checking the generation of a handle when it is used (section 13) is a second line and not what confines a writer.

### Tail calls and loops

A call inside a `region` block is not a tail call, because the block must still be left.

- **Build error.** A cycle of direct calls in which the recursive call is the last thing a `region` block does, and the block is the last thing the function does, directly or through further blocks that are each last, keeps one more region open for every iteration. The compiler rejects it and prints the rewrite: end the block, then call. The rule is syntactic. It also rejects a recursion of this shape that would have ended, and it does not see one written any other way.
- **Warning.** A tail call that passes the function's own region parameter is a proper tail call, but its allocations accumulate in the caller's region. The compiler warns when a recursive cycle allocates in a region parameter.
- **Standard loop.** `Process.serve (mailbox, state, handler)` receives one message at a time, opens one region per message, passes it to `handler` and carries the returned state, which must be global, into the next iteration. It is the recommended shape of a process and it cannot leak a region.

A proper tail call never becomes growing recursion silently. The build error covers cycles of direct calls. Recursion through a function value, and recursion inside a `region` block that is not a tail call, are not found statically. They end in a `RegionLimit` fault when the region marks are used up, or in `StackLimit`.

### Waiting, preemption and retention

Fuel preemption may interrupt any scope. The regions and everything in them stay with the paused process.

A process may wait in `receive` while regions are open. Its scratch is private and simply stays reserved. Two consequences are part of the memory model:

- The collector treats every object in an open region as live. A heap object that is referenced only from a dead scratch object stays allocated until the region exits. The compiler warns when a `receive` can be reached with a region open that holds heap references, and the profiler reports the heap bytes retained through each region and allocation site.
- A process that is waiting is not collected. Its heap is collected only after it resumes and reaches a collection point of its own (section 6).

A process cannot wait while it holds a loan, because loan callbacks are `@nosuspend`.

### Resource faults are outside the reference semantics

`RegionLimit`, `HeapLimit`, `StackLimit` and `ObjectTooLarge` depend on what the compiler removed and how it laid data out. The reference evaluator (section 8) therefore runs without resource limits. The differential contract is that the VM either agrees with the evaluator on results, output and language faults, or stops earlier with a resource fault. It never produces a different result. An operation whose result depends on a resource, such as `tryNewIn`, a `send` that returns `Full` or a `spawn` that returns `NoSlot`, is an input to the evaluator, taken from the recorded run of the VM.

Resource behavior is tested against the compiler's own report. An explicit `at r` or `…In` allocation is never removed by the 0.1 compiler, so the bytes a region uses are exactly the documented sizes of its explicit allocations, and the report states them.

### Placement report

Every build lists each allocation site with its destination, static size where known, provenance and the reason for the choice. This is the "explain why" of section 1.

Later: the compiler places a heap allocation in the enclosing region automatically when it can prove the value does not escape and its size and count are bounded. A mutable region object that may hold references provably older than itself, and borrow sets written in signatures, are considered if the rules above prove too restrictive in practice.

## 6 Values, objects and collection

### Slots

Frames hold unboxed machine scalars in typed 32-bit slots. The compiler monomorphizes polymorphic functions and then merges functions whose code and layouts are identical. Integers keep their full width, with no tag bits. The compiler knows which slots hold references, and the collector never guesses.

Several kinds of value occupy more than one slot: `u64` and `i64` (two slots), views (three slots), flat datatypes, and tuples and records. A tuple or record is an aggregate of its parts and not an object. In a frame it is spread over their slots, and inside an object its slots are stored in line. Tuple components are in position order and record fields in label order, numeric labels by value before the others by byte comparison, so one record type has one layout. The same component order numbers the parameter and result positions of section 5. `unit` occupies no slot and is no position. The only objects are boxed datatypes, refs, arrays, byte strings and closures.

### Representation of datatypes

The representation of every datatype follows from one algorithm, applied to the monomorphic datatype declarations in dependency order. A recursive datatype must be regular: a declaration such as `datatype 'a t = Stop | More of ('a * 'a) t`, whose instances never close, is rejected. Its normative form is the Strata specification `spec/layout`, which also holds the layout vectors.

1. A datatype that takes part in a recursive cycle is **boxed**. A cycle runs through constructor payloads, tuples and records. An occurrence under `ref`, an array or a function type is already a reference and makes no cycle. An instance of `option` is never boxed by this step, and every cycle contains some other datatype, because `option` cannot be recursive by itself. It is represented by the later steps, so in `datatype node = Node of u32 * node option` the type `node` is boxed and `node option` is a nullable reference.
2. Otherwise each constructor's payload is expanded into slots: a scalar is one slot, a reference one slot, a 64-bit integer two, a view three, `unit` none, and a tuple, record or flat datatype contributes its own slots in order, a nested tag slot included. A constructor whose payload has no slots counts as nullary.
3. The datatype is **flat** when no payload needs more than three slots and every slot position holds the same kind, scalar or reference, under every constructor that uses it. No slot is reordered to make this true.
4. A flat datatype is a tag slot followed by as many payload slots as its widest constructor. The tag is slot 0 and the payload starts at slot 1. A flat datatype with one constructor has no tag slot: it is represented exactly as its payload, nullability included, and occupies no slot when that constructor is nullary. Constructing a value writes every slot: slots a constructor does not use are zero if scalar and null if reference. The collector treats reference slots of a flat datatype as nullable.
5. Two cases use one slot. A datatype with two or more constructors, all nullary, is a scalar. `option` of a type represented as one non-nullable reference is a nullable reference, with null for `NONE`. Only `option` is treated this way: a user datatype of the same form is a tag and a reference, and so is `option` of a nullable reference.
6. Every other datatype is boxed: an object in the heap or a region, with image singletons for its nullary constructors.
7. Constructors are numbered from zero in declaration order. That number is the tag of a flat datatype, the value of a scalar one and the tag in the shape of a boxed one.

Flatness is a property of the representation, not of the type. An abstract type is represented as its implementation is.

| Datatype | Representation |
|---|---|
| `u32 option` | Flat: tag, scalar |
| `(unit, sendError) result` | Flat: tag, scalar |
| `Left of u32` or `Right of u32 * u32` | Flat: tag, scalar, scalar |
| `Data of bytes` or `Retry of bytes` | Flat: tag, reference, scalar, scalar |
| `Empty` or `Pair of bytes * u32` | Boxed: four payload slots |
| `Value of bytes` or `Error of u32` | Boxed: position 1 is a reference under one constructor and a scalar under the other |
| `End` or `Next of c`, defining `c` | Boxed: recursive |
| `Node of u32 * node option`, defining `node` | `node` is boxed, `node option` is a nullable reference |
| `u32 option option` | Flat: tag, tag, scalar |
| `Span of u64 * u64` or `Point of u32` | Boxed: four payload slots, although every field is a scalar |

### References and views

A managed reference is a 32-bit byte offset, a multiple of four.

| Bit 31 | Base |
|---|---|
| 0 | The process's own memory block, which contains its heap pair, frame stack and scratch. The collector and debug checks tell heap from scratch by range. |
| 1 | The image constant segment. References inside it must stay inside it. |

Offset zero is reserved in both, and the all-zero word is null. Null appears only in slots declared nullable. Offsets keep the object layout identical on 32-bit devices and 64-bit hosts and make images position independent. Whatever its value, a reference cannot denote another process's memory. A process block is physically contiguous in 0.1 (section 14).

A **view** is an owner reference, a bit offset and a bit length. The owner is always a managed reference to an object, and the object's shape says how its bytes are reached:

| Owner | Bytes are |
|---|---|
| Byte object in the heap or a region | In the object |
| Byte constant | In the image |
| Loan descriptor, in the region the loan opened | In a pool block. The descriptor holds the block index, its generation and its length. Every instruction that reads through it checks the generation first. |

A view's logical value is given by its offset and length. The bits around it in the owner are not part of it, and every consumer masks them. Only an independently owned bit string has zero padding in its last byte. Host handles are a distinct non-reference slot type. The kind of a slot says how the collector treats it and nothing about lifetime: section 5 decides by type which values are confined to a scope, so a capability such as a writer is confined whether a scalar slot or a reference holds it, and so is a flat datatype that holds one. No raw C pointer into a movable object survives a point at which the process can be stopped.

### Object layout

A normal header has bit 31 clear, a 15-bit shape ID in bits 30…16 and the payload size in words in bits 15…0. A forwarded heap header has bit 31 set and the new offset in bits 30…0. A shape table entry gives the tag, mutability, payload layout and either a reference bitmap or an array element description. The bitmap has one bit per payload word. Counting payload words from zero, word *i* has bit *i* mod 32 of bitmap word *i* div 32, set where it holds a reference. A shape of *n* payload words has ⌈*n*/32⌉ bitmap words, eight for the largest object. A packed variable-length object carries one extra payload word with its logical element count, and so does an array whose elements occupy no slot. Objects are four-byte aligned. Size arithmetic is checked. A list cell with one scalar and one link occupies 12 bytes.

A heap object has at most 256 payload words, so that copying one is a bounded amount of work. The count word of a packed object is part of the payload, so a heap byte string holds at most 1,020 bytes. A request for a larger heap object is rejected at compile time when its size is static and is otherwise an `ObjectTooLarge` fault, raised before any collection is attempted. `tryCopyHeap` and the other checked variants return `option`. Larger data belongs in pool blocks or regions. The cap of 256 payload words applies to every object that has a reference bitmap, wherever it lives. An array or a byte string in a region or in the image is described by its element, not by a bitmap, and may be as large as the 16-bit size field allows. A heap space may be smaller than the largest heap object; an allocation that does not fit it is a `HeapLimit` fault.

### Memory is always well formed

At every point where the engine can stop a process, the heap up to its free offset and the scratch up to its bump offset are each a sequence of complete objects: every object has a valid header, and every reference field is null or valid. Five rules establish this.

- A small object, of at most 12 words, is created in one step. Its header and all its fields are written before the instruction ends.
- A larger object is **under construction** until it is complete. Its storage is taken from the reservation but lies beyond the free offset, or beyond the bump offset in a region, so nothing that walks memory sees it. The creating instruction initializes it in chunks of 12 words and keeps its progress in scalar frame slots. Its last chunk also advances the offset, and that is the moment the object exists. No other instruction of the process runs in between, and a process that ends first leaves nothing behind. An array is initialized with its initial value, or with zero or null when it has none. An array of a non-nullable reference type always has one.
- A builder reserves an object of its exact final size before it writes anything. The object is pointer-free, so it is complete from the start even though its bytes are not final.
- A resumable instruction keeps its progress in scalar frame slots and its references in typed reference slots of its frame. The root maps list those slots wherever a collection is possible (below). No hidden continuation holds a managed reference.
- A received message is the one case in which a step creates more than 12 words. The step that takes a message from the mailbox decodes all of it. Its objects, at most 512 bytes together (section 12), are written into free room beyond the free offset, or beyond the bump offset in a region, and the same step advances the offset past all of them. Each object is written whole, from its first word to its last, by a codec table that the verifier has checked against the object's shape, so when the offset passes an object its header is valid and every reference in it is null or valid (section 12). Nothing of a message is under construction between steps. The bound on this step is the message limit, not the 12 words of an allocation, and it is charged as a message step (section 11).

### Collection points and root maps

Allocation is two steps. `RESERVE n` makes sure that n words are available in the active space and starts a collection if they are not. It is the only instruction at which a collection can start. The allocations that follow take from the reservation and cannot fail. The compiler emits one reservation for each straight-line group of allocations. An instruction whose need depends on data computes the need first and reserves before it creates anything: an array of computed length from its length. A receive is not such an instruction. It needs room for the largest decoded message of its mailbox's type, a number of words that the schema states (section 12), and that is reserved like any other fixed amount, before the receive.

A reservation belongs to the frame that made it. It ends at the next call, scoped call or `RESERVE` of that frame. The compiler puts none of these inside a group, and the verifier checks that every allocation is covered by a reservation that is still open. A reservation stays open while a receive waits: nothing writes to the memory of a waiting process, so the room is still there when a message arrives, and the receive takes the objects of its message from it.

So when a collection starts, the top frame of the process is at a `RESERVE` and every frame below it is suspended at a call. Root maps exist for exactly those two kinds of place, and they are separate tables. A map is keyed by PC and kind, where the kind is *reservation* or *suspended call*. A PC counts from the start of the code section and so names its function. The kind is not stored: the collector walks the frames from the top, takes the PC of the top frame from the process and the PC of each frame below from the frame record above it (section 9), and reads the reservation table for the first frame and the suspended-call table for all the others. A record is written once, by the call that suspends the frame, and the PC of a collecting process stays at its `RESERVE`, so a key always describes its frame.

One PC can need both kinds. When a `CALL` is followed directly by a `RESERVE`, the PC of the `RESERVE` is also the continuation of the call. As a reservation, its map includes the slots where the results of the call arrived, for the components of the result that are references and still live. As a continuation, its map lists only slots below the record slot of the call. The collector therefore never reads the record, the arguments, which belong to the callee, or the result slots, which are not yet written. A map lists the live reference slots, and dead slots are omitted so that they cannot keep objects alive.

The verifier checks where every map is placed, so that the collector reads no word outside the frame it visits. A reservation map is keyed by the PC of a `RESERVE` and lists only slots of the frame of the function that holds that PC. A suspended-call map is keyed by the PC directly after a call instruction and lists only slots below the record slot of that call. A table holds at most one map for a key, and a key with no map lists no slot. How the two tables are laid out is settled at the allocation gate (section 20).

The function of a closure receives the closure as its first argument, in slot 0, on every call that reaches it (section 9). That slot is an ordinary reference slot: a map lists it while the function still needs a captured value, and the collector updates it like any other root. No register, hidden slot or cache holds an environment, so nothing is restored after a collection, a return or a tail call.

A map says which slots of its frame hold references. The rules above make the collector apply the right map to the right frame, and they hold for every admitted image. That a listed slot holds a reference is a different fact, about the values the code computes. Compiled code has it by the **layout rule**. Each function has one layout: the count of its parameter words and which of them are references, and the same for its result words. Every edge that enters the function supplies exactly those parameter words, each of them written: a call, direct, tail or through a closure, and the start of a process whose class names the function as its entry (section 9). Every return supplies exactly those result words, and the code and the maps after a call read the results under that layout. The rule follows from typing, because the slots of a value are a function of its type, and the compiler checks it again on the lowered program, the entries of the process classes included, and emits no image that breaks it. Two functions are merged ("Slots" above) only when the image would hold the same for both: the same code, the same last slot, the same layout and the same root maps at every PC. Equal code with equal parameter and result words is not enough, because two specializations can differ only in whether a local slot holds a reference, and then their maps differ. A merged function therefore has one set of maps, and merging changes nothing that the interpreter, the collector or a caller can observe. The structural verifier does not check it. What a wrong word in a listed slot can do, in an image that no compiler produced, is bounded where a reference is followed, by the collector, by every load and by every store, and how a reference word is resolved is settled at the allocation gate (section 20).

### Collection

The first collector is a Cheney copying collector [M3] per process. It compacts, needs no write barrier because the process does not run while it is collected, and costs a second semispace. Heaps are small because each belongs to one process. Every other process, including those of the same app, runs between collector slices. [M5] [M6]

1. **Start.** At a failing `RESERVE` the VM keeps the PC there and marks the process as collecting. The process spends its turns collecting until the collection ends. Messages for it stay in its mailbox.
2. **Roots.** Enumerate the process's frames using the root maps, and every object in its open regions. Scratch is walked linearly by header. Image references and references to loan descriptors are left alone. Region-to-region references need no action because scratch does not move.
3. **Evacuate.** For each root or scanned field that refers to an object in the old space: if the object is already forwarded, store the new offset in the referring slot. Otherwise copy the object in chunks to the free offset of the new space, where it is under construction in the sense defined above. Then advance the free offset, then install the forwarding header, and only then store the new offset in the referring slot. Each of these is a recorded sub-step. The old copy stays intact until the forwarding header is written, so stopping between chunks is safe.
4. **Scan.** Scan the new space breadth-first, evacuating from each reference field, until the scan offset meets the free offset.
5. **Finish.** Flip the active space and retry the reservation once. If live data plus the request still exceeds the space, raise `HeapLimit`. Never collect twice with no progress in between. Ending a process mid-collection discards both spaces without visiting any object.

The collector is an explicit state machine, and its whole state is kept between slices:

| State | Content |
|---|---|
| Phase | Roots, scan, or finish |
| Root cursor | Frame, map entry and slot, or scratch offset and field |
| Scan and free offsets | In the new space |
| Field index | Inside the object being scanned |
| Evacuation in progress | Source offset, destination offset, size, words copied, and the location of the referring slot |

A step copies or scans at most 16 words, or visits at most 8 roots that need no copying. A root that needs an object copied starts an evacuation, and the copying is charged as copy steps of its own. Empty frames, pointer-free objects and root-list traversal are all charged. A pointer-free payload is not traced, but copying it costs fuel. Tests stop the collector after every transition, including the last chunk before the forwarding header is written.

The host holds no managed references in 0.1. Packet payloads and DMA buffers live outside the heap, and external resources belong to host tables keyed by handles. There is no root registration interface and there are no finalizers.

A closed region leaves the root set in constant time. An open region keeps heap objects alive through dead scratch objects until it exits (section 5). If the profiler shows this matters, the remedy is a separate pointer-free scratch range, which is also the cheapest storage for packet and numeric work and is the first collector extension to evaluate. A nonmoving allocator becomes a candidate when peak live data makes the second semispace too expensive (later).

## 7 Binary data

Wire formats are written with Erlang-style segment notation inside ordinary patterns and constructors. Widths and byte order are visible in the source. Compared with Erlang, SMLMicro checks construction ranges and deliberately limits variable widths. [B1] [B2] [B3]

### Syntax

```text
binary   ::= "<<" [segment {"," segment}] ">>"
segment  ::= term ":" format
format   ::= ("u" | "i") width ["be" | "le"]
           | "bytes(" size ["max" constant] ")" | "bits(" size ["max" constant] ")"
           | "bytes" | "bits" | "pad(" size ")"
term     ::= binder | "_" | literal | "(" expression ")"
```

A segment pairs a term with a format. The table lists every legal pair, and any other pair is a compile error that names the form to write instead.

| Format | Term in a pattern | Term in a builder |
|---|---|---|
| `uN` or `iN`, with an optional `be` or `le` | A binder, which gets the value of the field in the smallest type among 8, 16, 32 and 64 bits that contains N bits, with the signedness of the field. `_`, which skips the field unread. An integer literal, which the field must equal. | A variable or a parenthesized expression of the type that the same field binds in a pattern. An integer literal. |
| `bytes(size)` or `bits(size)`, with an optional `max` | A binder, which gets a `bytes` or a `bits` view of that size. `_`, which skips the field unread. | A variable or a parenthesized expression of the type of the format, `bytes` or `bits`, whose length must equal the size |
| `bytes` or `bits` without a size, in the last segment only | A binder, which gets the rest of the subject. `_`. | A variable or a parenthesized expression of the type of the format, which is written whole |
| `pad(size)` | `_` only | `_` only |

A literal is an integer literal. The subject of a pattern is a `bytes` or a `bits` value, and **a `bytes` field needs a `bytes` subject**. A pattern with a `bytes` field over a `bits` subject is a compile error, and the diagnostic names the two ways to write it: a match of the `bytes` value that the bits were cut from, or `bits(8 * n)` for the field, which is a different layout, because a `bits` field may start at any bit and counts its `max` in bits. A pattern with no `bytes` field takes a subject of either type. Inference finds which, and a subject whose type stays ambiguous needs an annotation, as a numeric overload does (section 4). A pattern contains no expression, and its binders are distinct. A builder binds nothing: every name in it is a variable of the enclosing scope, and `_` occurs in it only with `pad`, because every other field needs a value to write. A term has the same type in a builder as the binder of the same field has in a pattern, so a builder puts a frame together from the values that a pattern of the same text takes it apart into.

**Sizes.** A size is written with names, integer literals, parentheses and the checked operators `+`, `-`, `*`, `div` and `mod` of `int`. It contains no function call and no conversion. In a pattern a name is resolved once, when the pattern is compiled. A name that a binder of the pattern has is that binder, which must belong to an earlier field, so a forward reference is a compile error; any other name is a constant. Every size that can fail at run time therefore has a length field to point at. In a builder a name is a variable in scope. A name has an integer type, of any width, and stands for its value, and the size is computed in `int`, whatever the types of the names. A size is **valid** when the value of every name fits `int`, no operation overflows or divides by zero, and the result is neither negative nor above its `max`. An operation overflows when its result, floored for `div` and `mod` (section 4), does not fit `int`: the signed minimum divided by −1 overflows, and its remainder by −1 is 0. A `max` is a constant. An invalid size is a `Length` error in a pattern (Parsing a prefix) and a fault in a builder (Construction).

**Static checks.** A **constant** is an integer literal or the name of a top-level `val` of an integer type (section 4). A size is constant when every name in it is a constant. A term is constant only when it is an integer literal: a variable and a parenthesized expression are not, whatever they hold. Which checks are **static** follows from the text of the layout, check by check.

| Check | Static when | A static failure |
|---|---|---|
| The size of a field | The size is constant | A size that cannot be computed, is negative or is above its `max` |
| The start of a field | Every `bits` and `pad` field before it has a constant size | A little-endian integer or a `bytes` field that starts off a byte boundary |
| The end of a field | Every field up to it, the field itself included, has a constant size | An end that does not fit `int` |
| The value of an integer field | Its term is a literal | A literal outside the range of its field |
| The end of a built value | Every `bits` and `pad` field has a constant size, and the builder has no unsized `bits` field | A value that is not whole bytes, for a destination of whole bytes |
| The length of a built value | Every size is constant, and the builder has no unsized field | A value longer than the largest object of its region or of the heap (Construction) |

A static check is made when the program is compiled, with the arithmetic of the run-time check, and one that fails is a compile error. Every other check is made when the program runs. That is so even where arithmetic shows that the check must fail: in `<<n:u8, _:pad(8 * n + 1), p:bytes(1)>>` the field `p` starts off a byte boundary whatever `n` is, and the pattern compiles, because the start of `p` reads `n`; every input that holds its first byte gives `Bad (Alignment, 0)`. A variable that always holds 40 is checked against its 5-bit field at run time, and so is the term `(39 + 1)`. The compiler may warn about a run-time check that it can show to fail, and may leave out one that it can show to pass. Neither changes which programs compile or what a compiled program computes. A check that is left out changes the fuel the code spends and nothing else, as every choice of the compiler does (section 11).

| Form | Wire semantics |
|---|---|
| `x:u3`, `y:i13` | Bits are taken from bit 7 down to bit 0 of each byte, most significant first. Signed fields are two's complement. |
| `n:u16be`, `t:i16le` | Constant width from 1 to 64. Big endian is the default. Little endian requires a width that is a multiple of 8 bits and a start on a byte boundary. |
| `p:bytes(n)` | Requires a `bytes` subject and a start on a byte boundary, and borrows exactly n bytes as a view. `p:bits(n)` permits any bit offset. `max c` adds an upper bound on n that is tested before the input length. A final unsized `bytes` or `bits` field takes the remainder when matching and writes its whole value when building. |
| `_:pad(n)` | Requires n zero bits when matching and writes zeros when building. `_:bits(n)` skips input without inspecting it. |
| `0xA7:u8` | Matches the literal or emits the constant. An out-of-range literal is a compile error. |

**Byte boundaries.** Positions are counted in bits from the first bit of the subject, or of the value being built, and a byte boundary is a position that is a multiple of eight. Where a field starts and where a built value ends, modulo eight, depends only on the integer fields and the `bits` and `pad` fields before that point, because a `bytes` field holds whole bytes. A check of a byte boundary is therefore static, unless one of those `bits` or `pad` fields has a size that is not constant or is the unsized last field of a builder; only then is it made at run time.

**Bytes and bits.** A `bytes` value is a run of whole bytes of its owner: its bit offset and its bit length (section 6) are multiples of eight. It is contiguous, so a copy, a driver or a native kernel can take it as an address and a count of bytes. Every operation that yields a `bytes` value keeps this: an owner taken whole, a slice at byte indices, a build, and a `bytes` field, which starts on a byte boundary of a subject that is itself a `bytes` value. A `bits` value has any offset and any length, and records its logical bit length. A `bytes` value converts to `bits` without a copy. Bits become bytes only through a build, which copies them and requires whole bytes or explicit padding: no operation turns a `bits` value into a `bytes` value that shares its storage.

**Where a value lies in its owner cannot be observed.** What a match, a parse or a build makes of a `bytes` or a `bits` value depends on its type, on its bits and on their number, and on nothing else: not on its bit offset in its owner, not on the bits that surround it there, and not on where the owner is stored. A value can therefore be copied or stored again, and a `bytes` value sent in a message (section 12), at another address and another bit offset, without any change in what a program does with it. An independently built bit string has zero in the unused low bits of its last byte; a view is defined by its offset and length alone (section 6).

In a `case`, a pattern with no remainder field must consume the whole subject. Binary floats, UTF segments, variable-width integer codecs and implicit native endianness are outside 0.1.

### Matching a complete value

In a `case`, short input, a failed literal, nonzero padding, an invalid length, a misplaced field and trailing input each reject the current clause. The checks are those of `parse` (below), and a pattern with no remainder field also requires that no input is left, so the empty pattern `<<>>` matches the empty subject and nothing else. Whichever check fails, the clause is rejected, so the order of the checks decides neither which clause is selected nor what it binds, and the compiler may make them in another order, as a decision tree over the clauses does. That order is part of the compiled code: it decides how much fuel a rejected clause spends, and so where a quantum ends or a deadline falls (section 11), and nothing else. The cursor returns to the start and the next clause is tried. Matching has no side effects: a failed clause consumes nothing, allocates nothing and exposes no bindings. Running out of fuel pauses a match. It never selects another clause.

### Parsing a prefix

A stream needs a different interface, because "not enough bytes yet" is not the same as "wrong". `parse` checks one layout against the front of a view and distinguishes three outcomes.

```sml
parse input of
  Done (<<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le,
          body:bytes(n max 512)>>, used) => deliver (flags, t, body, used)
| Need bits                             => wait bits
| Bad (reason, offset)                  => resync (reason, offset)
```

`Done` binds the fields and the number of bits consumed. `Need k` says that the layout cannot complete with fewer than k more bits. `Bad (reason, offset)` says that no input that extends this one can match: it gives a reason (`Literal`, `Length`, `Padding` or `Alignment`) and the bit offset of the field whose value settles that. No result object is built: the three arms are continuations.

**Checks.** A **field** is the run of input bits that one segment covers. Positions are counted in bits from the first bit of the input, and a field starts where the field before it ends. A field has up to five checks, and each check reads certain fields: those whose values it needs.

| Check | Fields that have it | Passes when | Reads | Result when it fails |
|---|---|---|---|---|
| Size | `bytes`, `bits` and `pad` with a size | The size is valid (Syntax) | The fields that the size names | `Bad (Length, o)` |
| Start | Little-endian integers and `bytes` | The field starts on a byte boundary (Syntax) | The fields named by the sizes of the `bits` and `pad` fields before it | `Bad (Alignment, o)` |
| End | Every field except a final unsized one | The end of the field, counted in bits, fits `int` | The fields named by the sizes of this field and of every field before it | `Bad (Length, o)` |
| Presence | Every field | The input reaches the end of the field | The field itself | `Need` |
| Content | Literals and `pad` | A literal equals its bits. Padding is zero. | The field itself | `Bad (Literal, o)` or `Bad (Padding, o)` |

In each of these, o is the start of the last field that the failed check reads. That is the field whose value settles the failure: the length field of an invalid size, the width that moves a later field off a byte boundary, the literal that differs. The parser has taken that field, so o lies inside the input. The end of a field is computed without overflow: a field of n units of u bits that starts at s passes its end check when n ≤ (M − s) div u. Here M is the largest `int`, and u is 8 for `bytes`, 1 for `bits` and `pad`, and the width for an integer, which is one unit.

**Order.** A check that reads no field is static (Syntax). Every other size, start and end check has a **due field**: of the fields it reads, the one that comes last in the layout. For a size these are the fields of the binders it names, wherever in the expression they stand and however often, so the due field of `b + a` is that of the later of `a` and `b`; a constant names no field. The parser takes the fields in source order.

1. To take a field, it tests presence. If the input does not reach the end of the field, the result is `Need`. Otherwise it checks the content of the field and gives the binder its value. The end of the field is known by then, because its end check reads only fields before it.
2. After it has taken a field, it makes every check that is due at that field. It makes them in the source order of the fields they belong to, and for one field in the order size, start, end.
3. When no field is left, the result is `Done` with the end of the last field, which is 0 for a layout with no field.

The first check that fails gives the result. There is no ranking among the reasons: this order is the whole rule. Three consequences are easy to get wrong. A size, start or end check comes before the presence and the content of every field after its due field, even of a field that lies before the one it belongs to; so a bad length is reported before the fields between it and its payload are awaited, and before a wrong literal that has not been reached. Content checks are made in field order. Among the checks due at one field, the start of an earlier field is tested before the size of a later one.

**Known extent.** A field is placed when its end check has passed. The placed fields are always a run from the start of the layout, because the end check of a field reads everything that the end checks before it read. The known extent is the end of the last placed field, and `Need k` reports the known extent, as it stands when the first incomplete field is met, less the length of the input. It is a lower bound and not the length of the shortest frame: a field whose size is known can lie behind one whose size is not, and it is then not counted.

**Remainder.** A final unsized field takes what is left of the input and is always present, and `Done` then consumes the whole input. What an unsized `bytes` field takes is whole bytes, because its subject is a `bytes` value and its start has passed the start check.

**What the result depends on.** The result of `parse` is a function of the type of the input, of its bits and of their number (Syntax). An input **extends** another when it has the same type and begins with the bits of the other. The result on an input holds for every input that extends it:

- `Bad` stays the same `Bad`.
- After `Need k`, no input longer by fewer than k bits gives `Done`.
- For a layout with no final unsized field, `Done` stays the same `Done`, with the same bindings. With one, a longer input gives `Done` with the whole of it.

The consequences for a caller:

- A field is tested only when it is complete. Four bits that already differ from an 8-bit literal give `Need`, and the literal fails when its byte is whole.
- `Need` can grow when a length field completes, because the fields it sizes join the known extent. A caller that waits for the bits `Need` names parses again only when the known extent has arrived: twice for the telemetry frame below, at the end of its header and at the end of its body. A caller may parse earlier, whenever input arrives, and then sees a `Bad` as soon as the field at fault is complete.
- A completed zero-length payload still consumes its header. `Done` can consume no bits at all: the layout with no field does, and so does a layout whose fields all have zero width. The language has no repeating parser. A program that loops over a stream advances by `used`, and a layout that can consume nothing needs its own way out of the loop.
- `Need k` is a fact about the layout, not a promise that k more bits can be held. A 32-bit length with no `max` can ask for more than any transport stores. A size that has a bound states it with `max`, and a transport waits for the bits that `Need` names only while the frame, as far as it is known, fits the bound of the transport (Fragmented input).
- `parse` reads an immutable view and commits nothing. `used` tells the caller how far the layout reached. How much of its input a transport then drops is the caller's decision, which it states to the transport (section 13).

For several formats, dispatch on an unambiguous prefix first. If an earlier format needs more bytes, a later alternative does not win unless the source states a disambiguation rule. On malformed input the caller resynchronizes under a byte and work budget. The same untrusted suffix is never rescanned without charge.

### Fragmented input

A pattern matches one value, and a `bytes` value is contiguous (Syntax). Input that arrives in pieces therefore reaches a pattern only after its transport has made it contiguous, and in 0.1 a transport does that by copying: the adapter of a driver copies what the device produced into a pool block and lends the block (section 13). The ring or the spans behind a transport are never visible to a program, so the result of `parse` cannot depend on where the input was split. That copy is the work of the transport, outside the parser, which copies and allocates nothing. Lending a ring or two spans as they are would need an owner in several pieces, which no consumer of bytes accepts; it is later work, with the direct lending of section 13.

Four rules bind every transport, however it stores its input.

- **Views stay true.** The input is lent for a scope, and a field bound from it is a view that is local to that scope (section 5). A transport lends only bytes that its driver has finished writing, and no more than it lends can be read through the loan (Lowering). While the scope is open, the transport neither writes the lent bytes nor drops or refills them, and when the scope has closed no view of them is left. What the program consumed takes effect when the scope closes (section 13).
- **An input is one run of the stream.** The bytes of one input are consecutive bytes of the stream, in its order, with none missing between them. A transport can lose bytes: a device that cannot stop overwrites or drops in its driver, and a transfer can be cut short (section 13). A loss ends the run. Bytes from before a loss and bytes from after it are never offered in one input, so no `parse` sees a frame that was put together across a gap, which it could not tell from a frame that was sent. Bytes that an adapter drops from the front of what it holds leave no gap: what is left is still a run, and it starts later. `Need` cannot tell bytes that are late from bytes that will never come, so the program is told that a run has ended, by a loss, by a transfer that was cut short or by the end of the stream, no later than it is offered the bytes that follow. A transport learns of a loss from a value that a decision may read, which the loss count of an event ring is not (section 14).
- **An incomplete frame is kept by one side.** Either the program consumes nothing of it, and the transport offers its bytes again together with those that follow them in the same run; or the program copies the bytes it needs into bounded storage of its own before it waits. Bytes kept for a frame are never continued past the end of their run. A loaned view never crosses a `receive` (section 5).
- **A bound on reassembly, compared on totals.** A transport declares the longest frame that it reassembles, B bytes, and holds no more of a frame than that, so the L bytes of an input are at most B. `Need k` on that input says that the frame is at least L + ⌈k / 8⌉ bytes long, so the bits it names can be waited for only when ⌈k / 8⌉ ≤ B − L. The comparison is made in that form, with ⌈k / 8⌉ taken as k div 8 and one more when a remainder is left, so that nothing can overflow. It is made each time a `parse` gives `Need`, before anything is reserved or awaited. It shows that the known extent fits and not that the frame does: the extent can grow when a length arrives, and the comparison after the next `parse` then decides. A transport of 8 bytes that holds `A7 35 00 03` of the frame below gets `Need 40`: five more bytes are fewer than eight, and the nine bytes of the frame still never fit. An input that fails the comparison is not waited for: it is dropped or resynchronized under the byte and work budget of "Parsing a prefix". Every `parse` is ordinary work of the receiving app and is charged to its fuel.

How a transport lends its input and learns what was consumed, which side makes the comparison, where the copy that makes input contiguous is charged, how a program is told that a run has ended, and what becomes of the bytes held from that run are settled with the transport (section 20).

### Lowering

A match works on the subject and a bit cursor. The managed owner of the subject stays in its typed reference slot. The bit offset of the subject in its owner, its bit length and the cursor are in scalar slots, and the cursor is counted from the first bit of the subject.

**Schedule.** The order of the checks is fixed when the layout is compiled. The compiler resolves the binders of every size once, takes as the due field of a size the last of them in the layout, and gets the due fields of starts and ends as running maxima over the fields before them. Each size, start and end check is emitted after the code that takes its due field, in the order of "Parsing a prefix", and nothing is sorted or searched at run time, so no check runs before a binder that it reads has its value. One comparison of the input length with the known extent stands for the presence checks of every field up to that extent, and a new one is made when the extent has grown. A comparison that fails shows that some field up to the extent is incomplete, and shows nothing more: the parser goes on to take the fields one by one and to make the checks due at each, and at the first incomplete field it reports `Need` from the known extent as it then stands, which a length field taken on the way may have moved. Constant tags compile into a decision tree [L2]. Rollback restores saved scalar cursors.

**Two bounds.** Whether a field is there and whether its bytes can be read are separate questions. Presence is counted in bits of the subject: before a field of w bits is read at cursor p, the code has established that w ≤ length − p. The cursor never passes the length, so the subtraction cannot wrap, and for a field of n bytes the test is n ≤ (length − p) div 8, so that no product is formed before it is known to fit. Storage is counted in the owner. It is tested where bits are read and where a view is handed whole, and nowhere else: a view that is only made or passed on is not tested. Every step that makes the test resolves the owner in that step, with the one function that maps an owner word, for the process that executes the step, to what this process may read through it (section 9). The same word in two processes denotes what each of them was given, so each reads its own bytes. The function gives an **extent** of E bits, or nothing. The bits of an extent are initialized and were given to the process: all the bits of a finished byte object or of a byte constant, the logical length of an independently built bit string and not the rest of its last byte, and for a loan the extent that was lent, under a generation that is still live. They do not change while the process can read them: an object is not written after the step that completes it, and a transport does not write what it has lent (Fragmented input), so a match that is paused reads the same bits when it goes on. The test is one comparison of a range with the extent, the same in both places: w bits at position p of the owner lie inside the extent when p ≤ E and w ≤ E − p, with p computed without wrapping. The test fails when the owner resolves to nothing and when the range does not lie inside the extent.

A **load** reads at least one bit, and its range is the bits that it reads: one field, or one chunk. Each load is tested by itself, and never the view it reads through, and a load that fails the test faults with `Bounds`. A load of bytes also requires an offset that is a multiple of eight, as `GET8` does (section 9), and it reads whole bytes of the extent: the one byte that stores a bit string of three bits is no byte of its extent. A field of no bits and an empty chunk read nothing, so they resolve nothing and test nothing.

A view is **handed whole** by every operation that gives its address to native code, as a native import does (section 13), or that encodes all of it, as the walk of `send` and of `spawn` does (section 12). The range is then the offset and the length of the view, and it is tested also when the length is zero. A `bytes` view must have an offset and a length of whole bytes as well. An empty view therefore passes only at a position from 0 to E of an owner that resolves. Native code is given the address of that position, which lies in the storage of the owner or at its end, with a count of zero, and reads nothing through it. A view that fails is a `Bounds` fault at an import, and in the walk it is the failure that section 12 states. A read never goes past the owner's buffer, even when the next memory happens to be mapped.

Making a view loads nothing and resolves nothing. A field is cut from its subject by the presence test and one addition to the offset, which faults with `Bounds` if it wraps, so it is a part of its subject and reaches nothing that its subject does not reach.

That a view lies inside the extent of its owner, and that a `bytes` view is whole bytes (Syntax), are invariants of the compiler. The VM tests loads, not views. Every operation of the language that yields a view keeps the two invariants: an owner taken whole, a slice, whose bounds are checked, a field, which is a part of its subject, and a build, which makes a new owner. In a compiled program the storage test therefore does not fail. In an image that the compiler did not produce, the three slots of a view can hold any words, and the tests of each load and of each view that is handed whole are all that safety rests on. Over an owner of four bytes, a view of 40 bits has a byte 4 that is present and outside the extent, so that load faults with `Bounds`, while bytes 0 to 3 are read. A view of 24 bits reads bytes 0 to 2, and its byte 3 is absent by the view's own length. A view of 12 bits reads byte 0 and the four bits after it, and no second byte. A field that is absent gives `Need` or rejects its clause; `GET8`, which has no such result, faults with `Bounds` (section 9). The `p` that `<<p:bytes(5)>>` cuts from the view of 40 bits is made without a load and claims the same 40 bits: bytes 0 to 3 can be read through it, and byte 4 cannot. An empty view at bit 40 of that owner matches `<<>>`, which reads nothing, and is refused where it is handed whole, because 40 is beyond the extent of 32 bits; an empty view at bit 32 passes there.

**Extraction.** A field is cut out of the bytes that hold its bits, by shift and mask. A 3-bit field that ends an 11-bit input is read from the second byte of the input, which holds it, and the five bits that follow it in that byte do not reach the result. Neither do the bits of a neighboring field, or the bits of the owner before the first bit of the subject. A field that lies on byte boundaries of the owner may use `memcpy` and a byte reversal. A view is created only if it is used. No list, boxed integer or sub-binary object is created per field.

**Work per step.** No step of a match or of a build does work that grows with a size taken from data. An integer field is read, compared or written in one step of at most 64 bits. A view is made in constant time, whatever its length. Three operations are bulk work: examining a `pad` field, zeroing one, and copying a `bytes` or `bits` operand into a built value. A `pad` field of a constant size of at most 64 bits may instead be examined or written as an integer field of zeros. A bulk operation over n bits runs in **chunks** of 512 bits counted from its first bit, the last one shorter: ⌈n / 512⌉ chunks, and one empty chunk when n is zero. The chunks follow from n alone, whatever the grant, the alignment or the helper used. A scan of padding ends with the first chunk that holds a bit that is not zero: that chunk is charged as any other, and the chunks after it are not run. A chunk is one step, and it is the largest piece of binary work that cannot be divided. It is charged as bulk work (section 11) on its length in bytes, rounded up, so a full chunk costs 10 fuel, which is less than `MAXSTEP`. The position reached is kept in a scalar slot, so the process can be paused between any two chunks, and the result does not depend on where it is.

A chunk is counted in bits of the value and is read and written in bytes of storage, and the two differ. A chunk of b bits that does not start on a byte boundary can lie in ⌈b / 8⌉ + 1 bytes of its source, 65 at most, and its first and last byte can hold bits that are not its own, which a read masks away (Extraction).

A write never reads its destination. It writes each byte of the destination once and whole, when the last bit of that byte is known. The bits of a byte that the build has not finished, seven at most, are part of the state of the write, in a scalar slot, and pass from one field or chunk to the next, so a chunk completes at most 64 bytes. A byte that several fields share is thus made of their bits and of nothing else. Where a value ends inside a byte, which only `Bits.buildIn` allows, the rest of that byte is written as zero. No bit of a built value comes from what its storage held before. In `<<x:u1, _:pad(512), y:u7>>` the padding shares its first byte with `x` and its last with `y`, and a build with `x` 1 and `y` 127 gives `80`, 63 zero bytes and `7F`, whatever the storage held; `<<5:u3>>`, built as a bit string, is stored as `A0`.

The charge of a chunk is the same at every alignment. Each charge is that of a path under the cost floor of section 11, which is measured on the worst alignment of the worst path that has the charge: a chunk that is empty, one that is short, one that completes its operation, one that resumes, and a scan that stops at a bit that is not zero.

Presence comes before content, so padding is examined only when all of it has arrived. A header that announces 131,072 bits of padding costs its sender 16 KiB of input and the receiving app at most 256 chunks, 2,560 fuel, in its own turns. How long another app waits meanwhile is what section 11 gives for any work of an app. This section bounds the step: it adds no bound on waiting, and no step yields.

### Construction

Every builder names its destination, and a builder occurs only as the argument of one of these functions.

- `Bytes.buildIn (r, <<…>>)` builds a value of whole bytes in region `r` and returns it. `Bits.buildIn` accepts lengths that are not whole bytes. `Bytes.buildHeap` makes an immutable heap copy that may escape.
- `Buffer.buildInto (w, <<…>>)` appends whole bytes to a writer, which stands for a unique, preallocated output block (Writers, below). It returns `Ok ()`, or an error when the block has no room. Nothing grows automatically.

**Evaluate, check, write.** A build runs in three phases. Nothing is written before the third, and a writer or a region is asked for room in the third and not before.

1. **Evaluate.** The destination and then the operands are evaluated once into slots, as the fields of a tuple are: the terms and the sizes in source order, the term of a segment before its size. A size is an `int` expression like any other. A name of another integer type is converted to `int` and faults with `Overflow` when its value does not fit, and the operators are the checked ones, so a size that cannot be computed raises the fault that its expression raises anywhere: `Overflow` or `DivideByZero` (section 4). An operand is any expression, and its effects are its own: they happen in this phase, in order, before the build checks or writes anything. A fault in an operand is the fault of that expression. Every operand keeps its slots, three for a view (section 6), until the write is complete, so a builder needs slots for all of its operands at once. A function whose builder needs more slots than a frame has is refused when it is compiled, as every function that needs more than 256 slots is (section 9). The compiler does not evaluate an operand twice, write one before all are checked, or allocate to make room.
2. **Check.** The fields are checked in source order, each for its size, its start, its end and its value, in that order, and then the value as a whole, as in the table below. The first check that fails is a fault. A static check has been made by the compiler and is not repeated (Syntax).
3. **Write.** The destination is asked once for room for the whole value, and then the value is written. Every destination answers two questions, in this order: whether it can ever hold a value of this length, and whether it has room for it at this moment (the second table below). A writer that returns an error is left as this phase found it, because a full block is an expected event. A build whose length is not static computes it from sizes that have passed their checks. A writer and a region are asked in this phase and at no earlier point. A build of static length into the heap may instead take its room from the reservation of the group of allocations that it stands in, which is made before the group (section 6). A dynamic plan carries an exact bit count and a resumable write position. The operand views stay in slots of the frame until the write is complete: a write that is paused keeps offsets, never pointers, and reads each source through its owner again when it resumes.

| Check | Passes when | Fault |
|---|---|---|
| Size | The size is not negative and not above its `max` | `Bounds` |
| Start | The field starts on a byte boundary, if it is a little-endian integer or `bytes` | `Bounds` |
| End | The end of the field, counted in bits, fits `int` | `Overflow` |
| Value | An integer lies in the range of its field, signed bounds included. A `bytes` or `bits` value has the length that its size states. | `Overflow` for an integer, `Bounds` for a length |
| Whole | The value ends on a byte boundary, for every destination except `Bits.buildIn` | `Bounds` |

| Destination | A value it can never hold | No room at this moment |
|---|---|---|
| `Bytes.buildIn`, `Bits.buildIn` | Longer than the largest byte object or bit string of a region, which is 2,097,088 bits or 262,136 bytes (section 6): fault `ObjectTooLarge` | Fault `RegionLimit` (section 5) |
| `Bytes.buildHeap` | Longer than a heap byte string, which is 1,020 bytes (section 6): fault `ObjectTooLarge` | Fault `HeapLimit` |
| `Buffer.buildInto` | Longer than the capacity of the block: `Err TooLarge` | `Err Full` |

A static length that a region or the heap can never hold is a compile error (Syntax). The capacity of a block is not known when a program is compiled.

The order of failures follows from the phases: the fault of an operand, then the first check that fails, then the destination. A builder's own checks fault and never produce an error value. Storing a value in a narrower field is a conversion, and a conversion that does not fit faults, as `fromInt` does (section 4). A protocol length is never wrapped silently; `truncate` is the only opt-in for losing high bits. A program that expects a value to be out of range tests it before it builds, as `emit` below tests its length. For a writer and for a region this order is exact: each is asked in the third phase and nowhere else. An append that would fault therefore never returns an error value, and a build into a region that fails a check faults with that check, also when the region is exhausted. The faults of a region and of the heap are resource faults, which the reference semantics leaves out (section 5). One of them can come before the third phase: a build of static length into the heap that takes its room from the reservation of its group can end the process with `HeapLimit` where that reservation is made, and so before an operand or a check that would have faulted. It never turns a failure into a value. A source view cannot overlap the destination: a value built in a region or the heap is new, and no view of a writer's block exists.

**Atomic visibility.** The write is bulk work and can be paused between any two of its chunks (Lowering). A built value exists from the step that completes its write. Until that step no owner word denotes it, so the bytes of a value under construction are read by nothing, the process that builds it included (Lowering, Two bounds), and the write itself reads no byte of its destination (Lowering, Work per step). In a writer those bytes lie beyond the count. No reader, driver or second writer observes partial output. A block left unpublished by a fault is discarded and sanitized before another app can reuse it. Physical writes are not rolled back after a hardware fault. Bit packing is separate from bulk byte moves: adjacent narrow constants become shifts and masks, and contiguous payloads use a scalar loop or a library copy.

**Retention.** A heap view keeps its whole heap owner alive, so the profiler reports retained size as well as slice size, and the compiler warns when a small escaping slice would retain a large owner. For a long-lived 5-byte field of a 1 KiB frame, copy the field.

### Writers

A **writer** is the destination of `Buffer.buildInto`. It stands for one output block of fixed capacity, which a scoped operation acquired (section 13), and for a count of the bytes written to it. The capacity and the count are kept in the writer record, which the VM owns. The count starts at zero, it is never negative and never above the capacity, and the capacity fits `int`. No program value can set either. A writer exists only inside the callback of the operation that acquired the block, and it is local to that callback (section 5), so no stale alias of it can write later.

```sml
(* datatype Buffer.buildError = TooLarge | Full
   val Buffer.buildInto : local writer * <<…>> -> (unit, Buffer.buildError) result
   val Buffer.written   : local writer -> int *)
```

`Buffer.buildError` lists the two errors of an append and no others, as `sendError` lists those of `send` (section 12). Each `Buffer.buildInto` is one **append**. It goes through the three phases of a build. With n the length of the built value in bytes, the third phase reads the count as it stands when that phase begins, and has exactly one of three outcomes.

| Condition | Result | Writer afterward |
|---|---|---|
| n is greater than the capacity | `Err TooLarge`: the value can never fit this block | As the phase found it |
| n is at most the capacity and greater than the capacity less the count | `Err Full`: the block has no room at this moment | As the phase found it |
| n is at most the capacity less the count | `Ok ()` | The value lies behind the bytes counted before, and the count has grown by n |

The distinction between `TooLarge` and `Full` is the one `send` makes (section 12). An append **commits** in one step, the step that completes its write: that step sets the count to the end of the value and gives the result `Ok ()`. Before it the count is what the earlier appends left, whatever has been written beyond it, and from it on the count includes this append. An append that returns an error does so in the step that tests the room, and writes nothing. The bytes counted are therefore, at every moment, exactly the values of the appends that have committed, in the order in which they did. An append of no bytes commits on any writer. An append that faults ends the process, and the block is discarded with its scope. `Buffer.written w` returns the count.

**What a failed append leaves.** An append that returns an error changes nothing from its second phase on. Its first phase evaluates the operands, and an operand is any expression, so it can be an append to the same writer. That inner append is complete, and counted, before the outer one tests the room.

```sml
Buffer.buildInto (w,
  <<(case Buffer.buildInto (w, <<1:u8>>) of Ok () => 2 | Err _ => 3):u8>>)
```

On an empty writer of capacity 2 this returns `Ok ()` and leaves `01 02`. With capacity 1 the inner append takes the only byte and the outer one returns `Err Full`: the writer holds `01`, which the append that succeeded wrote, and nothing of the append that failed. With capacity 0 both return `Err TooLarge`.

**What holds for every admitted image.** The rules above describe a compiled program, and the safety of a block does not rest on them. Whatever instructions an admitted image executes (section 9), four statements hold.

- **Whose writer.** A writer value is resolved by one function, as an owner word is (section 9). For the process that executes the step, it gives the record of a writer whose scope this process holds open, and it gives nothing for any other word: the writer of another process, a writer whose scope has closed, also when its record or its block serves a later scope, a word that never named a writer. `Buffer.written`, the test of the room, every write and every step of a write that resumes resolve their writer in the step that uses it, and an operation whose writer resolves to nothing faults, having read and written nothing. The closing instruction and the teardown of a process do not resolve a program value: they reach the record through the mark of its scope (section 13).
- **Where it writes.** The VM writes to a block only at the position that its record holds, and inside the room that the record reserved for the append in progress. The record holds both. A step that resumes a write therefore continues the append of the record that its writer value resolves to, at the position of that record, and faults when that record has no append in progress. No instruction supplies a position or a count, so with two writers open in one process a step that is given the other writer writes inside that writer's own reservation or not at all.
- **What is counted.** The count is only ever set to a position up to which every byte has been written, whole, through this record since the block was acquired. A block is sealed at the count, so nothing that an earlier holder left in it is sent.
- **What it reads.** Every step of a write reads its sources through their views, under the two bounds of "Lowering", and resolves each again in the step that reads it. A value under construction is not a source (Construction, Atomic visibility), so bytes that no build has finished are never copied.

The third statement keeps the bytes of an earlier holder from being sent. The first keeps one process out of the block of another: without it a write could stay inside a reservation, advance over written bytes only, and still land in a block that its process does not hold. The representation of the record, how a writer value names it, and the instructions that keep the four statements are settled with the builder instructions and at the memory and ownership gates (section 20).

The callback of the scoped operation has the result type `(unit, 'e) result`. It never returns a length. Its result is global, as the result of every scoped callback is (section 5), so neither the writer nor a value that borrows from it can leave in the error. `Ok ()` seals the block at the count, which may be zero, and an `Err` discards the block and releases whatever else the operation had taken for it. Both are the work of the closing instruction of the scope, which commits in a later step than the return of the callback (section 13).

The closing instruction reads one word of the callback's result, the **disposition**: the first result word, a scalar that is 0 for `Ok ()` and 1 for an `Err`. That is where the tag of a `result` lies when the value is a scalar or flat (section 6), and the result of a writer callback must be one of the two. A callback whose result would be boxed, as it is with an error of more than three slots, is a compile error, and the diagnostic says to wrap the error in a datatype of its own, which makes it one reference. The error is the program's own value. Its words follow the disposition in the callback's result, and the closing instruction neither reads nor writes them, so one closing instruction serves every error type (section 13).

A process that is paused, because its fuel ran out or because the run returned to its host, keeps its writer and goes on where it stopped. A process that is ended, by a fault, by the expiry of a scope it holds or with its app, has abandoned the block, also after its callback returned `Ok ()`: the block is discarded and nothing is sent. What the operation does with a sealed block, and what it returns to its own caller, belong to its signature (section 13). A callback that appends records until one returns `Err Full` and then returns `Ok ()` fills a block. A callback that ignores the error of an append and returns `Ok ()` seals the appends that succeeded and nothing else. A writer has a deadline, and a writer held past it ends the process with `LoanExpired`, as a loan does (section 13).

### Worked example · telemetry frame

The frame has a magic byte, a 3-bit protocol version, five flag bits, a 16-bit length, a signed little-endian temperature in tenths of a degree and a payload of at most 512 bytes. `Sink.fold` is a non-retaining, bounded byte consumer.

```sml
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
    if n > 512 then Err Buffer.TooLarge
    else Buffer.buildInto (dst,
      <<0xA7:u8, 1:u3, flags:u5, (U16.fromInt n):u16be,
        t:i16le, data:bytes(n)>>)
  end
```

`U16.fromInt` faults outside the representable range; the preceding test makes that unreachable. `flags` is a `u8`, the type a `u5` field binds, and a value above 31 faults with `Overflow` in the check phase of a build that is reached, that is for data of at most 512 bytes; with longer data `emit` returns `Err Buffer.TooLarge` whatever the flags are. `dst` is a writer. `emit` is called directly, so its summary shows that it does not retain `dst` (section 5), and a callback may pass its writer to it. `frame` is a `bytes` value, as the `bytes` field of the first clause requires. `emit` returns `Ok ()` when the block has room for the 6 + n bytes of the frame, and `Buffer.written dst` has then grown by that number. `receive` matches a whole frame. The `parse` form shown earlier checks the magic when byte 1 is complete, the version in byte 2 and the length when byte 4 is complete, even when the rest is absent, which makes truncated oversized frames deterministic.

| Wire bytes in hex | `parse` result |
|---|---|
| `A7 35 00 03 FE FF 10 20 30` | `Done`, 72 bits used. Version 1, flags 21, length 3, temperature −2. Payload begins at bit 48. |
| `A7 35 00 03 FE FF 10` | `Need 16` |
| `A7 35 02 01` | `Bad (Length, 16)`: the length field. Its check is due when that field is complete, so the temperature is not awaited and 513 bytes are never requested. |
| `A7 35 00 00 00 00 EE` | `Done`, 48 bits used, `EE` left over. The whole-frame `case` rejects the trailing byte. |
| `A7 55` | `Bad (Literal, 8)`: the version field. |
| No bytes | `Need 48`: the header is the known extent. |
| `A7 35 00 03` | `Need 40`: the length is complete, so the known extent is the whole frame of 72 bits. |
| `A7 55 02 01` | `Bad (Literal, 8)`. The version is checked when its field is taken; the size of the body is checked only after the length field, two fields later. |

For the first row, construction emits `(1 << 5) OR 21 = 0x35`, and −2 in two's complement is `0xFFFE`, stored as `FE FF`. The input of this layout is a `bytes` value, so its prefixes are whole bytes: cut after j bytes, the first row gives `Need 48 − 8j` for j below 4, `Need 72 − 8j` for j from 4 to 8, and `Done` at 9. The same frame is cut at every bit under the layout as it is written for a `bits` subject, with `body:bits(8 * n max 4096)` as its last field: a prefix of k bits gives `Need 48 − k` below 32, `Need 72 − k` from 32 to 71, and `Done` at 72. These vectors and both splits are conformance tests.

## 8 Compiler

The compiler, `smlmc`, is written in OCaml. It compiles one app at a time as a closed program: the app's modules plus the parts of the Basis it uses. Every process class of the app is compiled into the same image and shares its code.

### Pipeline

1. **Parse.** Tokenize and parse the module graph. Keep a source span for every segment, allocation and function. Read the board import manifest and present it as a signature.
2. **Elaborate.** Check signatures and types, including the marks on function types, and check exhaustiveness and redundancy. The result is a typed tree.
3. **Lower.** Monomorphize into the core IR. The result, before any optimization, is the core program of section 5: every function value is built by a `fn` expression, tuples and records are spread into leaves, every value has one definition, and every binder carries its type with its marks and a source span. A type with more leaves than a frame has slots, or with more nodes than the compiler's limit, is reported before it is walked. Validate the core program, then check locality on it, where a diagnostic can still point at source structure. The locality verdict is this one, and nothing below changes it. The check can print the facts that `spec/locality` takes as input, and is tested against it. Compile patterns and bit patterns to decision trees over scalar cursors [L2] [L3]. Remove unreachable declarations, inline small wrappers, raise the arity of known functions, lift closed functions and closure-convert the rest. Flatten tuples and flat sums. Generate an encoder and a decoder for each message type. Observable evaluation order, overflow faults and ownership are preserved. An allocation in a region and a call that passes a region are effects: they keep the region they name as an operand that no pass makes or changes, and they are not removed, duplicated or reordered.
4. **Analyze.** Convert to typed SSA blocks with explicit effects, allocation sites and fault edges. Fuse cursor operations and remove dominated range checks. Select tail calls before frames are laid out. Then validate the lowered program for what lowering must keep (section 5, "After the verdict"): the region each operation names is the innermost one open where it stands, every allocation is in the heap exactly when the allocation of the core program it comes from is, the extent of every region, and no tail call under an open region. The locality rules are not run again. A failure of this validation is a compiler error and never a diagnostic about the program. Compute effect summaries and check annotations. Assign typed slots and derive root maps.
5. **Emit.** Write the image, a listing, the placement and size reports, a source map and a build ID. Run the verifier of section 10 over the emitted bytes. Signing, if any, happens outside the compiler.

Specialization and inlining are capped per app. When a cap is exceeded the compiler reports the instantiation paths and estimated bytes and fails. It never falls back to a boxed representation that would silently change allocation or timing.

### Reference evaluator

A separate, slow evaluator runs the typed tree with mathematical integers and explicit width checks. It shares the parser and type checker with the compiler and nothing after that. Every compiled program can be run both ways, and the two must agree under the differential contract of section 5: on results, language faults and output bytes, unless the VM stops earlier with a resource fault. The evaluator is the oracle for differential tests (section 18). It runs without resource limits (section 5) and in logical time: it models processes, mailboxes and events and is driven by the same schedule as the VM (section 11).

### Development loop

`smlmc build` produces an image from an app manifest. `smlmc dis` prints a listing from an image using the same opcode table as the emitter. `smlm-sim` loads a catalog of images into the POSIX host and drives it from a scripted event trace, so a session can be replayed exactly. Iteration is rebuild, reload, replay. `smlmc plan` reads the manifests of a firmware build and the board description and prints the planning report of section 16.

Releases of `smlmc`, the verifier, the simulator and `smlm-inspect` are standalone binaries for the supported development hosts, with a CMake module, dependency files for incremental builds and machine-readable diagnostics. A firmware build from a release needs neither OCaml nor Ruby, because the release carries the sources generated from the specifications. A build from a checkout runs the Ruby generators.

Later: a host session that keeps types and symbol IDs, links immutable snippets into a session namespace on the device and reconciles generations on disconnect. It is a development feature and is disabled in production builds.

## 9 Virtual machine

### A slot machine

The interpreter is register-style: operands name frame-relative slots. This avoids pushing, popping and redispatching through an operand stack for each field access. The risk is larger code and more flash reads. 0.1 uses 16-bit code units and short operand forms. A compact stack encoding is a later experiment; results from desktop interpreters do not predict the M55 winner. [V1] [V2]

Each function declares its entry offset and the number of its last slot, 0 to 255, in one word of the function table (section 10). A frame is exactly the declared slots, numbered from zero, so it has 1 to 256 slots and no declaration can state another count. Narrow instruction forms name slots 0 to 15. A `WIDE` prefix extends the indices to all 256. Operands are slots, never hardware registers. A multiword value occupies consecutive slots and does not overlap an unrelated live slot. An operand names the first slot of its value, and the verifier rejects an operand any of whose slots lies outside the frame. No C recursion implements a SMLMicro call.

A function's code is a run of at least one code unit that begins at its entry offset, and the entry is an instruction start. The code runs to the entry of the next function in the table, and that of the last function to the end of the code section, so the functions tile the code section. Code units are numbered consecutively from zero from the start of the code section, so a PC is a count of code units, is never negative, and names one instruction of one function. Each function is admitted by itself, with its own code and its own frame: "the code" in the admission rules below is the code of one function, so an instruction does not run from one function into the next and a branch lands on an instruction start of its own function.

The frame stack of a process is an array of 32-bit words, all zero when the process starts, and a frame is a run of those words. The frame of the entry function begins at word 0 and holds the argument words from slot 0 upward and zero in every other slot. A process class is admitted against admitted code, so after every function, and the classes of an image are admitted in the order of their table. Three rules are tried for a class, in this order. Its entry is a function of the image, or `function_id_out_of_range` refuses the class. The frame of that function fits the stack of the class, or `entry_frame_exceeds_stack` refuses it. The argument words fit that frame, or `entry_arguments_exceed_frame` refuses it. The count of argument words is not declared for this check: it is the count of slots that the validated schema of the class's argument gives, and the mailbox parameter adds none (section 12). A process is made only from an admitted class, in a test as on a device, so the start of a process writes no word outside its first frame. The start is an edge into the entry function as a call is: the argument words are that function's parameter words, all of them and no other ("Call and return" below). A frame made by a call holds its arguments and, in every other slot, what the stack holds there: zero, or what an earlier frame of the same process left. No slot is therefore read before it has a defined value, a word holds only what the start or a step of the same process wrote there, and no process sees a word that another wrote. The stack adds no input to a run: whatever determines the steps of a process determines every word of its stack. For the instruction slice below that is the fuel it has spent, and for a process that receives messages and calls imports it is the schedule of section 11. The compiler never emits a read of a slot that it has not written.

The instruction set is defined once, in the Strata specification `spec/isa`, which lists each opcode's number, mnemonic, operand form, the fuel cost of each of its paths, and whether it is a collection point. Today it holds the sixteen instructions of the first interpreter slice. The interpreter's dispatch enumeration, the compiler's encoder, the disassembler and the verifier's decoder are all generated from that table. The interpreter gives every member of the generated enumeration a step and has no default case, so a build whose table lists an instruction that the interpreter cannot run fails. A later family is specified and reviewed at its gate, and its rows enter the table in the change that implements it. The encoding is versioned with the compiler and is frozen only at the 0.1 release.

### Call and return

A frame is a window on the frame stack: slot *i* of the running function is the word at the frame base plus *i*. A call does not copy its arguments. The caller places them in consecutive slots of its own frame, above one slot that it leaves free. The call writes one word, the frame record, into that slot, and the callee's frame begins at the next. The results come back in the place of the arguments.

| Op | Mnemonic | Contract | Fuel |
|---|---|---|---:|
| 20 | CALL A,k | Write the frame record into slot A. Continue at the entry of function k, whose frame begins at slot A + 1. `StackLimit` fault if that frame does not fit the stack. | 3 |
| 21 | TAILCALL A,B,k | Move B words from slot A to slot 0. Continue at the entry of function k, in the same place. `StackLimit` fault if the frame of function k does not fit the stack. | 3 when A is 0, otherwise 3 + B |
| 22 | RET A,B | Move B words from slot A to slot 0. Then resume the caller after its call. In the entry frame, end the process instead. | 3 when A is 0, otherwise 3 + B |

A is a slot, B is a count of words from 0 to 13, and k is a trailing unit that holds a function ID. The A of `CALL` names one slot, and the A of `RET` and `TAILCALL` names B slots. When B is 0 it names none, so A is a field the instruction does not use and must be 0: a return with no result word has one encoding. Each of the three is one step with one cost, known from its operands, and a step that faults has paid it. A step moves at most 13 words, because 3 + 13 is `MAXSTEP`, and that is the interpreter's only limit on a call. The language's limits are narrower. A call passes at most 12 argument words and returns at most 12 result words, which covers three views in and out, and the thirteenth word of a move is the closure of a callee that has one. A function that needs more is rejected with a diagnostic, and the programmer declares a datatype for the group, whose values are objects with a stated place. The entry function of a process class is a function under the same limit. The compiler never invents an aggregate, so a call cannot hide an allocation. No call searches a table, allocates or fills a frame.

**The frame record** is one word: the continuation PC, which is the PC of the caller's instruction after the call, in bits 23…0, and the number A of the slot that holds the record in bits 31…24. The caller's frame base is the callee's frame base less 1 and less A. From the call to the return the caller's slots from A upward are not the caller's: slot A holds the record and the callee's frame covers the rest, so a value that the caller needs afterward is in a slot below A. Only the call writes the record. The callee and the frames above it cannot name a word below their own slot 0, the caller is suspended until the return, and a tail call does not touch it.

**Process state.** The PC and the frame base are process state, and with every word of the frame stack they are what the call family adds to the saved state of the execution contract below. Nothing else describes the running frame. Its function is the one whose code holds the PC, and it is the entry frame exactly when the frame base is 0. No field of the process or of a record names a function, a frame size, a result place or a frame state.

**The frame invariant.** With *b* the frame base, *F* the frame size of the function whose code holds the PC and *W* the count of words in the frame stack, *b* + *F* ≤ *W* at every step boundary. Class admission establishes it for the entry frame. A `CALL` and a `TAILCALL` commit only if the frame they make ends inside the stack, and a `RET` restores a base and a function for which it held. Admission keeps every slot of every operand below *F*, so each word that a step reads or writes lies in the running frame. The one exception is the record that a `RET` reads, the word below its frame. This holds for every admitted image, whoever produced it. The words that a `RET` or a `TAILCALL` moves lie in the frame that moves them. They can lie beyond the frame of the function that receives them, which cannot name them there. Comparisons with *W* are made by subtraction, a slot number plus a count of slots is formed in a type wider than a byte, and the record is packed in unsigned 32-bit arithmetic.

**Call.** `CALL A,k` reads the word of function k. If the callee's last slot would lie beyond the stack, the step faults with `StackLimit` and writes nothing. Otherwise it writes the record, moves the frame base to slot A + 1 and sets the PC to the entry. Stack capacity is always checked before a word is written, and the stack never grows beyond the process's reservation.

**Return.** `RET A,B` moves the B result words to slots 0 upward, where the caller finds them in its slots A′ + 1 upward, A′ being the record slot of its call. It then restores the PC and the frame base from the record. A function whose result is already in slot 0 moves nothing. A `RET` in the entry frame ends the process with the result *returned* and the count B; its result words are the first B words of the stack. They are part of the saved state of the ended process and stay as they are until its teardown begins, and whoever uses them reads them before that. This is a fifth result of a call of the interpreter, beside the four of the execution contract.

**Tail call.** `TAILCALL A,B,k` moves the B argument words to slots 0 upward and continues at the entry of function k with the same frame base. The record below the frame is neither read nor written, so the callee returns to the caller of the function that made the tail call. The new frame may be larger or smaller than the one it replaces and its argument layout may differ in every way, and the same holds for a tail call through a closure. The move has the result that reading every source word before writing any of them gives. Because the destination is below the source, copying in ascending order gives that result, and overlapping moves need no temporary. A function that computes the new arguments in place moves nothing. Section 5 defines which calls are tail calls. A proper tail call never becomes growing recursion silently: a loop written as a tail call uses no stack.

**Closures.** A function has one list of parameter words, and slot *i* of its frame holds parameter word *i* on entry, however it is entered: by a call instruction of any kind, or by the start of a process. A closure call passes the closure itself as the first argument word, in addition to at most 12 others, so the function of a closure finds its closure in slot 0 and reads what it captured with ordinary field loads. Because a function has one list, a direct call of a function that some closure names passes the closure in the first argument slot as well, and a function that no closure names has no closure parameter. A process starts with no closure, so the entry function of a class is a function that no closure names. When the binding that a class names is also used as a value, the function of that closure is a second function: one tail call that drops the closure and continues in the entry function. One function ID therefore has one layout, and each PC of its code has one meaning for the root maps (section 6). There is no environment register and no hidden slot. Immutable values are captured by value and mutable cells by reference. The closure instructions are `CALL` and `TAILCALL` with the function found through the closure. `CALLC A` names two slots, the record slot and the closure in the slot above it. `TAILCALLC A,B` names B slots, the first of which holds the closure, with B from 1 to 13, so a tail call to a closure moves at most 13 words, which costs exactly `MAXSTEP`. Each finds the function before it writes a word, and for every admitted image it either faults there or continues at the entry of a function of the image. The layout of closures, how the function is found, and what else a closure call checks are settled at the allocation gate (section 20).

**Regions.** A call, a tail call and a return leave the region marks as they are. A region belongs to the process, not to a frame, and the frame record holds no region depth. A mark records what made it, an `ENTER` or the opening instruction of a scoped call (section 13), and `LEAVE` removes only a mark that an `ENTER` made. Compiled code leaves every region in the activation that entered it, because a `region` block is a syntactic scope and a call inside one is not a tail call (section 5).

Admission adds two rules for these instructions. `word_count_out_of_range` refuses a `RET`, a `TAILCALL` or a `TAILCALLC` whose B is above 13, and a `TAILCALLC` whose B is 0. `function_id_out_of_range` refuses a `CALL` or `TAILCALL` whose k is not below the count of functions, and a process class whose entry is not ("A slot machine" above). For an instruction, both rules belong to the first pass. The first comes directly before `slot_out_of_frame`, so that a count is judged before a span is derived from it, and the second directly after `shift_amount_not_below_32`. The slot operands fall under `slot_out_of_frame`: the A of `CALL` names one slot, the A of `CALLC` two, and the A of `RET`, `TAILCALL` and `TAILCALLC` names B slots.

### Stop invariant

The engine can pause a process at any step boundary (section 11). At every step boundary the PC identifies the next instruction that has not committed, or a resumable phase of one, and memory is well formed (section 6). The interpreter caches the PC, slot base and fuel in C locals and writes them back before any helper that can allocate, collect, fault or call the host.

`CALL`, `TAILCALL` and `RET` are atomic steps, so a call has exactly two observable states. Before it, the caller is at the call instruction and its frame is whole, with the arguments in the slots above the record slot. After it, the callee's frame begins at the first argument, and the record below it holds the continuation PC. From then until `RET` has committed, the caller's slots from the record slot upward are dead to the caller, the slots where the results arrive included. A frame is therefore in one of three states, and its position says which: the top frame is running, or at a `RESERVE` while the process collects, and every frame below the top is suspended at a call. Root maps of suspended callers are keyed by the continuation PC (section 6).

A scoped call (section 13) adds no frame state and two step boundaries in the function that makes it: after its scope has been opened and before the callback is called, and after the callback has returned and before the scope is closed. At both the scope is open, and a process that is ended there has abandoned the operation. Abandoning takes back nothing that the callback itself committed, such as a message it sent.

### Execution contract

The interpreter runs admitted code only. Runnable code is a type that only admission constructs: the verifier, and on a device the loader for an image that the catalog lists (section 10). A call of the interpreter on unchecked code units cannot be written. Admission establishes once everything a step relies on that does not depend on data: the PC is always an instruction start, the instruction there is in the opcode table, every slot of its operands lies inside the frame, and no path leaves the code. A step therefore checks only what depends on data.

Admitted code is one value: the role it was admitted in, the function table and the code section. The class of a process names admitted code and one of its functions ("A slot machine" above), and the first frame of the process is the one that function's word declares, so no interface accepts a frame size, a code length or a role beside the code they belong to.

Admitted code borrows its storage. The function table and the code section are bytes, in the byte order of section 10, and admission and the interpreter read a code unit or a function word from them through one load function for each. The storage therefore needs no alignment, and a count of bytes that is not a whole number of units or words is an input that admission refuses. Those bytes are not written from the call of admission until the last use of the admitted code and of every process made from it. The storage of a process belongs to that process alone from its start until it is discarded, the time between two calls included: the start and the interpreter's calls on that process write it, and everything else only reads it. Writable storage, which is the scratch memory of admission during its call and the storage of each process, overlaps nothing else that is lent at the same time. Keeping these loans is an obligation of the host, like the arenas it supplies (section 14); on a device the loader accepts execute-in-place storage only with integrity guarantees (section 10). No admitted program can break them, because a step writes only the storage of its own process.

A process is what it started with and its saved state. What it started with is fixed when it is made: its admitted code, its entry function and arguments, the sizes of its stack and of its scratch reservation, the count of its region marks and the bytes its views reach. None of it changes while the process lives.

Admission gives admitted code or one refusal, and a refusal names a rule and the place the rule is about. The rule fixes the kind of place. For an instruction rule of "Bring-up instruction slice" below it is the function and the PC of the instruction. For a rule of section 10 on the form of the code section and the function table it is the section, and the function where the rule concerns one. No refusal carries a PC that it does not have. The working memory of admission is lent by its caller, and when it is too small for the code, admission says so before it reads the input; that answer is no verdict on the code. A record that stands for admission, as an entry of the firmware catalog does (section 10), stands for admission as an app and for no other role: an image verified as a test has the same bytes and the same digest, and gets no entry.

The contract below is complete for the bring-up slice. Later instruction families add to the saved state and to the results, for example a process that waits or one that is collecting, each at its gate. They keep its rule: there is one pending step, and it runs only when its whole cost has been paid.

```text
interpret(process, quantum) -> (result, left)      // 0 <= left <= quantum
    left = quantum
    if the process has ended: return (its result, left)
    loop:
        c = cost of the instruction at the PC      // the pending step; from the opcode table
        if c > left: return (out of fuel, needed = c, left)
        left -= c
        run the instruction:
            it faults with f  -> the process ends;  return (faulted f, left)
            HALT A            -> the process ends;  return (halted with slot A, left)
            YIELD             -> the PC advances;   return (yielded, left)
            any other         -> it commits, and the PC advances or branches
```

The interpreter is a function of the process and of the quantum, and has no other input. Of the process it changes only the saved state. In the slice the saved state is the PC, the slots, the region state (bump offset, ceiling and marks) and whether the process is ready or has ended, with its result if it has. A slot is a 32-bit word, and every instruction has an outcome for every value of the slots it reads. Every call returns one of four results.

| Result | When | The process afterwards |
|---|---|---|
| Out of fuel, with the fuel needed | The pending step costs more than the fuel that is left | Ready, and exactly as the last committed step left it. The fuel needed is the cost of the pending step, from 1 to `MAXSTEP`. |
| Yielded | A `YIELD` committed | Ready, with the PC after the `YIELD` |
| Halted, with a value | A `HALT` committed | Ended. The PC stays at the `HALT`. |
| Faulted, with the fault | The pending step was paid for and could not commit | Ended. The PC stays at the faulting instruction, and the slots and the region state are as they were before it. |

- **A quantum too small is not a separate result.** It is the out-of-fuel result of a call that spent nothing. The process is unchanged, bit for bit, and the caller learns how much the pending step needs. A quantum of zero is allowed and asks exactly that question.
- **A fault is paid for.** The step's cost is taken before the step can fault, so a fault is never reported from a quantum that could not have run the step, and it falls at the same fuel count however the fuel is divided.
- **No fuel is kept between calls.** What a call leaves unspent goes back to the caller. Two quanta of one fuel do not run a step that costs two.
- **Resuming is calling again.** There is no resume operation, and a quantum, a turn or a host grant leaves no trace in the process. A process that has ended returns the same result to every later call, which spends nothing.
- **Unsupported is a refusal, not a result.** An opcode that the table does not define is refused at admission as `undefined_opcode` and never reaches the interpreter. The interpreter in turn has a step for every instruction of the table ("A slot machine" above), so no call meets an instruction it cannot run. An instruction becomes executable in one change, which holds its row in the table, its step and every admission rule that the step relies on, so no step ever runs on input that its rules have not checked.
- **An ended process is not at a step boundary.** It has no next instruction, and its PC is that of the instruction that ended it. The stop invariant above describes a ready process.
- **The result is the whole answer.** A call returns its result, the fuel needed when it is out of fuel, and through the fuel left what it spent. None of the three can be derived from the others, and the caller reads all three. To the engine a process is a worker (section 11): out of fuel and yielded are two of a worker's answers, and halted, faulted and the *returned* of the call family are its answer *ended*. Section 11 says which answers end a turn and which suspend it.

No instruction of the slice takes anything from outside the process. It follows that the state of a process is a function of what it started with and of the fuel it has spent. Two processes of the same code that started with different things, for example with different bytes under one owner word, are two runs. The steps a process commits under any sequence of quanta are a prefix of the one sequence of steps it commits when run without interruption, in the same order, and two runs that have spent the same fuel are in the same state. A run under a finite sequence of quanta is the result of each call and the saved state after the last. When the quanta run out before the process ends, that state is ready, at the pending step that the uninterrupted run has after the same fuel. A call whose quantum is at least the fuel needed runs at least one step, so a sequence of quanta that keeps offering `MAXSTEP` reaches every step of the run. Progress is fuel spent: a step can leave the saved state as it was, as a jump to itself does. The fuel needed that a call reports stays true until it is paid, because the cost of the pending step of a ready process does not change until that step commits, in this slice and in every later family. Pausing a process at every step boundary, the stress mode of section 17, is a choice of quanta by the caller: each step is run by a call that is given exactly its cost. Where the previous call reported no need, which is at the start and after a yield, a call with a quantum of zero asks for it first; that call is a question, hands out no fuel and changes nothing. The interpreter has no mode for it.

### Bring-up instruction slice

The first word of an instruction is `(op << 8) | (A << 4) | B`. Opcodes are in hex. A trailing `k` is one more 16-bit code unit and `s` is its signed reading. Slots are numbered from zero. Unused nibbles and reserved bits must be zero. A destination is written only after all sources are read. Costs are those of cost profile 1 and are independent of elapsed cycles.

| Op | Mnemonic | Contract | Fuel |
|---|---|---|---:|
| 00 | NOP | Advance only | 1 |
| 01 | LI A,k | Load zero-extended u16 into u32 | 1 |
| 02 | MOV A,B | Copy one slot of the same type | 1 |
| 03 | ADD A,B | A ← A + B modulo 2³² | 1 |
| 04 | SUB A,B | A ← A − B modulo 2³² | 1 |
| 05 | JNZ A,s | If u32 A ≠ 0, jump by s | 1 |
| 06 | JMP s | Unconditional branch | 1 |
| 07 | HALT A | Test harness only: end the process with the result u32 A | 1 |
| 08 | YIELD | Advance, then end the call of the interpreter and with it the turn. The process stays ready and the unspent credit returns to its app. | 1 |
| 09 | ENTER k | Open a region with a ceiling of k bytes above the bump offset. `RegionLimit` fault if every region mark is in use. | 2 |
| 0A | LEAVE | Close the innermost region: restore the bump offset and the ceiling. `RegionLimit` fault if the innermost mark is not that of a region. | 2 |
| 0B | GET8 A,B,k | Load byte k of the byte view in slots B to B+2 into u32 A. `Bounds` fault if the view has no byte k. | 2 |
| 0C | EQ A,B | A ← 1 if u32 A equals u32 B, otherwise 0 | 1 |
| 0D | AND A,B | Bitwise conjunction into A | 1 |
| 0E | SHR A,k | A ← A shifted right by k, filling with zeros. k is a trailing unit below 32, and the verifier rejects a larger one. | 1 |
| 0F | OR A,B | Bitwise disjunction into A | 1 |

**Encoding.** Branch offsets are signed deltas in code units from the end of the instruction. `WIDE` is the only prefix. It is the unit `FF AB`, whose A and B nibbles are the high nibbles of the following instruction's operands, so an operand is an index from 0 to 255. A prefix and the instruction word after it are one instruction and one step: it starts at the prefix, its length counts the prefix, its cost is the instruction's, and a branch to it targets the prefix. Every instruction has exactly one encoding: it carries a prefix exactly when one of its operands is above 15. These two statements settle every use of a prefix. The word after a prefix is an instruction word, and the byte FF is not an opcode, so a prefix cannot follow a prefix. A branch to the word after a prefix lands inside an instruction. A prefix nibble for an operand that the instruction does not have is a nonzero unused field. A prefix whose nibbles are both zero is redundant. Every branch target is the start of an instruction, and the position just past the last instruction is not one.

**Admission.** Code is admitted in a role, for a test or for an app, as a function table and a code section (section 10), and each function is admitted with the number of its last slot and its code units. The role is the caller's statement of how the code will be used. Nothing in the code or in an image states it, so an image cannot admit its own test-only instructions. `HALT` cannot appear in an installed app, and it is the only test-only opcode outside the range 70–7F. The verifier (section 10) makes one pass over the units of a function in order, ignoring control flow, and decodes one instruction after another; that pass fixes the instruction starts. A second pass checks every branch, including those of unreachable code, and the end of the code. An image is refused for the first rule that fails, in one order: the rules of section 10 on the code section and the function table; then the functions in the order of the table, which is the order of their code, so that admission stops at the first function it refuses; within a function the first pass before the second. The process classes come after the functions ("A slot machine" above). The first seven rules of the table belong to the first pass, which stops at the lowest PC that breaks one of them and reports the first it breaks, in the order of the table. The last two belong to the second pass, which does the same. A refusal names the rule and the PC of the instruction, which is its prefix when it has one. No rule concerns a function as a whole: its word in the function table cannot state a frame of no slot or of more than 256, and the functions tile the code section, so a function always has a code unit. Bounds are checked by subtraction and a branch target is computed without wrapping.

| Rule | Code is refused when |
|---|---|
| `undefined_opcode` | The opcode of an instruction word is not in the table. The reserved ranges are refused by this rule, and so is a prefix that follows a prefix. |
| `truncated_instruction` | The code ends inside an instruction: after its prefix, or before its trailing unit |
| `redundant_prefix` | Both nibbles of a prefix are zero |
| `unused_field_nonzero` | An operand field that the instruction does not use is not zero, the prefix nibble included. An operand that names no slot is not used: the A of a `RET` or a `TAILCALL` that moves no word. |
| `slot_out_of_frame` | A slot of an operand lies outside the frame |
| `shift_amount_not_below_32` | `SHR` has a k of 32 or more |
| `test_only_in_app` | A test-only instruction appears in an app |
| `branch_target_not_start` | A branch lands anywhere but on an instruction start: inside an instruction, before the first unit, or at or past the end of the code |
| `runs_off_end` | The last instruction of the function can fall through. `JMP` and `HALT` cannot, and neither can the returns and the tail calls of the call family. |

Every instruction of this slice has a single path and so a single cost, which a step that faults pays too. An unconditional loop is legal because every executed instruction costs positive fuel.

**Regions and views.** A process starts with no region open, a bump offset of zero and a ceiling equal to its scratch reservation. `ENTER k` takes one of the process's region marks, saves the bump offset and the ceiling in it, and sets the ceiling to the smaller of the old ceiling and the bump offset plus k, where k is a u16 count of bytes. `LEAVE` restores both from the innermost mark and frees the mark. Both ends of the mark stack are `RegionLimit` faults: an `ENTER` when every mark is in use, and a `LEAVE` when the innermost mark is not that of a region, because the process has no mark or because a scoped call made it (section 13). Compiled code never executes such a `LEAVE`. No instruction of the slice allocates, so the bump offset does not move.

`GET8` reads its view as owner, bit offset and bit length in three consecutive slots (section 6). The view has a byte k when its bit offset is a multiple of eight, 8k + 8 is at most its bit length, and the owner holds a byte at index offset / 8 + k. The interpreter reaches the bytes of an owner only through the one function that maps an owner word, for the process that holds it, to the bytes that this process may read and their count. An owner word has no meaning outside its process: the same word in two processes denotes two unrelated runs of bytes, or none. That function gives nothing for null and for any other word that denotes no bytes of the process. The bytes it gives are initialized and are no more than the process was given, and the last of the three tests is made against the count it returns. No value of the three slots therefore makes `GET8` read a byte that the function did not return, and a view that claims more than its owner holds reads nothing beyond the owner.

The three tests are tests of one load. Nothing in `GET8` asks whether the view as a whole lies inside its owner or whether its length is a whole number of bytes: those are invariants of compiled programs (section 7), which the compiler keeps wherever it makes a view. A view that breaks them still reads every byte that its length covers and its owner holds, and faults only at a byte that one of the two does not. Over an owner of four bytes, a view of 40 bits reads bytes 0 to 3 and faults at byte 4, and a view of 12 bits reads byte 0 and faults at byte 1.

### Golden test · sum down from three

| PC | Units in hex | Instruction | State after first execution |
|---:|---|---|---|
| 0 | `0100 0003` | LI r0,3 | r0 = 3 |
| 2 | `0110 0000` | LI r1,0 | r1 = 0 |
| 4 | `0120 0001` | LI r2,1 | r2 = 1 |
| 6 | `0310` | ADD r1,r0 | r1 = 3 |
| 7 | `0402` | SUB r0,r2 | r0 = 2 |
| 8 | `0500 FFFC` | JNZ r0,−4 | next PC = 6 |
| 10 | `0710` | HALT r1 | reached once, with r0 = 0 and r1 = 6; returns 6 |

The program is one function of eleven units, 22 bytes, whose last slot is 2. Three loads, nine loop instructions and the halt cost 13 fuel. Run through the interpreter with quanta of four fuel, it stops with the next PC at 7, 8 and 10, each time out of fuel with one fuel needed, and a final quantum of one completes it. The conformance test checks the exact trace, every quantum size from 1 to 16 and the little-endian byte representation. The final state must be identical for every way of partitioning the fuel. This test drives the interpreter directly. Section 11 defines how the engine treats host grants.

### Instruction families

| Range | Families and required behavior |
|---|---|
| 10–1F | Checked signed arithmetic, multiply, divide, compare, wide constants, conversions, 64-bit operations. Fault before committing an invalid result. |
| 20–2F | Direct call, closure call, tail call, return, switch. Calls check frame bounds. Switch tables are immutable. |
| 30–3F | Reserve, allocate in heap or region, load tag or field, store, index, length. Enforce bounds and mutability. |
| 40–4F | Begin match, demand bits, read integer, test literal, slice, commit, restore. A mismatch jumps to a verified clause continuation. |
| 50–5F | Reserve builder, emit integer, bulk copy, seal, discard. Track the private writer and progress. |
| 60–6F | Spawn, send, receive, monitor, timer, native import, scoped call. Reserve the host request before publication. |
| 70–7F | Explicit poll, profiling and slow-path operations. Production images reject test-only instructions. |

All other opcodes are rejected. The ranges reserve design space, not an encoding. The first compiler lowers bit patterns to ordinary byte operations. Fused binary instructions are added only after a measured comparison against the unfused form, and they must have the same logical costs, interruption states and fault locations.

## 10 Image format and admission

### Container version 1

All multibyte integers are little-endian regardless of any wire protocol. Fields are decoded with checked loads. No runtime structure is serialized as a C struct.

| Offset | Field | Definition |
|---:|---|---|
| 0 | magic[4] | ASCII `SMLM`. A format identifier only. |
| 4 | major, minor | Two u8. Unsupported versions are rejected. |
| 6 | header bytes | u16, 32 in version 1 |
| 8 | total bytes | u32, including directory and padding |
| 12 | required features | u32 bit set. An unknown set bit rejects the image. |
| 16 | directory offset | u32, 32 in version 1 |
| 20 | section count, cost profile | Two u16. At most 32 sections. |
| 24 | process class count, import ABI | Two u16. The classes and their entry functions are listed in the quota section. |
| 28 | CRC32 | IEEE reflected CRC-32 of the whole image with this field zero. Detects accidental corruption only. |

A directory record is 12 bytes: `u16 kind, u16 flags, u32 offset, u32 bytes`. Offsets count bytes from the start of the image. Sections are four-byte aligned, disjoint, in ascending order of offset, outside the header and directory, with zero padding and at most one record per kind. The records may list the kinds in any order, and a section may be empty. The image ends at the end of its last section rounded up to four bytes, and the total size in the header says exactly that, so there is no trailing data. The last section is the one with the greatest end offset. Kinds 1 to 7 are always present, with a zero count in an empty table. Kind 8 is optional. A record of any other kind rejects the image. Bounds are checked by subtraction. Flags are zero in version 1. The header and the section kinds are specified in `spec/image`.

| Kind | Section |
|---:|---|
| 1 | Code |
| 2 | Functions |
| 3 | Shapes |
| 4 | Constants |
| 5 | Message schemas |
| 6 | Imports, quotas and process classes (one section) |
| 7 | Root maps |
| 8 | Debug metadata, optional |

Code offsets count code units from the start of the code section. Static tables use zero-based IDs. There are no relocations and no pointer patches.

The code section is a sequence of 16-bit code units, at most 2²⁴ of them, so that a PC fits in 24 bits. The function table is a sequence of 32-bit words, one for each function and at most 65,536 of them, so that a function ID fits in one code unit. Bits 23…0 of a function's word are its entry offset and bits 31…24 are the number of its last slot. Neither section has a count field: the count is the size of the section divided by the size of an entry. The count of functions can be 65,536, so it is held in a type wider than a function ID. The entries ascend strictly, the first is 0 and the last is below the count of code units. The functions therefore tile the code section (section 9): every code unit belongs to exactly one function, every function has at least one unit, and no end offset exists that could contradict an entry. An image with no function has an empty code section. Argument and result widths are not in the table, because neither the interpreter nor the verifier reads them; the debug section carries them for listings.

Three rules refuse an image whose code and functions do not have this form, before any function is admitted. `code_section_size` refuses a code section with an odd count of bytes or more than 2²⁴ code units. `function_table_size` refuses a function table whose size is not a multiple of four bytes or that holds more than 65,536 words. `functions_do_not_tile` refuses entries that do not start at 0, do not ascend strictly or do not end below the count of code units, and code with no function. A function with no code is one of those cases, so no rule of its own refuses it. The three rules are tried in this order and come before every rule of section 9. The table layouts inside each section are frozen by a golden emitter and decoder test before any image is distributed. Until the 0.1 release, version 1 is experimental.

### Verification

Two checks exist and they do different jobs.

**The verifier** is a C11 library, independent of the OCaml compiler. It decodes an image and checks structure: the form of the code section and the function table, instruction boundaries, branch targets, fall-through, the slots of every operand against its function's frame, table IDs, shape sizes, the keys and the placement of root maps, and stack maxima. Section 9 lists the rules for code, each with its name, and a refusal names the rule and the PC. It admits the functions one by one in the order of the function table, each with its own code and its own frame, and stops at the first it refuses: for each it first builds an instruction-start map and then checks every control-flow edge, including those of unreachable code. One input therefore has one refusal, in every decoder. After the functions it admits the process classes in the order of their table, each by the three rules of section 9 in their order: the entry is a function of the image, its frame fits the class's stack, and the frame holds the argument words of the class. Where those rules are applied again when host policy grants a class a smaller stack is settled at the admission gate (section 20). `smlmc` runs it on every image it emits. Because it is plain C it can also be linked into firmware; that is optional in 0.1.

**The loader** always runs on the device. It checks the magic, version, features, sizes, section table, CRC, cost profile and import ABI, compares the requested quotas with policy, and resolves imports. It rejects an image that the firmware catalog does not list. The catalog is generated at build time and records each verified image's length and digest. Execute-in-place storage that is writable or replaceable without platform integrity guarantees is rejected. A CRC alone never authorizes execution.

Full type-level verification of unauthenticated images is later work (section 18).

## 11 Fuel and scheduling

**Fuel limits logical work. A board timer limits elapsed time.** The engine model follows Chez Scheme's engines, the fairness goal follows Erlang reductions, and the separation of deterministic fuel from wall-time interruption follows Wasmtime. [S1] [S2] [S3] [S4]

### Four kinds of point

The design keeps four ideas apart. Resumability and collection are instruction metadata in the opcode table. The stop poll and the observation are not instruction metadata: they follow from the engine loop.

| Name | Where | What can happen there |
|---|---|---|
| Step boundary | Between any two instructions, and between the steps of a resumable instruction | The process can be paused because fuel ran out. A paused process is in a consistent state and the engine can end it without running it again. |
| Collection point | A `RESERVE` instruction | The collector can run. A root map exists (section 6). |
| Stop poll | Before every hand-out of fuel, so at most `POLL` fuel apart | The engine reads the stop flag and nothing else. If the flag is set, `smlm_run` returns. |
| Observation | When `smlm_run` or a host endpoint's `post` is entered, and when a turn ends after a unit has committed since the last observation | The engine reads the clock once and, for each of the port's queues, how far its producer has published. It acts on nothing: what the reading makes due or ready is the work of a unit. |

### Engine loop

The engine's work is a sequence of **units**. A unit is a step of a process or a tranche of service work. It costs between 1 and `MAXSTEP` = 16 fuel, its cost is known before it runs, and it runs only when its whole cost fits what the run has left. **Which unit comes next is decided after every unit, by one rule, from the engine's saved state alone.** A grant decides how many units a run commits, and nothing else. A hand-out of fuel that commits several units is a shorter way to run the same sequence: a call of a worker goes on to a further unit only where the rule would select that unit next. Where the calls of a run begin and end, and whether the engine is in single-step mode, therefore changes no decision.

The engine hands fuel to three kinds of **worker**: a process slot, a service source and the mandatory queue ("Service work" below). It does not look inside any of them. A worker is **ready** when it has a pending unit. A worker is called with a quantum and answers under the execution contract of section 9: it commits its pending unit and further units while each fits the quantum, adds the cost of each to the account the unit names and to the engine's fuel count, and returns out of fuel with the cost of the unit that did not fit, yielded, waiting, or ended. A quantum of zero commits nothing and returns that cost, which is how the engine asks for it. A process becomes ready only by a unit, its own or another worker's, or by a host call. A source is ready when the engine is started and the source has work that an observation made available: an admitted record, or a timer that is due. Three rules keep the sequence the same however it is divided into calls.

- **A process slot stops being ready only by a unit of its own**: a step that waits, or the last step of its cleanup. Whatever else happens to it makes it ready or changes what its pending unit is. A slot whose process is ended from outside stays ready, with the first step of its cleanup pending (section 12). That step cannot run before the marks of the process are removed, because mandatory work comes first. An end therefore takes no turn from its worker and no ready process from its app.
- **A cost holds for the state it was asked in.** The cost of a pending unit is a function of the worker's state and of what the unit will read, such as the head of a mailbox, and a unit of another worker or a host call can change it: a `receive` that would wait costs 1, and once a message has arrived it costs what taking the message costs. The engine uses a cost only from the worker's answer in the call just before, in the same run and with no unit committed in between, and otherwise asks.
- **A call ends where the sequence turns.** A unit after which the rule would not select the same worker's next unit is the last unit of its call. For the worker of a turn this needs no test of its own. The answers waiting, yielded and ended return. A unit that does not fit the credit does not fit the quantum. And mandatory work, the one thing that goes ahead of a turn in flight, does not arise in a unit that leaves its worker running: it arises at an observation, when a process ends with marks and when an app halts, and no observation is made inside a call, no scope is due in the step that opens it (section 13), and a process is ended and an app halted only by the last unit of a call, by the mandatory queue or by a host call.

```text
smlm_run(engine, fuel, deadline):                          // on the engine thread
    left = fuel
    observe()
    loop:
        if the mandatory queue has no work:     settle()           // the turn is next: it holds a worker that can run, or has ended
        if the stop flag is set:                return STOP        // the poll
        if now >= deadline:                     return DEADLINE
        if the mandatory queue has work:        w = the mandatory queue
        else if a turn is in flight:            w = its worker
        else if a turn can be dispatched:       w = the worker of dispatch()
        else:                                   return IDLE
        n = the cost of w's pending unit
        if n > left:                            return GRANT, needed n
        arm()                                              // section 14: the earliest deadline, if it is not what is armed
        call w with a quantum of min(left, POLL), and of no more than the credit if w holds the turn
        left, and the credit of w's turn, fall by what the call spent
        if w yielded:                           end the turn

a unit of a turn, as it commits:
    the owner's cursor stands just past the worker; in an app's turn, the ring cursor just past the app
    the kind of the turn, an app's or service, is the kind that ran last

settle():                                                  // costs no fuel; judges the turn on the state it finds
    if a turn is in flight and its worker is not ready:    // it waits, has no work left, or has finished its cleanup
        the owner's first ready worker at or after the owner's cursor holds the turn, if the owner has one
    if a turn is in flight and it has no ready worker, or the pending unit of its worker costs more than its credit:
        end the turn

end the turn:
    if a unit has committed since the last observation: observe()
    the unspent credit returns to what it was lent from; to an allowance only if the turn was dispatched in the current period
    after an app's turn: the app's books are settled

every return:
    disarm the alarm if this run armed it
    clear the stop flag in one atomic exchange             // the end of the run for a stop request
    the result carries the reason, fuel - left as the fuel spent, the fuel needed and the wake time
    in a trace build, the return record is written last
```

`dispatch()`, the rotations and the books are under "Scheduling across apps" and "Service work".

- Three amounts of fuel are kept apart. A *grant* is what the host passes to `smlm_run`. A *credit* is what a turn holds. The fuel handed to one call of a worker is that call's *quantum*, which is never more than the credit, `POLL` or what remains of the grant. Fuel exists only in a grant. A credit, a deficit and a period allowance are limits on spending: they are lent and returned, and they pay for nothing. A worker knows only its quantum.
- **The next unit is priced before it is paid.** The engine selects the worker, learns the cost of its pending unit, and returns `GRANT` with that cost when it is more than what is left. The fuel needed is therefore always the exact cost of the unit that would run next in the state the run returns in, also when nothing is left, and a run returns for want of fuel only with less than that cost unspent, so **a run leaves less than `MAXSTEP` of its grant unspent when it returns for want of fuel**. The cost is the worker's answer in the call just before, when that call ran out of fuel and no unit has committed since, and is otherwise asked with a quantum of zero. Asking changes nothing, so in the ordinary mode an implementation need not ask when what is left and the credit are both at least `MAXSTEP`.
- **The turn is judged when it is next.** `settle` runs at the top of a pass in which the mandatory queue has no work. After it, a turn in flight holds a ready worker whose pending unit fits the turn's credit, so a turn that is next can always run a unit when the grant allows. While mandatory work is pending the turn is left as it is: whatever the tranches do to its worker, the turn is judged once, on the state they leave, however many calls they took. A worker that waits, or a slot that has finished its cleanup, passes the turn to its owner's first ready worker at or after the cursor, and the turn ends at once if that worker's unit does not fit the remainder; that worker is then first in line for the owner's next turn, because no unit of its own has moved the cursor past it. A turn ends when the pending unit costs more than the credit that is left, and for no other reason of fuel; it then leaves at most `MAXSTEP` − 1 of credit. A yield ends the turn with whatever credit is left. A pending unit that fits the credit and not what is left of the grant suspends the turn: the run returns, and a later run resumes the turn with the same credit and the same worker.
- The complete charge for a unit is taken before any observable effect. The cost of a step is known from its operands or from a bounded scan, before the step begins.
- **A poll precedes every hand-out of fuel, and a hand-out is at most `POLL`.** The engine therefore spends at most `POLL` fuel between two polls on every path, whatever the work is: steps, tranches of service work, or a program that yields before its quantum is used. Between two polls it also does at most one stretch of work that is not charged: one `settle`, with at most one search for a ready worker and one end of a turn; one observation; one dispatch, with at most one start of a round; the asking of at most two costs, one by `settle` and one after a dispatch; and one call of `arm`. Section 16 says what bounds each. Two polls of one run never fall at one fuel count, because the pass between them commits a unit. A poll is one load of the stop flag. It reads no clock, no queue and no deadline. The interpreter is left at a poll only through its out-of-fuel result, and an implementation may inline it into the loop.
- Within a turn, where the quanta fall does not change what commits: because `POLL` is at least `MAXSTEP`, a unit that fits the credit and the grant fits the next quantum. A turn that is cut off and resumed commits the units of an uncut one, in the same order.
- **Conservation.** `spent + left = grant` holds at every return, including after a fault, which is the outcome of a step that was paid for. The engine keeps nothing of a grant from one run to the next, and budgets cannot wrap into credit. The fuel count of the engine is the sum of the costs of the units it has committed. Inside a call the worker holds the quantum: the fuel count and the account rise as each unit commits, and `left` and the credit are brought up to date when the call returns, so during a call their values are those at the call less what the call has spent so far. The statements of this section are about those totals; the counters that report them are 64 bits wide and saturate, which at one fuel a nanosecond takes 584 years.
- **Runnable** is a predicate on the saved state: the mandatory queue has work, or a turn is in flight, or a turn can be dispatched. The result of `smlm_run` carries a wake time of zero when something is runnable (section 14). The four reasons are tested in the order of the loop, so a set stop flag gives `STOP` whatever else holds. An engine that has not been started has no ready worker and returns by the same rules.
- **Progress.** A call of `smlm_run` is an **opportunity** when its grant is at least `MAXSTEP`, its deadline is later than the clock value that its entry observation reads, and its first poll finds no stop request. An opportunity commits at least one unit when anything is runnable at its first poll, which comes after the entry observation and the `settle` that follows it: the next tranche of mandatory work costs at most `MAXSTEP`; a turn in flight holds a unit that fits its credit; a dispatched turn holds at least `MAXSTEP`. No clock reading lies between the entry observation and that poll, because a turn that `settle` ends there has had no unit since the observation. An entry observation only adds work. A host call between two runs can take a turn's work away, by changing a cost so that the unit does not fit the turn's credit, which is why the statement is about the first poll and not about the previous return. A grant of exactly the fuel needed commits the unit it was reported for when nothing in between has changed what is next or what it costs: no host call, and an entry observation that takes nothing new. Otherwise the run reports the new cost.
- **The stop flag** means "return to the host" and nothing else. `smlm_request_stop` sets it, from any context, and so does the port's alarm. A poll that finds it set returns, and every return of `smlm_run`, whatever its reason, clears the flag in one atomic exchange. That exchange is the end of the run for a stop request: a request stored before it is consumed by this run, and one stored after it, even before `smlm_run` is back in its caller, stops the next run. A request made while a run is in progress is followed by the return of that run after at most `POLL` more fuel. A request made while no run is in progress makes the next run return at its first poll, with nothing spent. Posting a record does not set the flag: the record is admitted at the next observation. The engine also reads, at an observation and nowhere else, the words that the producer of a queue publishes (section 14).
- The engine reads the clock at an observation and at no other time. A deadline that falls inside a turn, a scope's or the run's own, is signaled by the port's alarm, which sets the stop flag. The run returns at the next poll, and the observation of the next entry reads the clock. The engine keeps the alarm armed, from the first hand-out of a run until it returns, for the earliest deadline it holds (section 14).
- A resumable step stores its progress after each commit. A write that was submitted is never repeated because fuel ran out.
- A VM is never entered recursively.
- **Single-step mode** is an option of the configuration in every build, and is the stress mode that pauses at every step boundary. The quantum of a hand-out is then the cost of the pending unit, which the engine asks whenever it does not hold it, so every call commits exactly one unit and a poll precedes each. Given the same host calls, clock readings and records, and no stop inside a run, it commits the same units, makes the same decisions and returns the same results as the ordinary mode, because the one rule selects the next unit from the same states. Only the polls differ, so a stop is replayed in the mode it was recorded in.

**`POLL` and the cost floor.** The bound on a stop is in time, and fuel bounds it only if a unit of fuel is worth a bounded number of cycles. Every cost profile therefore names R, a number of cycles per fuel on the reference core, and obeys a floor: every path of every instruction, and every tranche, costs at least its worst measured cycles on the reference board divided by R, rounded up. Where the cycles of a unit depend on how its data is aligned and its charge does not, as for a chunk of bulk work (section 7), the worst case is measured at the worst alignment. A path whose worst case exceeds `MAXSTEP` × R cycles is split into resumable steps. `POLL` is the largest number, not below `MAXSTEP`, for which `POLL` × R plus the worst uncharged work fits the stop target of section 16, where that work is counted. The interval between two polls then fits the target for every mix of units. `POLL` = 32 and R = 56 are the starting hypotheses, and the first board measurements fix both. The rules of this section use `POLL` ≥ `MAXSTEP` and nothing else about its value.

**Observation.**

```text
observe():
    now = the larger of now and port.now()                  // one reading
    if now is in a later period: every allowance becomes its cap
    for each queue, in index order: read once how far its producer has published
```

An observation happens when `smlm_run` is entered, and when a turn ends after a unit has committed since the last observation. An observation follows the units and not the bookkeeping: a turn that ends before anything has run, because a host call changed what its worker would do, is settled against the reading the engine already has, and no two observations of one run are made at one fuel count. A host endpoint's `post` (section 14) makes one too, before it sends, because the message it sends carries the engine's clock value as its arrival time (section 12) and the engine may have been idle for long. An observation costs no fuel, and its work is bounded by the numbers of apps and queues. It processes nothing. A period is the interval between two multiples of the configured period on the port's clock, and one period serves the app caps and the service cap; an observation in a later period restores the allowances once, however many periods passed. Reading a queue is a snapshot: the source of the queue may consume records up to the mark that was read, a record published later waits for the next observation, and a published record does not change until its source has released it (section 14). A deadline needs no action at an observation, because being due is a comparison: a scope is due, and the source of timers is ready, when its earliest deadline is at or before `now`. An observation that takes nothing new, the same clock reading and no new record, leaves the engine's state as it was. The count of records that a full ring refused is not read here: no decision uses it, and the health report reads it when asked (section 14).

### Determinism

There are two ways to run, and the determinism claim belongs to the first.

**Logical time.** The engine takes in the outside world at an **intake** and nowhere else: the arguments of a host call, the clock and the queue marks at an observation, the stop flag at a poll, and the result of an import at its crossing. Whatever a context other than the engine thread writes and a decision of the engine uses is read at an intake, once; a gate that adds such a value names the intake that reads it. Between two intakes the engine is a function of its state. An external occurrence, an event from a driver, a clock reading, the result of an import, a stop request, is therefore not addressed by a fuel count. It is the answer to a question that the engine asks at an intake, and its position is its place in the sequence of answers. A **schedule** is that sequence. Given the same build, images, configuration and policies, and the same schedule, results, fuel counts and scheduling decisions are identical on the simulator, on QEMU and on a board. The simulator always runs this way: its host loop makes the calls of the schedule and its port answers each intake from it.

A fuel count does not identify a state of the engine, because a dispatch, the end of a turn and an entry spend none: an idle engine that is entered twice makes two observations at one fuel count. An intake is identified by the record that holds its answer, in the order of the trace (section 17): a host call, an observation with what it admitted, the result of an import. A poll that finds nothing has no record and no place in that order. A poll that finds the flag set is identified by its run and by the fuel that the run had spent, which no two polls of a run share. Two coordinates are recomputed on replay and compared: the number of the run, counted from the first call of `smlm_run`, and the engine's fuel count, which is the sum of the table costs of the units committed, whatever way an interpreter uses to charge them. Occurrences at one fuel count have one order, which the listings above fix: the call, the entry observation (the clock, then the period, then the queues by index), then the poll.

What is claimed about dividing fuel is three properties.

1. **Replay.** One schedule replays identically.
2. **Common prefix.** Dividing fuel into different grants adds entries, and an entry is an observation. If every observation after the first takes nothing new, the host makes no other call between its runs, and no stop or deadline intervenes, the engine has one sequence of units and decisions, and every division of fuel into grants commits a prefix of it, in single-step mode as in the ordinary one. The sequence does not depend on where the calls of workers begin and end either, because the next unit is selected by one rule after every unit ("Engine loop"). How far a division gets is decided by the fuel it has spent, not by the fuel it was granted: at a return for want of fuel, the engine's state is a function of the fuel spent so far. Two divisions of the same fuel can spend different amounts, because each run returns an unspent fragment, and the one that has spent less is behind the other on the same sequence.
3. **Observation.** Schedules whose observations differ may differ in outcome. A cutoff is an observation point: the engine cannot know how long it was away, and a loan can have expired meanwhile. A run cut at fuel 20, whose next entry reads a clock value past a loan's deadline, ends the borrower. The uncut run, in which the borrower returns the loan at fuel 25, does not.

**Physical time.** On a board the same inputs can arrive at different fuel counts from run to run, because cycles per fuel vary with caches, flash and interrupts. A loan can expire in one run and not in another. Nothing is claimed about two physical runs being equal. To reproduce a physical run, the engine writes a **replay trace** and the simulator replays it. A replay trace is lossless. It starts at boot or at a complete checkpoint, holds every intake with its data, including received bytes and the results of imports, and stops with a marked overflow when its storage is full. Scheduling decisions are outputs of the replay and are compared with the recorded ones; they are never fed back in. Section 17 gives the format. The bounded recorder of section 17 is a different thing: a diagnostic record that overwrites its oldest entries and cannot drive a replay.

### Cost profile 1

| Work | Fuel |
|---|---|
| Narrow operations | The table of section 9. Other scalar loads and checked operations 1–2, division 6. |
| Call, tail call and return | The table of section 9, "Call and return": 3 for a `CALL`; 3 for a `RET` or a tail call whose A is 0, and otherwise 3 + B, the count in its operand, which is at most 13. The cost is that of the operands, so a step that faults has paid it although it moved no word. |
| Reservation | 2. A failed reservation and its retry after collection are charged separately. |
| Allocation | 1 + words initialized, per step of at most 12 words |
| Binary field | 2 for a scalar up to 32 bits, 4 up to 64 |
| Bulk movement, zero fill and padding scan | 2 + ⌈bytes / 8⌉ per chunk, on the length of the chunk in bytes, rounded up: 2 for an empty chunk and 10 for a full one. The chunks of an operation are 512 bits long counted from its first bit, the last one shorter, whatever the grant, the alignment or the helper used (section 7). A chunk is one unit. |
| Send, receive, spawn, registering | 2 + ceil(bytes / 32) for the whole atomic step, at most 10. The bytes are those of the item for a step that takes one, a receive or the start step of a process, and those of the largest message of the type for a step that writes one (section 12). A receive step that removes a canceled marker, waits or times out costs 1. |
| Collection | 1 + ceil(words / 2) per step of at most 16 words. 1 + entries for up to 8 roots. Copying and scanning are charged separately. |
| Clearing a frame stack | As a collection step: 1 + ceil(words / 2) per step of at most 16 words (section 12) |
| Cleanup of an ended process | 1 + slots visited, per step of at most 8 slots (section 12) |
| Mandatory tranche | Ending the holder of a due scope, and removing one mark: fixed costs that the gate defining the mark states, each covering the port call that moves the alarm when it removes a scope. Removing a region mark costs 1. Ending the processes of a halted app: 1 + slots visited, per tranche of at most 8 slots (section 12). |
| Native import | 4 for the crossing plus a declared step of at most 12 |

The complete profile is the intended final state of the table in `spec/isa` (section 18), which today covers the bring-up slice with one cost per opcode. Completed, it gives the charge of every success, failure and resumption path of every operation, and a cost profile number identifies all of it. The number is stored in the image. Every cost profile names R, its cycles per fuel, and obeys the cost floor of "Engine loop".

A chunk of bulk work is a unit like any other, and an operation of many chunks is that many units of its process. What waits for it waits as for any work of an app: a stop for at most `POLL` fuel, another process of the app for the rest of the turn, another app for the turns ahead of it ("What is guaranteed"). No bound is stated in chunks.

### Scheduling across apps

The scheduler holds one ready entry per app regardless of how many processes the app runs. A turn goes to one process slot of the app. If its process waits before the turn's credit is used, the app's next ready slot continues with the remainder when its pending unit fits it; when it does not, the turn ends and that slot is first in line for the next. A process that ends keeps the turn for its cleanup, and the turn passes when the cleanup is done. The policy is weighted deficit round robin applied to fuel. [S5]

**Every rotation is a cursor over a fixed order, and only a unit moves it.** The apps are in a ring in admission order, the processes of an app in the order of their slots, and the service sources in the order of their numbers. The next holder is the first one at or after the cursor that qualifies, going round. A cursor stands just past the last holder that committed a unit: a unit of a turn puts its owner's cursor just past its worker and, in an app's turn, the ring cursor just past the app. Nothing else moves a cursor but the start of a round (4 below). A holder that was chosen and did not run, because the grant ran out or because its unit did not fit a remainder, is therefore still first in line. Every cursor starts at the first position. A worker that becomes ready has no place to take: it is ready, and the cursor reaches it in its place. So no order of becoming ready exists, and a turn in flight is never taken over. A worker that stays ready is not passed over: a cursor moves past it only by a unit of its own, so it commits a unit within as many of its owner's turns as the owner has workers, counting the turns that commit anything. A process that yields ends the turn: the unspent credit returns, the cursor of its app stands past it, and the app is offered a turn again when the ring cursor comes back to it. A turn can therefore end with `MAXSTEP` or more of credit left while its process stays ready, which happens only at a yield. A process slot is one worker whatever it is doing, and the scheduler sees only the cost of its pending unit. A process that is collecting spends its turns on the collector. A process that has just been started spends its first turns clearing its frame stack, which section 9 requires to be zero before its first instruction. A slot whose process has ended spends its turns on the cleanup of what the process held, which begins when the marks of the process are removed, and can be used again only when that is done (section 12). All three are units of the slot, lent from the app's deficit and allowance like its instructions. A stack is therefore cleared, and an ended process cleaned up, in the fuel of the app that started it, however often a slot is used again. They go at the app's pace and no faster: an app that has used its allowance resumes them when it next has an offer, and with a small cap they take many periods, since a turn of 16 fuel fits one clearing step of 9 and a stack of 384 words has 24 of them. A slot can be spawned into when its cleanup is done, and the process spawned into it runs its first instruction when its stack is cleared.

1. The base quantum is Q = 128 fuel and an app's weight is w = 1 to 8. An app has two balances, which are its **books**: a **deficit**, which a round grants, and an **allowance**, which a period grants to an app with a cap. An app's **offer** is the smallest of Q, its deficit and its allowance. An app is **eligible** when it has a ready process and its offer is at least `MAXSTEP`. An offer below `MAXSTEP` is never dispatched.
2. A turn goes to the first eligible app at or after the ring cursor. Its offer is lent from the deficit and from the allowance, and what the turn leaves unspent returns to both when the turn ends. The first unit of the turn puts the ring cursor past the app, as a unit moves every cursor, so an app that is still eligible waits for the others.
3. **The books are settled** when an app's turn has ended, after the observation that follows the turn's units: an app with no ready process, or with an allowance below `MAXSTEP`, gives up its deficit. From a dispatch to that moment the app's offer is out of both balances, as the credit of the turn, and nothing is concluded from the balances. No other moment needs a verdict: a slot stops being ready only by a unit of its own, so an app loses its last ready process only in its own turn, which then ends. What an app is called follows from its books and is not stored. With a ready process and an allowance below `MAXSTEP` it *sleeps* until the next period. With a ready process, an allowance of at least `MAXSTEP` and a deficit below it, it has *retired* for the round and carries that deficit, which is at most 15 units.
4. **A round** starts exactly when an app's turn is to be dispatched, no app is eligible, and some app has a ready process and an allowance of at least `MAXSTEP`. A service turn starts no round. Every such app then adds Q × w to its deficit, and is eligible. An app that became ready during a round has no deficit, so it joins at the next round. Nothing is replenished on a wakeup. Each round starts one position further along the ring than the round before, and the first round starts at the first position. The cursors persist across host interrupts.
5. Spawning and failed sends are charged. Event storms are limited by per-source quotas and by the service cap.

```text
dispatch():                                    // no turn is in flight and a turn can be dispatched
    service = a source is ready, and the smaller of Q and the service allowance is at least MAXSTEP
    apps    = some app has a ready process and an allowance of at least MAXSTEP
    if service and (the kind that ran last was an app's, or not apps):
        lend the smaller of Q and the service allowance to the first ready source at or after the source cursor
    else:
        if no app is eligible: start a round
        a = the first eligible app at or after the ring cursor
        lend a's offer to a's first ready process at or after a's cursor
```

A turn can be dispatched when `service` or `apps` holds, and `dispatch` then always dispatches a turn of at least `MAXSTEP`. The kind that ran last is the kind of the last turn that committed a unit, and before the first unit it counts as an app's. The scheduler makes its decisions in one order, which is what makes the dispatch trace of two implementations the same.

Because a turn in flight always holds a unit that fits its credit, and a dispatched turn holds at least `MAXSTEP`, every pass of the engine loop returns or commits a unit: the unit it selects is priced, refused if the grant cannot pay it, and otherwise handed a quantum that covers it. The Strata specification `spec/sched` explores the books over all small caps and remainders.

Two continuously running apps with weights 1 and 2 spend 128 and 256 fuel per round on unit-cost steps, whether the first has one process or fifty. If a process of the second app spends 90 of those units collecting, 166 remain for the app's code. With steps of other costs these figures hold to within the 15 units that a turn can leave unspent. This is a share of fuel, not of CPU time.

**A host interrupt is not a new turn.** The remaining turn credit, the worker, the books and the cursors are saved across a host cutoff. A new host grant only raises the host allowance. Example: a 128-unit turn is interrupted after 50 units; the same process resumes with at most 78, even if the host now offers 512. If the process of a saved turn is ended in the meantime, its slot keeps the turn and goes on with its cleanup when the turn is next, or the turn ends because the cleanup step does not fit the credit, as it would inside a run. A host call never ends a turn: the next run judges it. A turn is charged to the period in which it was dispatched, also when it is cut off and resumed after the boundary: its credit was lent from the old allowance and is not charged again. An uncut turn that straddles the boundary is charged the same way. A boundary is found at the first observation after it, which is the one after the turn if the turn was not cut and the entry if it was. In both cases what the turn leaves unspent returns to the deficit and not to the new period's allowance, and the app's books are settled after the observation that follows the turn, against the new allowance, so the accounting does not depend on where the host cut. The price is that within one period an app can spend its cap and, in addition, the rest of one turn that was dispatched before it, which is at most Q. Only one turn is in flight at a boundary, so over all apps and the sources that addition is at most Q in a period.

**Time and overload.** An app may have a fuel cap per host period, for example 4,096 per 10 ms, with no banking. The cap limits what is dispatched in a period; a turn dispatched before the boundary can add at most Q to what is spent in it. A cap is at least `MAXSTEP`. The whole engine also runs inside a host CPU window. Under overload the engine coalesces periodic timers, rejects new work and reports missed deadlines. It never drops a completion that owns a resource.

### Service work

Work that belongs to no process slot is **service work**: processing completions, delivering timers, ending the holder of an expired loan, ending the processes of an app that has halted, removing the marks of a process that has ended, retiring quarantined transfers. It is done by workers, in **tranches**. A tranche costs between 1 and `MAXSTEP` fuel, known before it runs and at least the floor, and it names one account before it runs: the app it serves, where there is one, or the engine. Service fuel is paid from the host's grant like any unit and is never taken from an app's deficit or allowance. Service work is of two classes.

| Class | What | When it runs | Limit |
|---|---|---|---|
| Mandatory | Ending the holder of a scope that is due; ending the processes of an app that has halted; removing the region and scope marks of a process that has ended, which gives back what its open scopes held | Before anything else | None per period. Every tranche discharges one thing that exists: a due scope, a process slot of a halted app, a mark. The planning report states what an app can cause in a period. |
| Ordinary | Processing completions and timers | In service turns, which alternate with app turns | The service cap per period, if one is configured |

**Mandatory work** is done by one worker, the mandatory queue. It holds no turn and has no credit: its tranches are paid from the grant alone, and each is added, when it commits, to the mandatory account of the app it serves. Its pending unit is the first of three kinds that has work. First, the expiry of the scope whose deadline is earliest among those at or before `now`, deadlines that are equal being taken in the order of the scopes' identities. Then the end of the next processes of an app that has halted, the apps in the order of their slots and the processes in the order of theirs. Then the removal of the innermost mark of the first process in the queue. The expiry tranche takes the scope out of the set of deadlines, which happens once, and ends its holder with `LoanExpired` unless the holder has already ended.

A process ends in three ways, and in each it is detached at that moment (section 12) and runs no instruction again: by its own step, a return or a fault, which was paid for before it could end (section 9); by the expiry tranche of a scope it holds; and by the tranche that ends it because its app has halted. A process that ends with marks joins the back of the mandatory queue, once, whatever ended it and however many of its scopes are due. Its slot stays a ready worker with its cleanup pending ("Engine loop"), so an end changes neither the worker of a turn nor the books of an app.

**A halt is one bounded change.** An app halts by `smlm_stop`, at the call, or by its own policy, in the step or the expiry tranche that ends the process whose fault halts it. The halt changes the state of the app and advances its generation, and does no work in proportion to the app's processes. From that change no process of the app runs an instruction and nothing resolves to one (section 12): every path into a process tests the state of its app, and the ends of its processes are mandatory work, which goes ahead of every step. Each of those tranches visits at most 8 process slots of the app, in slot order, ends the live ones and empties those that wait to restart, and costs 1 plus the slots it visits, the rate of a cleanup step ("Cost profile 1"). No paid instruction and no call therefore carries work that grows with the number of processes of an app.

**Mandatory work is never skipped, never overtaken and never waits for an app's fuel. It can wait for the host's.** While the queue has work, no step of any process and no ordinary tranche runs, in this run or any later one, so the holder of a scope that an observation made due never runs again. Each tranche is paid from the grant of the run that runs it. If the grant cannot pay the next one, the run returns with its cost as the fuel needed and a wake time of zero. What is guaranteed before `smlm_run` returns is that no process that has ended, and no process of an app that has halted, will run an instruction again. What can remain pending is the ends of a halted app's processes and the removal of marks, and with it the return of a loan to its driver. No tranche of mandatory work waits for anything but fuel. There is no reserve that mandatory work may spend beyond a grant, and no debt.

**What one app can make the others wait for is bounded and stated.** Every mandatory tranche discharges one thing that exists: a scope that is due, a process slot of a halted app, a mark of an ended process. A mark is made by an instruction of the process, charged to its app. A scope expires at most once, a mark is removed once, and a halt visits each process slot of its app once, so over the life of an app its mandatory tranches never exceed twice the marks that its instructions have made plus the slot visits of its halts. Nothing that grows with what a process owned is mandatory: the search of its app's registration and request slots, its mailbox and its heap are the cleanup, and the zeroing of a stack is the clearing, and both are units of the slot in its app's turns ("Scheduling across apps"). An app that spawns a process that returns at once, again and again, spends its own deficit and allowance on each round and takes nothing from another app's turns.

A count over a life is not a figure for a period, so the planning report (section 16) states, for an app with a cap, the most mandatory fuel it can cause in one period:

```text
T × 2 × (M + floor((C + Q) / m))  +  H × (S + ceil(S / 8))
```

T is the largest cost of an expiry or of the removal of a mark, M the marks that the app's processes can hold at once, C its cap, so that C + Q is the most its turns spend in a period, m the least cost of a step that makes a mark, S its process slots, and H the most halts that its restart rule allows in a period (section 12). The first term counts the marks that exist when the period starts and those the app can pay to make in it, each removed once and expired at most once. An app with no cap has no such figure, because only the host's window bounds what it spends in a period, and the report says so.

**Service turns.** Ordinary service work takes turns as an app does, outside the ring. A service turn can be dispatched when a source is ready and the smaller of Q and what is left of the service allowance is at least `MAXSTEP`. Its credit is lent from the allowance, and what it leaves unspent returns. It goes to one source, and when that source has no work left, the next ready source continues with the remainder when its tranche fits. The sources rotate as the processes of an app do. They are a closed set fixed when the engine is initialized and numbered from zero: one for each port queue, in the order of the queues, and then the engine's own. Work beyond the cap waits for the next period and is counted in the health report.

**Each source has one order for its pending work**, fixed by identities and by values the engine holds, and never by the order in which the work became pending. A queue serves its records in the order of the ring. The source of timers serves what is due by deadline and then by the identity of the registration: its app slot, its process slot and its registration slot. Two timers that are due at one observation therefore fire in the same order in every run. A gate that adds a source states its order. A record or a firing takes a bounded number of tranches, and each tranche lowers what is left of it.

**Alternation.** When both a service turn and an app turn can be dispatched, the one dispatched is of the other kind than the one that ran last. Every dispatched turn commits at least one unit when the grant allows, so neither kind shuts the other out, however the host divides its fuel. No share of fuel is promised to either: a service turn can spend up to Q, and an app with a small cap gets less than the sources do. The service cap is what limits the sources. A source that stays ready commits a tranche within as many service turns as there are sources, counting the turns that commit anything, because a cursor moves past a source only by a tranche of its own. How long one record waits is not a number of turns. It follows from the records ahead of it in its ring, the tranches each takes, the turns of the other sources and of the apps in between, and the service cap, and the planning report derives a figure where each of these is bounded.

**The funding rules.** Fuel exists only in a grant, and a run spends at most its grant. A unit runs only if its whole cost is at most what the run has left and, in a turn, at most the turn's credit, and the cost is taken before the unit has any effect. A unit names one account before it runs, and the worker that commits it adds its cost to that account: per app, steps, ordinary service and mandatory service, and for the engine, ordinary and mandatory service. The claims on a run's fuel are served in one order: mandatory work, the turn in flight, a new turn. It follows that the fuel a run spent is the sum of the costs of the units it committed, and that over the life of the engine the grants equal what was returned unspent plus the accounts. The order of the claims does not depend on how the host divides its fuel.

**What the host owes.** The host owes the engine a call of `smlm_run` in four cases: while the wake time of the last result is zero; once its clock has reached that wake time; after any other call of the engine, a `post`, a `take` or `smlm_stop`, which makes the wake time stale; and after a producer has posted, which is what the doorbell reports (section 14). While it owes a call it keeps calling, and among its calls opportunities ("Engine loop") keep coming: calls with a grant of at least `MAXSTEP`, a deadline that has not passed and no stop pending. Every opportunity commits a unit when anything is runnable, and the order of the agenda gives every app that stays eligible a turn in every round, every ready source its place in the rotation, and mandatory work the front. Nothing in a saved engine becomes runnable by itself, because the engine learns the time only when it is entered: a host that sleeps past a wake time leaves a loan unreclaimed and a timer unfired for as long as it sleeps. A host that stops before every run, sets every deadline to the present or grants less than the fuel needed can hold the engine still. No division of fuel into grants of at least `MAXSTEP` can.

The planning report (section 16) tests a configuration against the host's window. With W the fuel the host gives in a period, in k grants, and with a cap on every app and on service work, the caps together with Q, for one turn dispatched before the period, and the mandatory figure of each app ("What one app can make the others wait for") should not exceed W − k × (`MAXSTEP` − 1). The test finds configurations that cannot fit. It promises no capacity: a run that is stopped or meets its deadline can return any part of its grant, and the fragment of at most `MAXSTEP` − 1 is the most only for a run that returns for want of fuel. The subtraction is a safe estimate, not the worst case that occurs: two runs in a row that return for want of fuel with the same unit pending cannot both leave `MAXSTEP` − 1. A configuration with an app or with service work that has no cap has no such sum, and the report says so. Ordinary service work is bounded in a period by the service cap and one turn, for all apps together. What one app causes of it is not bounded separately: a quota limits the timers and requests an app holds at once, not how often one of them fires. The accounts report it for each app.

### What is guaranteed

| Property | Guarantee |
|---|---|
| Fuel share | Apps that stay eligible through a round, that is ready, not asleep on their cap and not giving up their deficit, receive deficits in proportion to their weights. Each can leave up to 15 units unspent in a round and carries them. An app that sleeps on its cap or waits receives less. |
| Event acceptance | An event for a process is recorded in storage reserved when it was registered. It is not lost because the process or its app has no fuel. |
| Resource retirement | Ending the holder of an expired loan, ending the processes of an app that has halted and removing the marks of an ended process, which returns what its scopes held, are mandatory service work. It is never skipped and never overtaken: nothing else runs while it is pending. It is paid from the host's grants, so it can wait for the host and for nothing else. Completion processing and timers are ordinary service work and can wait for the next period. Neither waits for an app's fuel. The cleanup of what an ended process held of its own app's is that app's work and waits for its fuel, through as many periods as its cap makes it take (section 12). |
| Host fuel | A run spends at most its grant. When it returns for want of fuel it reports the exact cost of the next unit in the state it returns in, and has left less than that unspent. An opportunity, a run with a grant of at least `MAXSTEP`, a deadline that has not passed and no stop pending, commits at least one unit when anything is runnable at its first poll. |
| Division of fuel | The units the engine commits and the decisions it makes do not depend on how the host divides its fuel into grants, on where the engine's hand-outs begin and end, or on single-step mode, as long as the intakes are the same. |
| Service and apps | When both can run, service turns and app turns alternate, so neither shuts the other out, however the host divides its fuel. No share of fuel is promised to either. |
| Interference | What one app can make the engine spend outside its own turns is bounded and stated: mandatory work by the marks its own instructions made and the slot visits of its halts, with a figure for a period when the app has a cap; ordinary service work by the service cap, for all apps together. Its instructions, its collection, the clearing of its stacks and the cleanup of its ended processes are spent from its own deficit and cap. |
| Stop | A stop request made while `smlm_run` runs makes that run return after at most `POLL` more fuel. One made between runs makes the next run return at its first poll. The return consumes the request. |
| Response time | Not guaranteed. An app that has used its period allowance does not run until the next period, so an event can wait almost a full period. A process also waits through its own collection. |

A percentile from a benchmark is never a deadline guarantee. Work with a deadline shorter than the engine can show on the target board belongs in native code (section 13).

### Native imports and time

A fuel charge cannot bound the duration of C code. A synchronous import therefore declares a maximum duration in microseconds, measured on the target board, together with its maximum input size and the contexts it may run in. It must not block, poll for a device or take a contended lock. Longer work is split into resumable steps or done by a driver as an asynchronous request. Profiling builds time every import call. Overruns are counted per import and reported through the health interface (section 14), and board policy can disable an import that keeps overrunning. The cost floor applies to an import as to any step: its declared duration, in cycles, divided by R is at most the fuel of its declared step.

The result of an import is an intake ("Determinism" above). It is taken at the crossing, inside the step, and a replay supplies it from the trace instead of calling the import.

## 12 Applications and processes

### Processes

A process is the only unit of concurrency. It has a private memory block, a mailbox and a message type. Processes share no memory: there is no mutable global state (section 4), and a reference in one process cannot denote the memory of another (section 6). A process can be preempted anywhere without disturbing anyone else's invariants. It is collected independently. It can fail and be restarted alone.

An app is one image plus the processes started from it. The app is the unit of admission, policy, fuel and restart limits. The process is the unit of memory, execution and failure.

```sml
signature PROCESS =
sig
  type 'm pid            (* one incarnation of a process *)
  type 'm service        (* a named endpoint, resolved to its current incarnation at each send *)
  type 'm mailbox        (* the receiving end, held only by the process itself *)
  type ('a, 'm) class    (* a process class declared in the manifest *)

  datatype sendError  = Full | Closed | TooLarge
  datatype spawnError = NoSlot | ArgTooLarge
  datatype origin     = Peer of u32 | Timer of u32 | Device of u32
                      | Request of u32 | Monitor of u32

  val self      : 'm mailbox -> 'm pid
  val send      : 'm pid * local 'm -> (unit, sendError) result
  val receive   : 'm mailbox -> 'm
  val receiveIn : region * 'm mailbox -> local 'm
  val receiveBy : 'm mailbox * Time.instant -> 'm option
  val origin    : 'm mailbox -> origin      (* of the message received last *)
  val missed    : 'm mailbox -> int         (* firings merged into that message *)
  val spawn     : ('a, 'm) class * local 'a -> ('m pid, spawnError) result
  val monitor   : 'm mailbox * 'n pid * 'm -> u32      (* its token *)
  val serve     : 'm mailbox * 's * local (region * local 'm * 's -> 's option) -> unit
  val progress  : unit -> unit                         (* advances the app's progress counter *)
end
```

The entry function of a process has type `'a * 'm mailbox -> unit`. The process ends when it returns. A mailbox value cannot be sent or stored in a message. It occupies no slot: a process has one mailbox, and every operation on a mailbox acts on the mailbox of the process that executes it, so no instruction names a mailbox and no process can receive from another's. The `receive` functions are the only operations in the language that wait. `receiveBy` returns an item if one is in the mailbox when the process runs, even when the deadline has passed by then. It returns `NONE` only when the process runs at or after the deadline with nothing to take, so a loop that handles other messages while it waits for a reply compares the clock with its deadline itself. The deadline is one of the engine's wake sources (section 14). Among timers that are due at one clock value it is served after the registrations of its own process (section 11), so a timer message that is due with the deadline is received and the timeout is not taken. `serve` is the standard loop of section 5: one message and one region per iteration, ending when the handler returns `NONE`.

A **process class** is declared in the manifest with its entry function, memory sizes and number of slots. Processes of a class are reserved when the app is loaded and started with a `unit` argument when it is started (section 14), or created by `spawn` while the class has an empty slot. The argument of `spawn` must be of a sendable type.

`spawn` is one step, and it decides before it changes anything. It finds the encoded size of the argument, with the walk that also makes every check of the value ("Messages" below), and returns `ArgTooLarge` if a message of that size could not be sent to a process of the class or its record does not fit the class's mailbox. Then it looks for an empty slot and returns `NoSlot` if the class has none; the empty slots of a class form a list, so nothing is searched. A slot is empty again only when the cleanup of its last process is done ("Failure and supervision"), so `NoSlot` lasts until the app has paid for a cleanup, and the first instruction of the next process waits for the clearing of its stack as well. Otherwise it writes the argument into the slot's empty mailbox as its first record, exactly as `send` writes a message, and only then makes the slot live, so nothing reaches a slot whose argument is half written. The `pid` carries the generation that the slot has, because a generation advances when a process ends. Nothing is allocated, because the memory of every slot was reserved when the app was loaded, so a refused `spawn` leaves nothing to undo. The step costs the price of its argument's type ("Messages" below), whatever it returns. Messages sent to the new process before it has run wait behind the argument.

**The start of a process.** A slot becomes live by `spawn`, by the start of its app or by a restart, and each sets a constant number of fields. Before its first instruction a process clears its frame stack, in its own turns and at the cost of a collection step for every 16 words, as a collecting process spends its turns on the collector (section 11). No instruction therefore runs on a stack that is not zero (section 9), and the clearing that an app can cause is paid from that app's fuel. A spawned process then takes its **start step**: it decodes the argument record into its heap and into the slot words of the argument, which are words 0 upward of the stack, as a receive decodes a message, and it is charged as one, by the bytes of the record. It writes exactly those words. Their number comes from the verified descriptor of the argument, and it is the number that the admission of the class compares with the entry frame (section 9).

### Messages

- **Sendable types.** A message type is built from scalars, enums, tuples, records, non-recursive datatypes, `bytes` and, inside one app, `pid` and `service`. Functions, refs, arrays, mailboxes, capabilities such as a writer (section 5) and other handles are not sendable, and neither is a type that holds one of them at any depth, whatever slot represents it. The check is static.
- **Small.** An encoded message is at most 256 bytes, and less if the manifest says so: `max_message_bytes` is the limit of every mailbox of the app. In the ring a message is one record. It has three words of framing, which hold its length, the sender's identity and its arrival time, and then the encoded bytes, padded to a whole word. A message of n bytes therefore occupies 12 + 4⌈n/4⌉ bytes. The limit does not count the framing. The sender's identity is a number from 1 to 65,535 that the firmware catalog gives the sending app or host endpoint. The engine vouches for that and for nothing more: a `pid` that a message carries is its sender's statement. The arrival time is the whole 64-bit clock value (section 14). Bulk data does not travel in messages (below).
- **Bounded when decoded.** For every message type the schema section of the image holds a **descriptor**: the canonical form of the type ("Routes between apps"), its codec table, and five figures under the app's limit L: the slots s of a value, the smallest encoding m, the largest encoding e of a type that has no `bytes` field, the most objects that decoding one message creates, and a bound w on the words those objects occupy. A value is built with one constructor of each datatype it passes through. For any such choice, whether or not a message within L can carry it, take o the words of its boxed objects, k its `bytes` fields and f its encoded size when those fields are empty. Its amount is o when k is 0 and o + 2k + ⌊(L − f + 3k)/4⌋ otherwise, with the division rounded toward minus infinity, and w is the largest amount over all choices, and at least 0. No value within L occupies more. A type is sendable only if a value has at most ten slots, which is what `send` can pass beside a `pid` in the 12 words of a call (section 9); if it fits one step, with at most eight objects and w at most 128 words, which is 512 bytes; if m is at most L, so that some value can be sent; and if its canonical form, in which every datatype is written out with its constructors, has at most 4,096 nodes and 32 levels. The compiler counts the nodes and the levels from the declarations before it builds a form or a table, and the verifier counts them as it reads, so neither builds or walks a form above the bound. A sendable datatype therefore has fewer than 4,096 constructors. A wider group of values is declared as a datatype and is then one slot and an object. The compiler computes the figures. The verifier derives each of them again from the codec table and refuses a descriptor that records another, so the engine relies on no number that an image chose.
- **Encoding.** The wire form of a value follows from its type alone, and one value has one encoding. The table below gives it.
- **One codec.** The engine encodes and decodes. No code of an app writes or reads the bytes of a mailbox. The codec table of a descriptor holds the parts of the wire form in wire order, which are integers with their widths, `bytes`, `pid`, `service` and datatypes with their constructors, and for each datatype the representation that the image gives it (section 6), with the shape of each boxed constructor or its singleton. The entries of each constructor end in an end mark, which states the slots that a flat datatype leaves unused after that constructor and where the walk continues. A datatype has an entry only if it has two or more constructors or one that is boxed, so every entry reads a tag or opens an object. The table holds no places. The engine's codec is one loop that reads the table forward only and fills the slots of a value in the order of the entries, which is the order of slots, moves into the payload of an object when a boxed constructor begins and returns when it ends. An object it creates is therefore written from its first word to its last. The verifier checks that the entries are those of the canonical form, compared as trees; that every stated representation adds up and every end mark is the one it derives; that the payload of each boxed constructor's shape is exactly the slots of its entries, reference for reference; and that each singleton is an object of the image. A decoded object is then complete, and every reference in it is null or valid (section 6), for any image the verifier admits and any bytes. The loop keeps a stack of the boxed constructors it is inside, at most eight, and tests it at every push. It visits at most one entry for each encoded byte and one for each object, with one end mark for each datatype entry, however deeply the type is nested. Every record in a mailbox was written by the engine from a descriptor whose canonical form is that of the mailbox's type, so a receiver never meets bytes that its decoder does not expect, whatever the sender's code does. An integer is sent as the low bytes of its slot and extended by its sign when it is received, so a receiver holds no integer outside its type. **Every instruction that encodes or decodes names one descriptor of its image, and that descriptor alone gives the step its operand span, its room and its table.** The step requires it to be the descriptor that the other side has, which inside one image is a comparison of two indices: that of the mailbox of the executing process for a receive and for an operation that registers, that of the destination's mailbox for a `send` to a `pid` or to a service of the app, that of the route for a `send` to a route, and that of the class's argument for a `spawn`. A step whose descriptor is another is an engine fault of the process that executes it: it ends that process, as any fault does, before it writes a word or takes a slot, and touches nothing else. Two images agree on a message type when their canonical forms are equal, and that is tested where a route is bound and nowhere else. The slots and the decoded words of a type are each image's own.
- **Send is atomic.** `send` is one step, and it decides before it writes. It finds the encoded size of the value with a walk that reads only constructor tags and the lengths of byte fields and that makes every check of the value: a reference it follows denotes an object of the sender or of the image, of a shape the table gives, and a view lies inside the bytes of its owner. A value that fails a check is an engine fault of the sender. The walk stops at the first sum above the limit of the sender's app. The step costs the **price** of its type: 2 + ⌈M/32⌉ fuel for the largest message M that the type has under the limit, which is the limit itself for a type with a `bytes` field, whatever the value and whatever the step then returns. The price is known from the descriptor, so the engine walks no value to learn what a `send` costs. `spawn` and every operation that registers are priced in the same way. It resolves the destination, checks the limit and the space, encodes the message directly into the receiver's ring, which after that walk cannot fail, and publishes it. Because a message is small this is a bounded step. There is no partly sent message, no reservation that another sender could be stuck behind, and nothing to cancel if the sender is stopped. The argument is `local`, so a view into a loaned frame or a region object can be sent directly: one copy, no heap allocation in the sender.
- **Send never waits.** A mailbox is a ring of fixed size owned by the receiver. `send` returns `Closed` when the destination has no live incarnation or its route is revoked, `TooLarge` when the encoded message exceeds the limit of the sender's app or of the receiver's, and `Full` when the ring lacks space for the record at this moment. The three are tested in that order, and a send that returns one of them has written nothing. `Full` is worth retrying. `TooLarge` is not.
- **Receive.** A receive is one resumable instruction, and each of its steps looks at the record at the head of the ring. The instruction names its descriptor and the first slot of its destination. The destination is the span of slots that the descriptor gives the type, with the origin and the count where the form returns them, and admission checks that span against the frame (section 9). The step tests that the descriptor is that of the process's own mailbox, and a receive with another is an engine fault. If the head is a message, or the marker of a pending registration (below), the step decodes the item, removes it and completes. It is charged by the bytes of the item, on the message row of the cost profile (section 11), and the cost is read from the length at the head before the step begins. `receive` and `receiveBy` decode into the receiver's heap and `receiveIn` into a region, and the message's slots go into the frame. If the head is a marker whose registration is not pending, the step removes it for 1 fuel and the instruction runs again. If the ring is empty the process waits, or `receiveBy` completes with `NONE` when its deadline has passed; that step costs 1 fuel as well. A process that waits therefore has an empty ring, and the first record appended makes it ready.
- **Room for the largest message.** A receive does not size its need from the item it takes. It needs room for w words, the bound of its mailbox's type, whatever is in the mailbox. For the heap the compiler reserves w before the receive instruction (section 6), so a collection, if the process needs one, runs before it waits and not after a message has arrived for it. For a region the step needs w words below the region's ceiling, and it is a `RegionLimit` fault otherwise. The step checks the room itself before it writes, and its decoder checks every object it creates against w, so no item, whatever its bytes and whenever it arrived, makes a receive write outside its room. For the heap a failed check is an engine fault, never an unchecked write. A message whose representation holds no reference (section 6) has w = 0, is received into slots and allocates nothing. That is a property of the representation: a datatype that is boxed because a payload is wider than three slots needs room even when every field is a scalar. A message that carries bytes always needs room, because the ring is reused.
- **Results are built by ordinary code.** The receive step produces the message, its origin and its count, all in slots. Whatever object the program's use of the result requires is built after the step by ordinary allocation, and the compiler adds its size to the reservation before the receive. The size follows from the type of the result as section 6 represents it, and from whether the program keeps the value or only matches on it. For a message of four slots the `SOME` of `receiveBy` is an object of five words: the compiler reserves w + 5 before the receive when the program keeps the option, and nothing more than w when it only matches on it. The option of a message of at most three slots is flat and needs nothing more.

| Type | Wire form |
|---|---|
| `u8`, `i8` | 1 byte |
| `u16`, `i16` | 2 bytes, little-endian |
| `u32`, `i32` | 4 bytes, little-endian |
| `u64`, `i64` | 8 bytes, little-endian |
| `unit` | Nothing |
| Tuple | The components in position order |
| Record | The fields in the label order of section 6 |
| Datatype with one constructor | The payload of the constructor |
| Datatype with 2 to 256 constructors | One byte holding the constructor's number, then its payload |
| Datatype with more constructors | The number in two bytes, little-endian, then the payload |
| `bytes` | One byte holding the length, 0 to 255, then the bytes |
| `pid` | 8 bytes: the process slot and its generation, each as a `u32` |
| `service` | 4 bytes: the number of the service in its app |

Signed integers are two's complement. `bool` is the datatype `false | true`, one byte. There is no padding, so the summary of section 19 is `flags`, `peak` and `t` in seven bytes. A record whose tag is not a constructor's number, whose length runs past its end or which has bytes left over is malformed, and no value is published from it: the offset of the destination does not move and the record stays in the ring. The engine writes no such record, so meeting one is a failure of the engine's own invariants and not a fault of a process; its handling is settled at gate G8b (section 20). Whatever that gate decides, the process whose receive met the record does not run again and is not collected, because its destination slots may hold references to objects that were never published.

**What a successful send means.** The message is in the receiver's mailbox, once. It does not mean the receiver has taken it or acted on it. Messages still in a mailbox when its process ends are discarded and counted. The runtime never retries a send or an external effect. A protocol that must survive a restart carries request identifiers and makes its operations idempotent.

### Arrival order

A process takes items in the order they arrived, whatever their source, and the ring itself holds that order. The ring is a queue of whole records, and only its head is ever decoded or removed. A message is appended to the ring when it is sent. A registration that becomes pending appends a **marker**, a record of four bytes that names its slot. The receive step takes the record at the head: a message is decoded, and a marker delivers the message of the registration it names. Neither messages nor events can starve the other, and a `Stop` message that is in the mailbox is reached in its turn.

Three rules keep this bounded.

- Ring space for one marker is set aside for every registration slot that the manifest configures, whether or not the slot is in use. With a ring of B bytes and R slots, messages occupy at most B − 4R bytes. A firing can therefore always record its place, also in a mailbox that peers filled before the registration was made.
- A slot has at most one marker in the ring. Later firings merge into the pending one and keep its place.
- A marker is removed only at the head, by a receive step of its owner. A marker whose registration has been canceled stays in the ring until then, and removing it is a step of its own. If its slot has been registered again and has fired by then, the new registration is delivered at that marker and adds no second one.

There are no sequence numbers, so nothing wraps. The one departure from arrival order is the last case, in which a registration made after a cancellation can be delivered at the place of the one it replaced, ahead of records that arrived before it fired. It happens at most once for each slot whose marker lies ahead of a given record. A record that had r records ahead of it when it arrived leaves the ring in the (r + 1)-th removing step of its owner, canceled markers included: an append puts nothing ahead of it, a marker that is used again was ahead already, and every such step removes one record. No arrival can delay it. This is a statement about records that are in the ring. It promises nothing to a sender that finds the ring full.

Draft 0.4 ordered items by a 32-bit sequence number. The second review showed that canceled firings could make the comparison wrong, and that a wrong order could make `receive` decode an item other than the one it had reserved space for.

### Events are messages

Timers and drivers deliver into the same mailbox. `Timer.after (mailbox, duration, m)` and `Timer.every (mailbox, period, m)` deliver `m` when they fire. A driver's `notify (device, mailbox, m)` delivers `m` when the device has something to take. An asynchronous import is started with the message to deliver on completion. `monitor (mailbox, pid, m)` delivers `m` when that incarnation ends. Each of these returns a token that identifies the registration: its slot in the low 8 bits and the slot's generation in the other 24.

Each of these is a **registration**. A process has the registration slots that its class configures, and registering takes the lowest-numbered free one. Its message is encoded when it is registered and kept in the slot, so delivery cannot fail for lack of mailbox space. Registering is one step that decides before it acts: it tests its descriptor, sizes the message, finds the free slot and makes the checks of its source, and only then takes a slot, a timer, a request or a block. Registering with no slot free, or with a message above the app's limit, is a `Quota` fault. A slot is in one of five states. They say whether it holds a registration, whether that registration has a firing that is not yet delivered, and whether a marker of the slot is in the ring. A pending registration always has its marker in the ring, and no state says otherwise. Every change of state happens on the engine thread.

| State of the slot | A firing of k ticks of its registration | Cancellation | Its marker reaches the head of the ring |
|---|---|---|---|
| Free | — | — | — |
| Free, marker in the ring | — | — | The marker is removed. Free. |
| Idle | Pending with count k. A marker is appended. | Free | — |
| Idle, marker in the ring | Pending with count k. The marker in the ring serves. | Free, marker in the ring | The marker is removed. Idle. |
| Pending | The count increases by k, saturating at 65,535, if the registration repeats. Ignored if it fires once. | Free, marker in the ring. The pending firing is discarded. | The message is delivered with the count, and the marker is removed. Idle if the registration repeats, free if it fires once. |

Registering makes a slot in either free state idle and leaves its marker, if it has one, where it is. A firing names a token, and a firing whose token is not that of the slot's registration changes nothing.

A firing after the delivery starts a new pending state with a new marker, so below saturation no firing is counted twice or lost. A firing carries a number of ticks, which is 1 for every source but a repeating timer that is served late. A timer with deadline d and period p that is served at clock value t fires once, with 1 + ⌊(t − d)/p⌋ ticks, and is next due at the first of its deadlines after t, so serving a timer costs the same however long the engine was away. A period is at least one tick of the clock. `missed` returns the count minus one, and 65,534 means that many or more. Two rules complete the protocol. A level-triggered source is checked when it is registered and again after each consuming operation, and it fires if work is waiting. An event that stands for a distinct resource, such as the completion of one request, has a registration of its own and is never merged with another.

A registration that fires once, that is `Timer.after`, the completion of a request or a monitor, is released when its message is delivered, and a second firing of it is ignored. A repeating one lasts until the process cancels it by its token. Any registration can be canceled, and a cancellation discards a pending firing. A registration thus ends in one of three ways, and one function performs them all: it is delivered, it is canceled, or it is cleared by the cleanup of a process that has ended. In each the slot's link to its source is removed. Delivery leaves the source as it is: a request whose completion message has been delivered keeps its result, and its block if it has one, until the program observes it through its handle (section 13). Cancellation and clearing stop the source: a timer leaves the timer structure, a device subscription is cleared, and a request is released by its identity, its slot and its generation, which cancels it if it is outstanding and discards its result if it has completed. No step of messaging returns a block to a pool or frees a transfer record: a request that is canceled while its transfer is active leaves an abandoned transfer, which keeps its record and its block until the engine retires it (section 13). Clearing also leaves the slot in its initial state, free, without a marker and at generation zero, and reports a pending firing to the cleanup that counts it. A monitor keeps the watched `pid` in its own slot. When a process ends, its cleanup finds the monitors of that incarnation by looking through the registration slots of its app, so a process keeps no list of its watchers and canceling a monitor is only canceling a registration. A slot can be registered again at once, and a firing addressed to the earlier registration is recognized by its generation and ignored. A timer that is served and finds its registration or its process gone leaves the timer structure in that service, so it is served once. When a process ends, its registrations are cleared and each pending one is counted as one discarded message ("Failure and supervision").

The generation of a slot advances when a registration in it ends, by cancellation or by the delivery of one that fires once. It wraps after 2²⁴ registrations in one slot, which is 4.7 hours at a thousand a second. That is safe because nothing in the engine holds a token after the registration it names has ended: the slot owns the link to its timer, device subscription, request or watched process, and ending the registration removes the link before the generation advances. The only copy of an old token is then one that the process itself kept. Using it 2²⁴ registrations later is that process's own error, and it can act on a later registration of the same process and on nothing else. Across incarnations no token is accepted, because a source names the process generation as well and that is checked first (section 13). A token is a number that means something to the incarnation that was given it and to no other. It is not a capability: a process may put one in a message like any `u32`, a restarted process is given the same numbers again, canceling by a number that equals a current token of the caller cancels that registration wherever the number came from, and canceling by one that names no current registration of the caller changes nothing.

`origin` and `missed` describe the message received most recently. A `receiveBy` that times out leaves them unchanged. A message from a peer has `missed` zero. Before the first message they are `Peer 0` and zero; sender identities start at 1, so 0 names nobody. `origin` tells where that message came from: a peer process and its host-assigned sender identity, or the token of the timer, device registration, request or monitor that produced it. Two requests registered with the same completion message are told apart this way. The status of a completed request is then read from its handle (section 13). A library that receives on its caller's mailbox changes what `origin` reports afterward. The receive step itself delivers the origin and the count together with the message, in slots, so a receive form that returns all three needs no state in the mailbox, and no object unless the program keeps its result under an `option`. How that form is spelled, and whether `origin` and `missed` remain beside it, is a question of the language surface that gate note G6 (`docs/gates/g6-messaging.md`) puts to the owner.

### Services and addresses

A `pid` names one incarnation of a process. Every send checks that the process slot is live and that its generation is the `pid`'s. From the transition in which the process ends, a send returns `Closed`, and the address never reaches a successor.

A `service` names an endpoint that outlives incarnations. `Service.send` resolves it to the current incarnation at each send. For a service of the app's own it returns `Closed` only while there is none. For a route's service it also returns `Closed` once the route is revoked. `Service.whereis` returns the current `pid` if there is one, for a service of the app's own. It is not available for a route: a route's service can only be sent to, so revoking the route ends the access. A process can monitor only processes of its own app. The build generates a `service` value for every class that has exactly one process started at admission and for every route. That is how the processes of an app find each other, and how they find each other again after a restart.

### Knowing that a peer has gone

A monitor on an incarnation that has already ended fires at once. `monitor` covers the case that a timeout cannot: a requester that has sent its request and is waiting for a reply learns that the server ended. It is the one piece of Erlang's failure signaling that 0.1 includes. Links and supervisors written in the language remain later work.

Because `send` never waits, two processes with full mailboxes that each insist on sending before receiving make no progress, however fairly they are scheduled. Nor does anything promise a sender that it will find room: a mailbox that other senders keep full returns `Full` to it every time, so a protocol that must get a control message through sets capacity aside for it. The Basis documents and supports the patterns that avoid this: keep receiving while a send is pending, give every request an identifier and a deadline (`receiveBy`), and use credits for streams so that a sender never has more outstanding than the receiver has room for.

### Routes between apps

A message between apps travels through a **route**. The sending app's manifest names the route and host policy binds it to a service of another app or to an endpoint of the host firmware (section 14). The sender sees a `service` value.

Binding checks a canonical, versioned schema, not just a hash of a shape. The **canonical form** of a message type is a byte string: the version of the wire encoding, the qualified type name, and the type as a tree in preorder, with every integer's width and sign, every record's labels in order, and every datatype's qualified name and its constructors in order with their names. It says nothing about an image's representation. Two schemas agree when their canonical forms are equal byte for byte, and binding succeeds only then. The encoded sizes are not compared, because they follow from the form. The slots and the decoded words of a type are each image's own (section 6) and need not agree: each side decodes by its own descriptor. For a type with no `bytes` field, binding also requires that its largest encoding fits the message limit of both sides. A type with a `bytes` field has no largest encoding of its own: a message of it that exceeds either limit is `TooLarge` when it is sent. Admission makes every mailbox large enough for the largest message that its type and limit allow (Manifest), so a message that is not `TooLarge` can always be delivered to an empty mailbox. The verifier checks that the codec table of a descriptor puts on the wire exactly what its canonical form prescribes, constructor by constructor, so an image cannot be bound by one form and send another. The build report lists every route with both schemas and both limits.

Each delivered message carries a host-assigned sender identity. A `pid` or `service` cannot be sent across a route, so the rights of an app are exactly its routes and imports.

### Bulk data

Release 0.1 has no way to pass a pool block from one process to another. A process that receives a frame borrows it, takes what it needs and sends a small message, as the walkthrough of section 19 does. Data that must reach another process whole is copied in messages of at most 256 bytes. A pipeline that needs the original frame at several stages belongs in one process or in native code.

Draft 0.4 let a message carry a sealed block. The second review showed what that needs before it is safe: a token that names one owner, a state that forbids sending or releasing a block while it is being read, a check of the receiver's quota before publication, and rules for a block that appears twice in a message or sits in a stored timer message. Block transfer returns after 0.1, with that protocol and a model of it.

### Manifest

```toml
[app]
id = "sensor"
abi = 1
weight = 2
fuel_per_10ms = 4096
max_message_bytes = 64
pool_blocks = { small = 2 }   # blocks its requests may hold, per pool class
pending_io = 2                # request slots, shared by the app's processes
required = true               # the engine does not start without this app
imports = ["sensor.rx", "clock.monotonic"]

[[process]]
name = "parser"
entry = "Parser.main"
start = 1                     # started when the app starts
memory = "fast"               # memory class, see section 14
heap_space_bytes = 4096       # one of two equal spaces
stack_bytes = 1536
scratch_bytes = 1024
mailbox_bytes = 512
registrations = 4             # timers, notifications, monitors
loans = 2                     # scoped calls that may be open at once
on_fault = "restart"          # or "restart-app", "stop"
on_exit = "stop"              # or "restart"
restart_limit = 5
restart_window_ms = 60000
heartbeat_ms = 1000           # health deadline, see section 14

[[process]]
name = "worker"
entry = "Worker.main"
start = 0
slots = 2                     # at most two alive, created by spawn
heap_space_bytes = 1024
stack_bytes = 512
scratch_bytes = 256
mailbox_bytes = 128
on_fault = "stop"             # required for a class that is spawned

[[route]]
name = "samples"              # bound by host policy to a service of another app
```

Sizes have no defaults. `memory` defaults to `normal`, `registrations` and `loans` to 0 and `on_exit` to `stop`. `slots` defaults to `start` for a started class and must be written, at least 1, for a spawned one. A class without `heartbeat_ms` has no health deadline. `on_fault` is always written, and the restart limit and window are written for any class that restarts. A class is either started at admission, with `start` processes and no further slots, or spawned, with `start = 0`. `mailbox_bytes` is a multiple of four, `registrations` is at most 256, `restart_limit` is from 1 to 16 and `restart_window_ms` is at least 1. Message types and their maximum encoded sizes are not in the manifest. They come from the schema section of the image.

Admission checks every class against its message type, with the figures that the verifier has derived. The smallest encoding of the type is at most the app's limit, so that something can be sent to the mailbox. The mailbox, less four bytes for each registration, holds the record of a message of as many bytes as the limit, or as the type's largest encoding when the type has no `bytes` field and that is less. For a spawned class both hold for the argument type as well, one heap space holds the bound w of the argument type, and the slot words of the argument fit the entry frame (section 9), so the start step of a spawned process always has its room.

A request is not a grant. Host policy decides what each app receives. An app whose requested import is not granted, or whose route is not bound, is not admitted, so neither is discovered at run time. For each authorized import and bound route the host issues an opaque, typed, generation-checked handle, and ownership and rights are validated on every host crossing. Every size above is an enforced ceiling. The manifests of a firmware build and the board description are facts for the Strata specification `spec/budget`, which checks the whole configuration (section 18).

### Failure and supervision

A process ends by returning from its entry function, by a fault, by the expiry of a scope it holds, or because its app has halted. Whatever ends it, it ends in one transition, the **detachment**: the process slot leaves the state live and becomes ending, its generation advances, the time it was alive is added to the slot's total, and what is to follow is decided and recorded. The transition is a constant amount of work in the unit that ends the process: its own step, the expiry tranche, or the tranche that ends the processes of a halted app (section 11). An observation detaches nothing. Every path that could reach or run an incarnation tests two things, that its slot is live and that its app is running. From the transition on, a send to its `pid` or to its service returns `Closed`, a post from a host endpoint included, the scheduler gives it no step, and a firing addressed to it names a generation that the slot does not have and is ignored. A completion for a transfer that it submitted publishes nothing to it, and the engine retires the transfer all the same (section 13). Nothing can change its mailbox, its registrations or its requests afterward, so they stay as the end left them. A fault also records the app and image IDs, the process, PC, reason, high-water marks and last operation.

What is left of the end has two parts with different payers. First the region and scope marks of the process are removed, from the innermost outward, which resolves every open scope by abandoning it (section 13). This is mandatory work of section 11: nothing else runs while it is pending, and it is bounded by the marks of one process, each of which an instruction of the process paid to make. Then comes the **cleanup**, in bounded steps. The monitors on the incarnation are found among the registration slots of the app and fired. The registrations of the process are cleared, each pending one is counted as one discarded message, and every registration slot is left in its initial state. Its requests are released: a submitted one is canceled and its transfer left to quarantine, and a result that was never observed is discarded. What then becomes of a transfer record and of a block is section 13's, and the cleanup returns no block that hardware may still write. The messages left in its mailbox are counted as discarded and the ring is emptied. Its heap and scratch are reset. The count is exact, because nothing changes a detached mailbox and each slot is ended once, by the function that reports what it discarded. A slot that is ending is a ready worker from its detachment and spends its app's turns on these steps, as a collecting process spends its turns on the collector, so the cleanup is charged to the app whose process ended. Each step visits at most eight slots at the cost of a collection step, and the planning report states the cleanup cost of every class. The slot takes its next state when the cleanup is done, and it is then as new. Until then it can be neither spawned into nor restarted. What ending a process can cost another app, or the engine's service accounts, is therefore the removal of marks and, when an app halts, one visit of each of its process slots (section 11), and how often an app can end processes is bounded by what it pays for them.

What happens next is the policy of the process class. `on_fault` is restart the process, restart the whole app, or stop. `on_exit` is stop or restart. A process slot is in one of four states.

| State | The health interface reports | Meaning |
|---|---|---|
| Empty | Stopped, in a started class; nothing, in a spawned class | The slot holds no process. Its ring is empty, every registration slot is in its initial state, and it has no request or mark. `spawn` makes an empty slot of a spawned class live, and the start of the app one of a started class. |
| Live | Running or waiting | The slot holds a process |
| Ending | Restarting, when a restart follows; otherwise as empty | Its process has ended, and its cleanup is not done |
| Backoff | Restarting | As empty, and its process starts again at a set time |

| A live process | Policy | Decided at the detachment |
|---|---|---|
| Returns | `on_exit = "stop"` | Nothing follows: the slot becomes empty |
| Returns | `on_exit = "restart"` | A restart at a time, if the restart rule allows: the slot goes into backoff |
| Faults | `on_fault = "stop"` | Nothing follows: the slot becomes empty |
| Faults | `on_fault = "restart"` | A restart at a time, if the restart rule allows: the slot goes into backoff |
| Faults | `on_fault = "restart-app"` | The app halts until a time, if the restart rule allows |
| Ends while its app is not running | Any | Nothing follows, and the end counts as no restart |

The decision takes the first of these that applies: an app that is not running decides nothing; a policy of stop decides nothing; a detachment that retired the slot is an escalation, because the process cannot be started again; a used allowance is an escalation; and otherwise the policy is followed.

A slot whose cleanup is done becomes empty, or goes into backoff if a restart was decided and its app is running, and a slot in backoff becomes live at its time. A restarted process begins at its entry function with a `unit` argument, an empty mailbox and no inherited handle, and it reacquires its devices through its imports. The generation of a slot advances at every detachment, and a slot whose generation has reached its last value is retired: it is never made live again until the app is admitted again (section 13). Retirement is read from the generation and is not a state, so no transition loses it. A retired slot never enters backoff, and one of a spawned class leaves the list of empty slots. A class whose processes are created by `spawn` cannot be restarted, because the runtime does not keep the argument: both `on_fault` and `on_exit` must be `stop` for it, its slots are never in backoff, and they become live by `spawn` only.

An app is running, halted or starting. It halts when a process faults under `restart-app` and the restart rule allows it, with the time at which it starts again; and when an escalation or the host stops it, with no time, which is stopped. **A halt is one change**, of the state of the app and of its generation, and it does nothing for any slot (section 11). From that change no path reaches or runs a process of the app, because each tests the state of the app, and the processes are ended by mandatory tranches, each of which visits at most eight process slots in slot order, detaches the live ones and makes those in backoff empty. A halted app keeps its turns for the cleanup of its slots. It starts when its time is reached, every one of its slots is empty and it can start, which it cannot with a retired slot in a started class or with its own generation at its last value. **A start is one change as well**: the app is starting. Each slot of its started classes then becomes live by a unit of its own, of 1 fuel, in the app's turns, and those of its spawned classes stay empty. No process of a starting app runs an instruction or can be reached, and the app is running when the last started slot is live, so the first process that runs finds every service of its app. A stopped app stays stopped until the host starts it, and an escalation or a stop by the host replaces a time that a restart had set. While an app is not running, the end of one of its processes consults no policy and counts as no restart. An app that cannot start when its time is reached is stopped and reported.

**The restart rule.** Each process of a class that can restart has an allowance: n restarts, its `restart_limit`, from 1 to 16, in any stretch W, its `restart_window_ms`, of the time it has been alive. An incarnation is alive from the first instruction it runs to the unit that detaches it, on the engine's clock at its last observation. Every wait in between counts, for a message, for fuel or for the host, and nothing before the first instruction does. The slot keeps T, the sum of these times over its incarnations, which grows at every detachment, and a history, the values of T at its last n restarts that a policy asked for. Both are kept in an engine table outside the app's generation, so restarting the app does not clear them. A restart is counted whatever caused it: a return, a fault, or a fault that restarts the app. When an incarnation ends and its policy asks for a restart, the engine counts the values h in the history for which T − h is less than W. If there are n, the process has used its allowance: the app is stopped, and the health interface reports the escalation. Otherwise, with c the count, T replaces the oldest value in the history, and the process, or the app, starts after a wait of W / 2^(n − c + 1), rounded down. The window slides, because the history holds times and not a count, and the decision reads at most 16 values. Any n + 1 restarts of one process in a row span at least W of its time alive, so a stretch P of the clock holds at most n × (⌊P/W⌋ + 1) of them. The halts that the rule allows an app in a period (section 11) are that number summed over its processes whose policy is `restart-app`, and one more for an escalation.

Each wait is about twice the one before, and the last one allowed is a quarter of the window. With a limit of 5 in 60 seconds the waits are 0.94, 1.9, 3.75, 7.5 and 15 seconds. The time between an end and the first instruction of the next incarnation, which is the cleanup, the backoff, the wait of an app, the first turn and the clearing of the stack, is not time alive, so no wait and no starved app can keep a process that fails at once under its limit: a process that fails in its first instruction every time is restarted exactly n times. Activating a reserved slot allocates nothing and cannot fail; a process that faults in its first step is simply the next end.

An app's generation advances when the app halts, so every identity that other apps and drivers hold for it becomes stale at once. A route into the app is a binding of host policy and not an identity of an incarnation. It survives the restart, returns `Closed` while the service has no process, and reaches the new one afterward. Monitors do not survive, because both ends of a monitor are processes of the app. In 0.1 the supervisor is the runtime, configured by the manifest.

The app lifecycle is admit → instantiate → run → quiesce → revoke → drain → release. Image update with rollback and versioned state transfer is later work.

### Differences from Erlang

| Erlang | SMLMicro 0.1 |
|---|---|
| Dynamically typed messages | Each mailbox has one static message type |
| Unbounded mailboxes | Fixed-size mailboxes; `send` can return `Full` |
| Heaps grow on demand | Fixed heap per process; `HeapLimit` is a fault |
| Selective receive | Arrival-order receive; `origin` identifies the source |
| References for request and reply | Request identifiers by convention; `origin` for completions |
| Cheap, unbounded spawn | Spawn from declared classes with a fixed number of slots |
| Registered names | Generated `service` values |
| Supervisors are processes; links and monitors | Restart policy in the manifest; monitors |
| Large binaries shared by reference | Nothing is shared. Borrow and summarize in 0.1; transfer of single-owner blocks later. |
| Distribution and hot code loading | Neither |

## 13 Host I/O

### Where the work lives

No SMLMicro code runs in an interrupt handler, so every driver is split into three tiers. The split is the contract a firmware engineer programs against, and 0.1 ships one complete reference driver that shows all of it.

| Tier | Runs | Does |
|---|---|---|
| Interrupt handler, native | In interrupt context | Acknowledges the device, takes a timestamp, moves data or descriptors that cannot wait, writes the completion status, rings the doorbell |
| Driver adapter, native | On the engine thread, as service work | Replenishes DMA descriptors, frames a stream into pool blocks, applies backpressure, fires registrations, retires transfers |
| Process, SMLMicro | In its turns | Parses, decides, replies |

Anything with a deadline shorter than the engine demonstrates on the board stays in the first two tiers: motor and PWM updates, bus turnaround, radio timing windows, fault reactions. The board report (section 16) gives three separate latencies so that this decision can be made with numbers: interrupt to handler entry, handler entry to the doorbell, and doorbell to the first instruction of the handling process.

The build generates the adapter skeleton, the completion record and the SMLMicro signature of a driver from its entry in the board manifest. Adding a device is then one interrupt handler and the bodies of a few adapter functions.

### Imports

A board manifest lists the native operations an app may call. From it the build generates a signature for the compiler and C stubs for the runtime. The stubs validate lengths, status and output initialization.

In 0.1 an import declaration covers fixed-width scalars with explicit signedness, input and output buffers with their maximum lengths, opaque device instances, status codes mapped to a result type, the physical device the import belongs to and whether that device is shared between apps, its fuel cost and its maximum duration (section 11), and one asynchronous pattern: submit with a completion message. Optional values, C enumerations, structures and in-out buffers are added when a driver needs them.

A synchronous import may use raw pointers into the caller's memory only until it returns. Collection cannot run during the call and the import cannot re-enter the VM. An asynchronous import takes handles or copied data and a completion message, and returns at once. There are no blocking imports and no future values.

**Registers.** For a simple register a board manifest may give its resource, offset, access width and readable and writable masks, and the build generates typed imports for reading and writing it, each a single bounded native operation. A register with side effects, an unlock sequence, an owner in native code or timing between accesses gets a hand-written native import. A general register generator is later work. No integer from a program becomes an address. A timing-critical sequence of register operations is one hand-written native import.

### Scoped resources

A handle that owns a host resource cannot be dropped silently, because there are no finalizers. Every such resource is therefore obtained in one of two ways.

- **Scoped.** The operation takes a callback and the resource exists only while the callback runs. Loans and writers work this way. The VM runs the callback itself and releases the resource when it returns, or when the process ends.
- **Slotted.** The resource occupies a slot in a table with a quota: registrations per process, requests, and the blocks they hold, per app. Each slot records the process that holds it. It has an explicit release operation. A handle that is forgotten keeps its slot until the process ends and shows in the high-water marks. What follows depends on the operation that next needs a slot of that table: an operation with no error result faults with `Quota` (section 4), and a submission returns `Busy`. A process that asks for no further slot sees neither. The handle cannot leak a host resource past the life of the process.

**How a scoped call runs.** A scoped import is not a C function that calls back into the interpreter. The compiler lowers it to three consecutive instructions that name one slot A: one that opens the scope, a closure call of the callback, `CALLC A` (section 9), and one that closes the scope. Admission keeps the three together. An opening instruction is admitted only when a `CALLC` and then the closing instruction of the same import follow it directly and name the same slot, a closing instruction is admitted only there, and neither the call nor the closing instruction is a branch target. A closing instruction is therefore reached only through its own opening instruction and the return of the call between them. The callback is always called through its closure, so its argument has one place, whichever function the closure names.

**The slots of a scoped call.** The row of a scoped import states three counts: v, the argument words that the opening instruction writes for the callback; c, the result words of the callback that the closing instruction reads; and R, the words of the **outcome** of the operation. Every slot that the three instructions touch follows from A and these counts.

| Slots | Hold |
|---|---|
| A | The frame record, while the callback runs |
| A + 1 | The closure, which the code before the opening instruction places there |
| A + 2 to A + 1 + v | The callback's argument, a view or a writer, which the opening instruction writes when it opens the scope |
| A + 1 to A + c | The callback's result, after it has returned |
| A to A + R − 1 | The outcome, which the opening instruction writes when the host declines and the closing instruction writes otherwise |

The A of an opening instruction and of a closing instruction therefore names as many slots as the largest of 2 + v, 1 + c and R, and `slot_out_of_frame` refuses either when one of those slots lies outside the frame. What the opening instruction reads of the operation's own arguments is in further operands, checked in the same way. Neither instruction reads or writes a slot outside the spans of its operands. The verifier and the interpreter take the three counts from one generated table of the import ABI that the image names (section 10), so admission checks the spans that the instructions use.

The outcome is a fixed run of slots with one layout, as a flat datatype has (section 6). Each of its words is a scalar or a reference whichever way the operation went, and the instruction that writes the outcome leaves every word of it written, with zero in a word that this way has no value for. A callback's result that is part of the outcome stays in the slots where its return left it. Neither instruction allocates. When the result of the operation in the language is a boxed value, ordinary code after the closing instruction builds it from the outcome under an ordinary reservation, as for `receiveBy` (section 12).

**Opening.** The opening instruction has three outcomes, and it decides in a fixed order before it acquires anything. First it tests the process's own state: a region mark is free and the descriptor fits under the ceiling, or the instruction faults with `RegionLimit`. Whether an opening instruction faults for want of room is therefore a fact about the process, the same whatever the host has free. Then it asks the host, once. If the host declines, as when a submission finds no free transfer record, the instruction writes the outcome, acquires nothing and leaves every mark as it was, and the process continues after the closing instruction. The operation thus has one continuation and one place for its outcome, whether it was declined or ran. If the host grants the request, the instruction opens the scope in the same step: it takes the resource, opens a region whose mark records the scope, places the descriptor in that region and writes the callback's argument. From the step that acquires a resource the process therefore holds the means of releasing it, and no fault can fall between the two. A fault changes nothing.

**A scope holds its resource alone.** Opening moves the resource to the scope. From that step until the scope's mark is removed the scope is its only holder: the pool, the queue or the request that held it before does not. A second opening instruction for the same request therefore finds nothing to take and opens no scope, and a cancellation, an explicit release or the end of a transfer releases nothing that an open scope holds. What each of these returns, and the state of a request whose block is lent, are settled at the ownership gate (section 20).

The callback runs with the ordinary frame machinery (section 9), so it is preempted and resumed like any other code, and a call in its last position is a proper tail call. **The closing instruction is the commit point.** A scope is open from the step that opens it to the step in which its closing instruction commits, which is a later step than the return of the callback. In that one step the closing instruction acts on the callback's result, releases the resource, leaves the region and writes the outcome. Where this section says that something happens when a callback returns, it happens in that step. A process that is ended before it, for an expired deadline or for any other reason, has abandoned the operation, whatever its callback returned. What the callback itself committed, such as a message it sent, stays committed.

**Closing.** The closing instruction has two outcomes, because the words it reads can hold anything: a stream callback that was offered eight bytes can return nine, and a callback written by hand can return no word and leave an old one in its place. The row of each scoped import therefore says, for every value of the c result words, whether the result is valid. The check is bounded, and it compares the words with the scope's own record, which the program cannot write: a consumed count is at most the count that was offered, and a tag is one of the tags of its type. It follows a reference only through the function that resolves every reference (section 6), and a word that resolves to no object is not a valid result. The closing instruction makes this check before it has any effect. On a result that is not valid it faults: the fault is paid for, changes nothing and reaches no device, so the mark is still there and the teardown of the process abandons the scope. On a valid result it commits.

One rule gives every release: the closing instruction of a scope and the teardown of its process remove the scope's mark, nothing else does, and each resolves the scope as it removes the mark. The closing instruction resolves it by the callback's result and the teardown by abandoning it. A mark exists from the step that acquires the resource and cannot be removed twice. So no scope is resolved twice, in any admitted image, and every scope is resolved when its closing instruction commits or when the teardown of its process reaches its mark. Because a scope holds its resource alone, the same is true of the resource. Teardown removes the marks from the innermost outward, before any other part of the teardown. Scopes are therefore released in the reverse of the order in which they were opened, and the teardown of requests and blocks meets nothing that an open scope still holds. The release reads the mark and the engine's table of scopes, and it does not depend on the generation of the process. `LEAVE` removes only the mark of a region and a closing instruction only the mark of a scope, and each faults with `RegionLimit` on the other kind. With the admission rule above it follows that a closing instruction that commits removes the mark that its own opening instruction made. No frame and no frame record holds a cleanup obligation, so a call, a tail call and a return have nothing to preserve, and ending a process visits no frame. A mark holds scalars only, and what names its scope is kept where the program cannot write. The descriptor is an object in scratch, which the collector reaches as it reaches every object of an open region. The call of the callback is the second of the three instructions, so it is never a tail call of the function that makes it (section 5). The instructions of each scoped import with their three counts, the checks that the opening instruction makes for the host, what makes a callback's result valid and the fault for one that is not, and how a mark names its scope are settled at the allocation and ownership gates (section 20). Scoped calls nest up to the number of loans the manifest grants. The board manifest marks the callback parameter `nosuspend`, and the compiler checks the closure's effect summary against it.

**Output.** `Tx.send (tx, done, fn w => Buffer.buildInto (w, <<…>>))` acquires a block as a writer and runs the callback. The writer record, which the VM owns, holds the number of bytes written so far, and `Buffer.buildInto` can only append to it (section 7, Writers). The writer that the callback is given names that record for the process that holds the scope open and for no other, and names nothing once the scope has closed. The callback has the result type `(unit, 'e) result`: it returns `Ok ()` or an error, and never a length. Its result is global, as the result of every scoped callback is (section 5), so neither the writer nor a value that borrows from it leaves in the error. The result of `Buffer.buildInto` has that shape, so the callback may end with an append.

**The close of a writer.** The closing instruction of a writer's scope reads one word of the callback's result, so the c of its row is 1, for every operation that provides a writer and for every error type. That word is the **disposition**. It is the first result word, in slot A + 1, and it is 0 for `Ok ()` and 1 for an `Err`, which are the tags of `result` (section 6). The compiler admits a writer callback only when its result is a scalar or a flat value, whose first word is that tag (section 7, Writers). A disposition is valid when it is 0 or 1. On any other word the instruction faults with `Bounds`, before it has any effect (Closing). The words of the error follow the disposition, in the slots where the return of the callback left them. The closing instruction neither reads nor writes them, and its outcome does not reach them. The code after it reads them as it reads the results of any call, on the path where the outcome says that the callback returned an error. Two uses of one operation with different error types are therefore the same instruction with the same row.

On 0 the closing instruction seals the block at the length the writer recorded, which is the total of the appends that committed, and submits it to the device, and `done` is delivered when the transfer completes. On 1 it abandons the operation, as the teardown of the process would (Scoped resources), and the process goes on. Everything that the opening instruction took is released in that step: the block goes back to the pool, and the request slot, the registration and the transfer record that were reserved for the transfer are free again, with the quota that they counted against (Requests and transfers). Nothing is submitted and `done` is not delivered, so a callback can return an error any number of times and the next send still finds its slot. The same is released when the process ends before the closing instruction commits, whatever its callback returned. Every byte up to the recorded length was written through this writer, and bytes beyond it are never sent, so a block cannot carry a previous owner's data out. A writer has a deadline, like a loan, and a writer held past it ends the process with `LoanExpired` (Buffers and loans).

### Requests and transfers

An asynchronous operation involves two things with different lifetimes, and they have separate state machines.

| Logical request, owned by a process | Physical transfer, owned by the driver |
|---|---|
| Reserved: slot, registration and transfer record are held | Reserved: buffer is held |
| Submitted | Active: hardware owns the buffer |
| Completed, timed out or canceled: one result is published | Done: the interrupt handler has written the status. Or abandoned: the request is gone and the hardware is not yet known to be quiet. |
| Observed: the process has read the status | Retired: the engine has processed the completion, or the driver has confirmed that the hardware is quiet |
| Slot reusable | Record reusable. The buffer returns to the pool or, for completed input, stays with the request until it is observed. |

The reserved state lasts only while the writer callback of `Tx.send` runs: the slot, the record and the block are taken before the callback, and the transfer is submitted when it returns. An input request is reserved and submitted in one step. A process that ends in the reserved state frees the record and the block at once, because the hardware never saw them. A submission that finds no free transfer record takes nothing and returns `Busy`.

A **transfer record** belongs to the driver adapter. It is reserved with the request and holds the immutable identity of the submission, the buffer ID and the completion status. It stays allocated until the hardware is known to be quiet, whatever happens to the request, the process or the app. A logical request can time out, be canceled, or vanish with its process, and its slot can be reused, without touching the transfer. A late interrupt finds its transfer record, not a request slot, so it can neither be lost nor be applied to a newer request.

The engine processes a done transfer in one step. It publishes a result only if three things hold together: the identity in the record equals the current identity of the request slot, the request is still submitted, and its process is alive. In every case it then retires the transfer and frees the record. An abandoned transfer is retired when the engine processes its completion, or when the driver has canceled it and confirms that the hardware is quiet, whichever the engine sees first. The engine retires a record once: a completion or a confirmation that names an identity the record no longer holds is ignored. That confirmation is the driver's promise that no later interrupt will write to the record. A driver that cannot make the promise resets the device first.

The block of a completed input request stays with the request until the process observes it. Observing is a scoped call that lends the block and returns it to the pool afterward, and the request slot is released when that callback returns. A request without input data is observed by reading its status, which releases the slot. It returns to the pool if the process ends first.

A block that a request holds counts against the app's quota from the moment it is taken until it is back in the pool: through the writer callback and the transfer for output, through the transfer and the observation for input, and through the abandoned state if the request goes away. Since admission covers every quota with real blocks, a free quota always finds a block. An app whose quota is taken up by abandoned transfers gets `Busy`. Blocks that a receiving driver has filled and that nobody has taken yet belong to the driver, up to the queue depth in the board manifest.

**Quarantine is not a separate pool.** A transfer whose request has gone is simply a transfer record in the abandoned state. Its capacity was reserved at submission, so the teardown of any number of processes cannot overflow it. The board manifest names the driver of each asynchronous import and, for each driver, its transfer records, its receive queue depth and the pool class it draws from. Admission checks, per driver, that its transfer records cover the request slots of every app that is granted one of its imports. Per pool class it checks that the blocks cover the apps' quotas together with the drivers' receive queues. The check is a worst case, because `pending_io` is not divided between drivers. It does not make every submission succeed: a record held by an abandoned transfer is unavailable until it is retired, and a submission returns `Busy` meanwhile. A board that expects slow devices provisions spare records, and the planning report shows the margin. A driver that never confirms quiet is handled by board policy in three stages: reset the device, take the service out of use so that its imports return an error, and report through the health interface for system-level recovery.

**Completion storage.** The interrupt handler writes the status into the transfer record and then sets its done flag with release ordering. The event ring between interrupt handlers and the engine is only a doorbell. If it overflows, a sticky overflow flag makes the engine scan the transfer records, which are few and counted. Each producer has its own ring, so a handler never waits for another. The port's idle primitive rechecks the doorbell atomically before sleeping. The engine reads the done flag with acquire ordering. It takes the overflow flag with an atomic exchange before it scans, so a completion published during the scan sets the flag again and causes another scan. A handler writes only the status and the done flag of a record, and the engine writes only its logical state. The protocol field by field, including a cancellation that races a completion, is settled at the driver gate and is modeled before it is written in C (section 20).

**Identity.** A submission is identified by (app slot, app generation, process slot, process generation, request slot, request generation). App generations are 32 bits and are kept by the engine across re-admission, so an app generation does not repeat for the life of the engine. Process generations are 32 bits, and a process slot whose generation would wrap is retired until its app is re-admitted. At one restart or spawn per second that takes 136 years. A request generation advances when its slot is released, including by the end of the process that held it. It is 32 bits and it wraps, because a periodic request can exhaust any fixed width within the life of a product. When it advances it skips every value still named by an outstanding transfer record of that slot, and those are few and counted. An identity is therefore unique among the identities that an outstanding transfer record, a pending confirmation or a handler still running can name. It is not unique for the life of the engine. The exact protected lifetime is settled at gate G7b (section 20). A request handle that a process keeps after releasing it and uses again 2³² requests later is that process's own error. It can act on a later request of the same process, and on nothing that the process could not reach anyway. An app slot whose generation would wrap is retired until the engine is initialized again. A table of every object that can be named from outside its owner, with the width of its identity and what happens at exhaustion, is part of the driver gate (section 20).

### Buffers and loans

Pool blocks move through explicit states. Input: `Free → DeviceRx → Ready → Borrowed → Free`. Output: `Free → Writer → Sealed → DeviceTx → Free`. A `Ready` block belongs to the driver's receive queue, and it still counts against the depth of that queue while it is `Borrowed`.

A `Borrowed` block is a loan: a `local bytes` view inside a `@nosuspend` callback (section 5). The callback of a stream driver returns the number of bytes it consumed, from zero to the number offered. The adapter keeps the rest, up to its own bound, and offers it again with the next data. When the adapter's storage is full, the oldest bytes are dropped and counted.

**Expiry does not depend on the borrower running.** Every open scope, a loan or a writer, has an identity and a deadline. The deadline is the engine's clock value at the opening step plus the duration of the scope, which is at least one tick, so no scope is due in the step that opens it. The engine keeps the port's alarm armed for the run's own deadline or the earliest of these deadlines that its clock value has not reached, and the step that opens or closes a scope moves the alarm when that changes the earliest (section 14). When the alarm fires it sets the stop flag, the run returns at the next poll, and the observation of the next entry reads the clock. A scope is due when its deadline is at or before that value, and ending the holder of a due scope is the first work the engine then does, ahead of every step (section 11). The same observation makes due a scope that expired while the engine was not running. Being due is a comparison of the clock with the open scopes, so an expiry can never hit a scope that was closed, or one that was opened later, and a scope expires once.

- If the borrower is paused, it is at a step boundary. The engine ends the process there, without running it, and then reclaims the block. No resumable state survives that could touch the block.
- If the borrower is running, the alarm stops the run at the next stop poll, at most `POLL` fuel later. The borrower is then paused, and the first case applies at the next entry. If the callback has already closed the scope by then, nothing happens.
- If a native import is using the block, the engine waits for it to return, which its declared maximum duration bounds.

The process ends with `LoanExpired`. Two numbers are measured separately on the board: the nominal deadline, and the longest delay from the deadline to the block being reusable.

### Streams and DMA

A complete packet handed to a callback is the simple case. The port contract also covers streams.

- **Copying receive.** In 0.1 a driver's adapter copies what the device produced from its own storage, which may be a circular or double-buffered DMA ring, into a pool block, and lends the block. Every driver can do this. Lending a span of the DMA ring directly needs a driver that can prove the span will not be overwritten, an owner representation for it, and care with cache lines shared with other data. It is later work.
- **Running out of blocks.** A device that cannot stop producing overwrites or drops inside the driver, and the driver counts the loss and reports it in the next notification. The loss is never silent and never corrupts a block that a process holds.
- **Partial completion and truncation** are statuses in the transfer record.
- **Output.** A sealed block is handed to transmit DMA as it is. Descriptors and alignment padding belong to the driver.
- **Reset during a transfer.** The driver marks the affected transfers done with an error status once the device is quiet.
- **Caches.** Blocks used for DMA live in a DMA-reachable region with an explicit cache policy. Address and stride are aligned to the cache line and metadata is kept off payload lines. On a non-coherent target the driver cleans before transmit, and for receive it prevents dirty lines from overwriting device data and invalidates before the CPU reads. A memory barrier does not maintain a cache. DTCM is not assumed to be DMA-visible. [H1] [H4]

The reference driver on the board exercises continuous receive and transmit, a forced timeout, a DMA error, a device reset, an exhausted pool class and repeated process restarts. That run is a release gate (section 16).

### Races that must have one outcome

A timeout and a completion compete to move a request out of the submitted state. Both transitions happen on the engine thread, and the first one publishes the single result. A completion that arrives second only advances the transfer. A sample that owns no resource may be dropped, with a count.

The Strata specification `spec/ownership` explores requests, transfers, loans, blocks and process restarts together over small configurations, ending a process at every transition. Its invariants are: no double delivery, no use of a buffer after release, no completion applied to a different submission, and every buffer that has no live owner returned once the hardware is quiet and the engine has processed the pending completions. The block of a completed input request that the process has not yet observed has a live owner. Each exploration states its bounds. The largest covers two request slots and three generations.

## 14 Firmware integration

An SMLMicro engine is a library inside a firmware image that somebody else owns. This section is the contract between the two: the C interface, the ports, how C code calls a service, and what the engine tells the host about health, sleep, boot and storage.

### C11 interface

```c
size_t        smlm_required(const smlm_config_t *cfg, smlm_memory_class cls);
smlm_err      smlm_init(smlm_engine_t **out, const smlm_arena_t arenas[],
                        size_t count, const smlm_config_t *cfg,
                        const smlm_port_t *port);
smlm_err      smlm_verify(const void *image, size_t bytes,
                          void *scratch, size_t scratch_bytes);
smlm_err      smlm_load(smlm_engine_t *e, const smlm_image_t *image,
                        const smlm_policy_t *policy, smlm_app_id *out);
smlm_err      smlm_start(smlm_engine_t *e);
smlm_result_t smlm_run(smlm_engine_t *e, uint32_t fuel, uint64_t deadline);
void          smlm_request_stop(smlm_engine_t *e);
bool          smlm_post_isr(smlm_engine_t *e, uint32_t queue,
                            const smlm_event_t *event);
smlm_err      smlm_stop(smlm_engine_t *e, smlm_app_id app);
void          smlm_health(const smlm_engine_t *e, smlm_health_report_t *out);
size_t        smlm_snapshot(const smlm_engine_t *e, void *buffer, size_t bytes);
```

The caller owns the RAM and the image bytes for the engine's lifetime. The runtime never calls `malloc`.

**The runtime as C.** The portable runtime is freestanding C11. It has no heap allocator: its memory is the arenas and the buffers that a call hands it. It uses no C library beyond the freestanding headers and `memcpy`, `memmove`, `memset` and `memcmp`, which the toolchain or the port supplies, and no stdio. It has no mutable object of static storage duration, so its `.data` and `.bss` are empty: all state is reached through the engine pointer or the arguments of the call. A port may keep statics, because an interrupt handler has no argument to carry a pointer. The runtime recurses only through tail calls that the compiler must turn into jumps (section 9: no C recursion implements a call), and uses no variable-length array and no `alloca`, so its native stack has a static bound. Every global symbol begins with `smlm_`. This buys several engines in one host process, which the tests and the fuzzers use; a runtime image that is read-only apart from the arenas; one engine per core later; and an engine whose whole state is in its arenas, which is what lets a raw dump be decoded (section 17). The link asserts that `.data` and `.bss` are empty, a symbol check rejects a global outside the prefix, and a static check rejects recursion.

**Types.**

```c
typedef uint32_t	smlm_err;		/* SMLM_OK or an SMLM_ERR_ constant */
typedef uint32_t	smlm_memory_class;	/* an SMLM_MEMORY_ constant */

#define	SMLM_NEVER		UINT64_MAX	/* no deadline, no wake time */
#define	SMLM_ARENA_ALIGN	8

struct smlm_arena {
	void			*base;
	size_t			 bytes;
	smlm_memory_class	 memory_class;
};

struct smlm_config {
	uint64_t	period;		/* ticks in a period, below 2^62; 0: none, and then nothing has a cap */
	uint32_t	fast_bytes;	/* room for what smlm_load reserves in each class */
	uint32_t	normal_bytes;
	uint32_t	dma_bytes;
	uint32_t	apps;		/* app slots */
	uint32_t	queues;		/* producer rings */
	uint32_t	queue_records;	/* records in each ring, a power of two */
	uint32_t	service_cap;	/* fuel per period for service turns; 0: no cap */
	uint32_t	options;	/* SMLM_OPTION_SINGLE_STEP */
};

struct smlm_port {
	void		*ctx;
	uint64_t	(*now)(void *ctx);
	void		(*alarm)(void *ctx, uint64_t at);
	bool		(*trace)(void *ctx, const void *bytes, size_t count);
	void		(*poll)(void *ctx, uint32_t spent);
	uint32_t	tick_hz;
};

struct smlm_result {
	uint64_t	wake;		/* 0: runnable; else a tick count or SMLM_NEVER */
	uint32_t	reason;		/* an SMLM_RUN_ constant */
	uint32_t	spent;		/* at most the grant */
	uint32_t	needed;		/* 0 unless the reason is SMLM_RUN_GRANT */
};
```

No enumeration type crosses the interface, because the size of an enumeration type is implementation-defined and a firmware and a runtime built with different settings would disagree on a structure's layout. A member, a parameter or a return value that carries a code is a `uint32_t` under a typedef, the names are enumeration constants, and the header asserts the size of each structure. The engine copies the configuration and the port structure when it is initialized. The three `_bytes` members are capacity that the host states; the weights and caps of apps come with the policy.

**Memory classes and arenas.** The host supplies at most one arena per memory class, and `smlm_required` gives the size of each: `fast` for process blocks that should sit in tightly coupled memory, `normal` for the other process blocks and engine tables, and `dma` for pool blocks and transfer records. `normal` is required. Without a `fast` arena, what would be placed in `fast` is placed in `normal`, which must then hold what `smlm_required` gives for both. `dma` may be absent when the configuration reserves nothing in it. An arena is one contiguous range whose base is a multiple of `SMLM_ARENA_ALIGN`. A process block is contiguous inside one arena; the manifest names the class of each process class. The engine structure is at the base of the `normal` arena, followed by the app table and the queues. Every later reservation is taken from the front of what is free in the arena of its class, in the order of the calls of `smlm_load`; a load that fails gives back exactly what it took, and nothing is moved or reused for the life of the engine. Placement is therefore a function of the configuration and the order of loads. `smlm_required` returns a multiple of `SMLM_ARENA_ALIGN`, so the sizes of two classes add without padding when one arena holds both, and `smlm_init` checks that sum for overflow. It returns `SIZE_MAX` for a class that is not defined and for a configuration whose size overflows.

**Initialization.** `smlm_init` checks in this order and returns the first refusal. On a refusal it has written nothing to the arenas and `*out` is unchanged. On success it has zeroed the engine structure, its tables and the queues.

| Code | Refused when |
|---|---|
| `SMLM_ERR_CONFIG` | No app slot; a queue size that is not a power of two; a service cap that is neither zero nor at least `MAXSTEP`; a cap with no period; a period of 2⁶² ticks or more; an option bit that is not defined; a size, or a sum of sizes, that overflows |
| `SMLM_ERR_PORT` | `now` or `alarm` is null, or `tick_hz` is outside 1,000 to 1,000,000,000 |
| `SMLM_ERR_ARENA_CLASS` | More than three arenas; a class that is not defined; two arenas of one class; no `normal` arena; no `dma` arena when `dma_bytes` is not zero |
| `SMLM_ERR_ARENA_ALIGN` | A base that is null or not a multiple of `SMLM_ARENA_ALIGN` |
| `SMLM_ERR_ARENA_OVERLAP` | An arena shares a byte with another arena, with the array of descriptors, with the configuration, with the port structure or with `*out`; the port's `ctx` points into an arena; or a base plus its size wraps |
| `SMLM_ERR_ARENA_SIZE` | An arena is smaller than `smlm_required` gives for what it must hold |

Each gate names the refusals of the calls it settles, in this form.

**Who owns the memory.** From the return of `smlm_init` the arenas belong to the engine: the host neither reads nor writes them, and reaches their content only through the interface. An arena is storage that the host uses for nothing else and to which it has given no object of its own, such as a region reserved by the linker script. The descriptors, the configuration, the port structure and `*out` lie outside every arena, which the overlap check enforces, and the first three need not outlive the call. The engine keeps the port's `ctx` as a pointer and never follows it: what it points to, and whatever the port's functions reach through it, is the host's, lies outside every arena, and stays valid until the engine has ended and its arenas are quiet. The bytes of an image lie outside every arena and do not change from `smlm_load` until the engine ends: admitted code is executed without the checks that admission made (section 9), so a byte that changed afterward would be run unchecked. Every one of these changes of ownership requires the arenas to be quiet ("Ports" below).

**Running.** `smlm_run` returns for one of four reasons. Section 11 gives the loop, which tests them in this order.

| Reason | When | `needed` |
|---|---|---|
| `SMLM_RUN_STOP` | A poll found the stop flag set | 0 |
| `SMLM_RUN_DEADLINE` | The clock value of the last observation is at or past `deadline` | 0 |
| `SMLM_RUN_IDLE` | Nothing is runnable | 0 |
| `SMLM_RUN_GRANT` | The unit that would run next costs more than what is left of the grant | The cost of that unit, from 1 to `MAXSTEP` |

In every case the result carries the fuel spent, which is never more than the grant, and a wake time (see "Sleep"). No state of an engine has a result of its own. Before `smlm_start` no process and no source can run, so nothing is runnable, and the reasons apply as they stand: a pending stop gives `SMLM_RUN_STOP`. An engine whose apps have all stopped is idle only when nothing is left to do for them, and its wake time is that of whatever is still outstanding. The host treats every return alike: it does its own work and calls again when the wake time says so. A wake time is valid until the host next calls the engine: a host that calls `smlm_stop`, a `post` or a `take` after a run calls `smlm_run` again before it sleeps. `smlm_stop` halts the app at the call, which is one bounded change: from its return no process of the app runs an instruction and nothing resolves to one. Ending its processes and the rest of the stop are work of the engine's later runs (section 11); a separate event reports its completion. It ends no turn and reads no clock. `smlm_post_isr` copies one fixed-size record into the ring of the queue it names and publishes it. It returns false, and the ring counts a loss, when the ring is full. It returns false and counts nothing for a queue number outside the configuration, which has no ring to hold a count. Only `smlm_post_isr` and `smlm_request_stop` may be called from an interrupt handler.

### Calling a service from C

Existing firmware talks to an app the way another app would: through a service and a route. For a service that the manifest marks as reachable from the host, and for a route bound to a host endpoint, the build generates a C header from the message schema.

| Generated function | May be called from | Use |
|---|---|---|
| `smlm_<service>_post (engine, &message)` | The engine thread, between calls of `smlm_run` | Makes an observation (section 11), then performs the send and returns its outcome, as `send` does. |
| `smlm_<service>_enqueue (queue, &message)` | Any task | Copies the message into a bounded inbound queue and returns whether the queue took it. The engine performs the send when it next runs. A send that then fails is counted per service. |
| An event kind for `smlm_post_isr` | An interrupt handler | Posts a fixed-size record. |
| `smlm_<route>_take (engine, &message)` | The engine thread | Takes the next message that an app sent on a route bound to the host. |

Only one thread ever changes engine state. A message that crosses from another task is a copy in a queue until the engine thread takes it, and its variable-length fields are copied into the queue record, whose size the schema bounds. So `enqueue` can say that the queue accepted the message and cannot say that the mailbox did.

A request and its reply are two messages that carry a host-chosen identifier. The host applies its own deadline and can stop waiting at any time, because nothing in the engine is held on its behalf. A synchronous call from C into a pure, bounded SMLMicro function is later work.

### Ports

A port fits the engine to one host. It supplies the clock, the alarm, a trace sink in trace builds and the drivers behind the board manifest. The idle primitive and the doorbell are the port's own, and the engine neither calls nor sees them. A wakeup is a hint that work may be available. Every port rechecks state before sleeping.

| Call | Who calls it, from which context | What it does | What it may not do |
|---|---|---|---|
| `port.now(ctx)` | The engine, on the engine thread, once per observation | Returns the tick count | Block; call the engine, except as an interrupt handler may |
| `port.alarm(ctx, at)` | The engine, on the engine thread, inside `smlm_run` | Replaces the alarm; `SMLM_NEVER` disarms | The same |
| `port.trace(ctx, bytes, count)` | The engine, on the engine thread, in trace builds; may be null | Stores one record of the replay trace; returns false when it has no room | The same |
| `port.poll(ctx, spent)` | The engine, on the engine thread, in trace builds, before each poll of the stop flag, with the fuel the run has spent, which names the poll because no two polls of a run share it; may be null | Whatever a test or a replay does at that moment, such as requesting the stop that a trace recorded there | The same |
| `smlm_request_stop(e)` | The alarm's handler, any interrupt handler, any thread | Sets the stop flag | Be called once the arenas are being made quiet |
| `smlm_post_isr(e, queue, event)` | The one producer of that queue | Copies and publishes one record | Run for one queue in two contexts at once: on two cores, or in a handler that preempts another |
| `smlm_run` and every other call | The engine thread | | Be called from inside a port function or an import |

A port function may call the two functions that an interrupt handler may call, and no other. An interrupt can arrive while any of them runs, so the engine is built for exactly that. Each port function has a worst duration that the board measures, and the stop target counts it (section 16).

**The clock.** `now` returns a 64-bit count of ticks that never decreases, never wraps and stays below 2⁶² for the life of the engine; a port whose hardware counter is narrower extends it. At the largest `tick_hz` that limit is 146 years from a count that starts at zero. The engine treats a reading at or above it as 2⁶² − 1: its time then stands still, which the health report shows, and nothing it computes wraps. The count advances at `tick_hz` ticks per second of real time, a constant of the port, keeps counting in every sleep mode in which the engine stays initialized, and does not depend on the CPU frequency. Every time that crosses the interface is an absolute tick count on this clock, and `SMLM_NEVER` means none. The engine calls `now` once per observation and at no other time, and keeps the larger of the reading and its previous one. In scripted logical time the clock is whatever the schedule says.

The engine converts time in one direction. A duration from a manifest becomes ticks once, at load, with checked arithmetic and rounding up, and a duration of 2⁶² ticks or more is refused, as is a scope duration of zero (section 13). A deadline is a clock value plus a duration, and a period boundary is a clock value plus at most a period, so every time the engine computes is below 2⁶³: none wraps, none equals `SMLM_NEVER`, and the clock can reach each of them while it keeps its contract. The deadline that the host passes to `smlm_run` may be any value, and one that the clock does not reach means what `SMLM_NEVER` means. Ticks are never converted back: an arrival time and an age are clock values (section 12), reports give ticks, and the host has `tick_hz`. **A duration starts at the engine's clock value**, which is the reading of the last observation and so can be older than the operation that starts the duration, by at most the time of one turn and of the mandatory work that follows it. Rounding never makes a timeout early; the age of the reading can, by that much. The board measures the longest time between two observations, and the planning report states it beside the timeouts it lists.

**The alarm.** The port has one alarm, and the engine owns it from the entry of `smlm_run` to its return. After `alarm(at)` returns, once the clock reaches `at` the port calls `smlm_request_stop`, as soon as its interrupt latency allows, and at once if `at` has already passed. One function, `arm`, computes the earlier of the run's deadline and the first scope deadline, and calls the port only when that differs from what is armed. Nothing else arms, so arming for a scope cannot push back an earlier cutoff. The scopes are kept in the order of their deadlines, so `arm` reads one of them and does the same work however many are open or due. A scope that is due is never armed. While one is due, its expiry is the next unit (section 11), the hand-out goes to the mandatory queue, in which no holder runs, and `arm` arms the run's deadline alone. When a hand-out goes to a turn, the mandatory queue is empty, no scope is due, and the first deadline is later than the engine's clock value. So a deadline that has passed is never armed by the engine and cannot stop the work that answers it. `arm` is called before every hand-out of fuel, and by the step that opens or closes a scope, as part of that step and inside its cost, so a deadline that a process sets in the middle of a hand-out is armed before the process goes on. The engine disarms before it returns, and a run that hands out nothing does not touch the alarm. A firing carries no information: it sets the stop flag, the run returns, and the next entry's observation reads the clock. A firing that is stale, early or left from an earlier setting costs at most one run that returns at once.

**The queues.** Each producer has its own ring of fixed-size records in the `normal` arena, so a handler never waits for another. A ring has one producer at a time: the port serializes the calls of `smlm_post_isr` for one queue, across cores as well as across interrupt priorities. Three words of a ring are read by one side and written by the other, each a 32-bit atomic that the build asserts to be lock-free, and none is ever updated by a read-modify-write in a handler.

| Word | Written by | Read by | Rule |
|---|---|---|---|
| Published index | The producer, after it has written the bytes of the record, with a release store | The engine, once per observation, with an acquire load | The engine reads only records below the value it loaded, so it reads only bytes that were complete before the store |
| Released index | The engine, when the tranche that consumed a record has finished with its bytes, with a release store | The producer, with an acquire load, before it writes | The producer writes a slot only when the ring is not full, so it never writes a slot the engine may still read. No reference into a slot outlives the tranche that released it. |
| Loss count | The producer, when it finds the ring full | `smlm_health`, when asked | It stops at 2³² − 1. No decision of the engine reads it, so it is not an intake, and an observation does not read it. |

The indices are free-running 32-bit counts that wrap, and every comparison of two of them is one unsigned subtraction. The ring holds the published index minus the released index, modulo 2³², which is between zero and the capacity. It is full when that difference equals the capacity, and the producer writes only when it is less. The capacity is a power of two, so at most 2³¹, and a slot is an index modulo the capacity on both sides of a wrap. What an observation admits is the published index it loaded minus the one it loaded before. The stop flag is the fourth such word: a requester stores it, a poll loads it, and only the return path of `smlm_run`, on the engine thread, exchanges it. The exchange reads the latest store in the flag's own order, so a store is either consumed by it or left for the next run. The flag guards no other data, so none of the three operations needs an ordering stronger than relaxed. Whatever else an interrupt handler writes for the engine to act on, the status and the done flag of a transfer record and the bytes a device delivers (section 13), follows the same rule: complete before it is published, read at an intake and once for each decision, and recorded there in a trace build.

**The host loop.** On bare metal:

```c
for (;;) {
	port_doorbell_clear();
	result = smlm_run(engine, SLICE_FUEL, port_now() + SLICE_TICKS);
	if (firmware_work(engine))	/* true if it called the engine */
		continue;
	port_idle_until(result.wake);	/* returns at once if the doorbell rang or wake has passed */
}
```

The doorbell is cleared before the run, and the idle primitive tests it and sleeps atomically. Whoever gives the host loop something to do while it may be asleep rings the doorbell after making the thing visible: an interrupt handler rings it after it posts, so a post that lands after the engine's last observation keeps the host awake. A stop request interrupts a run; it does not wake a sleeping host. A requester that wants the loop's attention in either case makes its condition visible, requests a stop, and rings the doorbell, in that order, and the loop looks at its own conditions after every return. The return of `smlm_run` consumes the stop request, whatever its reason, so no order of the three can lose the condition: the loop sees it after the run that the request cut short, or the doorbell keeps the loop awake. A request that lands after the exchange on the return path stops the next run instead, and the loop sees the condition after either return. The condition and the doorbell are the host's own objects, and the host makes them visible to its loop by its own means.

| Host | Event loop and sleep rule | Release |
|---|---|---|
| POSIX simulator | Single thread. Events come from a schedule or from pipes and sockets standing in for devices. Logical time. | 0.1 |
| Bare metal | The loop above: a bounded engine slice, then sleep until the wake time. Recheck the doorbell and sleep atomically with the BSP's race-free idle primitive. Interrupt masking stays out of dispatch. | 0.1 |
| Zephyr | One preemptible engine thread. Fixed `k_msgq` records posted with `K_NO_WAIT` from permitted ISRs, or a wake signal plus a reserved ring. Only the engine thread blocks when idle. The VM loop never runs on a shared workqueue. [H5] | 0.1, on the Alif E8 |
| FreeRTOS | One statically provisioned engine task. An ISR-safe ring with a direct task notification as doorbell. The payload stays in the ring because notifications coalesce. Honor the port's interrupt priority limit, wake flag and ISR-exit yield. [H6] [H7] | Later |

**Quiescence.** The arenas of an engine are **quiet** when nothing but the engine thread can read or write them and nothing can call the engine from another context. The engine cannot make hardware quiet. The port does, and quiet means all four of these:

1. No transfer by hardware is outstanding in either direction. Every DMA transfer that writes into the arenas or reads from them has completed or has been aborted, and the device has confirmed it or has been reset. A handler that has returned does not show this: a receive still in progress writes after it, and a transmit still in progress reads.
2. No publisher is running or can start. Every interrupt that posts or requests a stop is disabled at its source, no such handler is in progress on any core, and every other thread that could call `smlm_request_stop` has stopped doing so.
3. The alarm is disarmed and its handler cannot run.
4. No reference to the engine is left with a handler or a thread: the port has cleared every copy of the engine pointer it handed out.

The arenas must be quiet before `smlm_init`, which holds at power-on, after a warm reset, in which devices may still run while the startup code has reset every static, and before a second initialization. They must be quiet before they are initialized again, handed to other code, or lost to a sleep mode. A host that cannot make them quiet keeps them: it does not reuse or release the memory, and recovers by a reset of the device or of the system, after which the first case applies. A source is enabled only after `smlm_init` has returned and the port has stored the engine pointer for its handlers; records posted before `smlm_start` wait in their rings. No call ends an engine: it ends when the host stops calling it and its arenas are quiet.

### Health and the watchdog

The host owns the watchdog and the recovery decision. An engine that keeps returning from `smlm_run` is not thereby healthy: a parser may be receiving nothing, a service may be restarting in a loop, a process may be spinning. So the engine reports facts and the host decides.

`smlm_health` reports:

- scheduler progress: counters of dispatched turns and completed rounds, and whether any app is ready;
- service progress: the age of the oldest transfer that is not retired, of the oldest open scope, of the oldest unprocessed completion, and of the oldest completed request that nobody has observed;
- for each process: its state (running, waiting, restarting, stopped) and the age of the oldest item waiting in its mailbox. An item is a message or a pending registration. A message's age counts from its arrival and a registration's from the firing that made it pending, wherever its marker lies in the ring;
- for each process class with a `heartbeat_ms`: whether that age exceeds it;
- one progress counter per app, which the app advances with `Process.progress ()` when it completes a unit of its real work;
- restart counts, escalations and apps that were stopped;
- event losses and quota high-water marks, and in trace and debug builds the overruns of imports.

A heartbeat is a bound on responsiveness. It is not a signal that the process has to send. A process is late when an item has waited in its mailbox for longer than `heartbeat_ms`. An idle process with an empty mailbox is healthy, and a process that spins without receiving is late as soon as something is sent to it. Whether a process does useful work is a different question that only the product can answer, and the progress counter is for that: a parser advances it for each valid frame, and the host knows what rate to expect.

The time of an item is kept with it, in a message's record and in a registration's slot (section 12). It is the clock value of the engine's last observation when the item was written, all 64 bits of it, so an age never wraps. A message that the host posts between two runs does not carry the clock value of the last run: the post observes before it sends. An argument that a new process has not yet taken is an item like a message, with the time of its `spawn`. The oldest item is the older of the earliest pending registration and the first message in the ring, which lies behind at most one marker per registration slot, so a health read looks at the slots and at no more than one record header beyond their number, and decodes nothing. It looks only into the mailbox of a live slot. The age of the record at the head of the ring is not the answer: a marker can be used again by a later registration while an older message waits behind it.

| Situation | What the report shows |
|---|---|
| Healthy and busy | Turns advance, mailbox ages are small, progress advances |
| Healthy and idle | No app is ready, no item waits, nothing is outstanding |
| Overloaded | Turns advance, mailbox ages grow, sleeps on caps are counted |
| Stalled process | An item older than its `heartbeat_ms` |
| Running but useless | Ages are small and the progress counter is flat |
| Stalled service | The age of an unretired transfer or an unprocessed completion grows |
| Recovery loop | Restart counts grow, then an escalation |
| Stalled engine | `smlm_run` does not return. Only the host can see this. |

A typical host policy feeds the watchdog while none of the bad rows has held for longer than a recovery interval.

### Sleep

The engine needs no periodic tick. `smlm_run` returns one wake time. It is zero when something is runnable (section 11), and the host then calls again without sleeping. Otherwise it is the earliest time at which something can become runnable or reportable, or `SMLM_NEVER`. That time is the earliest of every wake source: timers, `receiveBy` deadlines, request deadlines, scope deadlines, restart backoff, the next period for an app or for service work that waits on its cap, and the heartbeat deadline of a process with a waiting item. Each source contributes the time at which it can next make progress. An owner that has work and waits on its cap contributes the next period boundary, whatever deadlines of its own have passed. A deadline that has passed and whose owner could run would have made the engine runnable. A heartbeat deadline that has passed has been reported and contributes nothing more. A wake time other than zero is therefore later than the engine's clock value, and a host that sleeps until it does not spin. Each source answers from the head of an order it keeps, so the wake time costs a fixed amount of work for each source and each app. With nothing pending, the engine need not be called until something is posted. Each driver also reports its own sleep constraint, the deepest sleep mode that its current transfers allow, so the host does not infer it from a count.

Time across sleep is defined by four rules. The port's clock is monotonic, keeps counting through sleep and does not depend on the CPU frequency; a port that changes frequency converts at the change and keeps armed deadlines absolute. An app's period allowance is replenished once, however many periods passed. A periodic timer that missed several ticks delivers one message with the missed count. Deadlines are absolute. A sleep mode that loses the arenas or makes the bytecode storage unreadable is outside 0.1: the host stops the engine before it and initializes it again after.

### Boot and update

In 0.1 images are bundled with the firmware and replaced with it by the product's existing update mechanism.

- **Quiescence first.** Before `smlm_init` the arenas are quiet in the four senses of "Ports" above: no transfer by hardware is outstanding in either direction, no publisher can run, the alarm is disarmed and no pointer to an earlier engine is left with a handler. Initializing an engine while a peripheral from the previous one still runs is outside the contract.
- **Validate, reserve, then activate.** `smlm_load` is called for each app of the catalog, the required ones first and then the optional ones in catalog order. It validates and reserves and starts nothing. `smlm_start` then activates the admitted apps, and no process or adapter runs before it. If a required app cannot be admitted, nothing has run, and the host chooses a recovery start. An optional app that cannot be admitted is reported and left out.
- **Compatibility.** The loader checks each image's import ABI and cost profile against the runtime and its digest against the catalog built with the firmware.
- **Recovery start.** The host can initialize the engine with a subset of the catalog, for example a maintenance app only, after repeated failures. The crash record of the previous boot tells it why.
- **Boot report.** The engine records the time to the first runnable process, the time to complete admission and the bytes of RAM it initialized.

Updating one app independently, with rollback and state transfer, is later work.

### Persistent store

A process restart loses all ordinary state, so products need a standard place for calibration, configuration and identities. Most products already have a storage manager. `Store` is therefore a typed interface that binds to a storage service owned by the host. 0.1 ships the interface and a simulator backend, and no flash implementation of its own.

- Records are named, versioned and bounded in size. The bit syntax describes each version's layout.
- A record has one writing app, named in the board manifest, with a limit on write frequency.
- Reads and writes are asynchronous requests. A write completes with `Committed` and the new revision of the record, and only once it is durable.
- A read returns the value with its version and revision, or one of `Missing`, `Corrupt` and `Incompatible`. The three are distinct, and the app decides what a factory default is good for.
- After a reset during a write the record holds the old value or the new one, never a mixture. A reset can also fall after the write became durable and before `Committed` was delivered, so an app that must know reads the revision back.
- Integrity checking, wear, and the scheduling of erase and program operations belong to the backend.

The simulator backend can interrupt a write at each of these points.

### Security partitioning

On a target with TrustZone-M the reference deployment puts the engine, all process memory, the pools and the drivers it calls in the non-secure world. A secure service is reached through an import that crosses the platform's secure gateway. The service validates buffer ranges and permissions itself, and an app holds only an opaque handle to it. Debug and update policy stay with the platform. An interpreter in the secure world and apps that distrust each other are outside 0.1.

## 15 Cortex-M55

### Two targets, one image

The QEMU MPS3 AN547 model tests integer execution, faults, interrupt handoff and reset paths. Timing is established on a real M55 with a recorded board revision, clock tree, compiler, link map, cache and memory wait-state settings, and FPU and MVE configuration. Emulated timing validates nothing. The Alif E8 documents 0.25 MB of ITCM and 1 MB of DTCM on its HP core; that is silicon capacity, not memory the host has set aside for SMLMicro. [H1] [H2] [H3]

| Placement | Put here first | Reason to move it |
|---|---|---|
| ITCM | Hot native dispatch, checks and common helpers | Code growth, competition from ISRs, too little gain over cached flash |
| DTCM | Process blocks of memory class `fast`, hot descriptor tables, scheduler state | Pressure from native DSP, or a measured larger working set |
| Read-only mapped storage | Bytecode, constants, maps, cold helpers | Data-side XIP misses, flash erase stalls, bus contention |
| Shared SRAM | Process blocks of memory class `normal`, packet pools, event rings | DMA reachability and cache policy differ by SoC |

The VM fetches opcodes as data. Moving the dispatch loop to ITCM does not remove bytecode fetch stalls. Compare direct flash access with staging a hot function in DTCM. Saved PCs are always relative offsets. Apps must not execute from a flash bank the host is erasing unless the platform guarantees read-while-write.

### Native kernels

Release 0.1 builds a scalar Thumb baseline with one call ABI across objects, and its only native kernels are CRC and bulk copy. DSP, FP and MVE kernels are later work, selected only when compiled and enabled for the board, starting with FIR and Q15 conversion through CMSIS-DSP with a scalar tail at buffer boundaries [H9]. Rounding, saturation and aliasing must match the language tests. A vector kernel never reads past an exact buffer; where a library kernel needs readable padding, its adapter supplies padded storage or processes the tail separately. Vector and FP state stay out of interrupt paths unless the host saves them, and lazy stacking and context-switch costs are included in results.

A native kernel finishes within its measured atomic-step budget or is split into resumable tiles. Reducing dispatch count and memory traffic comes before any vector work.

The interface that native kernels will use is fixed before the 0.1 freeze even though the kernels come later, so that it is not shaped by byte buffers alone. It states element type, alignment, stride, aliasing, workspace, supported lengths, saturation and rounding, buffer ownership and the longest tile.

## 16 Budgets and performance

### RAM

**This is a design envelope, not measured consumption.** Four resident apps run in a 128 KiB runtime arena. The host reserves this RAM separately from firmware globals, kernel objects, native stacks and vendor drivers. A configuration is rejected if measured structure sizes exceed any line.

| Per process | Bytes | Constraint |
|---|---:|---|
| Heap pair | 8,192 | Two spaces of 4,096 bytes, 4,092 usable per active space after the offset-zero reservation |
| Frame stack | 1,536 | Including frame records |
| Scratch | 1,024 | Including a sentinel, 1,020 usable |
| Mailbox ring | 512 | Encoded messages, each padded to four bytes and with 12 bytes of framing. 16 bytes are set aside for the markers of the four registrations. |
| Registrations | 384 | Four × 96: 32 bytes of state, which hold the time of the firing and a timer's deadline and period, plus an encoded message of at most 64 bytes |
| Process control | 448 | Sixteen region marks, collector state, turn and wait state, high-water marks |
| **Process total** | **12,096** | |

| Per app | Bytes | Constraint |
|---|---:|---|
| Two processes | 24,192 | Two × 12,096 |
| App control | 1,536 | Handles, routes, process table, fuel accounts |
| Request metadata | 512 | Two × 256 |
| Alignment and guard reserve | 384 | Instrument the actual unused tail |
| **Total** | **26,624** | **26 KiB per app** |

Four apps take 104 KiB. Engine tables, transfer records and the event doorbells take 8 KiB, pools 8 KiB, and diagnostics plus bounded loader scratch 8 KiB, for 128 KiB in total. That total is the sum over the arenas of section 14. A process block is in the arena of its class. Pool blocks and transfer records are in `dma`. Everything else, including app control, request metadata, pool metadata, doorbells, diagnostics and loader scratch, is in `normal`. The example pool is 16 × 256 bytes plus 4 × 768 bytes plus 1,024 bytes of metadata. A 518-byte maximum telemetry frame needs the larger pool class. It does not fit in a message, so the parser sends a summary.

The ledger above is an illustration. The real one is intended to be computed: `spec/budget` is to derive every line from the manifests, the board description and the structure sizes reported by the C build, and to reject a configuration in which any table lacks an explicit maximum or any arena is overcommitted. Today `spec/budget` is a draft on stand-in structure sizes (section 18). The control lines of the illustration stand in for structure sizes that do not exist yet, so those lines, the totals that include them and the checks made against them are illustrative until measured sizes exist. App control is a base plus one entry per handle and per process. Request metadata is one record per `pending_io` slot. The restart history is one time for each allowed restart, at most 16, of each process of a class that restarts, in the engine tables. The guard reserve and the number of region marks are engine configuration. A required app that does not fit is an error. An optional app that does not fit is reported and left out. Native stacks are outside the arenas and are reported from the board's high-water marks. The four apps of this illustration are not the four demo apps of section 1; the demo's own configuration becomes the reference budget case once its drivers exist.

Sensitivity: an 8 KiB heap pair cannot keep 4.5 KiB alive. If 3 KiB survives a collection, 1,020 usable bytes remain for the next burst. Budgets of separate processes do not pool: free heap in one process cannot serve another, and one more slot in a spawned class reserves that class's whole block. An app that runs as a single process with a 16 KiB heap pair uses 22,656 bytes of the same envelope, 22.1 KiB, a little less than the sum of the lines because app control loses one process entry.

### Flash

Target: at most 64 KiB for the scalar production engine, excluding images, BSP, external libraries and debug tools. Map totals are published separately for each. Nothing is claimed to fit until it is linked.

Bytecode saves flash when the application text it replaces exceeds the interpreter and metadata overhead. Illustration only: if the runtime adds 24 KiB and bytecode is 0.4 times the size of the equivalent native code, the break-even point is 40 KiB of native application text.

### Planning report

A small source change can turn a latent sizing problem into an intermittent restart, and a new app can disturb the timing of the rest. `smlmc plan` exists so that the first is found at build time and the second in a workload test. It reads the manifests of a firmware build, the board description and, when available, measurements from a run. Its output is machine-readable, and a build can be compared with an accepted one against thresholds.

The memory part reports, per process, app and memory class: the reservation and its placement; the largest single allocation by type and the largest object each heap space can hold; frame cost per call chain, and the sites where recursion makes the stack depth unknown; the maximum of each region and any accumulation warning; the largest message each mailbox can encode and decode; datatypes whose representation changed between flat and boxed; metadata and alignment overhead; observed high-water marks against the configured sizes; and the difference from the previous build. Each line says whether it is measured from the C build, generated from the configuration, or outside the arenas.

The workload part reports measurements. It is not an analysis. From a recorded run it gives, for each event source, the rate seen, the fuel and the time its handling took, the collections it caused and the headroom of its app under its cap, with fuel and time side by side. It says which figures were measured and which are assumptions that the developer supplied. It also makes the checks that need no measurement: a cap below the cost of one declared event, and service budgets and caps that together exceed the host's window. Computing a sustainable rate from source is not attempted, because a handler can loop, allocate and send. That is later work and depends on `@bounded`.

### Optimization order

1. **Remove work at compile time.** Prune unreachable modules and imports, flatten short-lived tuples, specialize loops and closures, fold pure constants into flash. An explicit `at r` or `…In` allocation is excluded from constant folding and lifting, so it is never removed (section 5). Never precompute time, random values, grants or hardware state.
2. **Reduce allocation.** Keep views as owner plus scalars, return small products in slots, use loop-local regions, keep match cursors unboxed, preallocate buffers. Measure peak region retention as well as allocation speed.
3. **Reduce fetch and dispatch.** Compare switch dispatch with guarded computed goto and profile-guided case placement. Keep the stored encoding portable and free of host addresses. Track text growth and data wait time.
4. **Amortize fuel checks (later).** Precompute charges for straight-line blocks of cost at most 16 and fall back to single instructions when credit is short. A fused or block-charged step must have the same logical costs, interruption states and fault locations as its expansion, or it needs a new cost profile.
5. **Accelerate persistent bottlenecks only (later).** Compare a dedicated instruction, a bounded C import and AOT for the top kernels. Overflow, aliasing, quota and collection semantics are preserved.

Builds are compared at `-Os`, `-O2` and `-O3`, with and without LTO, with function and data sections and dead-section elimination. The generated assembly of the dispatch loop is inspected for spills and for unexpected division, FP or libc helpers. Fast-math is not used. Build flags and linker scripts are recorded with every result.

### Benchmark protocol

Equivalent C and SMLMicro workloads use identical input bytes, overflow semantics, driver boundaries and output checksums. Baselines are the reference evaluator and scalar C. Lua, MicroPython or AtomVM are added only for workloads whose semantics and I/O path can be matched. Cold boot, steady state and contention are reported separately.

| Workload | Vary | Record |
|---|---|---|
| Numeric loop, indirect map, tag dispatch | Dispatch strategy, tail recursion, slot packing | Cycles per iteration, fetches, text size, frame peak |
| Telemetry, invalid prefixes, CRC | 0, 3, 64 and 512 bytes, bit offsets 0…7, fragmentation | Cycles per byte, fixed overhead, bytes copied, allocations |
| List and tree churn, retained graph | Heap survival 10%, 50%, 75%, regions on and off | Total collection work, longest slice, allocation failures, peak live bytes |
| Four apps including an allocator and a busy loop | Weights, quotas, collection, stop and restart, timer bursts | Fuel by owner, CPU time, event-to-handler p50, p99 and max, missed deadlines |
| Bulk movement and CRC | Scalar, native import size | Cache effects, longest atomic duration |

Measurements use the M55 PMU cycle counter and supported event counters [H8], cross-checked with a timer or a GPIO pulse. Probe overhead is measured and subtracted, counter wrap is handled, and interrupt-inclusive and controlled runs are reported separately. Three latencies are reported for every driver: interrupt to handler entry, handler entry to the doorbell, and doorbell to the first instruction of the handling process. Energy is reported as idle power with the engine quiescent, the cost of one periodic wake, and energy per processed frame. Tail claims need at least 30 independent batches and 100,000 latency observations. Raw samples and extremes are published, not only means; they are kept in the records repository, separate from the source tree, and cited by path and commit.

### Release gates and targets

Release 0.1 must pass: byte-for-byte differential tests; constant frame use over a million tail calls; zero heap allocation on the designated receive path; no leaked grant or block after repeated restarts; bounded metadata; correct accounting under every interruption point; every formal specification of section 18 passing, with the implementation tests derived from it; the reference driver run of section 13 on the board; a watchdog recovery driven by the health interface; and a crash record decoded off the target after a forced fault.

Initial performance targets, to be tested: at most 10 µs of uninterrupted engine work, and under 1 ms p99 from input to handler under the four-app load. The worst case is recorded too. If a target is missed, chunk sizes are reduced or work moves to native drivers. Chunk sizes are frozen family by family, after each family's first board measurement, and the whole profile is frozen at release. A percentile is never presented as a deadline guarantee.

### Converting work into service bounds

At an illustrative 200 MHz, 10 µs is 2,000 cycles. The time from a stop request to the return of `smlm_run` has three parts that the engine controls (section 11). The engine spends at most `POLL` fuel before its next poll, and the cost floor makes a unit of fuel worth at most R cycles. Between two polls it also does one stretch of work that is not charged, and B is the worst case of that stretch. After the poll that finds the flag, the return path disarms the alarm, clears the flag and computes the wake time, and E is its worst case. The path from the entry of `smlm_run` to its first poll, an observation and a `settle`, is within B. The bound is `POLL` × R + B + E for every mix of units, and the check is one inequality per instruction and per tranche.

B and E depend on the configuration and on nothing else, and each part of them has a stated maximum.

| Uncharged work | How often between two polls | What bounds it |
|---|---|---|
| Writing back and reloading the interpreter's state | Once | A constant |
| `settle` and `dispatch`: the search for an owner's first ready worker | Once each | The process slots of the app that has the most, or the number of sources |
| The end of a turn and the verdict on one app | Once | A constant |
| An observation: one `port.now`, the allowances at a period boundary, the published index of each queue | Once, and only after a unit | The apps and the queues |
| A dispatch: the first eligible app, and the start of a round | Once | The apps |
| The asking of a cost | Twice | A constant: a call with a quantum of zero |
| `arm`: the first scope deadline, and the port's `alarm` | Once | A constant |
| The return: `alarm`, the exchange, the wake time | Once in a run, in E | The apps and the sources, each source answering from the head of its order |

So B is a constant plus a measured figure for each app, for each queue and for each worker slot of the largest owner, and E a constant plus a figure for each app and each source. The planning report evaluates both for the board's configuration, states the bound, and reports a configuration for which it exceeds the target; the stop bound of that configuration is then the figure reported and not the target. Nothing in them grows with what is due at one moment or with what a process owns: that work is done in units, which are charged. The figures are those of the production profile. A trace build also hands the sink every record that an observation admits, at most the capacity of every ring, and no stop target is stated for it (section 17). With `POLL` = 32, R = 56, B = 150 and E = 50, the bound is 1,992 cycles. These four figures are hypotheses, and at R = 56 a path of 900 cycles would cost 17, above `MAXSTEP`, and so is split. The board measures the worst cycles of every instruction and tranche, a chunk of bulk work at its worst bit alignment among them, of B and E and of the port's functions, with cold flash and under DMA contention, and R and `POLL` are fixed from them; the measurement is repeated after each expensive instruction family. The bound is as good as those measurements. It holds for every mix of units by construction, and it rests on a measured maximum for each unit, not on a proof of worst-case execution time.

Measure the longest interval between stop-flag polls in each optimized build as well, as a check on the bound. A deadline can be overrun by the work up to the next poll plus host scheduling and interrupt delays. App response is a separate measurement: an event can wait through other apps' turns, blocked I/O and the receiving app's own collection. A rough bound sums the longest turns ahead of it, the owner's remaining collection work across rounds, the event queue drain and any CPU-window throttling. Without bounded arrivals and bounded native handlers, no finite worst response is stated.

Two apps with equal fuel can consume unequal wall time. The remedies are to recalibrate helper costs, split variable work and enforce the CPU window. Changing every opcode weight does not shorten one indivisible native call.

## 17 Diagnostics and debugging

### Build output

Every build emits a readable listing with stable IDs, function slots, image bytes, maximum known stack and scratch, root maps, effect summaries, inlining cost and native dependencies, next to the placement report of section 5 and the planning report of section 16. The debug section of an image maps every PC to source locations, including the chain of inlined functions. A production image may leave the section out. The build then keeps it as a separate file indexed by the build ID, and `smlm-inspect` and the log formatter read it from there.

### Three runtime profiles

Diagnostics change timing, so they are separated into builds, and timing data always comes from the first.

| Profile | Contains |
|---|---|
| Production | Counters only: high-water marks, fault records, restart counts, losses, the health report, the crash record |
| Trace | Production plus the diagnostic recorder, the replay trace, binary logging and import timing |
| Debug | Trace plus per-opcode counts, poisoned region storage, owner labels, root-map checks against a shadow interpreter, and the stress mode that collects at every reservation |

Pausing at every step boundary is not a property of a build. It is the single-step option of the engine's configuration (section 11), and every profile has it.

### Logging

`Log` writes a fixed event identifier and typed binary arguments. Formatting happens off the target, from the image's debug section. A full log buffer drops the newest record and counts it, and never blocks. Payload capture is opt-in.

### The recorder and the replay trace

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

**Replaying.** The simulator makes the host calls of the trace in order, with their recorded arguments, on an engine of the build, configuration, images and policies that the trace names. Its port answers each observation from the `observe`, `admit` and `record` records that follow it: inside `port.now` it posts the recorded records through `smlm_post_isr`, which always finds room, because every record that the recorded run consumed before this observation has been released in the replay too. It requests the stop of a `stop` record from inside `port.poll`, when the fuel that the run has spent is the fuel the record names. A replay loses no record, so its health report counts no losses; those of the recorded run are in that run's own reports. The trace that the replay writes is compared with the original record for record, with nothing skipped and every run given its recorded grant, and the first difference is the divergence. A **schedule** is the input records of a trace, written by hand or taken from a run. In one written by hand every occurrence falls between two runs, and the clock is constant inside a run. The simulator's text form of a schedule and of a trace carries the same fields, one record a line.

**Process events and the evaluator.** A process event is an action of a process that takes something from outside it or gives something to it: its start with its argument, its end with its result or fault, and each operation that has such an effect, among them a send, a receive, a spawn, an import call and a log record. A trace carries each as a record of the kind for its form, with the identity of the process and its count of events so far. The projection of a trace is its sequence of process events, in order. Preemption, turns, rounds, collections and fuel are not in it; processes share nothing, so where a process was paused between two of its events cannot change either. The reference evaluator has no fuel and is compared with the VM on the projection and on nothing else. It performs the events in the trace's order. What the outside supplied is an input taken from the trace: resource outcomes such as `Full` and `NoSlot`, clock readings, the results of imports, and an end imposed from outside such as `LoanExpired` or a resource fault, after which the process is compared as a prefix. What the process produced is compared in full: which process acts, the kind of event, every argument it passes, the destination and the parameters of the operation included, the bytes it sends, and its result or language fault.

The projection checks what a program computes, given the outcomes it was handed. It does not check those outcomes: an engine that wrongly answers `Full` hands the same answer to the evaluator, and replaying the same engine repeats it. Each supplied outcome has an oracle of its own, which the gate that defines the outcome names: the scheduler model and `spec/sched` for the scheduling decisions, `spec/mailbox` for the outcomes of a mailbox, and `spec/ownership` with the ownership model for those of requests and loans. Replaying a trace on the engine checks one more thing, that the engine is deterministic.

### Snapshot and crash record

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

## 18 Verification and conformance

### Formal specifications

The rules and protocols on which safety depends are written in a form that a tool can check. Two kinds of tool are used, for two kinds of question.

**[Strata](https://github.com/stass/ruby-strata)**, a stratified Datalog with typed relations, recursion and constraints, is used where the question is what follows from a set of facts, or whether a configuration is consistent: tables, structure, layout, dataflow and budgets. A specification is a set of relations, rules that derive more of them, and `forbid` constraints. Checking it against facts returns the derived model or a list of findings. `spec/README.md` gives the conventions.

**A temporal model checker** is used where the question is about orderings in time: that a loan is always reclaimed, that service work cannot starve an app, that a completion racing a cancellation has one outcome. The checker is TLA+ with TLC. The models and their runner are in `spec/tla/`; every model has configurations that must pass and broken configurations that must each fail with one named property. It checks liveness under stated fairness assumptions and returns an ordered counterexample, which becomes a test script. Two models are planned, at the gates of section 20: the scheduler with service work and observation points, and requests, transfers, scopes and the interrupt handoff. The C that implements them is then checked with a bounded model checker for C.

| Specification | Normative for | State in draft 0.6 |
|---|---|---|
| `spec/isa` | Opcode numbers, the fields of the instruction word, operand forms with the slots each operand names, costs, collection points, each instruction's flow and whether it falls through, the admission rules with their pass and order, the fault names, the results of a call, the status of a process, and the execution contract of section 9: admission function by function, the run of a process and the result of every call under a finite sequence of quanta. The golden program and the vectors of M1's tests come from it. The C dispatch tables, the OCaml encoder, the disassembler and the verifier's decoder are generated from it. | Current for the 16-instruction slice, with every instruction executable and every admission rule of section 9. It has one cost per opcode, and path costs are added with each instruction family. The call family's rows, its two admission rules, its fault and its fifth result enter with that family. |
| `spec/image` | Container header fields and section kinds; the function word, the bounds of the code section and the function table, and the three rules on their form, with their order and the place each refusal names | Current for the directory and for the form of the code section and the function table. The admission of process classes and the rule on a class's entry function come with process classes, the key and the bound of each kind of root map with the root-map section, and a byte-exact container corpus with the loader. |
| `spec/layout` | Representation of datatypes (section 6) | Current for finite monomorphic datatypes. Arrays, closures and descriptors are specified at the memory gate. |
| `spec/locality` | Provenance, function summaries and locality verdicts, and the integrity of the facts they are derived from (section 5) | Derives verdicts from flow facts, with one value for a whole result, states a region captured by a closure as a fact in order to reject it, and states a Basis primitive as an allocation where section 5 calls a native function. The integrity constraints, summaries by result position, the function type of a function value and of a position of a type, the agreement of code with the type it is built at, and the rules for scoped interfaces are not in it; it is aligned with section 5 once, after the locality gate is reviewed (`docs/gates/g5-locality.md` lists the changes). |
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
- **The locality rules are specified and tested. They are not proved sound.** The gate note `docs/gates/g5-locality.md` gives a written soundness argument for section 5: the invariants, the induction over the steps of a core program, what each rule contributes, the obligation of a native function, what is assumed of lowering, and where the argument is informal. It runs on the frame stack and the region marks of section 9. It is an argument about what the compiler accepts; the verifier of section 10 does not establish it for an image (see the gate for untrusted images below). Mechanizing it is not planned.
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

Exact byte-level examples that are not rules, such as the telemetry frames of section 7, remain plain data files read by both test suites.

### Adversarial cases by layer

| Layer | Required cases and invariants |
|---|---|
| Types, locality, effects | Invalid widths, value restriction, partial matches, captured views, storing into older objects, leaking through abstract functions, a pair hidden behind an abstract type, a function of several arguments used one argument at a time, the same behind an opaque signature, a region value in a list given to `List.map`, a function value returned through a function type, a writer stored or captured, a writer inside a flat datatype stored or returned, a closure over a writer returned in its callback's error, a region named by a partial application, a tuple of units and a chain of function-type abbreviations that double thirty times, hidden allocation in a closure, `receive` reached from a loan callback, an unsendable message type |
| Binary | All offsets and alignments; 1, 7, 8, 9, 31, 32, 63 and 64-bit edges; signed extrema; endianness; truncation at every bit; length overflow; invalid padding; no partial output; cursor restoration on fallback |
| Regions and collection | Region-to-heap references during compaction, cycles, aliased arrays, nested ceilings, faults mid-copy, stale offsets after reset, collection of a process that was woken with open regions, cancellation at every resumable phase |
| Loader and verifier | Overlaps, impossible table counts, branch into an extension word, corrupted dead code, bad shape, capability substitution, incompatible cost profile |
| Messages | Every sendable shape, sizes at and over the limit, a full mailbox, send to an ended or restarted process, schema mismatch at bind, coalesced timer and device events, a local view sent from inside a loan |
| Scheduling | Infinite loops, wakeup storms, spawning until no slot is free, fragmented fuel, host interruption, collection under starvation, timer wrap, saturated event queue |
| Host | Completion after restart, racing timeout and cancel, lost wakeup, exhausted pool, generation reuse, full quarantine |

### Methods

- **Differential testing.** Generated well-typed programs run through the reference evaluator and the C VM on the 64-bit host, the 32-bit host build and the emulator. Parser and builder pairs are tested against independent reference functions.
- **Fuel-partition invariance.** The requirement is three tests, one for each property of section 11. A replay test runs one schedule twice, with the same observation points and host boundaries, and requires identical results, fuel counts and scheduling decisions. A partition test holds the observations and the pending step costs of a turn fixed, sweeps grants of at least `MAXSTEP`, separately pauses at every step boundary, and requires the same committed prefix. An observation test runs schedules whose observation points differ. It does not require equal outcomes, and each run must still replay identically.
- **Collection stress.** Suites run with a collection forced at every reservation. A process that waits with regions open is covered by waking it and running it to its next reservation.
- **Sanitizers and fuzzing.** Host builds run under ASan and UBSan. Malformed images are generated separately from valid programs and fed to the loader and verifier.
- **Protocol models.** The mailbox, ownership and scheduler specifications above are written and explored before the code they describe.
- **Hardware in the loop.** A repeatable board suite covers cold boot and warm reset; repeated load, stop and restart; interrupt bursts and full doorbells; DMA cancellation and stale completions; forced low memory; sleep and wake races; watchdog reset during active I/O; and long runs that wrap counters and generations. Each run keeps the firmware build, images, configuration, board revision and failure record.

A failing case is minimized to a seed, an image, an event log and a cost profile, and stays in the release suite.

### Gate for untrusted images (later)

Admitting images from an untrusted source requires a device-side typed verifier or a separately reviewed proof-checking scheme. It must propagate initialized slots, reference kinds, layouts, region depths, owner identities, effects and continuation signatures across every edge; require compatible joins and safe root maps; and exclude capability fabrication and unmetered paths. Its memory and iteration counts are bounded, and it verifies the same immutable bytes that execute. Platform isolation for native components is added where the hardware supports it. Until then only trusted builds are accepted and every update interface says so.

## 19 Walkthrough · receive to report

The parser process of the sensor app keeps one piece of state, a drop counter. The driver owns the receive ring and announces frames with a message. `Rx.take` hands the next frame to a non-retaining callback as a loan. The callback matches the frame in place and sends a three-field summary along a route to the reporting app.

```sml
datatype msg    = FrameReady | Stop
datatype report = Summary of {flags : u8, t : i16, peak : u32}
datatype status = Accepted | Dropped | Invalid

(* val Rx.notify : rx * msg mailbox * msg -> u32
   val Rx.take   : rx * local (local bytes -> status) -> status option *)

@noheap @nosuspend
fun consume (frame, out) =
  case frame of
    <<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le,
      data:bytes(n)>> =>
      if n > 512 then Invalid
      else region r limit 128 in
        let
          val bins = Array.newIn (r, 16, 0w0 : u32)
          val _ = Histogram.fill (bins, data)
          val peak = Histogram.maximum bins
        in
          case Service.send (out, Summary {flags = flags, t = t, peak = peak}) of
            Ok () => Accepted
          | Err _ => Dropped
        end
      end
  | _ => Invalid

@noheap
fun loop (self, rx, out, drops) =
  case Process.receive self of
    Stop => ()
  | FrameReady =>
      let
        val taken =
          region r limit 192 in
            Rx.take (rx, (fn frame => consume (frame, out)) at r)
          end
        val _ = case taken of
            SOME Accepted => ()
          | SOME _ => Counter.record drops 0w1
          | NONE => ()
      in loop (self, rx, out, drops) end

fun main ((), self) =
  let
    val rx = Board.sensorRx
    val _ = Rx.notify (rx, self, FrameReady)
  in loop (self, rx, Routes.samples, Counter.create ()) end
```

The types carry the protocol. The callback parameter of `Rx.take` is `local`, so the closure may live in a region, and the frame it receives is `local`, so it cannot be kept. `msg` and `status` are enums, `report` and `status option` are flat sums, and `send` returns a flat sum, so none of them allocates. The outer limit of 192 bytes covers the 12-byte closure and the nested 128-byte region of `consume`, because a nested region is bounded by its parent's ceiling. `Rx.take` is a scoped import (section 13): the VM runs the callback itself, inside the region that the loan opens. The notification is level-triggered: if another frame is ready when `Rx.take` returns, `FrameReady` becomes pending again.

**Resource trace.** The process waits in `receive` with no region open and no loan. A frame arrives. The interrupt handler writes the completion and rings the doorbell, and the driver adapter fires the registration, which makes `FrameReady` pending. The process becomes ready and receives the message into a slot. It opens a region and places the 12-byte closure in it. `Rx.take` opens the loan's own region above that, with the loan descriptor in it, and calls the closure. The callback matches the frame in place, opens a third region, reserves 68 bytes for the histogram and increments 16 bins. If the process is paused, the loop index and region marks stay with it and other processes run. On resume it encodes the 7-byte summary into the reporter's mailbox in one step and leaves the histogram region. Returning from the callback leaves the loan's region and returns the buffer. Then the outer region is left. A full mailbox counts a drop without holding the input block. `loop` calls itself outside any region, so the call is a proper tail call and the frame stack does not grow. In steady state this path allocates zero collected bytes per frame. `@noheap` makes that a build-time fact, and the high-water marks confirm it at run time.

## 20 Risks and open questions

### Risks and the decision each one gates

| Risk | Signal | Response |
|---|---|---|
| The locality rules reject useful programs: no allocation into an outer region, no local references in mutable local objects | Examples in the test corpus that need a copy only to satisfy the checker | Add lifetime-polymorphic signatures, or automatic local placement, as targeted extensions |
| Monomorphization inflates images | Size report per instantiation path | Tighter caps, shared representation-generic code for cold paths |
| The two-address, four-bit-slot encoding costs too many dispatches | Dynamic instruction counts against a three-address estimate from the same SSA | Change the opcode table before the 0.1 freeze; the generators make this a contained change |
| The second semispace is too expensive | Peak live bytes against active space under the churn benchmarks | Evaluate a bounded nonmoving collector on the same workload |
| Dead heap objects retained through open regions | Bytes scanned through scratch per collection | Split pointer-free scratch, or restrict hot regions to flat values |
| Fixed per-process budgets strand memory | High-water marks far below the reservations of several processes in one app | Merge processes, or add size classes for spawned processes |
| Copying every message costs too much | Bytes copied per event in the demo trace | Flat message types on hot paths; zero-copy transfer of sealed pool blocks |
| Receiving only in arrival order makes protocols awkward | State machines that buffer out-of-order messages by hand | Selective receive with a bounded scan |
| Skewed primitive costs break the service target | Longest interval between polls | Split the primitive and enforce host windows |
| The compiler is the trust base | Differential and stress failures | Keep the reference evaluator and the C verifier independent of the compiler back end |
| 0.1 is still large after the cuts of draft 0.5 | Milestones that slip | Cut next, in this order: the store interface, register accessors, fixed point. C endpoints, monitors, the reference driver, the health interface and the crash record are not cut. |
| A design gate is skipped under schedule pressure | Code for a subsystem appears before its gate note | A gate is a work item with a reviewer; the milestone's first item depends on it |
| A formal specification and the code drift apart | A test derived from a specification is disabled or edited without the specification | Generated files are build outputs that every checkout build regenerates from the specification; a design change edits the specification first |

The order of work follows one principle from the original proposal: a large language front end without a working preemption path would leave the highest-risk engineering question unanswered. The plan therefore proves the engine and scheduler with hand-assembled images before the compiler can emit anything.

### Design gates

The second review found the interfaces below incomplete. Each is settled before the milestone that depends on it, in a short design note with its model and cases, and the note changes this document wherever it decides something. The gates are work items of the implementation plan. Two gates of draft 0.5 are split and one is added, because the third review found parts of them needed earlier. Finding numbers are those of the second review; entries such as "2e" or "P4" are sections and findings of the third (`records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`).

| Gate | Before | Settles | Findings |
|---|---|---|---|
| G1 Execution contract | M1 | Host grants and resumed turns in exact terms; `YIELD`; the complete prefix decoder; an outcome for every program and every finite sequence of quanta (halt, yield, fault, quantum too small, unsupported); frame extent and initial slot values; empty functions, unit numbering and operand spans; what admitted code holds and the storage it borrows, the storage of a process between calls included; what a process starts with; what a refusal names; when an instruction and its admission rules land; what an owner lookup lets a process read, load by load. How the engine reads a result is settled at G2, the function table and the frame stack at G3, and the wording of section 7 on views at G9. Note: `docs/gates/g1-execution-contract.md`. | X06, F01, T02; 6.2, P1; the two reviews of the gate note (`records:reviews/2026-12-15-gpt-6.3-astra-g1.md@e8da783`, `records:reviews/2026-12-16-gpt-6.3-astra-g1-round2.md@2db4690`) |
| G2 Engine, ports and scheduling | M2 | The service classes with their minimum guarantees and rotation; how mandatory work is funded when a grant is exhausted; grants too small for a step; where an observation happens and how an intake is addressed (position, run, poll, fuel), including an idle engine, a host call and the return of an import; the three replay properties; publication and acknowledgment of a stop; one alarm for the earliest of host cutoff, scope expiry and engine deadline; the clock contract; arena placement; quiescence at boot and reset; what part of a VM trace the evaluator is compared on; the format of the replay trace. Also what a run returns and which results end or suspend a turn; a stop poll on every path; a turn that ends at a yield; quanta in single-step mode; `POLL` and the cost floor; the arena descriptor, the width of codes in the C interface and the runtime as freestanding C; the settled state of the engine between two passes of its loop, the books of an app and the rotations; what is mandatory work and what an app pays for in its own turns; the publication protocol of the queues; who owns the arenas, and when they are quiet. Note: Also that no decision depends on where a hand-out begins or ends; when a turn is judged and what moves a cursor; how long a cost holds; what a halt does at once and what it leaves to mandatory tranches; the mandatory fuel an app can cause in a period; what the host owes after a wake time; the arithmetic of the rings and the horizon of the clock; and the limits of a trace reader. Note: `docs/gates/g2-engine-ports-scheduling.md`. Modeled in TLA+. | N11–N15, F07; 2d, G5, P3, P4; H1 and H2 of the review of the G1 note (`records:reviews/2026-12-15-gpt-6.3-astra-g1.md@e8da783`); section 9 of the fuel accounting study (`records:studies/2026-12-16-fuel-accounting.md@e6a4038`); the two reviews of the gate note (`records:reviews/2026-12-16-gpt-6.3-astra-g2.md@47a49e9`, `records:reviews/2026-12-16-gpt-6.3-astra-g2-round2.md@4a0894a`) |
| G3 Memory ABI, calls | M4 | Frame record and frame states; map keys; the environment slot; tail-call replacement; where the cleanup of a scoped call lives, which is on its region mark and in no activation, so that no boundary needs protecting; what a frame made by a call holds; function code ranges and the function table; regions across calls; the entry frame against its argument words and its stack; one layout for each function; the slots a closure call reads; every outcome of a scoped call and its commit point; one order of refusal, the process classes included; the start of a process as an edge of the layout rule, and what merging compares; the placement of both kinds of root map; the operand spans of a scoped call, the order of its opening checks, its outcome in slots, the scope as the one holder of its resource, and the checked close; what holds of a call for every admitted image. Note: `docs/gates/g3-memory-abi-calls.md`. | N06, N08, N25; B4, E7; the two reviews of the gate note (`records:reviews/2026-12-16-gpt-6.3-astra-g3.md@da4099d`, `records:reviews/2026-12-16-gpt-6.3-astra-g3-round2.md@a470731`) |
| G4 Memory ABI, allocation | M5 | The construction state; the reservation balance as the verifier checks it; limits for heap, scratch and image objects; recursive closure groups; cleanup records as the collector sees them; collector sub-steps with exact chunk counts | N07, N09, N10; B2, B3, B5 |
| G5 Locality | Closure conversion in M5 | The intermediate language that flow facts are derived from, the scope of its values and of region names, and the integrity check on the facts with what it does not establish; what lowering must keep after the verdict, with a region as a name down to emission; which types borrow; marks at every depth, and the leaves that positions number through abstract types and type parameters, with the two bounds on a type; arrows that pass a region; every arrow of a curried function, and the number of arguments of a function behind an opaque signature; which names are called directly; result summaries by component; Basis functions checked through their bodies and native functions called through their marks; a scoped capability such as a writer as a strict origin whatever its representation, and the three properties of a scoped interface; the obligation of a native function; `at` on a constructor that builds no object; a written soundness argument on the machine of G3. Note: `docs/gates/g5-locality.md`. | N01–N05, F04; 2c; the two reviews of the gate note (`records:reviews/2026-12-16-gpt-6.3-astra-g5.md@5f69b1d`, `records:reviews/2026-12-16-gpt-6.3-astra-g5-round2.md@cadbaa4`) |
| G9 Binary data and writers | M7 | When the inputs of a size expression are available; the order of the checks of a layout, the precedence of competing errors and the bit position reported; which checks are made at compile time; the legal segments of a pattern and of a builder; the free variables of a builder; the order in which the operands and the checks of a builder fail; the result types of `Buffer.buildInto` and of a writer callback, the one word of that callback's result that the closing instruction reads, and what a discard releases; the largest value of each destination and the order of its two refusals; what a failed append leaves behind; what `Need` reports for a prefix that ends inside a field; which failures of a builder are faults and which are error values; byte boundaries, the subject that a `bytes` field needs, and why the place of a value in its owner cannot be observed; the two bounds of a read, what a load through a view and an operation that is handed a view whole check in every admitted image, an empty view included; the work of one step, in chunks counted in bits, its charge, and how a byte of a built value is written; the step in which an append commits; what holds of a writer for every admitted image, and whose writer a writer value names; what a pattern is owed by a transport: contiguous input, one run of the stream in each input, and a reassembly bound compared on totals. Note: `docs/gates/g9-binary-data-writers.md`. | N42; E4; the reviews of the gate note (`records:reviews/2026-12-15-gpt-6.3-astra-g9.md@d813711`, `records:reviews/2026-12-16-gpt-6.3-astra-g9-round2.md@14300bb`, `records:reviews/2026-12-16-gpt-6.3-astra-g9-round3.md@2364d15`) |
| G8a Admission and activation | M8 | The selected catalog and the rule that a required app depends only on required apps; reservation at load, activation at start and on restart; the admission checks that hold before real structure sizes exist | N38, F08; F5 |
| G6 Messaging | M8 | Wire encoding and canonical schema; the codec table and what the verifier establishes of a schema; decoded bounds and the limits of a sendable type, in slots as well; the marker ring as a physical queue (capacity per configured slot, removal of dead markers and its cost, the marker-present state); the reservation for the complete result of each receive form, and the destination span of a receive; how a decoded object above twelve words is built; where arrival time is kept for the health interface; the width and exhaustion of token generations; the three ways a registration ends, none of which returns a block; a receive that returns its origin; spawn preflight and the start of a process, with the clearing of its stack; the end of a process as a detachment, the removal of its marks and a cleanup that its app pays for; the restart state machine, on the time a process has been alive; one descriptor for each messaging step and the price of a step; the bound on a canonical form; the halt and the start of an app. `spec/mailbox` is rewritten. Note: `docs/gates/g6-messaging.md`. | N16–N19, N22, N23, F05; 2a, B1, F2; the two reviews of the gate note (`records:reviews/2026-12-16-gpt-6.3-astra-g6.md@69970dc`, `records:reviews/2026-12-16-gpt-6.3-astra-g6-round2.md@2db4690`); what the G2, G3 and G5 notes leave to this gate |
| G7a Devices and handles | M9a | Device identity; exhaustion of handles; arbitration with native clients of a device | N28–N30 |
| G7b Asynchronous ownership | M9b | The transfer record field by field under C11; cancellation racing completion, with a delayed confirmation and an interrupt handler in flight each holding a right to act on the record; reuse of identities; release of an input request tied to its observation scope; a stable source during a copying receive; notification after a callback consumed nothing; discard of an unobserved result; scope deadlines; fair use of shared transfer records; sanitizing of reused blocks; how a snapshot samples state an interrupt owns. Modeled in TLA+. | N24–N27, F06, E24, E26; E1–E3, E5, E6, E8, G4 |
| G8b Firmware integration | M9c | The inbound queue and when a service is resolved; the health policy, with progress by process class; wake sources, including transport reservations and driver maintenance; the store contract with several writers; the secure crossing; classes of engine fault and recovery from an engine invariant failure; publication of the crash record; the unit of work of the workload report and which measurements come from production builds | N31–N37, E23, E25, E27, E28; F1, F3, F4, F6, G1–G3 |

### Decisions recorded

Made by the project owner on 15 December 2026.

- The project is named SMLMicro.
- Newly written code is licensed under BSD-2-Clause.
- The reference board for measurements is the Alif E8 on the E8-AK board, attached by its USB UART. The core measured, the board revision, the memory map and the toolchain are recorded before the first cost profile is frozen.
- `f32` stays out of 0.1.
- The surface syntax of regions, locality, bit patterns and annotations is accepted as written in draft 0.2.
- Concurrency is Erlang-style processes. Fibers are removed.
- The findings of the external reviews are addressed, and formal specifications are written in Strata wherever that fits.
- After the second review: 0.1 is cut as that review proposed. Transfer of blocks between processes, a flash backend for the store, a general register generator, the full import description language and automatic timing analysis are later work. The remaining interface questions are settled at design gates, not in one more complete draft.
- A design revision is settled in the text first, and the affected specifications are aligned once at its end.
- After the third review: the temporal model checker is TLA+ with TLC, with the runner adapted from the owner's OpenBDB project. A Zephyr port on the Alif E8 is part of 0.1, beside bare metal.
- Ruby is a build tool: generated files are build outputs and are not committed. C follows the style of the owner's erXos project (`docs/c-style.md`), so struct types carry a `_t` typedef.
- The first release is numbered 0.1. Third-party OCaml packages of good quality may be used. Source files end in `.smlm` and images in `.smlb`.
- Accepted as limits of 0.1: processes are spawned only from declared classes with fixed sizes and slot counts, because the arenas are static; top-level bindings are constants, and a per-process instance of module state is designed only if ported code needs it.
- Binary data (gate G9): the operands of a bit builder may be any expression; a size uses `+`, `-`, `*`, `div` and `mod` on `int`; a builder reaches a region only through a build function, so `at` does not apply to a bit builder.
- Interpreter slice (gate G1): an instruction's row enters the opcode table in the change that implements its step, so an unimplemented instruction is refused at admission and never reaches the interpreter; pausing at every step boundary is a schedule of quanta that every interpreter suite runs, not a build option.
- The measured targets of section 16 bind the bare-metal build. The Zephyr build passes the functional gates and has its figures reported beside the bare-metal ones.

### Open questions

1. **Mutable region objects.** Rule 6 of section 5 forbids a local reference in any mutable field. Scratch tables of slices have to store offsets. A sound relaxation needs lifetimes that the rules do not track today.

## Appendix A · Changes from draft 0.1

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
| Global state | Mutable globals with initializers | Top-level bindings are constants | Processes share nothing; state belongs to a process |
| Root maps | Per-PC liveness | At reservations and suspended calls only | A heap is collected only when its own process reserves; less flash |
| Waiting | Several blocking operations; forbidden with an open region or a loan | `receive` is the only wait; forbidden while holding a loan | One way to wait; timers and device events are messages |
| Async style | `await` and futures mentioned | Completion messages | Follows from the process model |
| References | Two base bits: heap, scratch, image | One base bit: process memory or image | One base per process; a reference cannot denote another process's memory |
| Sum types | "Mixed sums as references" | Flat sums defined precisely | `result` values on a no-heap path must not allocate |
| Heap objects | Unbounded, resumable copy | At most 256 payload words | Copying one object becomes a bounded step |
| Host roots | Registered root slots updated by the collector | The host holds no managed references | Buffers live in pools; removes an interface and a class of bugs |
| Stop and deadline | Checked before every step | Stop flag every 32 fuel, clock between turns | Per-instruction clock reads are too expensive |
| Verifier | Independent decoder; device-side structural check always | One C verifier, run at build time, optional on device | Independent of the OCaml compiler by construction; saves flash for trusted images |
| Prefix parser | Described without syntax | `parse` with `Done`, `Need` and `Bad` arms, and `max` bounds | Needed to write the telemetry example |
| Match guards | Pure guards allowed | None, as in SML | Smaller match compiler |
| Hardware access | Generated MMIO accessors | Imports only: native operations and generated register accessors | No integer in a program becomes an address |
| Hosts | Bare metal, Zephyr and FreeRTOS together | Simulator and bare metal first | Owner decision |
| Deferred features | Functors, `@bounded`, `f32`, live session, zero-copy IPC in P1 | Later | Owner decision on 0.1 scope |
| ISA choice | Compare with a stack machine before freezing | Table-generated encoding, frozen at 0.1; comparison is a later experiment | Does not block bring-up |
| Companion model | `m55_ml_contracts.py` in Python | Strata specifications in `spec/`, and data files for byte-level examples | One source of truth, and the protocols are explored, not only illustrated |
| Failure model | Faults mentioned in passing | Fault table and supervision stated | Needed by every later section |

### Changes in draft 0.4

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
| G6 | `ObjectTooLarge`, with the cap stated in payload words. |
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

### Found while writing the specifications

Writing the rules as Datalog and exploring the protocols exposed errors that the prose of this draft still contained. Each is corrected in the text above, and each specification's README keeps its full list of findings, resolved and open.

| Specification | Error in the prose | Correction |
|---|---|---|
| `spec/locality` | A closure built in a region could store a captured local value into the heap when called through a parameter that promised not to retain it | A closure whose body may retain its environment captures global values only |
| `spec/locality` | With every parameter an origin, the rules read literally rejected any store of a parameter | Strict and open origins, and a definition of what retaining means |
| `spec/locality` | The direct-call rule and the indirect-call rule gave different verdicts for one closure | A result borrows from what the closure captured, not from the closure |
| `spec/layout` | `option` of a recursive datatype was boxed instead of being a nullable reference | `option` is exempt from the recursion step |
| `spec/sched` | A turn that was cut off and resumed executed fewer steps than an uncut one, so replay was not deterministic | A turn ends only when its next step does not fit in the credit |
| `spec/sched` | The accounting of a turn that crossed a period boundary was undefined, and the first correction made it depend on where the host cut the turn | A turn is charged to the period that dispatched it, cut or not, and the cap's overshoot of at most Q is stated |
| `spec/mailbox` | Sequence numbers had no width, and the comparison was claimed exact without condition | 32-bit serial comparison with its condition stated |
| `spec/mailbox` | Registrations had no end of life | One-shot release, cancellation, and discard at process end |
| `spec/ownership` | Several transitions and owners were unstated; a filled input block could be held outside any quota | Section 13 states them, and blocks are charged until they return to the pool |
| `spec/budget` | The single-process sensitivity figure was wrong, and several ledger lines had no source | The figure is corrected and each line names its source |
| `spec/isa` | The stop-poll bound was loose | The bound is `POLL` |

One further error was found while reconciling: 16-bit request generations that retired their slot on wrap would have stopped a long-running process from doing I/O. They are 32 bits and wrap past any value that an outstanding transfer still names.

### Changes in draft 0.5

Draft 0.5 answers the second external review (`records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`). It corrects what was wrong, cuts 0.1, and sends the remaining interface questions to the design gates of section 20. Finding numbers are that review's.

| Findings | Change |
|---|---|
| N01, X01 | Provenance is tracked by component for tuples and records. `at` applies only to expressions that build an object. |
| N02, N03 | Marks are compared at every depth of a type and wherever a value enters or leaves it. Partial application is a closure and cannot capture a region. `region` never instantiates a type variable. |
| N05 | The tail-call error is described as the syntactic rule it is. |
| N06 | Root maps are keyed by function, PC and kind. The environment's authoritative place is the hidden frame slot. |
| N07, X03 | Objects above 12 words are under construction, beyond the visible offset, until their last chunk. |
| N08, N09, N10, X26 | Recursive datatypes must be regular. Arrays of zero-slot elements carry a count. Where the 256-word cap applies is stated. A reservation ends at the next call, wait, scoped call or reservation. A heap may be smaller than the largest object. |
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

### Changes in draft 0.6

Draft 0.6 follows the third external review (`records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`), which approved starting the first two milestones. It is a text alignment and two owner decisions, not a new design round.

| Subject | Change |
|---|---|
| Owner decisions | TLA+ with TLC is the model checker (section 18). A Zephyr port on the Alif E7 joins 0.1 (sections 2 and 14). |
| Design gates | The device and admission parts of two gates move ahead of their first consumers, a gate for binary data and writers is added, and each gate's list gains the third review's findings (section 20). |
| Statements that draft 0.5 left inconsistent | `unit` has no slots. Period accounting, not the clock, changes only between turns. Import timing belongs to the trace profile. `Process.progress` is in the signature. `notify` returns a token. The contradictions listed in section 6.1 of the review are removed, except those that a gate decides. |

### Changes in draft 0.7

Draft 0.7 records owner decisions made after draft 0.6. Nothing in the design's mechanisms changes.

| Subject | Change |
|---|---|
| Reference board | The Alif E8 on the E8-AK board, attached by its USB UART, replaces the Alif E7 (sections 2 and 20). Reference H3 still describes the E7; the E8's documents are read at the first board checkpoint. |
| Release name | The first release is numbered 0.1. The text said v1 before. Image version 1 and cost profile 1 keep their own numbering. |
| Build | Ruby is a build tool. Files generated from a specification are build outputs and are not committed; a release distribution carries them (sections 8 and 18). |
| C interface | Struct types carry a `_t` typedef, after the C style adopted from the owner's erXos project (section 14). |
| Smaller decisions | External reviews move out of the tree into the records repository. Third-party OCaml packages of good quality may be used. The file extensions `.smlm` and `.smlb` are accepted. |

## Appendix B · Prior art and source map

Links point to pinned repository snapshots. They were carried over from draft 0.1 and have not been re-checked for this revision. Draft 0.1 checked paths and license declarations, not the correctness of the implementations. **Reference** means reading material. **Candidate** means a specific adaptation is worth evaluating, never that sources can be imported without review of headers, dependencies and notices at the exact revision. This is an engineering shortlist, not legal clearance.

**LunarML · reference · [MIT](https://github.com/minoki/LunarML/blob/ec4e3b3673be4abdaf37962ed6b01c1e36300ac9/LICENSE)** — [syntax.grm](https://github.com/minoki/LunarML/blob/ec4e3b3673be4abdaf37962ed6b01c1e36300ac9/src/syntax.grm), [typing.sml](https://github.com/minoki/LunarML/blob/ec4e3b3673be4abdaf37962ed6b01c1e36300ac9/src/typing.sml). A complete SML front end to consult for elaboration and module handling.

**SomewhatML · reference · [MIT](https://github.com/SomewhatML/sml-compiler/blob/199e4c85616d207b67189ee4d3eabe48162d02a5/LICENSE)** — the [tutorial compiler](https://github.com/SomewhatML/sml-compiler/blob/199e4c85616d207b67189ee4d3eabe48162d02a5/README.md) is a smaller view of an SML subset without full modules. Useful for sizing the front end.

**MLton · reference for algorithms · [HPND](https://github.com/MLton/mlton/blob/4906345074e3d1c494c6772ca60a0acbcb31493e/LICENSE)** — [packed representation](https://github.com/MLton/mlton/blob/4906345074e3d1c494c6772ca60a0acbcb31493e/mlton/backend/packed-representation.fun), [RSSA liveness](https://github.com/MLton/mlton/blob/4906345074e3d1c494c6772ca60a0acbcb31493e/mlton/backend/rssa-live.fun), [inserted checks](https://github.com/MLton/mlton/blob/4906345074e3d1c494c6772ca60a0acbcb31493e/mlton/backend/insert-checks.fun). Monomorphization, representation and liveness. Reimplement against this project's ABI.

**MLKit · reference · [project terms](https://github.com/melsman/mlkit/blob/2f8b74834959cef97e99894516fdbf236f9360b0/doc/license/MLKit-LICENSE)** — compiler GPL-2.0-or-later; much of the runtime is MIT with listed exceptions ([notice](https://github.com/melsman/mlkit/blob/2f8b74834959cef97e99894516fdbf236f9360b0/src/Runtime/MIT_LICENSE)). See [Region.c](https://github.com/melsman/mlkit/blob/2f8b74834959cef97e99894516fdbf236f9360b0/src/Runtime/Region.c) and [Region.h](https://github.com/melsman/mlkit/blob/2f8b74834959cef97e99894516fdbf236f9360b0/src/Runtime/Region.h) for region descriptors and profiling. Do not import compiler passes.

**OMicroB · study · [CeCILL 2.0](https://github.com/stevenvar/OMicroB/blob/9f28463eb7dc2aff784d02625fc6bca84ab80f01/LICENSE-en)** — [interpreter](https://github.com/stevenvar/OMicroB/blob/9f28463eb7dc2aff784d02625fc6bca84ab80f01/src/byterun/vm/interp.c) and [mark-and-compact collector](https://github.com/stevenvar/OMicroB/blob/9f28463eb7dc2aff784d02625fc6bca84ab80f01/src/byterun/vm/mark-and-compact.c) for size trade-offs. Keep its source out of the permissive core.

**AtomVM · candidate for small bit helpers · [Apache-2.0](https://github.com/atomvm/AtomVM/blob/3a9ea46b8cf28066caf126c46119dc58f950de5f/LICENSE)** — [opcode loop](https://github.com/atomvm/AtomVM/blob/3a9ea46b8cf28066caf126c46119dc58f950de5f/src/libAtomVM/opcodesswitch.h), [scheduler](https://github.com/atomvm/AtomVM/blob/3a9ea46b8cf28066caf126c46119dc58f950de5f/src/libAtomVM/scheduler.c), [bitstring helpers](https://github.com/atomvm/AtomVM/blob/3a9ea46b8cf28066caf126c46119dc58f950de5f/src/libAtomVM/bitstring.h). The closest MCU analog for process budgets combined with binary primitives.

**Erlang/OTP · reference · [Apache-2.0](https://github.com/erlang/otp/blob/ab174e87f84fa365ce500446fb9f827953912852/LICENSE.txt)** — [erl_bits.c](https://github.com/erlang/otp/blob/ab174e87f84fa365ce500446fb9f827953912852/erts/emulator/beam/erl_bits.c), [erl_process.c](https://github.com/erlang/otp/blob/ab174e87f84fa365ce500446fb9f827953912852/erts/emulator/beam/erl_process.c), the [binary matching pass](https://github.com/erlang/otp/blob/ab174e87f84fa365ce500446fb9f827953912852/lib/compiler/src/beam_ssa_bsm.erl), [supervisor.erl](https://github.com/erlang/otp/blob/ab174e87f84fa365ce500446fb9f827953912852/lib/stdlib/src/supervisor.erl) (lines 104 to 112: maximum restart intensity and period, the source of section 12's restart window). Use generated wire fixtures where semantics agree and test the differences in overflow and little-endian bit fields.

**Chez Scheme · reference · [Apache-2.0](https://github.com/cisco/ChezScheme/blob/36fbf6d10706f088a3df82ad22b5ff713bde65fe/LICENSE)** — [engine.ss](https://github.com/cisco/ChezScheme/blob/36fbf6d10706f088a3df82ad22b5ff713bde65fe/s/engine.ss), [interrupt handling](https://github.com/cisco/ChezScheme/blob/36fbf6d10706f088a3df82ad22b5ff713bde65fe/c/schsig.c). Suspension as an explicit resume value with a residual budget. One pending flag that every asynchronous source sets and that is read only when the counter runs out is the model of the stop flag (section 11). The links above are the snapshot that draft 0.1 pinned. The pending flag was read in another revision, tag v10.4.1, commit `e95a7efbafa2cf3bd5343ea542e6bc909a7ab2c4`, in [c/schsig.c](https://github.com/cisco/ChezScheme/blob/e95a7efbafa2cf3bd5343ea542e6bc909a7ab2c4/c/schsig.c) at lines 563 and 743, by the study `records:studies/2026-12-16-fuel-accounting.md@e6a4038`, which records the hash of the archive it read.

**Lua · [MIT](https://www.lua.org/license.html) and MicroPython · [MIT](https://github.com/micropython/micropython/blob/52a96d352d6e8ff8a50bca72203e54b404bf6bbe/LICENSE)** — Lua's [dispatch](https://github.com/lua/lua/blob/bd1578bdc53afd234e4ad8dd59bc0e99ea3ddc1f/lvm.c), [opcode layout](https://github.com/lua/lua/blob/bd1578bdc53afd234e4ad8dd59bc0e99ea3ddc1f/lopcodes.h) and [collector](https://github.com/lua/lua/blob/bd1578bdc53afd234e4ad8dd59bc0e99ea3ddc1f/lgc.c); MicroPython's [VM](https://github.com/micropython/micropython/blob/52a96d352d6e8ff8a50bca72203e54b404bf6bbe/py/vm.c), [GC](https://github.com/micropython/micropython/blob/52a96d352d6e8ff8a50bca72203e54b404bf6bbe/py/gc.c) and [scheduler](https://github.com/micropython/micropython/blob/52a96d352d6e8ff8a50bca72203e54b404bf6bbe/py/scheduler.c). Their dynamic object systems would defeat unboxed slots and precise maps.

**Toit · study · [LGPL-2.1](https://github.com/toitlang/toit/blob/4dbbc42527cfb9dbf9fa76e6b05f91ebdaddf266/LICENSE)** — [interpreter](https://github.com/toitlang/toit/blob/4dbbc42527cfb9dbf9fa76e6b05f91ebdaddf266/src/interpreter.cc) and [scheduler](https://github.com/toitlang/toit/blob/4dbbc42527cfb9dbf9fa76e6b05f91ebdaddf266/src/scheduler.cc) of an MCU-oriented multi-program system. No source reuse.

**CMSIS-DSP · later dependency · [Apache-2.0](https://github.com/ARM-software/CMSIS-DSP/blob/9f64ba31591e527c505951943b4b95b0eb2f834b/LICENSE)** — link a pinned library behind typed adapters; see the [Q15 FIR kernel](https://github.com/ARM-software/CMSIS-DSP/blob/9f64ba31591e527c505951943b4b95b0eb2f834b/Source/FilteringFunctions/arm_fir_q15.c) for state and data layout.

**Zephyr · [Apache-2.0](https://github.com/zephyrproject-rtos/zephyr/blob/a5987829e133cc95f9375320dcdfd53611b95c35/LICENSE) and FreeRTOS kernel · [MIT](https://github.com/FreeRTOS/FreeRTOS-Kernel/blob/c47de1b5fa835d94dca33d393ff0cd9a24fa4945/LICENSE.md)** — use public OS interfaces, with [message queue internals](https://github.com/zephyrproject-rtos/zephyr/blob/a5987829e133cc95f9375320dcdfd53611b95c35/kernel/msg_q.c) and the [task implementation](https://github.com/FreeRTOS/FreeRTOS-Kernel/blob/c47de1b5fa835d94dca33d393ff0cd9a24fa4945/tasks.c) as behavior references. Vendor HAL terms are separate.

## Appendix C · References

Carried over from draft 0.1 and not re-checked for this revision. Verify a link before relying on it.

### Language and execution

- **L1** · [Milner, Tofte, Harper, MacQueen · The Definition of Standard ML, Revised](https://smlfamily.github.io/sml97-defn.pdf). Baseline for elaboration and pattern semantics. Keep a tested list of dialect differences.
- **L2** · [Maranget · Compiling Pattern Matching to Good Decision Trees](https://moscova.inria.fr/~maranget/papers/ml05e-maranget.pdf). Preserve first-match semantics and short-input diagnostics when sharing binary checks.
- **L3** · [MLton · Monomorphize](https://www.mlton.org/Monomorphize.html). Static specialization; measure code expansion and sharing.
- **L4** · [Double-Ended Bit-Stealing for Algebraic Data Types · ICFP 2024](https://icfp24.sigplan.org/details/icfp-2024-papers/5/Double-Ended-Bit-Stealing-for-Algebraic-Data-Types). A more aggressive packing to compare with the simple header.
- **V1** · [Shi et al. · Virtual Machine Showdown: Stack Versus Registers](https://www.usenix.org/events%2Fvee05%2Ffull_papers/p153-yunhe.pdf). Dispatch count, encoding size and memory traffic.
- **V2** · [Titzer · A Fast In-Place Interpreter for WebAssembly](https://par.nsf.gov/servlets/purl/10403756). Interpreting immutable bytes with compact side metadata.
- **V3** · [Programming microcontrollers through high-level abstractions · OMicroB, 2023](https://www.sciencedirect.com/science/article/pii/S2590118423000382). An ML bytecode toolchain on constrained targets.
- **V4** · [WARDuino · An embedded WebAssembly virtual machine](https://www.sciencedirect.com/science/article/pii/S259011842400011X). Remote development and debugging across a device boundary.
- **V5** · [WebAssembly on Resource-Constrained IoT Devices · 2025](https://iotw-proceedings.dsg.tuwien.ac.at/article/id/753/print/). Cross-device measurement methodology.

### Memory and lifetimes

- **M1** · [Tofte and Talpin · Implementation of the Typed Call-by-Value Lambda Calculus Using a Stack of Regions, 1994](https://www.cs.cmu.edu/afs/cs/academic/class/15745-s06/web/handouts/tofte-popl94.pdf). Foundation of region inference.
- **M2** · [Programming with Regions in the MLKit](https://elsman.com/mlkit/pdf/mlkit-4.7.16.pdf). Accumulation through recursion and closure placement.
- **M3** · [Cheney · A Nonrecursive List Compacting Algorithm, 1970](https://bernsteinbear.com/assets/img/cheney.pdf). Forwarding and the implicit breadth-first queue.
- **M4** · [Lorenzen et al. · Oxidizing OCaml with Modal Memory Management, 2024](https://www.research.ed.ac.uk/files/475247237/LorenzenEtalPACMPL2024OxidizingOCamlWith.pdf). The basis of the locality design in section 5. See also the [OxCaml stack allocation reference](https://oxcaml.org/documentation/stack-allocation/reference/).
- **M5** · [Elsman and Hallenberg · Combining Region Inference and Generational Garbage Collection](https://elsman.com/pdf/gengc-techreport.pdf). Coexistence of regions and tracing.
- **M6** · [A Mechanically Verified Garbage Collector for OCaml · 2025](https://link.springer.com/article/10.1007/s10817-025-09721-0). Collector invariants: forwarding uniqueness, root completeness, heap separation.
- **M7** · [Regions as Continuation Marks · Scheme 2026](https://icfp26.sigplan.org/details/scheme-2026-papers/3/Regions-as-Continuation-Marks). Lexical regions and proper tail calls.
- **M8** · [Yarrow · Reconciling Effect Handlers and Region-Based Memory Management, 2026 preprint](https://arxiv.org/abs/2607.15876). Why multi-shot continuations complicate one-time reclamation.
- **M9** · [Perceus · Garbage Free Reference Counting with Reuse](https://www.microsoft.com/en-us/research/publication/perceus-garbage-free-reference-counting-with-reuse-2/). An alternative to tracing.

### Binary data and scheduling

- **B1** · [Erlang · Bit syntax](https://www.erlang.org/doc/system/bit_syntax.html). Segment notation. The checked construction and alignment rules here differ on purpose.
- **B2** · [Erlang efficiency guide · Constructing and matching binaries](https://www.erlang.org/doc/system/binaryhandling.html). Sub-binary retention and match contexts motivate scalar cursors and unique writers.
- **B3** · [Gustafsson and Sagonas · Native code compilation of Erlang's bit syntax](https://erlang.org/workshop/2002/Gustafsson.pdf). Normalized matching operations.
- **B4** · [LoCalMem · Type-Directed Adaptive Serialization, ICFP 2026](https://icfp26.sigplan.org/details/icfp-2026-icfp-papers/16/LoCalMem-Type-Directed-Adaptive-Serialization-for-Location-and-Content-Addressable-). A direction for typed message formats.
- **S1** · [Dybvig and Hieb · Engines from Continuations, 1988](https://legacy.cs.indiana.edu/~dyb/pubs/engines.pdf). Limited-time computation with resumable state.
- **S2** · [Chez Scheme User's Guide · Engines, section 6.4](https://cisco.github.io/ChezScheme/csug9.4/csug9_4.pdf). Completion, expiry and residual fuel as interface precedents.
- **S3** · [Erlang · Native implemented functions](https://www.erlang.org/doc/apps/erts/erl_nif.html). Scheduler cooperation by native code.
- **S4** · [Wasmtime · Interrupting execution](https://docs.wasmtime.dev/examples-interrupting-wasm). Deterministic fuel against time-driven interruption.
- **S5** · [Shreedhar and Varghese · Efficient Fair Queuing Using Deficit Round Robin](https://pages.cs.wisc.edu/~akella/CS740/S07/740-Papers/SV95.pdf). Deficit accounting, adapted here from packets to VM steps.

### Timing and research directions

- **T1** · [Real-time MLton, 2021](https://www.cambridge.org/core/journals/journal-of-functional-programming/article/realtime-mlton-a-standard-ml-runtime-for-realtime-functional-programs/2C7EF6A583AB68662F4DF3BF12844A53). Collection and scheduling in a real SML runtime.
- **T2** · [Bacon, Cheng, Rajan · A Real-Time Garbage Collector with Low Overhead and Consistent Utilization, 2003](https://d3ccyth396mz21.cloudfront.net/publications/a-real-time-garbage-collector-with-low-overhead-and-consistent-utilization--2). Time-based collector service and minimum mutator utilization.
- **T3** · [WCET of OCaml Bytecode on Microcontrollers, 2019](https://drops.dagstuhl.de/storage/01oasics/oasics-vol072-wcet2019/OASIcs.WCET.2019.5/OASIcs.WCET.2019.5.pdf). Bytecode paths and target cost models.
- **T4** · [Hoffmann and Wei · Toward Automatic Resource Bound Analysis for OCaml](https://www.cs.cmu.edu/~janh/papers/HoffmannW15.pdf). Amortized analysis for `@bounded`.
- **T5** · [LIR+LVM · Bounded execution of LLM-generated code on microcontrollers, 2026](https://www.sciencedirect.com/science/article/abs/pii/S1383762126003310). A comparison point for small instruction sets and step limits.

Experiments the literature suggests, all later work: compare explicit regions, automatic placement and heap-only placement on identical event streams; compare full-width slots with tagged immediates and packed datatypes, counting descriptors and maps in the size; compare fuel-only, clock-only and combined stopping on a branch loop, a memory-bound copy and a cache-cold import; drive heap survival past 75% to find where a nonmoving allocator beats the second semispace.

### Platform

- **H1** · [Arm Cortex-M55 Technical Reference Manual](https://documentation-service.arm.com/static/601287a94ccc190e5e6809e1). Check TCM, cache and memory features against the exact core revision and SoC.
- **H2** · [QEMU · Arm MPS2 and MPS3 boards](https://www.qemu.org/docs/master/system/arm/mps2.html). The AN547 model for regression automation.
- **H3** · [Alif Semiconductor · E7 datasheet](https://alifsemi.com/download/ADTS0005). HP and HE memory maps differ.
- **H4** · [Zephyr · Caching basics](https://docs.zephyrproject.org/latest/hardware/cache/guide.html). Sharing memory with DMA on non-coherent targets.
- **H5** · [Zephyr · Message queues](https://docs.zephyrproject.org/latest/kernel/services/data_passing/message_queues.html). ISR restrictions and copy costs.
- **H6** · [FreeRTOS · Direct-to-task notifications](https://www.freertos.org/Documentation/02-Kernel/02-Kernel-features/03-Direct-to-task-notifications/01-Task-notifications). Wakeup only; identities stay in a ring.
- **H7** · [FreeRTOS · Running the RTOS on an Arm Cortex-M core](https://freertoswww.freertos.org/Documentation/02-Kernel/03-Supported-devices/04-Demos/ARM-Cortex/RTOS-Cortex-M3-M4). Interrupt priority rules.
- **H8** · [CMSIS-Core · Armv8.1-M PMU functions](https://arm-software.github.io/CMSIS_5/Core/html/group__pmu8__functions.html). Counter access, event support and overflow.
- **H9** · [Arm CMSIS-DSP](https://github.com/ARM-software/CMSIS-DSP). Vector padding, toolchain flags and data layout.
