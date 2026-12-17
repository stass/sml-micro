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
| Added | Sized integer types, and `f32` beside `real`. The `result` datatype in the initial basis. `region` blocks, `at` placement and the `local` type qualifier (section 5). Bit syntax `<<…>>` and `parse` (section 7). Function annotations `@noheap`, `@noalloc`, `@nosuspend`. Processes and typed mailboxes in the Basis (section 12). |
| Removed | Exceptions (`exception`, `raise`, `handle`). Polymorphic equality and equality type variables. `abstype`. Functors and sharing constraints (later). User fixity declarations (later). Rebinding an infix identifier, infix-form `fun` clauses and `op` in a constructor binding. Qualified operator names (`Int.+`, `List.@`). `rec` after `and` in a `val`. A bare top-level expression. |
| Changed | `int` is 32-bit and overflow is a fault. `=` and `<>` apply to nullary enums and to scalars other than floats only. A non-exhaustive match is a build error. `<<` and `>>` are tokens; shifts are named functions. Record field selectors need a statically known record type. A top-level `val` is evaluated at build time and binds an immutable value kept in the image. |

**Fixed operators and the core forms left out.** The infix identifiers are the fixed set of SML's initial basis, with its precedences, and each always names its one operator: arithmetic and ordering are overloaded with defaulting and `=` has the scalar rule (below), and both rest on the set being fixed. With no fixity declarations, a program defines no infix identifier of its own, so `fun x ++ y = …` defines `x`, as in SML without a fixity declaration. A binding that would rebind an infix identifier is refused, as in `fun op + …`, `val op + = …` or a pattern that binds `op ::`, and so is an infix-form clause such as `fun x + y = …`; `op` before a constructor in a `datatype` is refused, since a datatype declares no infix constructor; `op` before an operator that is used, as in `foldl op + 0 xs`, stays. Rejected: reading `a + b` as applying whatever `+` is in scope, as SML does, which would make overloading and the `=` rule depend on the environment. A `val` refuses `rec` after `and`; `fun … and …` writes the same recursive group. A bare top-level expression, which SML reads as `val it = e` and runs for its effect, is refused: top-level code runs at build time, where effects are refused (below), so an effect belongs in a process (section 12), and a value computed only as a check, which stops the build when it faults, is written `val _ = e`. `local … in … end` and `withtype` stay, as in SML. Each refusal's diagnostic names the replacement. User impact: SML code that rebinds an operator names a function instead, such as `fun add (x, y) = …`; a `val … and rec` group becomes a `fun` group; a top-level expression run for its effect moves into a process, and one run as a check becomes `val _ = e`.

**What each operator means.** The compiler fixes what each infix identifier denotes. No source binds one, the Basis included: the Basis is written under the same rule and has no mode that lifts it. Each operator has one of three meanings, and `op` before it gives the same meaning as a value:

- *A constructor.* `::` is the constructor of the initial `list` datatype.
- *An operation the compiler types.* `=` and `<>` follow the scalar rule, and `+`, `-`, `*`, `/`, `div`, `mod`, `<`, `>`, `<=` and `>=` are overloaded over the integer and float types (both below). Typing resolves each use to one operation at one type, arithmetic and ordering to an operation of the arithmetic module of section 8, so neither the evaluator nor lowering meets an overload. `op +` is that operation as a function value at the type its context resolves: `foldl op + 0.0 xs` adds reals.
- *A fixed name of an ordinary Basis function.* `@` is `List.append`, `^` is `String.append`, which joins two texts, `o` is `General.compose`, `before` is `General.first`, of type `'a * unit -> 'a`, which returns its first operand after both are evaluated, and `:=` is `General.assign`, which stores into a ref. Each takes the pair of operands, as SML's operator does: `a @ b` applies `List.append` to `(a, b)`, and `op @` is `List.append` itself. The name refers to the Basis's own declaration, not to whatever `List` means where the operator is written, so a program's own structure `List` does not change `@`. Type, effect summary and locality come from that declaration, as for any call (section 5). These are Basis code like the rest; `General.assign` is a native primitive, since no SMLMicro code can store into a ref without one.

`~` and `abs` are not infix: they are ordinary names of the initial environment, overloaded as arithmetic is, and a binding in scope shadows them, as in SML. A qualified name whose last part is a fixed infix identifier, such as `Int.+`, `Real.<`, `Int.div`, `List.@` or `String.^`, is refused in 0.1, and the diagnostic names `op` with the operator or the named Basis function; other qualified symbolic names, such as `Real.==`, stay. On numbers the overloaded `op +`, with inference, covers every use of them; providing them would add a member the compiler supplies for each operator in each numeric structure, with rules for them under `open` and shadowing; and adding them after 0.1 breaks no program. User impact: `Int.>` becomes `op >`, annotated where nothing else fixes the type, as in `(op + : int * int -> int)`; `List.@` becomes `List.append`; and text ordering, which SML writes `String.<`, is written with `String.compare`. Rejected: every operator a compiler built-in, which would write `@` and `o` in the compiler twice, for the evaluator and for lowering, and state their locality by hand, where the Basis beyond section 9's operations is SMLMicro code (below) and section 5 checks a Basis function through its body; a mode in which only the Basis may bind an infix identifier, which makes a second dialect and rests correctness on a list, each operator bound exactly once. Tests: `@` still appends in a program that declares its own structure `List`, a test that fails when the compiler is seeded to look `List.append` up where `@` is written; `val add = op +` at the top level types as `int * int -> int`, which fails with defaulting removed; `Int.+` is refused with its diagnostic.

## Static and dynamic rules

- Call by value. Operands and fields are evaluated left to right.
- Hindley–Milner inference with the SML value restriction, let polymorphism and monomorphic recursion inside a recursive group. Arithmetic and ordering operators are overloaded over the integer and floating-point types. An overload is never generalized. It is resolved within the smallest enclosing declaration at the top level of a program or a structure, the largest context SML allows, and all the overloads on one type are resolved together: an operand, literal or annotation fixes the type, which must admit every operator applied at it, and a type nothing fixes defaults to `int`. `/` divides floats only, so `int` is no default for a type `/` is applied at, and such a type is `real`, as in SML (an `f32` operand or annotation selects `f32`); so `x + x / x` is `real`, and where no type admits every operator on it, as with `/` and `div` together, the program has a type error. Defaulting leaves no arithmetic or ordering overload ambiguous; `fun add (x, y) = x + y` at the top level is `int * int -> int`. `div` and `mod` divide integers only. `quot` and `rem` are functions of the integer structures, not infix, as in SML: `Int.quot (a, b)`.
- Algebraic datatypes, tuples, closed records, lists, pattern matching, first-class functions, ref cells, mutable arrays, immutable vectors and fixed byte buffers. A match subject is evaluated once and the first successful clause wins. Guards are not part of the language; use `if` in the clause body. Redundant clauses are reported.
- Functions are curried as in SML. A call that supplies every argument of a known function compiles to a direct multi-argument call. A partial application allocates a closure in the heap by default, and `@noheap` reports it. To place the closure in a region, it is written as a `fn` with `at r` (section 5). A `fun` declared inside a function builds no closure: the variables of enclosing functions that it uses become arguments of its calls, within the 12 argument words of a call, and a nested `fun` that needs more is rejected with a diagnostic that names the ways out (section 5).
- Structures, signatures and opaque ascription are elaborated statically and leave no runtime trace. Abstract types hide the constructors of grants, buffers and views, so an app cannot forge them.
- `=` and `<>` compare two values of one type that is a nullary enum or a scalar other than a float, and are refused on every other type: a float, a tuple, a record, a list, a vector or another structured value. The diagnostic names the comparison the Basis offers for that type, such as `Real.==` for a float (below) and `Vector.collate` for a vector (Basis), or says that the type has none, as for a function. Deep equality and ordering on variable-sized data are named library routines that charge fuel as they traverse. An apparently constant `=` therefore never hides an unbounded traversal. With no equality type variables, `=` has no default: where its operand type stays open in the smallest enclosing top-level declaration, as in `fun eq (x, y) = x = y`, which SML types with `''a`, an annotation is needed.
- A `val` at the top level of a program or of a structure may bind any expression. The compiler evaluates it at build time with the reference evaluator, and the value is an immutable constant of the image, read in place by every process of the app and never copied or collected (section 8). There is no mutable global state. A process creates its state and passes it along its loop, as an Erlang process does.
- There are no first-class continuations, GADTs, dynamic field lookup, reflection, finalizers or implicit lazy evaluation.

**What a top-level value may not do.** Evaluation at build time runs only what computes a value from its operands: the core language without refs, arrays and regions, and the Basis primitives that section 8's allow-list names. When the evaluation reaches anything else, the build stops with a diagnostic that names the operation, its source position, the binding being evaluated and the calls between them, and says what to write instead. Only operations the evaluation reaches are judged, so a branch not taken refuses nothing.

| Refused | Why | What the diagnostic proposes |
|---|---|---|
| Creating or updating a ref, an array or a fixed buffer | A top-level value is read by every process of the app, so it cannot hold or depend on state that changes | Create the state in the process that uses it; for a table, a vector built by `Vector.tabulate` or `Vector.fromList` |
| A `region` block, an allocation `at r`, an `…In` function, a builder into a region | A top-level value outlives every region | Build on the heap, as `Bytes.buildHeap` does, or in the process |
| An operation on processes, mailboxes, timers, the clock, the log, the store, pools or loans, and every import of the board manifest | Its result depends on the device or the moment, which the build does not have | Do it in the process when it starts |
| A function value that captured values of an enclosing function | Such a closure has no constant form in the image | A top-level `fun` that reads top-level values |
| More steps than the build-time step bound (section 8) | The build must end | Less work, or the computation in the process |

A language fault during evaluation (`Overflow`, `DivideByZero`, `Bounds`) stops the build with the same location, and a binding whose type keeps a type variable needs an annotation. Because nothing that is refused can run, a top-level value holds no mutable object and no region value by construction. User impact: a table computed with an array and a loop is written as a vector, built by `Vector.tabulate` from a function of the index, and state that changes stays in processes.

## Failure model

Expected failures are values. `option` and `('ok, 'err) result` with `Ok` and `Err` carry them, and resource operations return `Busy`, `Timeout`, `TooLarge`, `Full`, `Closed` or `Stale` as appropriate. There is no one error type. The signature of each operation declares a datatype that lists exactly the errors the operation returns, such as `sendError` (section 12) and `Buffer.buildError` (section 7), so a match on a result names that operation's cases and no others. A handle that has gone stale or been revoked is an ordinary error, because recovering a device is normal operation.

Everything else is a **fault**. A fault cannot be caught by SMLMicro code. It stops the process, records a report and hands control to the supervisor policy of section 12, which may restart the process or its whole app. This is Erlang's "let it crash" discipline.

| Fault | Raised when |
|---|---|
| `Overflow` | Checked signed arithmetic or a faulting conversion leaves its range. Includes the signed minimum divided by −1, a shift count outside the width, and a conversion of a float to an integer type when the float is a NaN or an infinity or its rounded value lies outside the type. |
| `DivideByZero` | Zero divisor of an integer division |
| `Bounds` | Index or slice outside an array, vector, buffer or view, or a negative length for a new array or vector. In a bit builder: a size that is negative or above its `max`, a value whose length differs from its size, a little-endian integer or a `bytes` field that does not start on a byte boundary, a value for a destination of whole bytes that does not end on one (section 7). |
| `RegionLimit` | A region allocation exceeds the region ceiling or the process scratch, or more regions are open than the process has region marks |
| `HeapLimit` | Live data plus the request exceeds the heap space after a collection |
| `ObjectTooLarge` | A heap object would exceed the object size cap (section 6) |
| `StackLimit` | A call needs more frame stack than the process reservation |
| `LoanExpired` | A loaned buffer was held past its host deadline |
| `Quota` | A fixed table (timers, pending requests) is exhausted by an operation with no error result |

**Floating-point arithmetic never faults.** For `real` and `f32` alike, an operation whose result IEEE 754 defines as an infinity or a NaN gives that value: a result whose correctly rounded value overflows its format is an infinity, a nonzero number divided by zero is an infinity of the matching sign, and zero divided by zero, the difference of two equal infinities and the square root of a negative number are NaN. SML's Basis `Real` gives the same values [L6], and numerical code relies on them: SML/NJ's `twenty-four` benchmark divides by a zero real and expects an infinity (section 16). A fault would also make every division a place where the process can end. An infinity or a NaN stays visible in the value, and `Real.isFinite` and `Real.isNan` test for it. Only a conversion to an integer faults, because no integer stands for a NaN or an infinity.

## Numbers

| Source type | Representation and operations |
|---|---|
| `int`, `i32` | The same signed 32-bit type. Addition, subtraction, multiplication and negation are checked. Overflow is a fault. |
| `u8 u16 u32`, `i8 i16` | One canonical zero- or sign-extended slot. Packed in specialized arrays. No implicit mixed-width arithmetic. Unsigned arithmetic is modular. Checked and saturating variants are named. |
| `word`, `byte` | Aliases of `u32` and `u8`. Decimal literals default to `int`, `0w` literals to `word`. The expected type may narrow a literal that fits. |
| `u64 i64` | Two consecutive slots, low word first. Required for host timestamps. Addition, subtraction, comparison and conversion are instructions. Multiplication and division are helper routines with their own charge. |
| `bool` | Canonical 0 or 1. Never interpreted as a reference. |
| `unit` | One value and no slots (section 6). |
| `real`, `f64` | The same IEEE 754 binary64 type. Two consecutive slots that hold its bit pattern, low word first, as for `u64`. |
| `f32` | IEEE 754 binary32. One slot that holds its bit pattern. |

`quot` and `rem` truncate toward zero. `div` and `mod` floor. Shift counts that are negative or not less than the width are rejected at compile time when constant and fault otherwise. Conversions follow one naming rule in every integer structure: `toU16` and its siblings return `option`, `fromInt` faults with `Overflow` when the value does not fit, and `truncate` keeps the low bits and is the only way to drop high bits. The C implementation performs wrapping arithmetic on unsigned types and tests before any operation that would be undefined in C.

**Floating point.** A float is its bit pattern, and every operation on it is defined so that its result depends on the patterns of its operands and on nothing else, on every host and target and in the reference evaluator (section 9, "Floating point").

- *Rounding.* Addition, subtraction, multiplication, division, square root, and conversion from the other format or from an integer round once, to nearest with ties to even, into the format of their result, as IEEE 754 defines. No operation is fused, so `a * b + c` rounds twice, and no expression is evaluated in a wider format. Subnormal numbers are kept, never flushed to zero. Negative zero is a value: `Real.== (0.0, ~0.0)` holds, `1.0 / ~0.0` is negative infinity, and the two zeros have different bit patterns.
- *NaN.* Every NaN that an arithmetic operation produces is the canonical quiet NaN of its format: positive, with no payload. Arithmetic here means section 9's arithmetic steps: the operations above, rounding to an integral value and conversion between the formats. Negation, absolute value, copying a sign and the bit conversions are bit operations: they act on the sign bit or the pattern and leave every other bit of a NaN alone, a signaling NaN's included, and moving, storing or sending a float keeps its whole pattern. So a NaN carries a payload only if it came from `fromBits`, a message or a device.
- *Literals.* A literal is written as in SML (`1.5`, `~2.0`, `6.02E23`, `1.0E~9`). A literal with a point or an exponent is a float and never an integer, and an integer literal is never a float, so `x + 1` with `x : real` is a type error, as in SML. A float literal is `real` unless the expected type is `f32`. The compiler rounds the decimal once, directly into the literal's format, with its own conversion and not through the other format or a host's C library. A literal that rounds to an infinity is a compile error. Infinities and the NaN have no literal; `Real` and `F32` name them.
- *Equality.* `=` and `<>` on a float type are compile errors, as `real` is not an equality type in SML '97 [L6]. The diagnostic names `Real.==` and `Real.!=` (and those of `F32`), which compare as IEEE 754 does: a NaN is unequal to everything, itself included, and the two zeros are equal; and it names `toBits` for comparing patterns. A float literal in a pattern is a compile error for the same reason, and its diagnostic names `==` in the clause body. `<`, `<=`, `>` and `>=` compare as IEEE 754 does and are false when either operand is a NaN, as in SML [L6].
- *Where SML raises.* SMLMicro has no exceptions. A float function that SML's Basis lets raise `Overflow` faults with `Overflow`, and where it raises `Domain` on a NaN as well, the NaN is an `Overflow` fault too, since SMLMicro has no `Domain` fault: this covers the conversions to integers. A function whose only exception is for a NaN, such as `compare` (`IEEEReal.Unordered`) or `sign` (`Domain`), is not offered, because SML has a form that cannot fail, and a use is refused with a diagnostic that names it: for `compare`, `compareReal`, whose result includes `UNORDERED`; for `sign`, `compareReal (x, 0.0)`, which gives `EQUAL` for either zero as `sign` gives 0, and `UNORDERED` for a NaN; the same holds in `F32`. `signBit` reads the sign of the representation, which a zero has too, and is no replacement for `sign` [L6].
- *Conversions are explicit.* No conversion between the two formats, or between a float and an integer, is implicit, and mixed arithmetic is a type error, as it is between integer widths. `f32` to `real` is exact for every number, and a NaN becomes the canonical NaN, as from every arithmetic operation. `real` to `f32` and every integer to a float round once to nearest with ties to even and never fault; the result is an infinity exactly when the correctly rounded value overflows `f32`, as IEEE 754 defines, so a `real` a little above the largest `f32` can round down to it. The same criterion decides which literal is refused. A conversion from a float to an integer names its rounding, as SML's `floor`, `ceil`, `trunc` and `round` do, and follows the integer naming rule: the form that faults raises `Overflow` when the float is a NaN or an infinity or its rounded value does not fit the type, and the form that returns `option` gives `NONE` there. SML's top-level `real`, `floor`, `ceil`, `trunc` and `round` exist with their SML types. `F32.toBits` and `F32.fromBits` (with `u32`) and `Real.toBits` and `Real.fromBits` (with `u64`) reinterpret a pattern and compile to no instruction. The C implementation tests the range before converting a float to an integer, which C leaves undefined outside the range.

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

Release 0.1 provides `Int`, `U8` to `U64`, `I8` to `I64`, `Real` (also named `F64`), `F32`, `Fixed.Q15`, `Fixed.Q31`, `Bool`, `Option`, `Result`, `List`, `Array`, `Vector`, `Bytes`, `Bits`, `Buffer`, `CRC`, `Time`, `Timer`, `Process`, `Service`, `Store`, `Log`, `String` and `General`, plus the structures generated from the board manifest and the app manifest. `Ring` follows later.

`Real` and `F32` hold the operations and conversions above, the constants (infinities, the NaN, the largest and smallest values), classification (`isNan`, `isFinite`, the sign bit), minimum and maximum. A `Math` structure for `real` and `f32` provides `sin`, `cos`, `atan2`, `exp`, `ln` and `pow`, and a float is formatted to text; reading a float from text comes after 0.1 (section 20). Whatever the Basis provides beyond the operations of section 9 is SMLMicro code built on them, so it gives the same bits on every host and in the evaluator, and it costs fuel as any code does.

`Result` and `Option` have the usual combinators (`map`, `bind`, `mapErr`, `withDefault`). The compiler inlines them, so they add no closure and are usable on `@noheap` paths; a use that would allocate is reported like any other. Fixed-point types define saturating addition and subtraction, widening multiplication, multiply-accumulate, explicit rounding modes and saturating narrowing, with reference vectors for the boundary values: Q15 −1 times −1 saturates to the largest positive value.

**Vectors.** `'a vector` is an immutable sequence with constant-time access, as in SML, and `Vector` is SML's `VECTOR` signature without `maxLen` [L7]: `fromList`, `tabulate`, `length`, `sub`, `update`, `concat`, `app`, `appi`, `map`, `mapi`, `foldl`, `foldr`, `foldli`, `foldri`, `find`, `findi`, `exists`, `all` and `collate`, each with SML's meaning, and SML's top-level `vector`, which is `Vector.fromList`. `Vector.tabulateIn` and `Vector.fromListIn` build in a region (section 5). Where SML raises `Subscript`, the operation faults with `Bounds`; where it raises `Size`, a negative length faults with `Bounds`, and a length its destination cannot hold faults with `ObjectTooLarge` on the heap or `RegionLimit` in a region (section 6).

- *Equality.* `=` and `<>` on a vector are compile errors, as on every variable-sized value, although SML '97 makes `'a vector` an equality type when `'a` is one [L7]. The diagnostic names `Vector.collate`, which compares two vectors with a comparison of their elements and charges fuel per element.
- *No `maxLen`.* The largest vector depends on its element and on where it lives (section 6), so one number would promise lengths that the heap refuses. A use is refused with a diagnostic that names those limits.
- *One type for every element.* Monomorphization packs a vector at every scalar element, as it packs an array (section 6), so SML's monomorphic vector structures (`Word8Vector`, `IntVector`, `RealVector` and the rest) would only be second names. `bytes` is not `u8 vector`: a byte string is a view, three slots that slice without copying (section 6), where a vector is one reference to a whole object; `bytes` takes the place SML gives `Word8Vector`.
- *Literals.* `#[e1, …, en]` as an expression and as a pattern is an extension of SML/NJ and MLton, not SML '97 [L8]. 0.1 adds neither it nor the monomorphic structures (section 20): a `#[` is refused with a diagnostic that names `vector [e1, …, en]`, and a monomorphic structure with one that names `bytes` or `t vector`. A vector is written `vector [e1, …, en]`, which at the top level is a constant computed at build time.

A top-level vector is a table computed at build time and read in place by every process (section 8), at any element type and longer than the largest heap object.

Text, the type `string` with its operations in `String`, is immutable validated UTF-8. `General` holds the functions that `o`, `before` and `:=` name (above). Byte strings are a separate type, and indexing bytes never invokes Unicode processing. Formatting and Unicode tables link only on demand.

Elapsed durations and absolute monotonic instants are distinct abstract types. A timer delivers a message to its owner's mailbox (section 12). A periodic timer coalesces missed ticks and reports the count (section 12). That is the only policy in 0.1. A periodic timer advances from the scheduled deadline, not from the wakeup time, so it does not drift.

## Alternatives considered

The owner decided that 0.1 has floating point in two formats (section 20). The decisions below follow from that one.

- *`real` for binary64 and `f32` for binary32.* `real` is SML's name, and a program ported from SML expects the 64-bit format under it; every floating-point member of the benchmark set needs double precision to reproduce its suite's check values (section 16). `f32` follows the naming of `u32` and `i32`, and `f64` names `real` as `i32` names `int`. Rejected: SML's structure names `Real32` and `Real64`, which the design does not use for integers either (`U32`, not `Word32`); `float` and `double`, C's names, with no precedent in SML or in this design; `real` for binary32, which would cost every ported program precision without a word of warning.
- *Arithmetic gives IEEE 754's infinities and NaN and never faults.* Rejected: faults on overflow, on a zero divisor and on an invalid operation, as integer arithmetic has. SML's Basis gives the IEEE values, so a ported program that divides by zero, as `twenty-four` does, would stop where SML continues; every float division would become a place the process can end; and the check would cost a test on every operation for a condition the value already shows.
- *`=` refused on floats, with a diagnostic.* SML '97 makes the same choice, so an SML programmer meets what they expect. Rejected: `=` as IEEE equality, under which a NaN is unequal to itself and `x = x` can be false, which breaks code that uses `=` as identity; `=` as equality of bit patterns, under which `0.0 = ~0.0` is false, which surprises numerical code. Both comparisons stay available under their own names.
- *A function whose only exception is for a NaN is left out when SML has a form that cannot fail.* Rejected: `compare` as a total order on patterns, which promises an answer for a NaN that SML's `compare` refuses to give; faults `Domain` and `Unordered`, new fault kinds for a handful of functions whose non-failing forms SML already names.
- *Conversions to integers fault or return `option`, by the integer naming rule.* Rejected: saturating conversions that turn a NaN into zero and a large value into the largest integer, which return a wrong value as a right one and add a third convention beside the two of the integer structures.
- *One canonical NaN, made by the operation that produces it*, decided with the instruction family (section 9).
- *Whatever is not a correctly rounded operation is Basis code.* Mathematical functions written in SMLMicro give the same bits everywhere, because the steps they are built from do. Rejected: binding them to a C library or a native kernel, whose last bits differ between libraries and hosts, so the evaluator could agree with only one of them. The functions 0.1 offers are listed above and recorded in section 20.

The owner added an immutable vector to 0.1 (section 20). The decisions below follow from that one; its representation is decided in section 6.

- *SML's `VECTOR` without `maxLen`.* A ported program finds the names and the meanings it expects, and every function beyond the two constructors, `sub` and `length` is Basis code over them. Rejected: only `fromList`, `tabulate`, `sub` and `length`, which leaves ported code to rewrite maps and folds that cost nothing to provide; `VectorSlice`, which waits until a program needs it.
- *`=` refused on vectors, with a diagnostic.* Section 4 keeps `=` from every variable-sized value so that no `=` hides a traversal, and a vector is one. Rejected: `=` on vectors alone, as SML '97 allows, which would make one variable-sized type the exception to that rule.
- *SML's exceptions become the faults of section 4.* `Subscript` is `Bounds` and `Size` is `Bounds` or the resource fault of the destination, as for arrays. Rejected: a `sub` that returns `option`, which SML does not have and which turns every table lookup into a match.
- *The evaluator computes `fromList`, `tabulate`, `sub` and `length` itself* and holds a vector as a value of its own (section 8). Rejected: running the Basis bodies at build time, which build through an array (section 6) and would need the refusal of arrays relaxed.

