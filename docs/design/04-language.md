# 4 Language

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

## Differences from Standard ML '97

| | Items |
|---|---|
| Added | Sized integer types. The `result` datatype in the initial basis. `region` blocks, `at` placement and the `local` type qualifier (section 5). Bit syntax `<<…>>` and `parse` (section 7). Function annotations `@noheap`, `@noalloc`, `@nosuspend`. Processes and typed mailboxes in the Basis (section 12). |
| Removed | Exceptions (`exception`, `raise`, `handle`). Polymorphic equality and equality type variables. `real`. `abstype`. Functors and sharing constraints (later). User fixity declarations (later). |
| Changed | `int` is 32-bit and overflow is a fault. `=` and `<>` apply to scalars and nullary enums only. A non-exhaustive match is a build error. `<<` and `>>` are tokens; shifts are named functions. Record field selectors need a statically known record type. A top-level `val` is evaluated at build time and binds an immutable value kept in the image. |

## Static and dynamic rules

- Call by value. Operands and fields are evaluated left to right.
- Hindley–Milner inference with the SML value restriction, let polymorphism and monomorphic recursion inside a recursive group. Arithmetic operators are overloaded over the integer types and default to `int`. A numeric overload that stays ambiguous needs an annotation.
- Algebraic datatypes, tuples, closed records, lists, pattern matching, first-class functions, ref cells, mutable arrays and fixed byte buffers. A match subject is evaluated once and the first successful clause wins. Guards are not part of the language; use `if` in the clause body. Redundant clauses are reported.
- Functions are curried as in SML. A call that supplies every argument of a known function compiles to a direct multi-argument call. A partial application allocates a closure in the heap by default, and `@noheap` reports it. To place the closure in a region, it is written as a `fn` with `at r` (section 5). A `fun` declared inside a function builds no closure: the variables of enclosing functions that it uses become arguments of its calls, within the 12 argument words of a call, and a nested `fun` that needs more is rejected with a diagnostic that names the ways out (section 5).
- Structures, signatures and opaque ascription are elaborated statically and leave no runtime trace. Abstract types hide the constructors of grants, buffers and views, so an app cannot forge them.
- Deep equality and ordering on variable-sized data are named library routines that charge fuel as they traverse. An apparently constant `=` therefore never hides an unbounded traversal.
- A `val` at the top level of a program or of a structure may bind any expression. The compiler evaluates it at build time with the reference evaluator, and the value is an immutable constant of the image, read in place by every process of the app and never copied or collected (section 8). There is no mutable global state. A process creates its state and passes it along its loop, as an Erlang process does.
- There are no first-class continuations, GADTs, dynamic field lookup, reflection, finalizers or implicit lazy evaluation.

**What a top-level value may not do.** Evaluation at build time runs only what computes a value from its operands: the core language without refs, arrays and regions, and the Basis primitives that section 8's allow-list names. When the evaluation reaches anything else, the build stops with a diagnostic that names the operation, its source position, the binding being evaluated and the calls between them, and says what to write instead. Only operations the evaluation reaches are judged, so a branch not taken refuses nothing.

| Refused | Why | What the diagnostic proposes |
|---|---|---|
| Creating or updating a ref, an array or a fixed buffer | A top-level value is read by every process of the app, so it cannot hold or depend on state that changes | Create the state in the process that uses it |
| A `region` block, an allocation `at r`, an `…In` function, a builder into a region | A top-level value outlives every region | Build on the heap, as `Bytes.buildHeap` does, or in the process |
| An operation on processes, mailboxes, timers, the clock, the log, the store, pools or loans, and every import of the board manifest | Its result depends on the device or the moment, which the build does not have | Do it in the process when it starts |
| A function value that captured values of an enclosing function (open question, section 20) | Such a closure has no constant form in the image | A top-level `fun` that reads top-level values |
| More steps than the build-time step bound (section 8) | The build must end | Less work, or the computation in the process |

A language fault during evaluation (`Overflow`, `DivideByZero`, `Bounds`) stops the build with the same location, and a binding whose type keeps a type variable needs an annotation. Because nothing that is refused can run, a top-level value holds no mutable object and no region value by construction. User impact: a table computed with an array and a loop is written with recursion, a list or a byte string built on the heap instead, and state that changes stays in processes.

## Failure model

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

## Numbers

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

## Effect annotations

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

## Hardware access

No integer in a program becomes an address. Every hardware effect goes through an import generated from the board manifest (section 13). There are two kinds: native operations written in C, and, for simple registers, accessors that the build generates from a reviewed register description. Time-critical interrupt handling and bus arbitration stay in native drivers. Wire records never use C bitfields, native struct padding or unaligned pointer casts.

## Basis

Release 0.1 provides `Int`, `U8` to `U64`, `I8` to `I64`, `Fixed.Q15`, `Fixed.Q31`, `Bool`, `Option`, `Result`, `List`, `Array`, `Bytes`, `Bits`, `Buffer`, `CRC`, `Time`, `Timer`, `Process`, `Service`, `Store` and `Log`, plus the structures generated from the board manifest and the app manifest. `Vector` and `Ring` follow later.

`Result` and `Option` have the usual combinators (`map`, `bind`, `mapErr`, `withDefault`). The compiler inlines them, so they add no closure and are usable on `@noheap` paths; a use that would allocate is reported like any other. Fixed-point types define saturating addition and subtraction, widening multiplication, multiply-accumulate, explicit rounding modes and saturating narrowing, with reference vectors for the boundary values: Q15 −1 times −1 saturates to the largest positive value.

Text is immutable validated UTF-8. Byte strings are a separate type, and indexing bytes never invokes Unicode processing. Formatting and Unicode tables link only on demand.

Elapsed durations and absolute monotonic instants are distinct abstract types. A timer delivers a message to its owner's mailbox (section 12). A periodic timer coalesces missed ticks and reports the count (section 12). That is the only policy in 0.1. A periodic timer advances from the scheduled deadline, not from the wakeup time, so it does not drift.

