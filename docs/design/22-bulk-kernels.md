# 22 Bulk kernels

## Decisions every reader needs

- **A kernel is the allocation-free loop of a Basis operation, compiled to one instruction.** A *kernel body* is a Basis function whose SMLMicro body, a loop over the scalar operations of sections 4 and 9, is its meaning. A row of the kernel table in `spec/isa` names it, and the compiler lowers it to the one instruction of the bulk family, whose immediate names the row; the runtime runs the row's kernel in C. With the family switched off the body compiles as written, and the evaluator always runs the body. So every kernel has one definition, and the C is an implementation of it that the differential suite holds to it bit for bit. The functions around a kernel, which make a CRC parameter set or a filter, start or finish a checksum, are ordinary Basis code with their ordinary effects.
- **One dispatch per chunk.** A kernel runs in chunks of a fixed amount of work, each chunk a step at the row's price. Its progress is the process's pending operation (section 6), so a process can be paused, stopped or ended between any two chunks.
- **The same bits and the same fuel everywhere.** A kernel gives its body's results and faults. Integer and fixed-point bodies are exact; float bodies round each operation once, with no fusion and no flush to zero, and reduce in one order that the body writes. A row's price is a figure of the table, which every implementation enabled on the reference board must fit, so no core, port or override changes a fuel count.
- **Destination-passing, and one aliasing rule.** A kernel writes only into arrays its caller passes and allocates nothing. Destinations are whole mutable arrays and views are immutable sources, so two operands are different objects or the same one. Two sources may be the same object, and a destination may be the same array as a source, which gives the body's result; every other shared object is refused when the kernel starts.
- **The scalar reference kernel is the only implementation until a measured override.** Every row has one in the portable runtime. The interface through which a port replaces a row, and the M55's MVE overrides (section 15), land with the first override that a measurement justifies; this section fixes their shape and their obligations now.
- **CRC is the first row set, and the family's vertical slice in 0.1.** The two `CRC` rows land with the family: the instruction, the kernel run and the lowering are proven by them before release, and a release freezes only what they exercise ("What a release freezes"). The numeric rows and the `Dsp` structures follow after 0.1.

## Context and requirements

**The problem.** Signal work on a microcontroller is loops over sample arrays: converting ADC samples, scaling, filtering, summing energy, checking a CRC. In SMLMicro each element of such a loop costs several dispatched steps, an index check per access and the loop's own compare and branch. The Cortex-M55 has a vector extension, MVE (Helium), whose 128-bit operations process four `f32` or eight 16-bit lanes at once, as the vector types of its C intrinsics show [H15]. A program in an interpreted language reaches neither the speed of C nor the vector unit unless the loop runs in native code. Interpreted languages used on microcontrollers solve this with bulk operations written in C over whole arrays: micropython-ulab offers numpy's array operations from a C module [V12], and Erlang offers built-in functions such as `crc32/2` for the same reason. The owner chose this approach (tracker `bulk_numeric_kernels`): bulk array operations in the runtime's C, a scalar kernel on every core and an MVE kernel on the M55, the same bits everywhere and fuel per chunk, with no vector types in the language.

**Requirements.**

1. A kernel gives the same results and faults as its SMLMicro body on every host, on QEMU and on the board, with or without an override: the determinism of section 11 covers programs that use kernels.
2. Fuel per kernel is the same on every port, and no chunk of any enabled implementation exceeds `MAXSTEP` or the cost floor of section 11.
3. No allocation in a kernel; each operand is read where it lives, a loaned view included, so received samples reach a kernel with no copy.
4. No mechanism outside `runtime/ports/` names a core; the interpreter uses no MVE state.
5. Every operand is untrusted at the step: for any operands that pass resolution, a kernel reads and writes nothing outside them and its C has no undefined behavior.
6. Adding a row adds a table row, a body and a reference kernel: no admission rule, opcode, pricing case or port interface change.

## Overview

### Kernels and the functions around them

Only a loop that allocates nothing and computes over its operands is a kernel. A public Basis function is a kernel body itself where it is such a loop, as `Dsp.F32.add` and `Dsp.F32.sum` are, and otherwise ordinary Basis code that calls one:

- `CRC.make` computes a parameter set's 256-word table in SMLMicro; `start` and `finish` transform the running value; `checksum` composes them; only `update`'s byte loop is a kernel body, over the table, the running value and a view.
- `Fir.make` and `Biquad.make` allocate a filter's history; `run` calls a kernel body over the coefficients, the history, the source and the destination. The kernel bodies of filters are private to their structure, so typed code reaches a filter's history only through its abstract value.

The compiler recognizes the resolved Basis binding that a row names, never a spelling, so a user's function of the same name is ordinary code. It lowers after typing and the locality check of section 5, and the Basis build refuses a row-named function whose type does not match its row's operand block or whose body allocates, so the instruction and the body have the same effects, none: the verdicts of section 4's `@noheap` and `@noalloc` and of section 5 are the same with kernels on and off. A kernel body is usable in such code, and a constructor keeps the allocation it has.

Each body checks its row's length relations and its item work before its loop, so a body meets `Bounds` before any fault of its formula, in the kernel's order.

### The kernel table

The kernel table is a relation of `spec/isa`, one row per kernel, generated into C for the runtime and into OCaml for the compiler (section 9, "Operands and prices"). It holds only what the C and the OCaml must agree on:

- the row's id and the Basis function it names;
- its *operand block*: the role of each operand (destination, source, vector source, view source, state, scalar parameter, result), the complete element description of each array, vector or view, and the slots each takes;
- the *length relations* between operands, from a closed set of kinds: equal lengths, a fixed length such as a CRC table's 256 words, a length that follows from another operand's count (a FIR history from its coefficient count), a view whose byte length is a whole number of elements; a relation may require a count of at least one;
- the *item* the row counts and the *work* of one item: 1 for elementwise rows, reductions and CRC; the coefficient count for a FIR output; the stage count for a biquad sample;
- the *chunk work*, the work one chunk does, and the *price* of one chunk;
- the number of *accumulator words* that a chunk carries to the next: none for elementwise rows and filters, up to eight for a float reduction.

The formulas are the bodies'; the table does not restate them. Each row's id is written in the table, as an opcode's number is, so a row added later never renumbers another. The spec's constraints, each with a broken variant: the ids are dense from zero and their count stays under a named bound within what the instruction's immediate can name; the work of one item is at least one and at most the chunk work for every count the length relations admit; no role that a kernel writes has an element description that holds a reference, so no kernel writes a reference word; and no price exceeds `MAXSTEP`.

**User-visible bounds are design facts.** The largest coefficient count of a FIR and stage count of a biquad, `maxTaps` and `maxStages`, are fixed facts of `spec/isa`, chosen for the filters programs need, and the Basis receives them through a structure generated from `spec/isa`, as the C and the OCaml receive the table. A row's chunk work is derived from them, never the other way round, and its price is measured; if a measured price exceeds `MAXSTEP`, the spec rule refuses the profile and the remedy is the profile or a FIR output split across chunks, never a smaller bound. So re-measuring never shrinks what a program may ask for.

### The instruction and its chunks

The bulk family is one instruction with one opcode, taken from the unassigned values of `spec/isa`. Its immediate B names the row, the `WIDE` prefix reaching the ids that B alone cannot, and its slot operand A names the first slot of the operand block, whose span admission derives from the row (section 9, "Operands"). Admission judges B against the table by the rule of every immediate, `immediate_out_of_range`, before it derives a span or a price from it, and refuses a block that leaves the frame by `slot_out_of_frame`; it adds no rule. The instruction is no collection point and allocates nothing.

A chunk holds the largest whole number of items whose work fits the chunk work, at least one, since the first chunk has checked that one item fits; an operation of n items takes max(1, ⌈n / items per chunk⌉) steps, one for zero items. Every step is priced by the row (the pricing kind *kernel* of section 9): fixed by the opcode and operands, so block fuel charging and the per-step path agree, and not plain, since the step may stay at its PC, so it ends a run and each chunk pays for itself as a resumable phase does.

- **The first chunk validates.** It resolves every operand through section 6's resolver, checks the identity rule ("Operands" below), the work of one item between one and the chunk work before it derives any length or quotient from a count, and every length relation, and only then writes. A failed check faults with `Bounds`, or with the resolver's fault, and nothing is written. It then records in the pending operation the item count and the items per chunk it validated, sets the accumulator words to the row's starting values, and runs its items.
- **Each later chunk** resolves the operands again from their slots, which no other step can have changed, and runs the next items. A chunk whose formula faults, the first included, as a checked `i16` addition or a float-to-integer conversion out of range does, ends the process with that fault and writes no slot; elements of its destination that it wrote before the fault may stay written, which nothing observes, since the destination is the process's own array and ends with it (section 9, "Writes and commits"). Promising that such a chunk writes nothing would cost a validation pass or scratch storage per chunk for a guarantee no reader can use; the checks that open the first chunk cannot establish that its formula will succeed.
- **The last chunk** writes the row's results, if any, into their slots, clears the pending operation and advances the PC.

Between chunks the process is at a step boundary with a pending operation that names the next chunk and its price, so a stop, a query with a quantum of zero and a resumption see one pending step (section 6, "The pending operation names the next step"). No collection can begin during a kernel run: the kernel allocates nothing and no other step of the process runs until it ends. Only the interpreter writes the pending operation, so no word a program writes moves a kernel's position.

**A kernel is an instruction like any other.** Section 9's rule for an instruction that a sequence already gives covers it ("Instruction families", "What a change may change"): an image with kernels and one without are two programs, each compared with the evaluator on its own. What is particular to a kernel is its off switch, which compiles the Basis body that the row implements in place of the instruction.

### Operands

**Destination-passing.** A kernel writes only into the arrays its block names as destinations or state, and into the slots of its results.

**What an operand can be.** A destination is a mutable array in the heap or the scratch. A source is an array or a vector, or, for rows that state it, a `bytes` view whose bytes hold the elements packed and little-endian at any alignment, which is how a received block reaches a conversion with no copy (section 13). A filter's coefficients are a *vector source*, which only a vector satisfies, typically a top-level constant read in place (section 8); its state, the history, is a mutable array inside the filter's abstract value. The resolver gives a kernel an object only under the row's complete element description, the description of any reference in it included, and only of the kind the role admits: an array or a vector for a source, a vector for a vector source, a mutable array for a destination or state (section 6, "One resolver"); a reference that resolves to nothing, or to an object of another description or kind, faults as an element instruction does. A `Fixed.Q15` array has the element description of an `i16` array, so rows serve both.

**Views.** A view operand is resolved by section 7's owner lookup for the executing process, through a loan's live generation, and passes section 7's whole-view test, byte boundary, offset, logical extent and empty views included, before any element of it is read. A view's bits are stable while it is readable (section 7), and a driver lends only a pool block it has copied into, never a live DMA ring (section 13, "Copying receive"), so a kernel that spans chunks sees one input. A kernel's memory safety does not rest on that stability: it loads each element once, and masks every index it computes from a loaded value to its table.

**Aliasing.** Partial overlap cannot be written: arrays are whole objects, a destination resolves only to an array shape and a view's owner never does, so two operands are different objects or the same one. Two sources may be the same object, and so may a destination and a source other than a vector source: every row reads the source elements at an index before it writes the destination element at that index and never reads them again, so the result is the body's, element by element. Every other shared object, a state with any other operand or two destinations, is refused by the first chunk with `Bounds`, by comparing the objects of the roles involved. A vector source shares with no written role, since a vector is never a mutable array: a filter's coefficients cannot change while it runs, so an override may load them in any order. A typed program never meets that refusal, since the history is reachable only through its abstract filter; it stops a hand-assembled image that passes a history as a source and would have the kernel overwrite inputs it has yet to read. The FIR row filters in place by copying each chunk's inputs into its history before writing that chunk's outputs and reading only the history afterward.

**Totality.** For any operands that pass resolution and the first chunk's checks, a kernel is memory-safe and its C free of undefined behavior, including for aliasing that typed code never produces: no pointer is `restrict`-qualified, a range test precedes every float-to-integer conversion, no shift count comes from an operand, and view elements are read by byte at any alignment.

**Contiguous, unit stride, whole arrays.** Every operand is a contiguous run of elements and a whole array or view: no row takes an offset or a count. A program that works in blocks allocates arrays of its block size once and reuses them for every block, and takes a source from a larger received block as a view of exactly the block's bytes. Interleaved channels, as a stereo I2S buffer holds them, and a prefix count are later row forms, each on a use case.

### Identical results

Each row computes its body's result. The body uses only operations whose results are functions of their operand patterns (section 9, "Floating point"), so the requirement on the C is that it computes the same function. The bodies implement these decisions:

- **Elementwise rows** apply the element type's own scalar operation of section 4 element by element: an `f32` arithmetic step, rounded once and with the canonical NaN; `Fixed.Q15`'s saturating addition and subtraction and its rounding multiply, which rounds half up and then saturates as WebAssembly's `i16x8.q15mulr_sat_s` does [V10] and as, by its name and its ACLE mapping, MVE's `VQRDMULH` does [H15] (the instruction's pseudocode is in the unread Armv8.1-M manual, and the board's differential test settles it); and the checked `i16` and `i32` arithmetic, which faults with `Overflow`. `clamp` is the scalar clamp, through section 4's `min` and `max` for floats.
- **Conversions** between `f32` and `i16` or `u16` take a scale: from an integer, the exact conversion followed by one rounded multiply; to an integer, one rounded multiply followed by rounding to nearest with ties to even, with `Overflow` for a NaN, an infinity or a value outside the type, as every conversion of section 4. Q15 conversions are these rows with the scale 2⁻¹⁵ or 2¹⁵, which multiplies exactly.
- **Integer and fixed-point reductions** add exactly into a 64-bit accumulator that no array within section 6's limits can overflow, so their result is order-free and any division into lanes gives the same bits. Each such sum, dot product and energy returns an `i64`. Where an exact accumulator would need more than 64 bits, as the dot product of two `i32` arrays does, the row is not offered.
- **Float reductions** (sum, dot product, energy) keep eight partial sums, the elements whose index is j modulo 8 added in increasing index into partial sum j, each product rounded before it is added, and combine them in a fixed tree that the body writes. Eight serves every implementation: an MVE kernel keeps two four-lane registers, which also hides the latency of the adds, a scalar kernel keeps eight independent sums that a pipelined core overlaps, and an eight-lane host unit keeps one register.
- **Minimum and maximum with index** select an original element and its index: a number beats a NaN, the better number beats the worse, and every remaining tie, two NaNs and `0.0` against `~0.0` included, goes to the lower index. The selected element's bits are returned unchanged, a signaling NaN's included. That is the left fold of section 4's `min` or `max`, and because the rule orders elements by class, value and index with no ties left, lanes may split the array and combine in any order and select the same element. MVE's `VMINNM` and `VMAXNM` quiet a signaling NaN, so an override cannot select with them alone. An empty array faults with `Bounds`, as `List.hd []` does.
- **A float FIR output** is the sum over the coefficients in their stored order from the newest sample to the oldest, one product and one addition at a time, unfused. A vector kernel computes four outputs at once, each lane in that order. **A Q15 FIR output** is the exact 64-bit sum of the products, rounded once as the Q15 multiply rounds and then saturated.
- **A biquad cascade** runs each sample through each stage in transposed direct form II, each operation rounded in the order the body writes.
- **CRC** is the table-driven byte loop, reflected or left-aligned, over a parameter set's 256-word table, with the running value in and out. Reflection and the final XOR are the Basis's: a parameter set holds the input reflection and the output reflection apart; the running value is kept in the input's orientation, into which `start` places the initial value; `finish` reverses the value's width bits when the output reflection differs from the input's, and then applies the final XOR. So every parameter set of the usual CRC model is expressible with the two rows.

The C of the reference kernels is compiled as the rest of the runtime is (section 9): no contraction, no fast-math reassociation, arithmetic in the declared type, and the canonical NaN made by an integer test of each float result.

### Reference kernels and overrides

The portable runtime holds one scalar reference kernel per row, freestanding and with no static state, as all runtime code is. A kernel runs inside its chunk's paid step. It receives its operands already resolved and checked, its chunk's item range and its accumulator words, and returns either success or the fault its formula meets; resolution, checks, chunking and the pending operation are the runtime's, in one place for every row.

The reference kernels are the only implementation until a measurement shows an override worth its code. The interface through which a port replaces a row lands with that first override and not before; until then the port interface (section 14) has nothing of it. Its shape is fixed here: a constant array that the port owns for the engine's lifetime, indexed by the generated row ids, each entry null or a function of the one kernel type, from which the step chooses the override or the reference for each chunk with one load. The array comes with the identification of the rows it was built against ("One compatibility obligation" below) and its length, and `smlm_init` refuses a mismatch, so a port compiled separately from the runtime (section 14) is refused, never read past its end. Adding a row then needs no port edit. An override:

- gives the reference's bits and faults for every input, which its differential test checks;
- reads and writes only its operands' elements, with no read past the last one, so no buffer needs padding, and keeps no operand's address after it returns;
- may hand any case to the reference, an unaligned view for example;
- runs on the engine thread inside the paid step, and leaves the floating-point control state as it found it (section 14);
- is enabled on the reference board only when every one of its paths, a hand-off to the reference, a fault and a short tail included, fits the row's price under section 11's cost floor. An override that does not is disabled, or the common profile and chunk work are revised; a price never changes for one port.

The interpreter and the reference kernels are built without MVE; only the M55 ports' override objects will use it (section 15). A POSIX port may add overrides for its host's vector unit under the same rules.

**CMSIS-DSP.** The overrides are our own C, written with the MVE intrinsics of Arm's C Language Extensions [H15], not imported CMSIS-DSP source. CMSIS-DSP is licensed under Apache-2.0, which would allow import, but it does not fit: its README requires `-O3 -ffast-math` for its performance, and strongly advises it with Helium; it lists `-ffreestanding`, under which the runtime is built, among the options to avoid, because it disables the builtins its `memcpy` type punning relies on; and its functions check no lengths or aliasing [H9]. Its float kernels use their own reduction orders and fused operations, so they would have to be rewritten to meet the identical-result rule, at which point they are our code under the import rules' rewritten mode with none of the import's benefits, and its integer kernels are each a few lines of intrinsics. Its block FIR, which copies each block into a state buffer before filtering, is the model for the FIR history here (appendix B).

### The Basis surface

The structures are named `Dsp.F32`, `Dsp.Q15`, `Dsp.I16` and `Dsp.I32`, one per element type. `Signal` was considered and rejected: SML programmers know it from `Posix.Signal` and `MLton.Signal` as operating-system signals, which SMLMicro's POSIX hosts also have. `Dsp` promises array arithmetic and filters, and each function documents its body.

The four structures share one signature for what every element type supports, with an element type and an accumulator type (`f32` for `Dsp.F32`, `i64` for the others). Each of these functions is a kernel body:

- `add`, `sub`, `mul` over records `{a, b, dst}`; `scale` and `offset` over `{src, k, dst}`; `clamp` over `{src, lo, hi, dst}`. Records with named fields follow SML's `Array.copy {src, dst, di}`, so operand order is never guessed.
- `sum`, `dot`, `energy`, returning the accumulator type, and `minIndex` and `maxIndex`, returning the index and the element. The names avoid numpy's `argmin`, which returns the index of the first NaN where `minIndex` prefers numbers; `Dsp.I32` leaves out `dot` and `energy` (above).

Beside the signature:

- `Dsp.F32` holds the conversions `fromI16`, `fromU16`, `toI16` and `toU16`, each with a scale, and `fromI16Le` and `fromU16Le`, which read a little-endian `bytes` view such as a loaned receive block. `Dsp.Q15` holds `toF32` and `fromF32`. These are kernel bodies too. A conversion to `Fixed.Q15` that saturates is not offered: a program clamps first, which section 4's rule against saturating conversions asks for.
- `Dsp.F32.Fir`, `Dsp.Q15.Fir` and `Dsp.F32.Biquad` each hold an abstract filter type with `make` (and `makeIn` for a region, section 5), which takes a coefficient vector of 1 to `maxTaps` coefficients, or 1 to `maxStages` stages, faults with `Bounds` otherwise, and allocates the history; `reset`; and `run (filter, {src, dst})`, which calls the structure's private kernel body. The history of a FIR filter holds the last coefficient count minus one inputs and room for one chunk, so `run` with `src` and `dst` the same array filters in place.
- `CRC` is incremental and parameterized, as Erlang's `crc32/2` is: a parameter set made by `make` from the width (up to 32), the polynomial, the input and output reflections, the initial value and the final XOR, at build time for a top-level binding; `start`, `update` over a `bytes` view, `finish`, and `checksum` for a whole value; and named parameter sets for the common checksums.

A body whose operands are all immutable, a CRC of a byte constant or a reduction over a vector, is evaluated at build time like any other top-level computation (section 8).

### Kernel sets and their order

1. The two CRC rows, reflected and left-aligned: in 0.1, as the family's vertical slice.
2. Conversions with scale, from arrays and from little-endian views: how sampled data enters and leaves.
3. Elementwise rows for the four structures.
4. Reductions.
5. FIR for `f32` and Q15.
6. Biquad cascade for `f32`.

Overrides follow, each on a measured gain, the Q15 and `i16` rows first, since they do not depend on the floating-point facts that tracker `mve_float_fpscr_semantics` must establish. A biquad is a recursion, so its override gains little over the reference, which already removes the dispatches. Later rows, each on a measurement or a use case: FFT with a fixed butterfly order, matrix multiply, correlation and convolution, Q7 and Q31, complex samples, interleaved channels, a prefix count, a Q15 biquad and a truncating Q15 multiply.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| A kernel's results and faults are its body's | The C implements the body's decisions; elementwise rows read an index before writing it; reductions are exact or in the body's order; extrema break every tie by index; the body checks lengths before its loop, as the first chunk does | An override that fuses a multiply and add or adds in its own order; flush to zero on the core; a body that meets `Overflow` before its length check | Differential suite, kernels on and off, against the evaluator; vectors per row; overrides against the reference on the board |
| Fuel is the same on every port | Every chunk costs the row's price, a spec figure; items per chunk follow from the row and the operands | A price taken from a port's own cycles; an override that runs more items than its range | Fuel counts of one image compared across hosts, QEMU and board; counting test of chunks |
| No chunk exceeds `MAXSTEP` or the cost floor | A spec rule refuses a price above `MAXSTEP`; an override is enabled only when its worst path fits the price; item work never exceeds the chunk work | An override whose fallback pays its probe and the whole scalar chunk; a zero or oversized item work | Spec broken variants; worst-path measurement of every enabled implementation; the first chunk's item work check |
| No access outside the operands, no undefined behavior | The first chunk resolves every operand under its complete description, checks item work before any quotient, then every length relation and the identity rule; kernels see only checked ranges | A view whose last byte lies beyond its extent; an empty coefficient vector; a history passed as a source; a destination array passed as the coefficients | Forbidden samples run under ASan and UBSan; seeded removed checks |
| No kernel writes a reference | A spec constraint: no written role's element description holds a reference | A row whose destination is an array of records | Spec broken variant |
| No allocation, no copy of an operand | Destinations are passed; the kernel reads in place; the FIR history copy is the only one, and stated | A kernel body that returns a new array or copies a view first | Allocation and copy counting tests |
| One pending operation | A kernel run allocates nothing, so no collection starts during one, and no other step of the process runs | A kernel that could reach a collection point | Stress mode of section 17 that pauses at every step boundary; the pending operation's kinds are a closed set in C |

## Interfaces

- **`spec/isa`.** The instruction's row, the pricing kind *kernel*, the kernel table, its closed sets of roles and length relations, its constraints and bounds (`maxTaps`, `maxStages`, the row count, prices against `MAXSTEP`). Generated into the runtime's C, the compiler's OCaml, and the Basis's structure of bounds.
- **Compiler (section 8).** Lowers each row-named kernel body to the instruction over its parameters, which it places as the operand block, after typing and the locality check. An off switch compiles the bodies instead, and the differential suite runs both. The Basis build refuses a row-named function whose type does not match its row or whose body allocates.
- **Evaluator.** Runs the bodies; it has no kernel of its own.
- **Runtime.** The instruction's step, the kernel kind of the pending operation (section 6) and the reference kernels.
- **Port interface (section 14).** Nothing until the first override lands, with the shape above.
- **One compatibility obligation.** A row's meaning is its table entry and its body: a changed reduction tree is a changed row even where the id, operand block and price stay. An image's identification (section 10) names the instruction set, every row's meaning included, and the cost profile its code was built against; the loader admits an image only under the identification the runtime holds, and the override array, when it lands, carries the same identification and `smlm_init` refuses a mismatch. So neither an image nor a separately built override runs against a row whose meaning differs from the one it was built for. How the identification is represented, and how the build derives or checks it from the table and the bodies, is `spec/image`'s and `spec/isa`'s, settled before the first kernel image (tracker `native_kernel_interface_timing`).
- **What a release freezes.** Only what its images hold: the instruction's form and the ids and operand blocks of the rows it ships. The table's other columns, the pending operation's contents and the override interface stay open until the first numeric rows and the first override set their needs.

## Failure handling

| Failure | Outcome |
|---|---|
| Operand lengths that break a relation of the row; an item work of zero or above the chunk work; `minIndex` or `maxIndex` of an empty array; a filter made with no coefficients or stages, or more than its bound | `Bounds` at the first chunk, or at `make`, nothing written, one chunk's price paid at the first chunk |
| A reference that resolves to nothing or to an object of another element description or kind than its role admits, a mutable array as a filter's coefficients included; a view that fails section 7's whole-view test | The resolver's or the view's fault, as for an element instruction (sections 6 and 7) |
| A state operand shared with another operand, or two destinations that are one array (only in an image that no compiler produced) | `Bounds` at the first chunk, nothing written |
| A checked integer step or a float-to-integer conversion out of range | The formula's fault (`Overflow`) at the chunk that meets it, the first included; the process ends, and elements its destinations received before the fault end with it |
| A loan of a source view expires during a kernel run | Section 13's protocol: once the engine observes the expiry, the process is paused at a step boundary and ended there without running; no further chunk runs, and no kernel state can touch the reclaimed block |
| The process is stopped, paused or ended between chunks | Paused: it resumes at the next chunk. Ended: nothing survives, since destinations are its own arrays |

Section 4's `Bounds` row names operands of a bulk operation whose lengths do not agree. Every `Bounds` a typed program can meet has a way around it that cannot fail: a test of the lengths, or of a coefficient count against `maxTaps`, before the call. An `Overflow` is the checked scalar operation's, avoided as it is there: by the range of the data, or by a saturating or float row.

## Security

Kernel ids, operand slots and lengths come from an image and are untrusted. Admission keeps the id in the table before using it, and the block in the frame. The first chunk checks the work of one item before deriving any quotient or length from a count, then every length relation, with arithmetic that cannot wrap (items per chunk is a quotient, and chunk counts are computed without multiplying lengths). The resolver refuses a reference to anything but an array, vector or view of this process with the row's complete element description, a vector source that is not a vector, a destination or state that is not a mutable array in the heap or the scratch (never an image vector, a frozen vector, a byte owner, a loan descriptor or a writer record), and a view that fails section 7's whole-view test for the executing process. The identity rule refuses every shared object a kernel could corrupt. A kernel then indexes only inside checked ranges, loads each element once and masks every index computed from loaded data, so even a view whose bits changed could steer it nowhere; it writes every element of its destination range from its sources, reads no uninitialized storage (the history's working room included, which each chunk writes before it reads), and writes no reference. A kernel's time is bounded by its chunk price and `MAXSTEP`, so preemption bounds hold. An override, when one lands, is port code, trusted as the rest of the port is (section 14): the image only names a row, never supplies or selects a function beyond the checked table.

## Verification

Each passing case has a seeded failure that it must catch. Tests marked *override* land with the first override.

| Test | Passes when | Seeded failure it catches |
|---|---|---|
| Vectors for every row, each expected pattern worked by hand: Q15 −1 × −1, the rounding boundaries at 2¹⁴, an `f32` sum whose result depends on the partial-sum layout, subnormal operands and results, NaN operands with payloads; `minIndex` over signed zeros and over NaNs of distinct payloads, signaling ones included, placed in different lanes and chunks; an `f32` `clamp` whose value and both bounds are NaNs of distinct payloads; a FIR impulse response; the check values of `"123456789"` for the named CRC sets and for a set whose reflections differ and whose final XOR is not symmetric; run by the evaluator, by the runtime with kernels off and on, on the 64-bit and 32-bit hosts and QEMU | Every result is the expected pattern | A reference sum that adds in index order: the layout vector differs. A Q15 multiply that truncates: a boundary vector differs. An extremum that keeps the later NaN or quiets it: the NaN vector differs. A `finish` that applies the final XOR before reversing: the mixed-reflection check value differs |
| Random lengths from 0 to three chunks plus one and random data, special values included, mismatched lengths mixed with values that make the formula fault, from fixed seeds: kernels on against kernels off against the evaluator | Bit-equal results and the same faults | A body that checks lengths after its loop: a short destination with an overflow at an early element gives `Overflow` from the evaluator and `Bounds` from the kernel. The position advanced one item short at a chunk boundary: lengths above one chunk differ |
| `add` with `dst`, `a` and `b` one array; FIR `run` in place | Each equals the result with separate arrays | The FIR kernel without the history copy: the in-place output differs |
| Hand-assembled forbidden samples, under ASan and UBSan: a FIR whose history is also its source, or its destination; a two-tap `f32` FIR whose destination is also its coefficients; an empty coefficient vector; a stale view owner, a view not on a byte boundary, an empty view beyond its owner, a view whose last byte lies beyond its extent; a destination slot holding a vector or a byte string; an id one past the table, and a `WIDE` id past it; an operand block one word too long beside the last valid one | Each refused with its fault and nothing written; the last valid block runs | The identity check removed: the history sample runs instead of faulting. The resolver accepting an array for a vector source: the coefficient sample runs and its second output reads a coefficient the first overwrote. The item work check removed: UBSan reports the division by zero |
| A length mismatch; a checked `i16` `add` that overflows in the third chunk | `Bounds` with nothing written and one chunk's price spent; `Overflow` with three chunks' prices spent | Lengths checked against the shorter operand only: ASan reports a write past the destination |
| A kernel of k chunks under quanta of one chunk's price, with a zero quantum between chunks | k calls, each out of fuel needing the price; result and total fuel equal those of one call | Progress held in a C local, not in the pending operation: the second call starts over |
| A view loan whose expiry is observed between chunks of `fromI16Le` | No further chunk runs, the process ends with `LoanExpired`, teardown releases the loan and the block is reclaimed; ASan silent | The engine resumes the kernel after reclaiming the block: ASan reports the read |
| Counting: steps per kernel call; allocations; bytes through the runtime's copy routine during `fromI16Le` from a loan | max(1, ⌈n / items per chunk⌉) steps; no allocation; no copy | Items per chunk set to one: the step count exceeds the figure. A body that copies the view into an array first: the copy count is the view's length |
| The fuel count of one image on the 64-bit and 32-bit hosts, QEMU and the board | Identical | Items per chunk derived with the host's word size: the 32-bit count differs |
| Effects with kernels on and off: a `@noalloc` function that calls `CRC.update`, and one that calls `CRC.make` | The first accepted and the second refused, the same both ways | Every function of `CRC` lowered to the instruction, `make` included: the second is accepted with kernels on |
| The Basis build against the table | Every row-named function matches its row and allocates nothing | A body whose parameters are swapped against its row, and a body that builds a temporary array: the build refuses each |
| The `spec/isa` constraints | The reference profile passes | Broken variants, each refused alone: a price above `MAXSTEP`, an item work that can be zero, a written role with a reference in its element, a row count above its bound |
| *Override:* each override against the reference on the board, every alignment of a view source, the same vectors and random inputs; on QEMU too if its AN547 model executes MVE (unverified) | Bit-equal | An override that uses the fused `VFMA`: the `f32` dot vector differs. An override that canonicalizes a selected result: the all-NaN `clamp` vector differs. A test port that sets flush to zero: the subnormal vectors differ |
| *Override:* an interrupt whose handler uses MVE and floating point, firing repeatedly while an override runs | Bit-equal results | A handler that changes VPR without saving it: the result differs |
| *Override:* worst cycles of every path of each override on the board, short tails, hand-offs and faults included, against the row's price | Every path fits under the cost floor | An override that probes alignment and then runs the whole reference chunk: its worst path exceeds the price and it is not enabled |
| The build check that no MVE instruction appears in the runtime archive or in a port object other than its override objects | The check passes | The reference kernels built with MVE auto-vectorization on: the check names the object |

## Costs

| Operation | Cost |
|---|---|
| A kernel call over n items | max(1, ⌈n / items per chunk⌉) dispatches; one resolution of each operand per chunk; validation once, a pure read with one identity comparison per pair of roles that may not share; the row's price per chunk |
| Allocation | None in a kernel; `Fir.make` and `Biquad.make` allocate once when a filter is made |
| Copies | None of any operand, a loaned view included. A FIR writes each input once into its history and moves the retained coefficient count minus one samples at most once per chunk, so a short call costs that move once; the history's representation is the implementation's, measured with short calls and the longest filter |
| A formula fault | No extra pass: a chunk writes as it computes |
| Pending operation | The item count, items per chunk, the position and at most eight accumulator words; the saved state grows only where this exceeds the collection kind (section 6) |
| Flash | Estimated, unmeasured: under 1 KiB for the CRC rows; 4 to 8 KiB for the scalar numeric rows; 6 to 12 KiB for the M55 overrides. The size report shows the kernels on a line of their own (section 16). Every build links every row |
| Speed | Unmeasured. Tracker idea `bulk_kernel_speedup`: a Q15 dot product over 256 elements runs at least ten times faster as the scalar kernel than as its body compiled, and the MVE override adds at least twice on the E8. Kernels on against kernels off is the measurement |

The least a bulk operation needs is one read of each source element and one write of each destination element; the family adds one dispatch and one operand resolution per chunk, and the FIR's history, which in-place filtering needs.

## Alternatives considered

- *Vector types in the language*, as Zig's `@Vector`, WebAssembly's `v128` and Rust's `std::simd`. Rejected: WebAssembly's fixed-width SIMD alone has about 200 operations [V10], each of which would need a row, verifier samples, a fixture and an evaluator semantics; the lane width is a core's fact, which the language would fix or abstract, against port neutrality; an interpreter pays a dispatch for every four-lane operation where a kernel pays one per chunk; and WebAssembly's Relaxed SIMD shows the pressure such types bring, trading determinism for speed with instructions that may give different results for the same inputs [V11]. Reconsidered only with a native back end (plan, After 0.1 item 18).
- *A kernel per opcode, or a reserved range of opcodes.* Rejected: the immediate already selects the row, so more opcodes add admission samples and fixtures and select nothing.
- *Every function of the structures lowered, constructors included.* Rejected: a constructor allocates, so it either breaks its kernel's `@noalloc` promise or loses the allocation its body makes; only the loop needs to be native.
- *A bounded kernel instruction that an ordinary Basis loop calls with explicit progress.* Rejected: progress arguments, validation repeated at every call and a dispatch per call, with eight float accumulators and a filter's history to pass back and forth; the pending operation holds them once.
- *Formulas, rounding and reduction orders written in the spec.* Rejected: a third copy beside the body and the C; the body is the one source and the differential suite holds the C to it.
- *A chunk that faults writes nothing.* Rejected: a validation pass or scratch storage per chunk for a promise nothing can observe, since the fault ends the process that owns the destination. Only a failed check of the first chunk writes nothing, since the checks run before any write; a formula fault in the first chunk may follow writes, as in any chunk.
- *An override table in the port interface from the first row.* Not chosen: with every entry null it is an interface frozen on no use; its shape is fixed here and it lands with the first measured override.
- *CMSIS-DSP linked as it is, or imported behind checked adapters.* Rejected above ("CMSIS-DSP").
- *Kernels as native imports* (section 11). Rejected: an import is a board's declaration, priced by a declared duration, with no chunking and no host or evaluator counterpart, where a kernel must give the same result and fuel on every host.
- *A kernel semantics written in OCaml in the evaluator.* Rejected: a second definition to keep in step with the body, and no off switch.
- *Recognizing loops in user code.* Rejected: a list of loop shapes that would never be complete, and results that would change with a program's spelling.
- *Abstract filter state as the only aliasing guard.* Rejected: it binds typed programs, not images; one identity comparison at the first chunk binds both.
- *Float reductions in index order, with four partial sums, or pairwise as numpy sums.* Rejected: index order is one dependency chain that no vector unit shortens; four sums leave an MVE kernel waiting on its adds and an eight-lane host half idle; a pairwise tree depends on the length and on where chunks fall.
- *Prices per port, fuel as cycles.* Rejected: fuel counts would differ between hosts and the board, against section 11's determinism.
- *Linking only the rows that the catalog's images use.* Not chosen: a generated table per firmware and a refusal at load for an unlinked row, to save flash that the size report has not yet shown to matter; as for floating point (section 9), the option follows if the report shows the rows too large.

## Risks and open questions

- **MVE floating-point behavior.** Whether MVE's float instructions honor FPSCR's flush-to-zero, default-NaN and rounding fields is in the Armv8.1-M Architecture Reference Manual, unread here (tracker `mve_float_fpscr_semantics`). If MVE flushes subnormals regardless, the `f32` rows run their reference kernels on the M55 and only the integer and Q15 rows have overrides.
- **QEMU and MVE.** Whether QEMU's AN547 model executes MVE is unverified; if not, overrides are tested on the E8 only.
- **Gains are unmeasured** (`bulk_kernel_speedup`).
- **`MAXSTEP` and long filters.** If the measured price of a chunk that holds one `maxTaps` output exceeds `MAXSTEP`, the remedy is an output split across chunks, at the cost of a partial sum in the pending operation, or a revised profile; `maxTaps` stays.
- **The Q15 element description** is assumed equal to `i16`'s; `spec/layout` decides it, and if it differs, the Q15 rows name their own.
