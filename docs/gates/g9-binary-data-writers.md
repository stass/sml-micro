# G9 · Binary evaluation order and the writer interface

This note settles gate G9 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M7. It fixes the order in which a parser checks its input and what it reports, the steps of a build and how each can fail, and the interface of a writer, so that M7 can be built and its wire vectors written from [design](../design.md) sections 7 and 13 alone. The rules are stated in the design; this note explains them, gives the reasons and the alternatives that were rejected, and lists the vectors and tests M7 takes from them.

## Questions

Design section 20 and the tracker item `g9_binary_data_writers` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository.

| Question | Source | Answered in |
|---|---|---|
| When are the inputs of a size expression available? | N42 (`records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, section N42); section 3.2 item 1 of `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88` | [The order rule](#the-order-rule) |
| Which of several competing errors is reported, and at which bit position? | The same two | [What Bad reports](#what-bad-reports) |
| What does `Need` report for a prefix that ends inside a field? | Finding 3 of `spec/bytes/README.md`; the tracker item | [Known extent](#known-extent) |
| What are the free variables of a builder, and which conversions may its terms use? | N42 | [Names and types](#names-and-types) |
| What are the result types of `Buffer.buildInto` and of a writer callback? | E4 (round 3, section E4); N24 (round 2, section N24) | [Result types](#result-types) |
| What does a failed append leave behind? | E4 | [A failed append](#a-failed-append) |
| Which failures of a builder are faults and which are error values? | Needed to answer the precedence question for builders | [Faults, not error values](#faults-not-error-values) |

The reference vector fixes one answer in advance. For the telemetry layout of design section 7, the four bytes `A7 35 02 01` give `Bad (Length, 16)`. The length field says 513 and the payload allows 512. A parser that checks each segment when its cursor reaches it would instead ask for the two bytes of the temperature, which lies between the length and the payload.

## What the questions rest on

The design the reviews read gave the syntax, three parse outcomes, four `Bad` reasons, five wire vectors and the builder functions. N42 found no general statement of when a size is checked, which error wins, or what offset a `Length` error carries. E4 found two result types for one value: `Buffer.buildInto` returned `Ok written`, a writer callback returned `Ok ()` and never a length, and the example `Tx.send (tx, done, fn w => Buffer.buildInto (w, <<…>>))` returned one as the other. The same text named `Builder.append` as a separate streaming interface, and the Basis list of design section 4 has no `Builder` structure.

The byte fixture `spec/bytes/telemetry.txt` holds the five vectors and the line `boundaries 8 11 16 32 48 72`, which reads `Need` as the deficit to the end of the field a prefix ends in. No compiler or runtime code implements bit syntax; M7 writes the first.

## The construction

Three constructions answer the questions, one for each of parsing, building and writers.

**Parsing: every check waits for the fields it reads, and for nothing else.** A layout is a list of fields. Each field has at most four checks, and each check reads a known set of fields. The parser takes the fields in source order and makes each check as soon as the fields it reads have been taken. The first check that fails is the result. Nothing ranks the reasons against each other. The length check of the reference vector reads only the length field, so it is made when that field is complete, two fields before the payload it sizes.

**Building: evaluate, check, write.** A build evaluates its operands, then checks every field, then asks the destination for room and writes. Nothing is reserved or written before the third step. A failed check is a fault. A destination without room is the only failure that the build itself reports, and only a writer reports it as a value.

**Writers: the VM owns the count.** A writer is a block of fixed capacity and a count of bytes that only a completed append advances. The bytes counted are always exactly the appends that returned `Ok ()`. Sealing reads the count; the program never states a length.

## Parsing

### Checks and what each reads

A **field** is the run of input bits that one segment of the pattern covers. Its start is the sum of the widths of the fields before it.

| Check | Passes when | Reads |
|---|---|---|
| Size | The size is valid: the value of every name fits `int`, no operation fails, the result is not negative and not above its `max` | The fields its size names |
| Place | The field starts on a byte boundary, if it is a little-endian integer or `bytes`. Its end, counted in bits, fits `int`. | The fields named by the sizes of this field and of every field before it |
| Presence | The input reaches the end of the field | The field itself |
| Content | A literal equals its bits. Padding is zero. A final unsized `bytes` holds whole bytes. | The field itself |

Most fields have fewer than four. A fixed-width binder such as `t:i16le` has a presence check and, unless its start is known at compile time, a place check. A check that reads no field is made at compile time and its failure is a compile error: a constant size above its `max`, a little-endian integer at a start that is known to be off a byte boundary.

### The order rule

The parser takes the fields in source order.

1. Before the first field, and after each field it takes, the parser makes every size check and place check that reads only fields already taken and has not been made yet. It goes through the later fields in source order, and for one field makes the size check before the place check.
2. It turns to the next field. If the input does not reach the end of that field, the result is `Need`.
3. Otherwise it checks the content of the field and takes it: a binder gets its value.
4. When no field is left, the result is `Done` with the end of the last field.

The first check that fails gives the result.

To apply the rule to any layout, list the checks of each field, write beside each the last field it reads, and sort by that field, then by the field the check belongs to, then by the order size, place, presence, content. The parser makes the checks in that order and stops at the first that does not pass.

For the telemetry layout the list is short. The size of `body` reads `n`, the fourth field. Every place check is decided at compile time except the end of `body`, which reads `n` too.

| After field | Checks made | On `A7 35 02 01` |
|---|---|---|
| (none) | None at run time | |
| 1, magic | Presence and content of the magic | Pass |
| 2, version | Presence and content of the version | Pass |
| 3, flags | Presence of the flags | Pass |
| 4, length | Presence of the length; then size and place of `body` | `n` is 513, above 512: `Bad (Length, 16)` |
| 5, temperature | Presence of the temperature | Not reached |
| 6, body | Presence of the body | Not reached |

### Known extent

A field is **placed** when its place check has passed. The **known extent** is the end of the last field in the unbroken run of placed fields from the start of the layout. It is the shortest frame that the fields taken so far allow. `Need k` reports the known extent less the length of the input.

For the telemetry layout the known extent is 48 bits until the length field is taken and 48 + 8n bits afterward. An 8-bit prefix therefore gets `Need 40`, and a 32-bit prefix of a frame with a 3-byte payload gets `Need 40` as well: the need grows when the length arrives.

A final unsized field takes what is left of the input. It is always present, it adds nothing to the known extent, and `Done` then consumes the whole input.

### What Bad reports

`Bad (reason, offset)` names the field at fault by the bit offset of its start.

| Failed check | Reason | Offset |
|---|---|---|
| Size | `Length` | The start of the last field the size names: the field whose completion made the error certain |
| Place, start off a byte boundary | `Alignment` | The start of the misplaced field, which is the offending position itself |
| Place, end does not fit `int` | `Length` | The start of the last field the check reads |
| Content, literal | `Literal` | The start of the literal's field |
| Content, padding | `Padding` | The start of the padding field |
| Content, a final `bytes` that does not hold whole bytes | `Alignment` | The start of that field |

Precedence among competing errors is the order rule and nothing more. Three consequences cover the cases the reviews asked about.

- An error in an earlier field wins over an error in a later field. `A7 55 02 01` has a wrong version and an oversized length, and the result is `Bad (Literal, 8)`.
- An error that depends on one field is found when that field is complete, wherever the field it constrains lies. That is the reference vector.
- Two checks can fall due at the same field only if both are size or place checks of later fields. Size checks due at one field all report `Length` at the start of that field, so their mutual order cannot be seen. A size check and a place check differ in what they report, and the rule orders them by field and then size before place. [Layout S](#layout-s-size-before-place) shows both.

### Sizes

A size is written with names, integer literals, parentheses and checked arithmetic. In a pattern a name is an earlier binder of the same pattern or a constant. A name of any integer type stands for its value, and the size is computed in `int` whatever the types of the names. `n - 4` with `n : u16` equal to 2 is therefore −2 and invalid, where `u16` arithmetic would wrap to 65534.

Three decisions sit in that paragraph.

- **One arithmetic for every size.** The design requires underflow and overflow of a size to be rejected, and unsigned arithmetic in the language is modular (design section 4). Sizes therefore cannot use the arithmetic of their binders' types. Computing in checked `int` gives one rule, and it lets `bytes(n)` take a `u16` binder in the pattern and an `int` variable in the builder of the telemetry example without a conversion.
- **A binder that does not fit `int` makes the size invalid.** A `u32` length of 2³¹ or more describes no view the runtime can hold.
- **A pattern size names only binders of its own pattern and constants.** The reason is that every size error at run time then has a length field to point at; a size over an enclosing variable would need an offset of its own kind. A program that needs such a size slices the input first.

No limit of the app applies to a pattern size. A parsed field is a view of input that already exists, so its size is bounded by its `max`, by `int` and by the input, and the last of these gives `Need`, never `Bad`. A builder's limit is the room in its destination.

### Properties

For a layout with no final unsized field, the order rule gives three properties, and the tests check each.

- **`Bad` is final.** If a prefix gives `Bad (r, o)`, every longer input gives the same `Bad (r, o)`. The parser makes the same checks in the same order on the longer input and stops at the same one.
- **`Done` is final**, with the same bindings and the same bits consumed.
- **`Need` is a lower bound.** After `Need k`, no input longer by fewer than k bits gives `Done`. The known extent never shrinks as fields are taken, and `Done` requires the input to reach it.

A `Bad` is also as early as fields allow: it is reported on the shortest prefix that holds every field the failed check reads.

The result depends only on the bits of the input and their number. An input held by a transport as two spans gives the result of the same bits held as one.

In a `case` the same checks apply and a pattern with no final unsized field also requires that no input is left. Every failure rejects the clause, so the order cannot be observed there, and a compiler may make the checks of a `case` in any order that makes the same ones.

### Decisions and reasons

**A check is made when the fields it reads are complete.** Rejected alternatives:

- *Check each segment when the cursor reaches it.* This is the plain sequential lowering. It gives `Need 16` on the reference vector, and on a layout with a variable field between a length and the field it sizes it waits for that whole field before rejecting a length that was already known to be invalid.
- *Rank the reasons*, for example `Length` over `Literal`. A ranking needs every check evaluated before any result, says nothing about two errors of one reason, and makes the result on a prefix change as later fields arrive, which breaks the finality of `Bad`.
- *Settle the layout strictly in source order, ahead of reading.* This agrees with the rule whenever sizes name binders in the order of the fields they size. In `<<a:u8, x:bytes(a), b:u8, z:bytes(b), y:bytes(a max 4)>>` it delays the check of `a` against 4 until `b` has arrived. The rule chosen has no such exception and costs the same.

**A field is tested only when it is complete.** Four bits `0101` cannot become `A7`, yet the result is `Need 44` and the literal fails when its byte is whole. Testing partial fields would make the bit the unit of every check and offset, for an error that arrives at most one field earlier.

**`Need` reports the known extent.** `spec/bytes/README.md` (Finding 3) lists three readings: to the end of the field the prefix ends in, to the next byte boundary, and to the known extent. The reasons for the third:

- *It is defined by the wire format, not by how the pattern is cut into segments.* `<<x:u16be>>` and `<<hi:u8, lo:u8>>` describe the same two bytes. On empty input the reading per field gives `Need 16` for the first and `Need 8` for the second. The known extent gives 16 for both.
- *It is the work a caller needs.* `parse` commits nothing and starts from bit 0 each time. A caller that waits for the bits `Need` names parses a telemetry frame twice after its first attempt, at 48 bits and at the end of the body. Under the reading per field it parses six times, once per field, and rereads every earlier field each time. Under the reading per byte it parses once per byte.
- *It is a quantity a transport can wait for.* The reading per field gives `Need 3` after the magic byte. A transport delivers bytes, so the caller would round up and wait for the next byte in any case.
- *It is what the sentence the fixture quotes describes.* "`Need` gives the deficit in bits to the next boundary the parser can know about; it can grow once a length field arrives" has a meaning only if the boundary is the furthest one known: per field, nothing grows when a length arrives.
- *It costs no error latency.* Which prefixes give `Bad` is the same under all three readings. A caller that wants an error at the earliest field parses whenever input arrives. `Need` is a lower bound for `Done`, not an instruction to wait.

The sentence "a fixed field reports a deficit to its end before its literal is tested", which the fixture read as support for the reading per field, orders presence before content inside one field. That order stands.

The reading per byte is also undefined for the inputs `parse` accepts: its input is a view with a bit offset and a bit length.

**`Length` is reported at the length field.** The reference vector fixes 16, the start of `n`, and not 48, the start of the payload. The general rule keeps that meaning: the start of the last field the size names. The start of the sized field is not always known when the size fails, and the length field is where the bad value is.

**`Alignment` is reported at the misplaced field**, because its start is the position that is off a byte boundary. `Literal` and `Padding` report the start of their own field; an offset to the first wrong bit would be the only offset finer than a field.

## Building

### Names and types

A builder binds nothing. Every name in a term or a size is a variable of the enclosing scope, resolved as in any expression. The free variables of a builder are the free variables of its terms and sizes. This is the reading under which the telemetry builder of design section 7 is well formed: `n` comes from the enclosing `let` and appears in a term and in a size.

The term of an integer field has the type the same field binds in a pattern: the smallest of 8, 16, 32 and 64 bits that contains the width, with the field's signedness. `flags:u5` takes a `u8`, `x:i13` an `i16`, `(U16.fromInt n):u16be` a `u16`. The example already follows this: it converts `n` with `U16.fromInt` where an implicit conversion would have let it write `n:u16be`. The reason is the language's rule against implicit mixed-width arithmetic, and it gives a round trip: a builder takes the values a pattern of the same text binds.

No conversion is special to a builder. A term is an expression, and it uses the conversions of design section 4 with their own behavior: `fromInt` faults, `toU16` returns an option, `truncate` drops high bits. A size is not a term: it is computed in `int` as for a pattern, and its names may have any integer type.

A builder occurs only as the argument of a build function. "Every builder names its destination" (design section 7) leaves no place for a builder that is a value on its own.

### Evaluate, check, write

1. **Evaluate.** Terms and sizes are evaluated once, in source order, into slots, as the fields of a tuple are. A fault here is the fault of the operand expression.
2. **Check.** Fields are checked in source order, each for its size, its place and its value. The first check that fails is a fault. A check the compiler can decide is a compile error.
3. **Write.** The destination is asked once for room for the whole value. Then the value is written.

| Check | Passes when | Fault |
|---|---|---|
| Size | The size is valid. The size of a `bytes` or `bits` field equals the length of its value. | The fault that the arithmetic, or the conversion of a name's value to `int`, raises (design section 4). `Bounds` for a negative size, a size above its `max` and a size that differs from the length. |
| Place | The field starts on a byte boundary, if it is a little-endian integer or `bytes`. Its end, counted in bits, fits `int`. The last field ends on a byte boundary, for every destination except `Bits.buildIn`. | `Bounds`. For an end that does not fit, `Overflow`. |
| Value | An integer lies in the range of its field, signed bounds included | `Overflow` |

| Destination | Without room |
|---|---|
| `Bytes.buildIn`, `Bits.buildIn` | Fault `RegionLimit` (design section 5) |
| `Bytes.buildHeap` | Fault `ObjectTooLarge` or `HeapLimit` (design section 6) |
| `Buffer.buildInto` | `Err TooLarge` or `Err Full`; the writer is unchanged |

Precedence follows from the steps: an operand fault, then the first failed check in source order, then the destination. A build that would fault never reports a full destination, because `Err Full` has to mean that a valid value did not fit.

An inactive owner and an overlap between input and output are not builder failures, because neither can arise. Every read through a loan descriptor checks its generation already (design section 6). A value built in a region or the heap is a new object, and no operation yields a view of a writer's block, so a source never overlaps a destination.

### Faults, not error values

A builder's own checks fault. Only the room in a writer is an error value.

The reason is design section 4. An expected failure is a value and everything else is a fault. Storing a value in a narrower field is a conversion, and the language's faulting conversion is `fromInt`; a value outside its field is the same failure. A size that disagrees with the length of its value, or a byte field placed off a byte boundary, is a wrong program. A full block is expected: it is how a program learns that a batch is complete.

Rejected alternatives:

- *Every build function returns a result.* Then `Bytes.buildIn (r, <<1:u8, x:u16be>>)`, which cannot fail a check, must be matched on at every use, and a fixed layout is the common case.
- *`Buffer.buildInto` returns its check failures as values and the other build functions fault.* The same builder would then fail in two ways, depending on its destination.

The cost of the choice is that a value which reaches a builder unchecked ends the process. That is the cost of any unchecked conversion in the language, and the telemetry example shows the style: test first, then build.

All builder faults use existing fault kinds. `Bounds` covers a field that does not fit the place its layout gives it.

## Writers

### Result types

```sml
(* val Buffer.buildInto : local writer * <<…>> -> (unit, error) result
   val Buffer.written   : local writer -> int *)
```

`error` stands for the type of the resource errors of design section 4 (`Busy`, `Timeout`, `TooLarge`, `Full`, `Closed`, `Stale`), which the design does not name. The callback of a scoped operation that provides a writer has the result type `(unit, 'e) result`.

- `Buffer.buildInto` returns `Ok ()`, `Err TooLarge` when the value is longer than the capacity of the block, and `Err Full` when it is longer than the room left. The two errors mean what they mean for `send` (design section 12): never, and not at this moment. A program that fills blocks with records needs the difference, because retrying a record after `Err Full` in a new block succeeds and after `Err TooLarge` never does.
- `Buffer.written w` returns the count of the writer. It is the only way the program learns a length, and it reads the one copy of that fact.
- The callback returns `Ok ()` to seal the block at the count and an `Err` to discard it. The provider looks only at which of the two it is. The error type is the callback's own, as the result type of an `Rx.take` callback is (design section 19).

Under these types both examples of the design are well typed as written.

| Example | Typing |
|---|---|
| `emit` (section 7) | `Err TooLarge : (unit, error) result` and `Buffer.buildInto (dst, <<…>>) : (unit, error) result`, so the `if` has one type |
| `Tx.send (tx, done, fn w => Buffer.buildInto (w, <<…>>))` (section 13) | The `fn` has type `local writer -> (unit, error) result`, an instance of `local writer -> (unit, 'e) result` |

The destination of `Buffer.buildInto` is a writer and nothing else. A program-owned mutable buffer as a destination would need a count of its own and a rule against overlap, and no example needs it.

There is no `Builder.append`. An append is one `Buffer.buildInto` on a writer, a stream is a sequence of them, and partial progress is the count. A second streaming interface would have no consumer that the first does not serve.

### A failed append

The count advances once for each append, in one step, when the copy of that append is complete. Hence the invariant: **the bytes counted are, at every moment, exactly the values of the appends that returned `Ok ()`, in order.**

| Event | Count and counted bytes | Block |
|---|---|---|
| An append returns `Err TooLarge` or `Err Full` | Unchanged. The room is tested before any byte is written. | Still with the writer |
| An append faults in its checks | Unchanged | Discarded when the process ends |
| The process is ended during the copy, by a fault, an expired deadline or a stop | Unchanged; bytes beyond the count may have been written | Discarded, and sanitized before another app can use it (design section 7) |
| The callback returns `Ok ()` | | Sealed at the count |
| The callback returns an `Err` | | Discarded |

The case the third review asked about: a first append succeeds, a second returns an error, and the callback ignores it and returns `Ok ()`. The block is sealed with the first append and nothing else. This is not a wrong result reported as right. Every byte sent was written by an append that succeeded, and the program was told which append did not.

Rejected alternative: *a failed append poisons the writer*, so that later appends fail and the scope discards the block whatever the callback returns. It protects a program that drops an error. It also forbids the one use a sequence of appends has, which is to add records until one does not fit and send the rest; that program would have to compute each record's size by hand before appending, repeating the layout the builder already states.

### The two ideas

**`unit_result_and_written`: confirmed.** Claim: `Buffer.buildInto` returns unit on success for every destination and `Buffer.written` reads the count; the telemetry builder and the `Tx.send` example typecheck unchanged. Evidence: the typing table above. Both examples are well typed as the design prints them. The count has one copy, in the writer record.

**`count_result_discarded`: refuted.** Claim: `Buffer.buildInto` keeps its count result and a writer callback discards it explicitly; the same two examples settle which reads better. Evidence: with `Buffer.buildInto : local writer * <<…>> -> (int, error) result`, `emit` is well typed as written, and the `Tx.send` example is not: its `fn` has type `local writer -> (int, error) result` where the callback needs `(unit, 'e) result`. It has to become `fn w => Result.map (fn _ => ()) (Buffer.buildInto (w, <<…>>))` at every send. The returned count would also be the length of one append, while the sealed length is the total of all of them, so a program with two appends would hold two numbers called "written" that differ.

## Concurrency and failure

Parsing reads an immutable view and commits nothing. A parse that runs out of fuel is paused and resumed with its cursor in scalar slots; its result does not depend on where it was paused.

A build can be paused during its write. The value under construction is not visible until the write is complete: in a region or the heap it is one pointer-free object that only the builder holds (design section 6), and in a writer it lies beyond the count. No other process can reach either. A process that ends during a build leaves no value and no counted bytes behind.

A writer has a deadline, like a loan (design section 13). Expiry ends the process at a step boundary, which may fall inside an append; the count is then where the last completed append left it, and the block is discarded.

## Costs

| Operation | Cost |
|---|---|
| `parse` of a complete frame | One comparison of the input length with the known extent for each time the extent grows (two for a telemetry frame); one read of each field; one size check for each sized field; no allocation |
| `parse` of a prefix | The same up to the first incomplete field, then one `Need` |
| A caller that waits for `Need` | One `parse` each time the known extent has arrived: two for a telemetry frame after the first attempt |
| A build into a writer | Each operand evaluated once; each payload byte copied once, into the block; no allocation |
| A build into a region or the heap | The same, with one reservation of the exact size |

The least possible is one read per field and one copy per byte, and the design meets it. The counting tests are in [Tests M7 derives](#tests-m7-derives).

## Worked vectors

Bytes are hexadecimal. Bits are numbered from the first bit of the input.

### Telemetry frame

`<<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le, body:bytes(n max 512)>>`. The fields are the magic at bits 0 to 8, the version 8 to 11, the flags 11 to 16, the length 16 to 32, the temperature 32 to 48 and the body from 48.

| Input | `parse` result | Shows |
|---|---|---|
| `A7 35 00 03 FE FF 10 20 30` | `Done`, 72 bits. Version 1, flags 21, length 3, temperature −2, body at bit 48. | A complete frame |
| `A7 35 00 03 FE FF 10` | `Need 16` | Presence of the body |
| `A7 35 02 01` | `Bad (Length, 16)` | The reference vector |
| `A7 35 00 00 00 00 EE` | `Done`, 48 bits; `EE` is left | A zero-length payload consumes its header |
| `A7 55` | `Bad (Literal, 8)` | The version |
| No bytes | `Need 48` | The header is the known extent |
| `A7` | `Need 40` | A prefix that ends at a field boundary inside the header |
| `A7 35 00` | `Need 24` | A prefix that ends inside the length field |
| `A7 35 00 03` | `Need 40` | The need grows when the length is complete |
| `A7 35 02 00` | `Need 4112` | The largest length allowed: 512 bytes and the temperature |
| `A7 35 FF FF` | `Bad (Length, 16)` | |
| `A7 35 02 01 00 00 99` | `Bad (Length, 16)` | `Bad` is final |
| `55` | `Bad (Literal, 0)` | |
| `A7 55 02 01` | `Bad (Literal, 8)` | An earlier field wins over a later one |
| The 4 bits `0101` | `Need 44` | An incomplete field is not tested |
| `A7` and the 2 bits `01` | `Need 38` | The same, for the version |
| `A7` and the 3 bits `010` | `Bad (Literal, 8)` | The version is complete at bit 11 |

In the whole-frame `case` of the design's `receive`, the fourth input is rejected by the first clause for its trailing byte.

### Split points

The first vector, cut after its first k bits, for every k from 0 to 72:

| k | Result |
|---|---|
| 0 to 31 | `Need (48 − k)` |
| 32 to 71 | `Need (72 − k)` |
| 72 | `Done`, 72 bits |

The known extent is 48 for the first range and 72 for the second. The line `boundaries 8 11 16 32 48 72` of `spec/bytes/telemetry.txt` and the rule beside it ("the least boundary above k") cannot state this: with boundaries 48 and 72 that rule gives `Need (48 − k)` for k from 32 to 47, where the result is `Need (72 − k)`. The fixture needs pairs: from 0 bits the extent is 48, from 32 bits it is 72.

Two more inputs are cut the same way, because their results change from `Need` to `Bad`:

| Input | k | Result |
|---|---|---|
| `A7 35 02 01` | 0 to 31 | `Need (48 − k)` |
| | 32 | `Bad (Length, 16)` |
| `A7 55` | 0 to 10 | `Need (48 − k)` |
| | 11 to 16 | `Bad (Literal, 8)` |

**Fragmented input.** When a transport offers its input as two spans, the first vector is stored with its first j bytes in one span and the rest in the other, for every j from 0 to 9, and the result is the `Done` of the first row every time. This test arrives with the first two-span cursor; M7 has only contiguous views.

### Layout R: errors in competition

`<<n:u8, _:pad(4), w:u4, head:bits(w), body:bytes(n - 1 max 8)>>`. The fields are `n` at bits 0 to 8, the padding 8 to 12, `w` 12 to 16, `head` from 16 for `w` bits, and `body` after it for `n − 1` bytes. The size of `body` reads `n`, the first field. The place of `body` reads `n` and `w`. The layout sizes its last field from its first, so the size of `body` falls due before the size of `head`.

| Input | `parse` result | Shows |
|---|---|---|
| No bytes | `Need 16` | The extent stops before `head`, whose size is unknown |
| `02` | `Need 8` | The size of `body` is known, and the extent still stops before `head` |
| `02` and the 4 bits `0000` | `Need 4` | |
| `00` | `Bad (Length, 0)` | `n − 1` is negative; found with one byte of input |
| `0A` | `Bad (Length, 0)` | 9 is above the `max` of 8 |
| `0A F3` | `Bad (Length, 0)` | The padding and the alignment are wrong too; the length fell due first |
| `02 F3` | `Bad (Padding, 8)` | The alignment is wrong too; the padding's field comes first |
| `02 03` | `Bad (Alignment, 19)` | `body` would start at bit 19 |
| `02 08 AB` | `Need 8` | |
| `02 08 AB CD` | `Done`, 32 bits. `head` is the 8 bits `AB`, `body` is `CD`. | |
| `02 00 CD` | `Done`, 24 bits. `head` is empty. | A zero-width field |
| `01 00` | `Done`, 16 bits. `head` and `body` are empty. | |
| `09 00` | `Need 64` | |

### Layout S: size before place

`<<w:u8, head:bits(w), body:bytes(w max 2)>>`. The size and the place of `body` both fall due at `w`.

| Input | `parse` result | Shows |
|---|---|---|
| `03` | `Bad (Length, 0)` | 3 is above 2, and `body` would start at bit 11; size is checked before place |
| `02` | `Bad (Alignment, 10)` | The size passes and the place fails |
| `10` | `Bad (Length, 0)` | `body` would start on a byte boundary |
| `00` | `Done`, 8 bits | |

### Builders and writers

The frame of the telemetry builder, `emit (dst, flags, t, data)`, with `flags` 21, `t` −2 and `data` `10 20 30`, is `A7 35 00 03 FE FF 10 20 30`, 9 bytes. With empty `data` it is `A7 35 00 00 FE FF`, 6 bytes. `Bytes.buildIn` and `Bytes.buildHeap` with the same builder return the same bytes.

| Writer capacity | Callback | Results of the appends | `Buffer.written` at the end | Block |
|---|---|---|---|---|
| 16 | One `emit` of the 9-byte frame, returned | `Ok ()` | 9 | Sealed: the frame |
| 9 | The same | `Ok ()` | 9 | Sealed: the frame |
| 8 | The same | `Err TooLarge` | 0 | Discarded |
| 16 | Two `emit` calls, the second returned | `Ok ()`, `Err Full` | 9 | Discarded |
| 16 | Two `emit` calls, the second ignored, then `Ok ()` | `Ok ()`, `Err Full` | 9 | Sealed: the frame once |
| 18 | Two `emit` calls, the second returned | `Ok ()`, `Ok ()` | 18 | Sealed: the frame twice |
| 16 | `Ok ()` with no append | | 0 | Sealed at length 0 |
| 16 | `emit` with `flags` 40 | Fault `Overflow` | | Discarded |
| 0 | `emit` with `flags` 40 | Fault `Overflow`, not `Err TooLarge` | | Discarded |

| Builder | Operands | Result |
|---|---|---|
| `<<x:i13, y:u3>>` | `x` −4096, `y` 5 | `80 05` |
| | `x` 4095, `y` 0 | `7F F8` |
| | `x` 4096, or `x` −4097 | Fault `Overflow` |
| `<<d:bytes(n)>>` | `d` of 3 bytes, `n` 2 | Fault `Bounds` |
| | `d` of 3 bytes, `n` −1 | Fault `Bounds` |
| `Bits.buildIn (r, <<5:u3>>)` | | 3 bits, stored as `A0` |
| `Bytes.buildIn (r, <<5:u3>>)` | | Compile error: not whole bytes |
| `Bytes.buildIn (r, <<h:bits(w), d:bytes(n)>>)` | `h` of 3 bits, `w` 3, `d` of 1 byte, `n` 1 | Fault `Bounds`: `d` would start at bit 3 |

## Tests M7 derives

Each test is paired with a seeded fault that it must catch. The seed is planted in the code under test, the test is seen to fail, and the seed is removed.

| Test | Passing case | Seeded fault it catches |
|---|---|---|
| Vectors | Every row of the telemetry table gives its result, in the evaluator and in the compiled parser | The size of `body` checked when the cursor reaches `body`: `A7 35 02 01` gives `Need 16` |
| Split points | The three split tables above, at every k | `Need` reported to the end of the current field: k = 8 gives 3. The extent not extended when the length completes: k = 32 gives 16. |
| Incomplete field | `0101` gives `Need 44` | A literal compared on the bits present: `Bad (Literal, 0)` |
| Competition | Every row of layouts R and S | The size of `body` checked when the cursor reaches `body`: `0A F3` in layout R gives `Bad (Padding, 8)`. Place before size: `03` in layout S gives `Bad (Alignment, 11)`. No place check at run time: `02 03` in layout R gives `Need 11`. |
| Finality | For generated layouts and inputs, extending an input that gave `Bad` or `Done` gives the same result, and after `Need k` no extension shorter than k gives `Done` | An offset computed from the input length instead of the field start |
| Reference function | The compiled parser and the evaluator agree with an independent function that lists the checks of a layout, sorts them by the order rule and runs them, on generated layouts and inputs | Any of the seeds above, on layouts no table lists |
| Whole match | `receive` accepts the first vector and rejects the fourth for its trailing byte | The trailing-input check removed: the fourth is accepted |
| Builder bytes | The builder table and the frame, into a region, the heap and the test writer | Big and little endian exchanged: `FF FE` in place of `FE FF`. Fields packed from the low bit: `A9` in place of `35`. |
| Builder faults | Each fault row; nothing is written before the fault | The range check removed: `flags` 40 gives `Ok ()` and a wrong byte |
| Fault before room | Capacity 0 and `flags` 40 give `Overflow` | Room tested before the checks: `Err TooLarge` |
| Appends | Every row of the writer table, with `Buffer.written` and the sealed bytes | The count advanced before the room test: the fifth row seals 18 bytes. `Full` reported where `TooLarge` belongs: the third row gives `Err Full`. |
| Parse counts | Parsing the first vector makes two comparisons of the input length and reads six fields, with no allocation; the parser is `@noheap` | The combined comparison removed: six comparisons |
| Build counts | Building the 9-byte frame into the test writer writes 9 bytes once and allocates nothing | The payload copied through a temporary: 12 bytes written, or one allocation |

The test writer of M7 is a provider of the writer interface: a scoped operation of the test host that hands its callback a writer over a preallocated block of a stated capacity and gives the test the callback's result and the sealed bytes. It uses nothing a device writer does not.

## Where the design records this

| Place | Content |
|---|---|
| Section 7, Syntax | A builder binds nothing and its integer terms have the pattern's binder types. Sizes: names, `int` arithmetic, validity. |
| Section 7, Matching a complete value | The checks are those of `parse`; their order cannot be observed. |
| Section 7, Parsing a prefix | The table of checks, the order rule, the known extent and the properties. |
| Section 7, Fragmented input | The result does not depend on how the input is stored. |
| Section 7, Lowering | One comparison with the known extent stands for the presence checks up to it. |
| Section 7, Construction | Evaluate, check, write; the table of faults; `Buffer.buildInto` returns `Ok ()`. |
| Section 7, Writers | The writer, its two operations, the outcomes of an append, the invariant, the callback's result type. |
| Section 7, Worked example | The vectors and the split of the first row. |
| Section 13, Output | The callback's result type and a pointer to section 7. |
| Section 20, G9 row | The two questions the gate added. |

Not edited with this note, and left to the coordinator: Appendix A, which lists changes by draft; the `Bounds` row of the fault table in section 4, which does not mention builders; section 5, which lists a bit builder among the forms `at` applies to (question 3 below).

## What other gates own

- **G5.** A writer as a scoped capability with a strict origin, whatever its representation. This note relies on it for "no stale alias can write later".
- **G3 and G4.** The frame record of a scoped call and its cleanup record, by which a block is discarded when a process ends inside a writer callback.
- **G7b.** `Tx.send`: what it does with a sealed block of length zero, what it returns to its caller, the deadline of a writer, sanitizing of reused blocks. The transport's two-span cursor and ring.

## Questions for the owner

These are forks of the language or its surface. The owner accepted the recommendation of each on 15 December 2026: (a) for question 1, (b) for question 2 and (a) for question 3. The design records the answers in sections 7 and 20; the clause of section 5 that lists a bit builder among the `at` forms goes with gate G5's edit of that section.

1. **Must builder operands be pure?** Design section 7 says "builder operands must be pure and non-blocking" and does not define pure. Options: (a) drop the rule, so that a term is any expression; (b) keep it and define it as a syntactic class (names, literals, constants, arithmetic, the integer conversions). Recommendation: (a). Operands are evaluated before anything is checked or written, so an effect in an operand is an effect of an ordinary expression and cannot disturb a build; a writer callback is already `nosuspend`. Option (b) adds a definition, an analysis, a diagnostic and a negative test for a failure that cannot occur.
2. **Which operators may a size use?** The design says "checked arithmetic". Options: (a) `+`, `-` and `*`; (b) those and `div` and `mod`, with a zero divisor making the size invalid. Recommendation: (b). They are the checked operators of `int`, leaving two out is a rejection that needs its own reason and diagnostic, and padding to a word boundary, `_:pad(8 * ((4 - n mod 4) mod 4))`, needs `mod`. Under either option a size contains no function call and no conversion.
3. **Is `<<…>> at r` a second way to build in a region?** Design section 5 lists "a bit builder" among the expressions `at` applies to, and section 7 says every builder names its destination through a build function. Options: (a) build functions only; (b) both spellings. Recommendation: (a). `at` cannot say whether the result is `bytes` or `bits`, and two spellings of one operation is one too many. The edit is one clause of section 5.

## Tracker items

For the coordinator to file; tracker files are outside this note's change.

1. `g9_binary_data_writers`: set idea `unit_result_and_written` to confirmed and `count_result_discarded` to refuted, with the evidence of [The two ideas](#the-two-ideas). The gate stays open until the owner has reviewed this note.
2. New, area `spec`, medium: `spec/bytes/telemetry.txt` and `test_bytes.rb` read `Need` per field. They change to the known extent; the `boundaries` line cannot express it and becomes pairs of a prefix length and the extent known from it (0 and 48, 32 and 72). Finding 3 of `spec/bytes/README.md` closes with this note's decision.
3. New, area `project`, on the owner: builder operand purity (question 1).
4. New, area `project`, on the owner: operators of a size (question 2).
5. New, area `project`, on the owner: `<<…>> at r` beside the build functions (question 3).
6. New, area `project`, low: design section 4 gives the constructors of the resource errors and no name for their type; the signatures of `Buffer.buildInto` and `send` need one.
7. New, area `project`, low: the `Bounds` row of the fault table in design section 4 does not mention the builder checks that section 7 assigns to it.
8. New, area `project`, low, idea (untested): a warning when a `result` is discarded in sequence position, as in `(Buffer.buildInto (w, a); Ok ())`, would catch the ignored append; the claim is settled by counting such sites in the M7 and M9 example programs.
9. New, area `runtime`, low: the test that `parse` of a two-span input equals `parse` of the same bits in one span has no home until a transport cursor exists (M9b); the vectors are in [Split points](#split-points).
