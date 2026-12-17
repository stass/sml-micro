# 7 Binary data

## Decisions every reader needs

- **Layouts are written in the source.** Wire formats use Erlang-style segment notation inside ordinary patterns and builders, with widths and byte order visible. A builder takes the values that a pattern of the same text binds, so one text both takes a frame apart and puts it together. [B1] [B2] [B3]
- **A check is made as soon as the fields it reads have been taken, and the first check that fails is the result.** `parse` answers `Done`, `Need` or `Bad`. Nothing ranks the reasons, a `Bad` points at the field whose value settles it, `Need` counts to the end of everything the parser knows, and each answer stays true for every longer input.
- **The type says bytes or bits, and where a value lies in its owner cannot be observed.** A `bytes` value is whole bytes of its owner, in one piece. A `bytes` field is cut only from a `bytes` subject, and bits become bytes only through a build, which copies.
- **Every load is tested on its own.** Presence is counted in bits of the subject. Storage is tested at each load, and wherever a view is handed over whole, against what the executing process may read. That a view lies inside its owner is the compiler's invariant, not a run-time test, so an image the compiler did not produce still reads nothing it was not given.
- **A build evaluates, then checks, then writes.** Nothing is written until every check has passed. A failed check is a fault; the only failure a build returns as a value is a writer without room.
- **The VM owns a writer's count.** It covers exactly the appends that committed, a writer names its record only for the process that holds its scope open, and sealing reads the count, never a length the program states.
- **No step does work that grows with a size taken from data.** Bulk work comes in chunks, each one unit of the scheduler.

## Context and requirements

Devices, sensors and peers speak byte and bit layouts, and their bytes are untrusted input. A program needs to take a frame apart without copying its payload, to tell a stream that is short ("not enough bytes yet") from one that is wrong, and to build output into fixed blocks that a driver sends, without allocating and without letting any reader see a half-built frame. Malformed input fails with a reason; it never crashes the process or reads memory outside what the process was given.

The reference case is the telemetry frame (a magic byte, a 3-bit version, five flag bits, a 16-bit length, a little-endian temperature and a payload of at most 512 bytes): the four bytes `A7 35 02 01` must give `Bad (Length, 16)`, because the length says 513. A parser that checked each segment only when its cursor reached it would instead ask for the temperature bytes that lie between the length and the payload.

The section serves the language (the `Bytes`, `Bits` and `Buffer` structures and the failure model, section 4), regions and locality (views local to a scope, the writer as a capability, section 5), values (views and the largest objects, section 6), the virtual machine (the owner function and `GET8`, section 9), the scheduler (the charge of bulk work, section 11), messaging (section 12) and host I/O (loans, transports and writer scopes, section 13).

Against Erlang, deliberately: construction ranges are checked, variable widths are limited, a `bytes` field always lies on byte boundaries, no sub-binary or boxed integer is created per field, and output goes into fixed blocks that do not grow. A float on the wire is an integer field of its width and byte order, converted by `F32.fromBits` or `Real.fromBits` and built from `toBits` ("Alternatives considered"). UTF segments, variable-width integer codecs, implicit native endianness and input lent in several pieces are outside 0.1, and the language has no repeating parser.

## Overview

### Syntax

A binary is a list of segments between `<<` and `>>`, and a segment is `term:format`. The formats:

- `uN` and `iN`, a constant width from 1 to 64 bits, with an optional `be` (the default) or `le`. Bits are taken from bit 7 down to bit 0 of each byte, most significant first; signed fields are two's complement. Little endian needs a width that is a multiple of 8 and a start on a byte boundary.
- `bytes(size)` and `bits(size)`, each with an optional `max c`. A `bytes` field starts on a byte boundary and borrows exactly that many bytes as a view; a `bits` field may start at any bit and counts its `max` in bits.
- `bytes` and `bits` with no size, in the last segment only: the rest of the subject in a pattern, the whole operand in a builder.
- `pad(size)`: zero bits, required in a pattern and written in a builder.

In a pattern a term is a binder, `_`, which skips the field unread, or an integer literal, which the field must equal; a pattern holds no expression, and its binders are distinct. An integer field binds the smallest of 8, 16, 32 and 64 bits that holds its width, with its signedness. In a builder a term is a variable, a parenthesized expression or an integer literal, of the type that the same field binds in a pattern; `_` appears only with `pad`, which takes nothing else. A builder binds nothing: its free variables are those of its terms and sizes. Any other pairing is a compile error whose diagnostic names the form to write, and so is a literal outside its field. A literal term is an integer literal; a byte-string literal is not a term of either form. The diagnostic says what to write instead: in a builder the literal in parentheses, which makes it an expression term; in a pattern integer fields with literals for a constant of up to 64 bits, or a binder whose value the clause body compares. No example or corpus program needs more, and the form can be added later without changing anything else.

**Sizes.** A size is written with names, integer literals, parentheses and the checked operators `+`, `-`, `*`, `div` and `mod`, with no call and no conversion. In a pattern a name is resolved at compile time: a name that a binder of the pattern has is that binder, which must belong to an earlier field, and any other name is a **constant**, an integer literal or a top-level `val` of an integer type. So every size that can fail at run time has a length field to point at. In a builder a name is a variable in scope. A size is computed in `int` whatever the types of its names, and is **valid** when every name's value fits `int`, no operation overflows or divides by zero (`div` and `mod` floor, section 4), and the result is neither negative nor above its `max`, which is a constant. An invalid size is `Bad (Length, o)` in a pattern and a fault in a builder.

**Static checks.** A check is **static** when everything it reads is constant by syntax: a size whose names are all constants, a start or an end that reads only constant sizes, an integer term that is a literal. A variable or a parenthesized expression is never constant, whatever it holds. The compiler makes a static check with the run-time arithmetic, and one that fails is a compile error. Every other check runs at run time, even where arithmetic shows that it must fail. The compiler may warn about such a check and may leave out one it can show to pass; neither changes which programs compile or what they compute, only the fuel spent (section 11).

### Bytes and bits

Positions are counted in bits from the first bit of the subject, or of the value being built, and a **byte boundary** is a multiple of eight. Where a field starts, modulo eight, depends only on the integer, `bits` and `pad` fields before it, because a `bytes` field holds whole bytes.

A `bytes` value is a run of whole bytes of its owner: its bit offset and bit length (section 6) are multiples of eight, and it is contiguous, so a copy, a driver or a native kernel can take it as an address and a count. Taking an owner whole, slicing at byte indices, building and cutting a `bytes` field all keep this. A `bits` value has any offset and any length. A `bytes` value converts to `bits` without a copy; bits become bytes only through a build, which copies them and requires whole bytes or explicit padding.

**A `bytes` field needs a `bytes` subject.** A pattern with a `bytes` field over a `bits` subject is a compile error, and the diagnostic names the two ways to write it: match the `bytes` value the bits were cut from, in one pattern, or use `bits(8 * n)`, which is a different layout, with no start check and a `max` in bits, and make bytes of it with a build, which copies. Because Erlang lets a binary start at any bit, the diagnostic also says why SMLMicro differs: a parse depends on the bits alone, and a `bytes` value stays whole bytes, so every consumer takes it as an address and a count with no alignment test at run time. The cost falls on a program that passes `bits` remainders and later wants a byte view: it restructures the pattern or pays for an explicit copy. A pattern with no `bytes` field takes a subject of either type, found by inference; an ambiguous subject needs an annotation, as a numeric overload does (section 4).

**Where a value lies in its owner cannot be observed.** What a match, a parse or a build makes of a `bytes` or `bits` value depends on its type, its bits and their number, and not on its offset in its owner, the bits around it or where the owner is stored. A value can be copied, stored again by a transport or sent in a message (section 12) with no change in what a program computes from it. An independently built bit string has zeros in the unused low bits of its last byte.

### Matching a complete value

In a `case`, a clause is rejected by short input, a failed literal, nonzero padding, an invalid size, a misplaced field, or input left over when the pattern has no remainder field, so `<<>>` matches only the empty subject. The checks are those of `parse`. Every failure rejects the clause, so the order of the checks decides neither which clause is selected nor what it binds, and the compiler may reorder them, as a decision tree over the clauses does [L2]. The order decides only the fuel a rejected clause spends, and so where a quantum ends or a deadline falls (section 11). A failed clause consumes, allocates and binds nothing, and running out of fuel pauses a match without selecting another clause.

### Parsing a prefix

A stream needs a different interface, because "not enough bytes yet" is not "wrong". `parse` checks one layout against the front of a view and continues in one of three arms, building no result object. `Done` binds the fields and `used`, the number of bits consumed, which can be 0: for the empty layout, a layout of zero-width fields or a remainder alone. A loop over `parse` that does not advance is the program's own. `Need k` says that the layout cannot complete with fewer than k more bits. `Bad (reason, offset)` says that no input that extends this one can match, with a reason (`Literal`, `Length`, `Padding` or `Alignment`) and an offset.

**Checks and what each reads.** A **field** is the run of input bits one segment covers. It has up to five checks: **size**, for a sized `bytes`, `bits` or `pad` field, which reads the binders the size names; **start**, for a little-endian integer or a `bytes` field, which passes on a byte boundary and reads the sizes of the `bits` and `pad` fields before it; **end**, for every field but a final unsized one, which passes when the field's end fits `int` and reads every size up to and including its own; **presence**, which passes when the input reaches the field's end; and **content**, which requires a literal to equal its bits and padding to be zero.

**The order rule.** A size, start or end check that is not static has a **due field**: the last, in the layout, of the fields it reads. The parser takes the fields in source order. To take a field it tests presence, giving `Need` if the input is short, then checks content and binds the value. It then makes every check due at that field, in the source order of the fields they belong to, and for one field in the order size, start, end. When no field is left the result is `Done` with the end of the last field, 0 for an empty layout. The first check that fails gives the result, and its offset is **the start of the last field the check reads**: the length field of an invalid size, the width that moves a later field off a byte boundary, the literal or padding field itself. That field has been taken, so the offset lies inside the input.

The order is fixed when the layout is compiled; nothing is sorted or searched at run time, and no check runs before a binder it reads has its value. A bad length is therefore reported before the fields between it and its payload are awaited, and content checks come in field order, so a wrong version is reported ahead of a bad length after it.

**Known extent.** A field is **placed** when its end check has passed. The placed fields are always a run from the start of the layout, and the **known extent** is the end of the last of them. `Need k` reports the known extent, as it stands when the first incomplete field is met, less the length of the input. It is a lower bound, not the length of the shortest frame: it grows when a length field arrives, and a field of known size behind one of unknown size is not counted.

**Remainder.** A final unsized field takes what is left and is always present, so `Done` then consumes the whole input; an unsized `bytes` field takes whole bytes.

**What the result depends on.** The result of `parse` is a function of the input's type, its bits and their number. An input **extends** another when it has the same type and begins with the other's bits, and the result on an input holds for every input that extends it: `Bad` stays the same `Bad`; after `Need k`, no input longer by fewer than k bits gives `Done`; without a final unsized field, `Done` stays the same `Done` with the same bindings, and with one, a longer input gives `Done` with the whole of it.

For a caller: a field is tested only when it is complete. A caller that waits for the bits `Need` names parses again only when the known extent has arrived; one that parses whenever input arrives sees a `Bad` as soon as the field at fault is complete. `Done` can consume nothing, so a program that loops over a stream advances by `used` and needs its own way out for such a layout. `Need k` is a fact about the layout, not a promise that k more bits can be held; a size with a bound states it with `max`. `parse` reads an immutable view and commits nothing, and how much input a transport drops is the caller's decision, stated to the transport (section 13). For several formats, a program dispatches on an unambiguous prefix first, and a later alternative does not win over an earlier one that needs more bytes unless the source states a rule for it. On malformed input the caller resynchronizes under a byte and work budget, and the same untrusted suffix is never rescanned without charge.

### Fragmented input

A pattern matches one contiguous value, so input that arrives in pieces reaches a pattern only after its transport has made it contiguous. In 0.1 that is a copy: the driver's adapter copies what the device produced into a pool block and lends the block (section 13). The ring or spans behind a transport are never visible to a program, so no result depends on where input was split, and the parser itself copies and allocates nothing. Lending storage in several pieces is later work, with the direct lending of section 13.

Four rules bind every transport, however it stores its input.

- **Views stay true.** The input is lent for a scope, and a field bound from it is a view local to that scope (section 5). A transport lends only bytes its driver has finished writing, and while the scope is open it neither writes the lent bytes nor drops or refills them. What the program consumed takes effect when the scope closes (section 13).
- **An input is one run of the stream.** Its bytes follow each other in the stream with none missing. A loss in the driver or a transfer cut short ends the run, and bytes from before a loss are never offered in one input with bytes from after it, so no `parse` sees a frame assembled across a gap. The program is told that a run has ended, by a loss, a cut transfer or the end of the stream, no later than it is offered the bytes that follow. The transport learns of a loss from a value a decision may read, which the loss count of an event ring is not (section 14).
- **An incomplete frame is kept by one side.** Either the program consumes nothing of it and is offered its bytes again with those that follow in the same run, or it copies what it needs into bounded storage of its own. Held bytes never continue past their run, and a loaned view never crosses a `receive` (section 5).
- **Reassembly is bounded on totals.** A transport declares the longest frame it reassembles, B bytes, and holds at most that much. Holding L bytes, after a `parse` that gives `Need k`, it waits only when ⌈k / 8⌉ ≤ B − L, decided before anything is reserved or awaited. The comparison shows that the known extent fits, not the frame, so it is made after every `Need`. A frame that fails it is dropped or resynchronized under the budget of "Parsing a prefix", and every `parse` is charged to the receiving app.

### Two bounds

Whether a field is there and whether its bits can be read are separate questions. **Presence** is counted in bits of the subject. **Storage** is tested where bits are read and where a view is handed over whole, and nowhere else. Each such step resolves the owner in that step, by the one function that maps an owner word, for the executing process, to what that process may read (section 9); the same word in two processes denotes what each was given. The function gives an **extent** of E bits, or nothing: all the bytes of a finished byte object or constant, the logical length of a bit string, the bytes lent while a loan's generation is live, and nothing for a value under construction, null or a word that denotes nothing of this process. The bits of an extent do not change while the process can read them, so a paused match reads the same bits when it resumes. A range of w bits at position p lies inside the extent when p ≤ E and w ≤ E − p.

A **load** reads at least one bit and is tested alone on the bits it reads, never on the view it reads through; a load that fails faults with `Bounds`. A load of bytes also needs an offset that is a multiple of eight and reads whole bytes of the extent, as `GET8` does (section 9). A field of no bits or an empty chunk reads and tests nothing.

A view is **handed whole** by any operation that gives its address to native code, as a native import does (section 13), or encodes all of it, as the walk of `send` and `spawn` does (section 12); an operation added later that does either is covered without being listed. Its offset and length are range-tested, also when the length is zero, and a `bytes` view must be whole bytes. An empty view passes only at a position from 0 to E of an owner that resolves, and native code then gets an address inside the owner's storage or at its end, with a count of zero. A refused view is a `Bounds` fault at an import and, in the walk, the failure section 12 states.

Making a view loads and resolves nothing: a field is cut from its subject by the presence test and one checked addition to the offset, so it reaches nothing its subject does not. That a view lies inside its owner's extent, and that a `bytes` view is whole bytes, are invariants every operation of the language keeps, so in a compiled program the storage test never fails. In an image the compiler did not produce, the three slots of a view can hold any words, and the tests of each load and of each view handed whole are all that safety rests on.

**Extraction.** A field is cut out of the bytes that hold it by shift and mask, so no bit of a neighboring field, or of the owner around the subject, reaches the result. A view is created only if it is used, and nothing is allocated per field.

### Work per step

No step of a match or a build does work that grows with a size taken from data. An integer field is read, compared or written in one step, and a view is made in constant time. Three operations are bulk work: examining a `pad` field, zeroing one, and copying a `bytes` or `bits` operand into a built value. Bulk work runs in chunks counted in bits from the operation's first bit, whose length and charge the cost profile fixes (section 11), so the chunks follow from the length alone, whatever the alignment. A chunk is one unit, and the position reached is kept in a scalar slot by a match and in the construction record by a build (section 6), so a process can be paused or ended between any two chunks and its result does not depend on where. A build's write phase is one straight run of the builder family that admission keeps together, whose first instruction alone names the destination, and its seal publishes only when the position has reached the size taken at its start (section 6). A padding scan ends with the first chunk that holds a nonzero bit, and padding is examined only once all of it has arrived, so a header announcing a large pad costs its sender that input and the receiving app its own fuel. How long other apps wait meanwhile is section 11's.

**A write never reads its destination.** Each byte of the destination is written once and whole, when its last bit is known; the bits of an unfinished byte are part of the write's state. Where a value ends inside a byte, which only `Bits.buildIn` allows, the rest of that byte is zero. No bit of a built value comes from what its storage held before.

### Construction

Every builder names its destination: it occurs only as the argument of a build function. `Bytes.buildIn (r, <<…>>)` builds whole bytes in region `r`, `Bits.buildIn` a value of any length, and `Bytes.buildHeap` an immutable heap value that may escape. `Buffer.buildInto (w, <<…>>)` appends whole bytes to a writer (Writers). Nothing grows automatically.

**Evaluate, check, write.** A build runs in three phases, and nothing is written before the third.

1. **Evaluate.** The destination and then the operands are evaluated once into slots, as a tuple's fields are: terms and sizes in source order, a segment's term before its size. A size is an ordinary `int` expression, so one that cannot be computed raises its own `Overflow` or `DivideByZero` (section 4). An operand is any expression, and its effects are its own. Every operand keeps its slots until the write is complete, and a function whose builder needs more slots than a frame has is refused at compile time, as any such function is (section 9).
2. **Check.** The fields are checked in source order, each for its size, start, end and value, and then the value as a whole, which must end on a byte boundary for every destination but `Bits.buildIn`. The first failure faults: `Overflow` for an integer outside its field or an end beyond `int`, `Bounds` for a size that is negative or above its `max`, a misplaced field, an operand whose length differs from its size, or a value that is not whole bytes.
3. **Write.** The destination is asked once for room for the whole value and answers two questions in order: can it ever hold a value of this length, and has it room now. A region or the heap refuses the first with `ObjectTooLarge`, at the largest object it can hold (section 6), and the second with `RegionLimit` or `HeapLimit`; a writer returns `Err TooLarge` and `Err Full`. A static length that a region or the heap can never hold is a compile error. A paused write keeps offsets, never pointers, and reads each source through its owner again when it resumes.

Failures come in the order operand, check, destination. A writer or a region is asked for room in the third phase and nowhere else. The one exception is a build of static length into the heap, which may take its room from the reservation of its group of allocations (section 6) and can then end the process with `HeapLimit` before an operand or check that would have faulted: a resource fault, which the reference semantics leaves out (section 5), and never a failure turned into a value. A source cannot overlap the destination, because a built value is new and no view of a writer's block exists.

**Faults, not error values.** A builder's own checks fault. Storing a value in a narrower field is a conversion, and one that does not fit faults, as `fromInt` does; `truncate` is the only way to drop high bits (section 4). A program that expects a value out of range tests it first. Only a writer's lack of room is a value, because a full block is how a program learns that a batch is complete.

**Atomic visibility.** A built value exists from the step that completes its write. Before that no owner word denotes it, so nothing reads it, the building process included, and in a writer its bytes lie beyond the count. A block left unpublished by a fault is discarded and sanitized before another app can reuse it. Physical writes are not rolled back after a hardware fault.

**Retention.** A heap view keeps its whole owner alive. The profiler reports retained size beside slice size, and the compiler warns when a small escaping slice would retain a large owner, which the program avoids by copying the field.

### Writers

A **writer** stands for one output block of fixed capacity, acquired by a scoped operation (section 13), and a count of the bytes written to it. The VM keeps the capacity and the count in the writer record, with the count between zero and the capacity, and no program value can set either. A writer exists only inside the callback of the operation that acquired the block, as a `local` value of that callback (section 5).

`Buffer.buildInto` takes a `local writer` and a builder and returns `(unit, Buffer.buildError) result`; `Buffer.buildError` lists the two errors of an append, `TooLarge` and `Full`, and no others (section 4). `Buffer.written` returns the count. Each `Buffer.buildInto` is one **append**: with n the length of the value in bytes, its third phase returns `Err TooLarge` when n exceeds the capacity (it never fits this block), `Err Full` when n exceeds the room left (it does not fit now), and otherwise writes the value behind the bytes already counted, as `send` distinguishes its two errors (section 12).

An append **commits** in one step, the step that completes its write, which sets the count to the end of the value and gives `Ok ()`. An append that returns an error does so in the step that tests the room, and writes nothing. So the counted bytes are always exactly the values of the committed appends, in commit order. An operand of an append can itself append to the same writer; that inner append is complete and counted before the outer one tests the room. A failed append does not poison the writer: a callback can append records until one returns `Err Full` and send the rest.

**What holds for every admitted image.** The safety of a block does not rest on the compiler. Whatever instructions an admitted image executes (section 9), four statements hold.

- **Whose writer.** One function resolves a writer value, for the executing process, to the record of the writer whose scope that process holds open and whose opening number the value holds (section 6), and to nothing for any other word: one whose scope has closed (even when its record or block serves a later scope), the number of a scope that is not a writer's, or a word that never named a writer of this process. A value copied from another process never reaches that process's writer; it reaches only a writer of the executing process that took the same number. Every operation on a writer resolves it in the step that uses it and, when it resolves to nothing, faults having read and written nothing. The closing instruction and the teardown reach the record through the scope's mark (section 13).
- **Where it writes.** The VM writes to a block only behind the count that its record holds, at the position of the append in progress and inside the room that the append's reserve took. The position and the room are in the process's construction record, which holds one construction at a time, and the record holds only the count, which the append's commit sets to the position (section 6). Only the reserve of an append names its writer; the instructions after it name none, and admission admits them only in the run that reserve begins, so every write of an append goes to the writer whose number the construction record keeps, resolved again at each step, or faults. No instruction supplies a position or a count.
- **What is counted.** The count is only ever set to a position up to which every byte has been written, whole, through this record since the block was acquired, and a block is sealed at the count.
- **What it reads.** Every step of a write reads its sources through their views under the two bounds, and a value under construction is not a source.

The third statement keeps an earlier holder's bytes from being sent; the first keeps one process out of another's block.

**The callback's result.** The callback of a scoped operation that provides a writer returns `(unit, 'e) result`, never a length. Its result is global, as every scoped callback's is (section 5), so neither the writer nor a value borrowing from it leaves in the error. `Ok ()` seals the block at the count, which may be zero; an `Err` discards the block and releases everything else the operation took. Both are the work of the scope's closing instruction, which reads one word of the result, the **disposition**, which is the tag of `result` (section 13, "The close of a writer"). A writer callback's result must therefore be a scalar or a flat value (section 6), which it is when the representation of its error `'e` takes at most three slots; an error that is already boxed takes one. A wider error is a compile error, decided on each monomorphic instance, with the diagnostic

> Writer callback error occupies N slots. At most 3 are supported. Wrap it in a single-constructor datatype such as `datatype writerError = WriterError of diagnostic`. Constructing the wrapper allocates a heap object.

A datatype can be too wide although it is one already: `datatype error = Invalid of bytes | Full` is four slots, a tag and a view, and the diagnostic says that the tag is one of them. The limit sees the representation through abstraction, so a callback whose error is an abstract type of another structure, or a type parameter, is accepted or rejected by the representation of the instance: a structure that widens an abstract error type can make an unchanged client fail to compile, and a generic encoder can fail at one specialization. Returning a wrapped error costs one object, which `@noheap` reports. Such errors are rare in transmit code, which mostly passes on an append's error, a protocol reason or a field. The words of the error are the program's own and the closing instruction does not touch them, so one closing instruction serves every error type.

A process that is **paused**, because its fuel ran out or the run returned to its host, keeps its writer and goes on where it stopped. A process that is **ended**, by a fault, by the expiry of a scope it holds or with its app, has abandoned the block, even after its callback returned `Ok ()`: the block is discarded and nothing is sent. A writer has a deadline, and one held past it ends the process with `LoanExpired`, as a loan does (section 13).

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| A `parse` result holds for every input that extends it | The same checks run in the same order on a longer input; the known extent never shrinks; nothing depends on where the input lies in its owner | Ranking the reasons; testing a field before it is complete; a start check counted in the owner | Property tests over generated layouts and inputs; a reference function of the order rule; byte fixtures split at every position |
| No check reads a binder before it has a value | The due field is the last field the check reads, fixed at compile time | Taking the due field from the last name written in a size | The reference function on sizes of several names in every order |
| A `bytes` value is whole bytes of its owner, in one piece, and a view lies inside its owner | Every operation that yields a view keeps both; a `bytes` field needs a `bytes` subject; bits become bytes only by a copy | A Basis function that turns bits into bytes without copying; a `bytes` field accepted over a `bits` subject | Negative compile tests of the subject rule; the same bits parsed at every offset in owners padded with zeros and with ones |
| No load reads outside what the executing process was given, in any admitted image | Each load resolves its owner for that process and tests its own range; a view handed whole is range-tested, empty or not | Testing the view instead of the load; skipping the test of an empty view; resolving an owner without its process | Hand-assembled images with views the compiler never makes, each with its expected fault |
| No bit of a built value comes from what its storage held, and no one reads a value before it is complete | A write never reads its destination; a value has no owner word until its write completes, and in a writer it lies beyond the count | Merging a partial byte with storage; publishing before the last chunk | Builds over storage of zeros and of ones, paused at every step boundary |
| A build that fails before its write phase writes nothing; one that fails inside it publishes nothing and moves no frontier or count | Evaluate, check, write; room is asked for only in the third phase; only the seal publishes (section 6) | Asking for room before the checks; writing before all are checked; publishing before the last chunk | Each fault tested before any write, with an exhausted destination; a loan that ends between two chunks of a build, over storage an earlier object filled |
| A writer's count covers exactly the committed appends, each written whole through its record | The VM owns the count and sets it only in the commit step; the position and room of the append in progress live in the construction record, never in the writer record or a slot | Advancing the count with each chunk; a length stated by the program | An append ended at every step boundary; forbidden samples of the builder instructions |
| A writer value reaches only a record whose scope the executing process holds open | One function resolves it in every step that uses it | Another process's writer; a writer of a closed scope whose block serves a later one | Negative cases with two live scopes and two processes |
| No step does work that grows with data | Bulk work runs in chunks, each one unit | Examining padding in one step | Counting tests of chunks and fuel; single-step mode |

## Interfaces

- **Language (section 4).** The `Bytes`, `Bits` and `Buffer` structures; `Buffer.buildError` as one operation's error datatype; the faults `Bounds`, `Overflow`, `DivideByZero`, `ObjectTooLarge`, `RegionLimit`, `HeapLimit` and `LoanExpired`; `fromInt` and `truncate`.
- **Regions and locality (section 5).** Views of lent input are local to their scope; a writer is a `local` capability; a scoped callback's result is global; a builder reaches a region only through a build function; a resource fault may come earlier than the evaluator's result.
- **Values (section 6).** A view is an owner, a bit offset and a bit length in three slots; the largest heap byte string and region object; the tags of `result`.
- **Virtual machine (section 9).** The owner function and the per-load rule of `GET8`; the frame limit that bounds a builder's operands.
- **Scheduler (section 11).** The length and charge of a chunk, its floor measured at the worst alignment; a chunk is one unit.
- **Messaging (section 12).** `bytes` is sendable and `bits` is not; the walk of `send` and `spawn` hands each view whole.
- **Host I/O (section 13).** Lent input and the four rules of a transport; writer scopes, the closing instruction and what a discard releases; a native import receives only the address and count of a view that passed the range test.

Precise facts that several parties must agree on live in specifications, never here:

| Fact | Specification |
|---|---|
| Wire vectors of the telemetry frame and its split points | `spec/bytes` (byte fixtures) |
| Opcodes, operand forms and costs of the matching and builder instructions, including the chunk rows | `spec/isa` |
| The representation of views and of `result`, and when a result is flat or boxed | `spec/layout` |
| Where views, writers and callback results may flow | `spec/locality` |
| The legal segment pairs and the verdict on each other form, the static verdicts, and the vectors of competing errors, views and builds | None yet |

## Failure handling

A pattern fails by value: a rejected clause, `Need` or `Bad`. It faults only when a load fails its storage test, which a compiled program never causes. A build fails by the fault of an operand, by the fault of its first failed check, or at its destination, and only a writer without room answers with a value, leaving the writer as it was.

A process ended during a build leaves no value and no counted bytes. One ended after an append committed but before its scope's closing instruction committed still abandons the block; once the closing instruction has committed, a sealed block stays sealed. A disposition other than 0 or 1, possible only in a hand-built image, makes the closing instruction fault with `Bounds` before any effect, and the teardown discards the block (section 13).

A transport loss ends the run, the program learns of it no later than the bytes that follow, and it resynchronizes. A frame whose known extent exceeds the transport's bound is dropped or resynchronized, not awaited.

## Security

Frames from devices and peers are untrusted. The parser reads only bytes it was lent, allocates nothing, does bounded work per step and reports `Bad` that later bytes cannot undo; `Need` is no promise of storage, so a peer cannot make a transport hold more than its declared bound, and no frame is assembled across a loss. Admission does not make a view trustworthy: the tests of each load and of each view handed whole, against the extent the owner function gives the executing process, keep an image the compiler did not produce from reading another process's bytes, uninitialized bytes or bytes beyond its own, and native code never gets an address the owner does not have. The four statements for writers keep a process out of another's block and a resumed write inside its own reservation, and because the count follows the write position and a write never reads its destination, no earlier holder's bytes are sent. A failed or abandoned operation sends nothing, and an unpublished block is sanitized before another app reuses it.

## Verification

The evaluator gains bit syntax first and is the oracle: every compiled parser and builder is compared with it. An independent reference function of the order rule runs on generated layouts and inputs, and property tests check the three finality properties. The fixtures of `spec/bytes` hold the telemetry frame's vectors and are checked split at every byte and, under the layout written for a `bits` subject, at every bit. Every static check and refused form has a negative compile test with its diagnostic: among them a byte-string literal as a term, a `bytes` field over a `bits` subject, and a writer callback whose error is three slots (accepted), four slots (refused) and wrapped (accepted). Hand-assembled images exercise the views and writer values the compiler never makes. Builds run over storage that held zeros and storage that held ones, uncut and paused at every step boundary, and an append is ended at every step boundary on both sides of its commit and of the closing instruction. Each stated cost has a counting test, and each test is paired with a seeded fault it must catch.

## Costs

| Operation | Work | Allocation |
|---|---|---|
| `parse` of a complete frame | One comparison of the input length with the known extent each time the extent grows; at most one read of each integer field, each with one resolution of the subject; one check for each size, start and end that is not static; no read of a payload that is only borrowed | None |
| `parse` of a prefix | The same up to the first incomplete field, then one `Need` | None |
| A caller that waits for `Need` | One `parse` each time the known extent has arrived | None |
| A bulk operation | Its length in chunks, rounded up, and one chunk for zero bits; a failing padding scan stops at the first chunk with a nonzero bit | None |
| A build into a writer | Each operand evaluated once; each payload byte copied once, into the block | None |
| A build into a region or the heap | The same | One reservation of the exact size |

The least possible is one read per field that has a value and one copy per byte, and the design meets it. Resolving the owner at each load is the least that holds for every admitted image, because any instruction can write a view's three slots. The counting tests state upper bounds.

## Alternatives considered

Gate G9 makes the decisions below, before M7. Adjacent gates decide the edges: G1 the per-load rule of `GET8` that every binary load shares ([section 9](09-virtual-machine.md), "Bring-up instruction slice"); G3 the scoped call and its closing instruction ([record](../gates/g3-memory-abi-calls.md)); G5 the writer as a `local` capability and the global result of a callback ([section 5](05-regions-and-locality.md)); G4, G6 and G7b the parts under "Risks and open questions". The owner has decided that a builder's operands may be any expression, that a size uses `+`, `-`, `*`, `div` and `mod` on `int` with no call and no conversion, that a builder reaches a region only through a build function, that a literal term is an integer literal, that a layout may consume nothing, that a `bytes` field needs a `bytes` subject, and that a writer callback's error takes at most three slots (section 20, Decisions recorded).

**Parsing**

- *A check is made when the fields it reads are complete.* Rejected: checking each segment when the cursor reaches it, which asks for the temperature on the reference case; ranking the reasons, which needs every check made first and breaks the finality of `Bad`; strict source order ahead of reading, which delays some size checks for nothing; all sizes due at a field before all starts and ends, which needs two passes and reports a far field before a near one.
- *The due field is the last field among those the check reads,* not the last name written, which for `b + a` runs before `b` has a value.
- *Start and end are two checks,* because they read different fields; one place check would have two answers for a field that both starts off a boundary and ends beyond `int`.
- *The start check reads only `bits` and `pad` sizes.* Reading every earlier size puts an unfailing check into every byte-oriented layout and lets a layout that can never match compile.
- *A field is tested only when complete.* Testing partial fields makes the bit the unit of every check and offset, for an error at most one field earlier.
- *`Need` reports the known extent,* not the deficit to the end of the current field or to the next byte boundary. It is defined by the wire format, not by how the pattern is cut into segments; it is what a transport can wait for and needs the fewest parses; and which prefixes give `Bad` is the same under all three.
- *Every offset is the start of the last field the failed check reads.* `Alignment` at the misplaced field could lie beyond the input and would name the victim where `Length` names the cause.
- *Static means constant by syntax.* Rejected: whatever the compiler can decide, which ties the set of compiling programs to the optimizer; whatever elementary arithmetic shows, which needs a definition of that arithmetic; parenthesized literal expressions as constants. The cost: a layout that can never match compiles when its check is not static.
- *A literal term is an integer literal.* Rejected for 0.1: a byte-string literal as a term of a `bytes(n)` field, matched in a pattern and written in a builder, which no example or corpus program uses and which can be added later; a parenthesized `bytes` expression is already a builder term.
- *A layout may consume nothing.* Rejected: a compile error for a `parse` whose layout can match zero bits, which refuses the empty layout, layouts of zero-width fields and a remainder alone, rare and harmless outside a loop, and needs a definition of "can match zero bits" over size expressions.
- *No float format.* A float field is written `u32` or `u64`, with `le` where the wire is little-endian, and its value converted by `F32.fromBits` or `Real.fromBits` (section 4); a builder takes `toBits` of the float. The conversion only changes the type of the same slots and compiles to no instruction, so the field costs exactly what an integer field costs. Rejected: `f32` and `f64` formats, as Erlang's `/float`, which would repeat every check of an integer field of the same width (width, byte order, byte boundary for `le`) and add rows to the layout rules for no capability. A segment whose format is `f32`, `f64`, `real` or `float` is a compile error, and the diagnostic names the integer field of that width and the conversion; a negative test holds it. Erlang programmers lose the one-segment spelling.
- *Sizes in checked `int`, naming only earlier binders and constants, a binder shadowing a constant.* Modular arithmetic could not reject underflow; an enclosing variable would give an error no field to point at; without shadowing, moving a field behind its size would silently change the size.

**Bits and bytes**

- *Boundaries counted in the subject, `bytes` as whole bytes of the owner, a `bytes` field only over a `bytes` subject.* It is the only option under which a parse depends on the bits alone, and it removes a run-time check instead of adding a rule to every operation that moves a value. Rejected: boundaries in the owner, under which the same bits parse differently at different offsets; `bytes` starting at any bit, which gives every consumer of bytes a shifting path; a run-time test of a `bits` subject against its owner, which makes an offset part of a value's meaning; a fault there, which lets malformed input end the process. The cost: bytes from a `bits` value come by a copying build.

**Reading and writing storage**

- *Storage is tested at each load, not where a view is made.* In a foreign image any instruction fills a view's slots, so only the load is a place every access passes. A load that fails whenever its whole view overruns its owner would give a byte two answers, one here and another under `GET8`.
- *A view handed whole is range-tested, empty or not, and such operations are defined by what they do.* The test of one load says nothing of an empty view; a list of operations left out `spawn`; fields of no bits and empty chunks read nothing and need no test.
- *A write never reads its destination.* Merging a partial byte with storage keeps an earlier holder's bits.
- *Chunks are counted in bits of the value,* so their number follows from the length whatever the alignment.

**Building**

- *Evaluate, check, write.* Every size is evaluated before any is checked, so a build has one answer whichever operand fails, and nothing is written before the checks pass.
- *Faults, not error values.* A result from every build function would have to be matched at every fixed layout; check failures as values from `Buffer.buildInto` only would make one builder fail two ways by destination.
- *Every destination answers "ever" before "now".* `RegionLimit` for a value no region can hold would tell a program that a ceiling is too low.
- *Room is asked for in the third phase; only a static heap build takes it early.* A reservation boundary after the checks would cost a reservation per static build, for a difference no program can branch on.
- *Operands keep their slots until the write, bounded by the frame limit;* no staging mechanism.

**Writers**

- *`Buffer.buildInto` returns `Ok ()` and `Buffer.written` reads the one count.* Returning a count per append makes the `Tx.send` callback convert its result at every use and gives a program two numbers called "written".
- *An error datatype per operation,* not one type for all resource operations, which forces matches on cases an append never returns.
- *A writer is the only destination of an append, and there is no second streaming interface.* A program-owned buffer would need its own count and overlap rule; a stream is a sequence of appends.
- *An append commits in one step, and a failed append does not poison the writer.* Poisoning protects a program that drops an error and forbids filling a block until a record does not fit.
- *A writer callback's error takes at most three slots, and a wider one is wrapped by the program.* The closing instruction stays independent of the error, and the fix is one declaration. Rejected for 0.1: a second form of the closing instruction for a boxed result, the extension if protocol libraries turn out to need wrappers often (`records:reviews/2026-12-16-gpt-6.3-astra-consult-writer-error.md@4a4b2b4`).
- *The closing instruction reads one word, the tag, for every error type.* Rejected: a row per error type, against the rule that an import's counts come from one table; a second form reading a boxed tag, which can come later; a compiler wrapper around the callback, which hides an allocation; one fixed callback type, which cannot say why it stopped; sealing whatever the callback returns, which sends earlier appends while the caller is told of an error.

**Transports**

- *One contiguous view per input, made by copying.* A cursor over two spans makes a `bytes` field something other than an address and a count.
- *One run per input,* because no bit of an input shows a frame assembled across a loss.
- *The reassembly bound compared on totals, after every `Need`.* Comparing the increment accepts a frame that never fits; comparing once misses an extent that grows.

## Risks and open questions

- **The cost floor of a chunk.** Each charge of a chunk must cover its worst path at its worst alignment on the board; if a path exceeds the floor, the profile shortens the chunk or raises its charge (`padding_work_cost_rows`).
- **The fixture lags the rule for `Need`.** `spec/bytes` reads `Need` as the deficit to the end of the current field (its Finding 3), where this section counts to the known extent (`telemetry_need_per_extent`).
- **Parts other gates decide.** Section 6 settles the largest byte and bit string of each location, the owner lookup's extent for real objects, a build's destination beyond the frontier until its write completes, the position and room of an append in progress in the construction record, and the writer record as a built-in shape that only its scope's opening instruction writes; the writer record's fields, its capacity and committed count, are M7.5's (`writer_record_any_image_invariant`). G7b: what a transport owes, including which side makes the reassembly comparison, where the copy is charged, how a program is told that a run has ended, what becomes of the bytes held from it and the resynchronization budget (`transport_view_lifetime_across_commit`, `transport_reassembly_bound_for_need`); the row of `Tx.send`, its outcome, and a discard as the release from the reserved state (`writer_close_and_discard_in_tx_send`). G3: that result words beyond those a closing instruction reads stay as results of the call (`callback_result_words_outside_outcome`). G5: the negative cases of a writer leaving through a callback's error (`writer_escape_through_callback_error`) and the marking of a capability parameter against the inferred summary of a direct call (`capability_parameter_mark_and_direct_calls`). G6: the walk of `send` and `spawn` range-tests each view, empty views included (`send_walk_tests_view_as_range`). The import stubs: the address an empty view gives native code (`import_stub_empty_view_address`). Section 4: the remainder of the signed minimum by −1 for every expression (`remainder_of_minimum_by_minus_one_unstated`).
