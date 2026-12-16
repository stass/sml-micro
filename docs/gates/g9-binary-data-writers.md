# G9 · Binary evaluation order and the writer interface

This note settles gate G9 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M7. It fixes the order in which a parser checks its input and what it reports, which checks the compiler makes, which segments a pattern and a builder may contain, the steps of a build and how each can fail, the interface of a writer, how bits are read safely, and how much work one step does, so that M7 can be built and its wire vectors written from [design](../design.md) sections 7 and 13 alone. The rules are stated in the design; this note explains them, gives the reasons and the alternatives that were rejected, lists the vectors and tests M7 takes from them, and answers the external review of the gate (`records:reviews/2026-12-15-gpt-6.3-astra-g9.md@d813711`).

## Questions

Design section 20 and the tracker item `g9_binary_data_writers` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository. "G9 review" is the review of this gate named above.

| Question | Source | Answered in |
|---|---|---|
| When are the inputs of a size expression available? | N42 (`records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, section N42); section 3.2 item 1 of `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88` | [The order rule](#the-order-rule) |
| Which of several competing errors is reported, and at which bit position? | The same two; G9 review H1 and H4 | [The order rule](#the-order-rule), [What Bad reports](#what-bad-reports) |
| What does `Need` report for a prefix that ends inside a field? | Finding 3 of `spec/bytes/README.md`; the tracker item; G9 review M1 | [Known extent](#known-extent) |
| Which checks does the compiler make? | G9 review M4 | [Static checks](#static-checks) |
| How are bits read safely, and what is a byte boundary? | G9 review H3 | [Bits and bytes](#bits-and-bytes) |
| Which segments are legal, what are the free variables of a builder, and which conversions may its terms use? | N42; G9 review H5 | [Names and types](#names-and-types) |
| In which order do the operands and the checks of a builder fail? | G9 review H2 | [Evaluate, check, write](#evaluate-check-write) |
| What are the result types of `Buffer.buildInto` and of a writer callback? | E4 (round 3, section E4); N24 (round 2, section N24) | [Result types](#result-types) |
| What does a failed append leave behind? | E4; G9 review M2 and M3 | [A failed append](#a-failed-append) |
| What holds of a writer for an image that the compiler did not produce? | G9 review S1 | [Any admitted image](#any-admitted-image) |
| Which failures of a builder are faults and which are error values? | Needed to answer the precedence question for builders | [Faults, not error values](#faults-not-error-values) |
| How much work is one step? | G9 review S2 | [Concurrency and failure](#concurrency-and-failure) |

The reference vector fixes one answer in advance. For the telemetry layout of design section 7, the four bytes `A7 35 02 01` give `Bad (Length, 16)`. The length field says 513 and the payload allows 512. A parser that checks each segment when its cursor reaches it would instead ask for the two bytes of the temperature, which lies between the length and the payload.

## What the questions rest on

The design the reviews read gave the syntax, three parse outcomes, four `Bad` reasons, five wire vectors and the builder functions. N42 found no general statement of when a size is checked, which error wins, or what offset a `Length` error carries. E4 found two result types for one value: `Buffer.buildInto` returned `Ok written`, a writer callback returned `Ok ()` and never a length, and the example `Tx.send (tx, done, fn w => Buffer.buildInto (w, <<…>>))` returned one as the other. The same text named `Builder.append` as a separate streaming interface, and the Basis list of design section 4 has no `Builder` structure.

The design gives each operation its own error datatype in its signature: `sendError` and `spawnError` in section 12. `Buffer.buildInto` had none. There is no single type of resource errors to name.

The byte fixture `spec/bytes/telemetry.txt` holds the five vectors and the line `boundaries 8 11 16 32 48 72`, which reads `Need` as the deficit to the end of the field a prefix ends in. No compiler or runtime code implements bit syntax; M7 writes the first.

## The construction

Four constructions answer the questions, one each for parsing, building, writers and the reading of bits.

**Parsing: every check waits for the fields it reads, and for nothing else.** A layout is a list of fields. Each field has at most five checks, and each check reads a known set of fields. The parser takes the fields in source order and makes each check as soon as the last field it reads has been taken. The first check that fails is the result. Nothing ranks the reasons against each other, and the offset of every `Bad` is the start of the last field its check reads. A check that reads no field is made by the compiler. The length check of the reference vector reads only the length field, so it is made when that field is complete, two fields before the payload it sizes.

**Building: evaluate, check, write.** A build evaluates its operands, then checks every field, then asks the destination for room and writes. An operand that cannot be evaluated raises the fault of its own expression. Nothing is reserved or written before the third step. A failed check is a fault. A destination without room is the only failure that the build itself reports, and only a writer reports it as a value.

**Writers: the VM owns the count.** A writer is a block of fixed capacity and a count of bytes that only a completed append advances, and that is only ever set to a position up to which the block has been written. The bytes counted are always exactly the appends that returned `Ok ()`. Sealing reads the count; the program never states a length.

**Reading: two bounds, and work in chunks.** Whether a field is present is counted in bits of the subject. Whether its bytes can be loaded is counted in bytes of the owner. A field is cut out of the bytes that hold it by shift and mask. No step does work that grows with a size taken from data: padding and payload copies proceed in chunks of at most 64 bytes.

## Parsing

### Checks and what each reads

A **field** is the run of input bits that one segment of the pattern covers. Positions are counted in bits from the first bit of the input, and a field starts where the field before it ends.

| Check | Fields that have it | Passes when | Reads |
|---|---|---|---|
| Size | `bytes`, `bits` and `pad` with a size | The size is valid: the value of every name fits `int`, no operation overflows or divides by zero, the result is not negative and not above its `max` | The fields its size names |
| Start | Little-endian integers and `bytes` | The field starts on a byte boundary | The fields named by the sizes of the `bits` and `pad` fields before it |
| End | Every field except a final unsized one | The end of the field, counted in bits, fits `int` | The fields named by the sizes of this field and of every field before it |
| Presence | Every field | The input reaches the end of the field | The field itself |
| Content | Literals and `pad` | A literal equals its bits. Padding is zero. | The field itself |

Most fields have fewer than five. A fixed-width binder such as `t:i16le` has a presence check, a start check and an end check, and in the telemetry layout the last two read no field.

Start and end are two checks because they read different fields. Where a field starts, modulo eight, depends only on the integer fields, whose widths are constants, and on the `bits` and `pad` fields before it; a `bytes` field holds whole bytes and moves nothing. Where a field ends depends on every size up to its own. The end is computed without overflow: a field of n units of u bits that starts at s passes when n ≤ (M − s) div u, with M the largest `int`, u 8 for `bytes` and 1 for `bits` and `pad`, and an integer counted as one unit of its width.

### Static checks

A **constant** is an integer literal or the name of a top-level `val` of an integer type. A check is **static** when everything it depends on is a constant. In a pattern that is a check that reads no field: a size that names only constants, the start of a field with no `bits` or `pad` field of variable size before it, the end of a field with no variable size up to it.

A static check is made by the compiler, and a static check that fails is a compile error. Every other check is made at run time, whatever the compiler can work out about the values.

| Program | Verdict |
|---|---|
| `<<x:u1, n:u8, p:bytes(n)>>` | Compile error: `p` starts at bit 9. Its start check reads no field; only its end check reads `n`. |
| `<<n:u8, a:bytes(n), x:u1, b:bytes(2)>>` | Compile error: `b` starts one bit after a byte boundary whatever `n` is, because `a` holds whole bytes |
| `<<p:bytes(3 max 2)>>` | Compile error: a constant size above its `max` |
| `<<w:u8, h:bits(w), p:bytes(1)>>` | Compiles. The start of `p` reads `w` and is checked at run time. |
| A builder with the term `f:u5`, where every call passes 40 | Compiles, and faults with `Overflow` when it runs. The compiler may warn. |
| A builder with the term `40:u5` | Compile error: a literal outside its field |

The compiler may leave out a run-time check that it can show to pass, since that cannot be observed. It never turns a run-time failure into a compile error: which programs compile is decided by the rule above and by nothing an optimizer knows.

### The order rule

Every size, start and end check that is not static has a **due field**: the last field it reads, in source order. The parser takes the fields in source order.

1. To take a field, it tests presence. If the input does not reach the end of the field, the result is `Need`. Otherwise it checks the content and gives the binder its value. The end of the field is known by then, because its end check reads only fields before it.
2. After it has taken a field, it makes every check that is due at that field: in the source order of the fields the checks belong to, and for one field in the order size, start, end.
3. When no field is left, the result is `Done` with the end of the last field, which is 0 for a layout with no field.

The first check that fails gives the result.

To apply the rule to any layout, list the checks of each field, write beside each the last field it reads, and sort by that field, then by the field the check belongs to, then by the order size, start, end, presence, content. The parser makes the checks in that order and stops at the first that does not pass. The sort is done once, when the layout is compiled: a size's due field is the last name in it, and the due fields of starts and ends are running maxima over the fields before them.

For the telemetry layout the list is short. The size of `body` reads `n`, the fourth field. Every start and end check is static except the end of `body`, which reads `n` too.

| After field | Checks made | On `A7 35 02 01` |
|---|---|---|
| (none) | None at run time | |
| 1, magic | Presence and content of the magic | Pass |
| 2, version | Presence and content of the version | Pass |
| 3, flags | Presence of the flags | Pass |
| 4, length | Presence of the length; then size and end of `body` | `n` is 513, above 512: `Bad (Length, 16)` |
| 5, temperature | Presence of the temperature | Not reached |
| 6, body | Presence of the body | Not reached |

### Known extent

A field is **placed** when its end check has passed. The placed fields are always a run from the start of the layout, because the end check of a field reads everything that the end checks before it read. The **known extent** is the end of the last placed field. `Need k` reports the known extent less the length of the input.

For the telemetry layout the known extent is 48 bits until the length field is taken and 48 + 8n bits afterward. An 8-bit prefix therefore gets `Need 40`, and a 32-bit prefix of a frame with a 3-byte payload gets `Need 40` as well.

The known extent is a lower bound on the frame, and it is not the length of the shortest frame the fields taken so far allow. In [layout R](#layout-r-errors-in-competition) the input `02` proves that `body` holds one byte, yet `body` lies behind `head`, whose size is not known, so the extent stays at 16 and the result is `Need 8`. `Need` can grow when a length arrives and does not have to: a length of zero adds nothing.

A final unsized field takes what is left of the input, and `Done` then consumes the whole input. An unsized `bits` field is always present. An unsized `bytes` field takes whole bytes: it is present when the input ends on a byte boundary, and otherwise the result is `Need` with the bits missing to the next one.

### What Bad reports

`Bad (reason, offset)` says that no input that extends this one can match. The offset is **the start of the last field that the failed check reads**: the field whose value settles the failure.

| Failed check | Reason | The field at the offset |
|---|---|---|
| Size | `Length` | The last field the size names |
| Start | `Alignment` | The last field named by the size of a `bits` or `pad` field before the misplaced field: the width that moves it off a byte boundary |
| End | `Length` | The last field named by a size up to and including the field's own |
| Content, literal | `Literal` | The literal's field |
| Content, padding | `Padding` | The padding field |
| The input of a layout with a `bytes` field is off a byte boundary of its owner ([Bits and bytes](#bits-and-bytes)) | `Alignment` | None. The offset is 0, the start of the input. |

The parser has taken the field at the offset, so the offset of a failed check always lies inside the input.

Precedence among competing errors is the order rule and nothing more. Three consequences are easy to get wrong.

- A size, start or end check comes before the presence and the content of every field after its due field, even of a field that lies before the one the check belongs to. The reference vector is one case. [Layout T](#layout-t-checks-due-at-one-field) is another: its one-byte prefix `02` is rejected for the start of the fourth field while the literal in the second field has not arrived.
- Content checks are made in field order. `A7 55 02 01` has a wrong version and an oversized length, and the result is `Bad (Literal, 8)`: the version is taken, and fails, before the length field is.
- Among the checks due at one field, the order is by the field a check belongs to, then size, start, end. The start of an earlier field is tested before the size of a later one ([layout T](#layout-t-checks-due-at-one-field)), the size of a field before its start ([layout S](#layout-s-size-before-start)), and the start of a field before its end ([layout U](#layout-u-start-before-end)).

### Sizes

A size is written with names, integer literals, parentheses and checked arithmetic. In a pattern a name is an earlier binder of the same pattern or a constant. A name of any integer type stands for its value, and the size is computed in `int` whatever the types of the names. `n - 4` with `n : u16` equal to 2 is therefore −2 and invalid, where `u16` arithmetic would wrap to 65534.

Three decisions sit in that paragraph.

- **One arithmetic for every size.** The design requires underflow and overflow of a size to be rejected, and unsigned arithmetic in the language is modular (design section 4). Sizes therefore cannot use the arithmetic of their binders' types. Computing in checked `int` gives one rule, and it lets `bytes(n)` take a `u16` binder in the pattern and an `int` variable in the builder of the telemetry example without a conversion.
- **A binder that does not fit `int` makes the size invalid.** A `u32` length of 2³¹ or more describes no view the runtime can hold.
- **A pattern size names only binders of its own pattern and constants.** The reason is that every size error at run time then has a length field to point at; a size over an enclosing variable would need an offset of its own kind. A program that needs such a size slices the input first.

The operators are `+`, `-`, `*`, `div` and `mod` (design section 20, Decisions recorded). Every way a size can fail to be valid has one outcome: `Bad (Length, o)` in a pattern, and in a builder the fault of [Evaluate, check, write](#evaluate-check-write).

No limit of the app applies to a pattern size. A parsed field is a view of input that already exists, so its size is bounded by its `max`, by `int` and by the input, and the last of these gives `Need`, never `Bad`. A builder's limit is the room in its destination.

### Bits and bytes

**A byte boundary is counted from the first bit of the subject.** It is a position that is a multiple of eight. The start check of a little-endian integer or a `bytes` field uses that count and nothing else.

**A `bytes` value lies on the byte boundaries of its owner.** Its bit offset in its owner and its bit length (design section 6) are multiples of eight. This is an invariant of the type, which every operation that yields a `bytes` value keeps, and it is what lets a copy, a driver or a native kernel take a `bytes` value as an address and a count. A `bits` value has any offset and any length.

**The input itself.** The two statements meet in one place. A `bytes` field is borrowed as whole bytes of the owner of the input, so a layout with a `bytes` field needs an input that starts on a byte boundary of its owner. A `bytes` input always does. A `bits` input that does not gives `Bad (Alignment, 0)` before any field is taken, and in a `case` it rejects the clause. Whether a `bits` value starts on a byte boundary of its owner is a fact of the value, fixed when it is made: a built value does, and a field bound at position s of a subject has the offset of the subject plus s. The evaluator and the VM therefore agree on it.

Apart from that one fact, the result of `parse` depends only on the bits of the input and their number. The eight bits `A7` give the same result as the whole of the owner `A7` and as the view at bit 1 of the owner `53 80` or `D3 FF`.

**Two bounds.** *Presence* is logical. Before a field of w bits is read at cursor p, the code has established that w ≤ length − p, in bits of the subject. The 3-bit version field of the 11-bit input `A7` and `010` passes that test and is read. *Storage* is physical. Every load goes through the one function that maps an owner to its bytes and their count (design section 9), and tests the index of each byte it loads against that count. A view lies inside its owner, so in a compiled program the storage test does not fail; for a view that does not lie inside its owner the outcome is the fault `Bounds`.

**Extraction.** A field is cut out of the bytes that hold its bits by shift and mask. Bits of those bytes that are not the field's never reach the result: the bits of a neighboring field, the bits of the owner before the first bit of the subject, and the bits after its last.

### Properties

The order rule gives three properties, and the tests check each.

- **`Bad` is final**, for every layout. If a prefix gives `Bad (r, o)`, every longer input gives the same `Bad (r, o)`. The parser makes the same checks in the same order on the longer input and stops at the same one.
- **`Need` is a lower bound**, for every layout. After `Need k`, no input longer by fewer than k bits gives `Done`. The known extent never shrinks as fields are taken, and `Done` requires the input to reach it.
- **`Done` is final** for a layout with no final unsized field, with the same bindings and the same bits consumed. With a final unsized field, a longer input gives the result of that field: `Done` with the whole input, or the `Need` of an unsized `bytes`.

A `Bad` is also as early as fields allow: it is reported on the shortest prefix that holds every field the failed check reads.

`Done` can consume no bits: the layout with no field does, and so does a layout whose fields all have zero width. The language has no repeating parser, so nothing in the compiler or the runtime tests for progress. A program that loops over a stream advances by `used`, and a layout that can consume nothing needs its own way out of the loop.

In a `case` the same checks apply and a pattern with no final unsized field also requires that no input is left. Every failure rejects the clause, so the order cannot be observed there, and a compiler may make the checks of a `case` in any order that makes the same ones.

### Decisions and reasons

**A check is made when the fields it reads are complete.** Rejected alternatives:

- *Check each segment when the cursor reaches it.* This is the plain sequential lowering. It gives `Need 16` on the reference vector, and on a layout with a variable field between a length and the field it sizes it waits for that whole field before rejecting a length that was already known to be invalid.
- *Rank the reasons*, for example `Length` over `Literal`. A ranking needs every check evaluated before any result, says nothing about two errors of one reason, and makes the result on a prefix change as later fields arrive, which breaks the finality of `Bad`.
- *Settle the layout strictly in source order, ahead of reading.* This agrees with the rule whenever sizes name binders in the order of the fields they size. In `<<a:u8, x:bytes(a), b:u8, z:bytes(b), y:bytes(a max 4)>>` it delays the check of `a` against 4 until `b` has arrived. The rule chosen has no such exception and costs the same.
- *All sizes due at a field before all starts and ends due there.* It needs two passes over the later fields where the rule needs one, and it reports the size of a far field before the place of a near one.

**Start and end are separate checks.** One place check with two ways to fail has two answers for `01 0F FF FF FF` in [layout U](#layout-u-start-before-end): the field starts at bit 41 and would end beyond `int`. The two conditions read different fields, so they are two checks with two due fields, and the order rule orders them like any others.

**The start check reads only `bits` and `pad` sizes.** Rejected: *it reads every size before the field.* A byte-oriented layout such as `<<n:u16be, a:bytes(n), crc:u16le>>` would then carry a run-time alignment check that can never fail, and a layout such as the second row of [Static checks](#static-checks), which can never match, would compile. The narrower read set is also earlier: a misplaced field is found as soon as the width that misplaces it arrives.

**A field is tested only when it is complete.** Four bits `0101` cannot become `A7`, yet the result is `Need 44` and the literal fails when its byte is whole. Testing partial fields would make the bit the unit of every check and offset, for an error that arrives at most one field earlier.

**`Need` reports the known extent.** `spec/bytes/README.md` (Finding 3) lists three readings: to the end of the field the prefix ends in, to the next byte boundary, and to the known extent. The reasons for the third:

- *It is defined by the wire format, not by how the pattern is cut into segments.* `<<x:u16be>>` and `<<hi:u8, lo:u8>>` describe the same two bytes. On empty input the reading per field gives `Need 16` for the first and `Need 8` for the second. The known extent gives 16 for both.
- *It is the work a caller needs.* `parse` commits nothing and starts from bit 0 each time. A caller that waits for the bits `Need` names parses a telemetry frame twice after its first attempt, at 48 bits and at the end of the body. Under the reading per field it parses six times, once per field, and rereads every earlier field each time. Under the reading per byte it parses once per byte.
- *It is a quantity a transport can wait for.* The reading per field gives `Need 3` after the magic byte. A transport delivers bytes, so the caller would round up and wait for the next byte in any case.
- *It is what the sentence the fixture quotes describes.* "`Need` gives the deficit in bits to the next boundary the parser can know about; it can grow once a length field arrives" has a meaning only if the boundary is the furthest one known: per field, nothing grows when a length arrives.
- *It costs no error latency.* Which prefixes give `Bad` is the same under all three readings. A caller that wants an error at the earliest field parses whenever input arrives. `Need` is a lower bound for `Done`, not an instruction to wait.

The sentence "a fixed field reports a deficit to its end before its literal is tested", which the fixture read as support for the reading per field, orders presence before content inside one field. That order stands.

The reading per byte is also undefined for the inputs `parse` accepts: its input is a view with a bit offset and a bit length.

**One rule for every offset.** The reference vector fixes 16, the start of `n`, for an oversized payload, and not 48, the start of the payload: the length field is where the bad value is, and the start of the sized field is not always known when the size fails. The same holds for a misplaced field: its position follows from a width read earlier, and that width is the bad value. Rejected: *`Alignment` at the start of the misplaced field.* That offset can lie beyond the end of the input, and "the field at fault" would mean the cause for `Length` and the victim for `Alignment`. `Literal` and `Padding` report the start of their own field, which is the field their check reads; an offset to the first wrong bit would be the only offset finer than a field.

**An unsized `bytes` that does not hold whole bytes is `Need`.** Rejected: *`Bad (Alignment, o)`.* `<<p:bytes>>` on one bit would be `Bad` and on eight bits `Done`, so `Bad` would not mean that no extension of the input can match, and its finality would hold for some layouts only.

**Byte boundaries are counted in the subject, and `bytes` values are whole bytes of their owner.** Rejected alternatives:

- *Count boundaries in the owner.* The same bits would parse differently at different offsets of their owner, and a start check that reads no field would depend on the input after all.
- *Let a `bytes` value start at any bit of its owner.* Every consumer of bytes (indexing, bulk copy, `send`, a native kernel, an import that takes a buffer) would need a shifting path or a refusal of its own.
- *Forbid a `bytes` field in a pattern over a `bits` subject.* It removes the test of the input, and it also removes the conformance test the design names: the telemetry layout, which has a `bytes` field, split at every bit.
- *Fault when a `bytes` field is bound from a `bits` value off a byte boundary.* The offset of such a value can come from data, as in `rest` of `<<w:u8, h:bits(w), rest:bits>>`, so malformed input would end the process.

**Static means constant by syntax.** Rejected: *a check the compiler can decide is a compile error.* Which programs compile would then depend on inlining and constant propagation, and would change with the optimizer.

## Building

### Names and types

A segment pairs a term with a format. These pairs are legal, and any other is a compile error that names the form to write instead.

| Format | Term in a pattern | Term in a builder |
|---|---|---|
| `uN`, `iN`, with an optional `be` or `le` | A binder; `_`, which skips the field unread; an integer literal | A variable or a parenthesized expression of the binder's type; an integer literal |
| `bytes(size)`, `bits(size)`, with an optional `max` | A binder; `_` | A variable or a parenthesized expression of type `bytes` or `bits`, whose length must equal the size |
| `bytes`, `bits`, in the last segment only | A binder, which gets the rest of the subject; `_` | A variable or a parenthesized expression of type `bytes` or `bits`, which is written whole |
| `pad(size)` | `_` only | `_` only |

The forms the grammar admits and the table does not:

| Form | Verdict |
|---|---|
| `_:pad(8)` in a builder | Legal: one zero byte |
| `data:bytes` as the last segment of a builder | Legal: all of `data`. The size is not stated, so no length check is made. |
| `data:bytes` before the last segment | Compile error, in a pattern and in a builder: state a size |
| `x:pad(4)`, `0:pad(4)` | Compile error: padding has no value; write `_` |
| `_:u8`, `_:bytes(n)`, `_:bits(n)` in a builder | Compile error: the field has no value; write `_:pad(…)` for zeros |
| A literal with `bytes` or `bits` | Compile error: a literal is an integer literal ([question 1](#questions-for-the-owner)) |
| A parenthesized expression in a pattern | Compile error |

A builder binds nothing. Every name in a term or a size is a variable of the enclosing scope, resolved as in any expression. The free variables of a builder are the free variables of its terms and sizes. This is the reading under which the telemetry builder of design section 7 is well formed: `n` comes from the enclosing `let` and appears in a term and in a size.

The term of an integer field has the type the same field binds in a pattern: the smallest of 8, 16, 32 and 64 bits that contains the width, with the field's signedness. `flags:u5` takes a `u8`, `x:i13` an `i16`, `(U16.fromInt n):u16be` a `u16`. The example already follows this: it converts `n` with `U16.fromInt` where an implicit conversion would have let it write `n:u16be`. The reason is the language's rule against implicit mixed-width arithmetic, and it gives a round trip: a builder takes the values a pattern of the same text binds. The unsized last field follows from the same round trip: the pattern `<<h:u8, rest:bytes>>` binds two values, and the builder of the same text writes them back.

No conversion is special to a builder. A term is an expression, and it uses the conversions of design section 4 with their own behavior: `fromInt` faults, `toU16` returns an option, `truncate` drops high bits. A size is not a term: it is computed in `int` as for a pattern, and its names may have any integer type.

A builder occurs only as the argument of a build function. "Every builder names its destination" (design section 7) leaves no place for a builder that is a value on its own, and `at` does not apply to one (design section 5).

### Evaluate, check, write

1. **Evaluate.** The destination and then the operands are evaluated once, into slots, as the fields of a tuple are: terms and sizes in source order, the term of a segment before its size. A size is evaluated completely here. A name of another integer type is converted to `int`, and the operators are the checked ones, so a size that cannot be computed raises the fault that the same expression raises anywhere: `Overflow` for a name that does not fit and for arithmetic that leaves `int`, `DivideByZero` for a zero divisor. A fault in this step is the fault of the operand expression.
2. **Check.** The values the first step produced are checked: the fields in source order, each for its size, its start, its end and its value, in that order, and then the value as a whole. The first check that fails is a fault. A static check has been made by the compiler.
3. **Write.** The destination is asked once for room for the whole value. Then the value is written.

| Check | Passes when | Fault |
|---|---|---|
| Size | The size is not negative and not above its `max` | `Bounds` |
| Start | The field starts on a byte boundary, if it is a little-endian integer or `bytes` | `Bounds` |
| End | The end of the field, counted in bits, fits `int` | `Overflow` |
| Value | An integer lies in the range of its field, signed bounds included. A `bytes` or `bits` value has the length its size states. | `Overflow` for an integer, `Bounds` for a length |
| Whole | The value ends on a byte boundary, for every destination except `Bits.buildIn` | `Bounds` |

| Destination | Without room |
|---|---|
| `Bytes.buildIn`, `Bits.buildIn` | Fault `RegionLimit` (design section 5) |
| `Bytes.buildHeap` | Fault `ObjectTooLarge` or `HeapLimit` (design section 6) |
| `Buffer.buildInto` | `Err TooLarge` or `Err Full`; the writer is as the third step found it |

Precedence follows from the steps: an operand fault, then the first failed check, then the destination. A build that would fault never reports a full destination, because `Err Full` has to mean that a valid value did not fit.

The split between the first two steps is what gives `Bytes.buildIn (r, <<a:bytes(m), b:bytes(n + 1)>>)` one answer. With `m` −1 and `n` the largest `int`, the first step faults with `Overflow` at `n + 1`, and the negative size of `a` is never checked. With `m` −1 and `n` 0 the first step completes and the second faults with `Bounds`.

The size, start and end of a field are checked in the order a pattern checks them, and the value where a pattern tests presence and content. `<<d:bytes(n)>>` with `n` 2²⁸ and a `d` of three bytes therefore faults with `Overflow` for its end, not with `Bounds` for its length.

An inactive owner and an overlap between input and output are not builder failures, because neither can arise. Every read through a loan descriptor checks its generation already (design section 6). A value built in a region or the heap is a new object, and no operation yields a view of a writer's block, so a source never overlaps a destination.

### Faults, not error values

A builder's own checks fault. Only the room in a writer is an error value.

The reason is design section 4. An expected failure is a value and everything else is a fault. Storing a value in a narrower field is a conversion, and the language's faulting conversion is `fromInt`; a value outside its field is the same failure. A size that disagrees with the length of its value, or a byte field placed off a byte boundary, is a wrong program. A full block is expected: it is how a program learns that a batch is complete.

Rejected alternatives:

- *Every build function returns a result.* Then `Bytes.buildIn (r, <<1:u8, x:u16be>>)`, which cannot fail a check, must be matched on at every use, and a fixed layout is the common case.
- *`Buffer.buildInto` returns its check failures as values and the other build functions fault.* The same builder would then fail in two ways, depending on its destination.

The cost of the choice is that a value which reaches a builder unchecked ends the process. That is the cost of any unchecked conversion in the language, and the telemetry example shows the style: test first, then build.

All builder faults use existing fault kinds. `Bounds` covers a field that does not fit the place its layout gives it, and the `Bounds` row of the fault table in design section 4 says so.

## Writers

### Result types

```sml
(* datatype Buffer.buildError = TooLarge | Full
   val Buffer.buildInto : local writer * <<…>> -> (unit, Buffer.buildError) result
   val Buffer.written   : local writer -> int *)
```

`Buffer.buildError` lists the two errors an append can return and no others, as `sendError` lists those of `send` (design section 12). Design section 4 states the convention: each operation's signature declares its own error datatype, so a match on a result names that operation's cases. The callback of a scoped operation that provides a writer has the result type `(unit, 'e) result`.

- `Buffer.buildInto` returns `Ok ()`, `Err TooLarge` when the value is longer than the capacity of the block, and `Err Full` when it fits the block and is longer than the room left. The two errors mean what they mean for `send`: never, and not at this moment. A program that fills blocks with records needs the difference, because retrying a record after `Err Full` in a new block succeeds and after `Err TooLarge` never does.
- `Buffer.written w` returns the count of the writer. It is the only way the program learns a length, and it reads the one copy of that fact.
- The callback returns `Ok ()` to seal the block at the count and an `Err` to discard it. The provider looks only at which of the two it is. The error type is the callback's own, as the result type of an `Rx.take` callback is (design section 19). The result is global, like the result of every scoped callback (design section 5), so the writer cannot leave in the error.

Under these types both examples of the design are well typed.

| Example | Typing |
|---|---|
| `emit` (section 7) | `Err Buffer.TooLarge` and `Buffer.buildInto (dst, <<…>>)` both have type `(unit, Buffer.buildError) result`, so the `if` has one type |
| `Tx.send (tx, done, fn w => Buffer.buildInto (w, <<…>>))` (section 13) | The `fn` has type `local writer -> (unit, Buffer.buildError) result`, an instance of `local writer -> (unit, 'e) result` |

The destination of `Buffer.buildInto` is a writer and nothing else. A program-owned mutable buffer as a destination would need a count of its own and a rule against overlap, and no example needs it.

There is no `Builder.append`. An append is one `Buffer.buildInto` on a writer, a stream is a sequence of them, and partial progress is the count. A second streaming interface would have no consumer that the first does not serve.

Rejected: *one error type shared by all resource operations.* A match on the result of an append would have to name `Busy`, `Timeout`, `Closed` and `Stale`, which an append never returns, or hide them behind a wildcard that also hides a case added later.

### A failed append

The writer record holds the capacity and the count, with 0 ≤ count ≤ capacity and a capacity that fits `int`. With n the length of the built value in bytes, the third step of an append reads the count as it stands when that step begins and has exactly one outcome.

| Condition | Result |
|---|---|
| n > capacity | `Err TooLarge` |
| capacity − count < n ≤ capacity | `Err Full` |
| n ≤ capacity − count | `Ok ()`, and the count grows by n |

A 9-byte value offered to an empty block of 8 bytes meets the first row only. An append of no bytes meets the third row on any writer.

The count advances once for each append, in one step, when the copy of that append is complete. Hence the invariant: **the bytes counted are, at every moment, exactly the values of the appends that returned `Ok ()`, in the order in which they completed.**

| Event | Count and counted bytes | Block |
|---|---|---|
| An append returns `Err TooLarge` or `Err Full` | As the third step found them. The room is tested before any byte is written. | Still with the writer |
| An append faults in its checks | As the second step found them | Discarded when the process ends |
| The process is ended during the copy, by a fault, an expired deadline or a stop | As the third step found them; bytes beyond the count may have been written | Discarded, and sanitized before another app can use it (design section 7) |
| The callback returns `Ok ()` | | Sealed at the count |
| The callback returns an `Err` | | Discarded |

**Where the guarantee begins.** "A failed append leaves nothing behind" is a statement about the second and third steps. The first step evaluates the operands, and an operand may be any expression (design section 20, Decisions recorded), including an append to the same writer:

```sml
Buffer.buildInto (w,
  <<(case Buffer.buildInto (w, <<1:u8>>) of Ok () => 2 | Err _ => 3):u8>>)
```

The inner append is a complete append of its own. It is counted before the outer one tests the room, and the invariant above holds throughout.

| Capacity | Inner append | Outer append | Count | Counted bytes |
|---|---|---|---|---|
| 2 | `Ok ()` | `Ok ()` | 2 | `01 02` |
| 1 | `Ok ()` | `Err Full` | 1 | `01` |
| 0 | `Err TooLarge` | `Err TooLarge` | 0 | None |

With capacity 1 the writer changes while the outer call runs, and the outer call returns an error. The byte was written by an append that returned `Ok ()`; the append that failed wrote nothing. An operand's effects are its own. They can change what the third step finds, and they cannot change what it writes, because every operand has its value before the first byte is written.

The case the third review asked about: a first append succeeds, a second returns an error, and the callback ignores it and returns `Ok ()`. The block is sealed with the first append and nothing else. This is not a wrong result reported as right. Every byte sent was written by an append that succeeded, and the program was told which append did not.

Rejected alternative: *a failed append poisons the writer*, so that later appends fail and the scope discards the block whatever the callback returns. It protects a program that drops an error. It also forbids the one use a sequence of appends has, which is to add records until one does not fit and send the rest; that program would have to compute each record's size by hand before appending, repeating the layout the builder already states.

### Any admitted image

The rules above are rules of the source language, and the compiler keeps them. The safety of a block must not rest on that: the interpreter gives every instruction an outcome for every value of the slots it reads (design section 9), and the builder instructions are held to the same standard. For every admitted image, whatever instructions it executes:

- The VM writes to a block only through its writer record: at the position the record holds, inside the room the record reserved for the append in progress, and only while the scope of the writer is open. No instruction supplies a position or a count.
- The count is only ever set to a position up to which every byte has been written, whole, through this writer since the block was acquired. A block is sealed at the count, so no byte that an earlier holder left in the block is sent.
- A write that resumes finds its writer through the record and its sources through the slots of its frame, and reads through each owner again with the owner's bounds and, for a loan, its generation.

The second statement is the one that prevents disclosure, and it is a property of the construction: a count that follows the write position cannot cover a byte that was not written. A hand-assembled image can still complete an append early or leave one out. It then sends fewer of its own bytes, which hurts nobody else.

The fields of the record, how an instruction names a writer, and the state a paused write keeps are settled with the builder instructions of M7.5 and at the memory gates ([What other gates own](#what-other-gates-own)).

### The two ideas

**`unit_result_and_written`: confirmed.** Claim: `Buffer.buildInto` returns unit on success for every destination and `Buffer.written` reads the count; the telemetry builder and the `Tx.send` example typecheck unchanged under it. Evidence: the typing table above. The `Tx.send` example is well typed as it stands. `emit` keeps its shape and its result type, with one edit the claim did not foresee: it writes its error as `Buffer.TooLarge`, because the constructor belongs to `Buffer.buildError` and not to a type shared by all operations. The count has one copy, in the writer record.

**`count_result_discarded`: refuted.** Claim: `Buffer.buildInto` keeps its count result and a writer callback discards it explicitly; the same two examples settle which reads better. Evidence: with `Buffer.buildInto : local writer * <<…>> -> (int, Buffer.buildError) result`, `emit` is well typed, and the `Tx.send` example is not: its `fn` has type `local writer -> (int, Buffer.buildError) result` where the callback needs `(unit, 'e) result`. It has to become `fn w => Result.map (fn _ => ()) (Buffer.buildInto (w, <<…>>))` at every send. The returned count would also be the length of one append, while the sealed length is the total of all of them, so a program with two appends would hold two numbers called "written" that differ.

## Concurrency and failure

Parsing reads an immutable view and commits nothing. A parse that runs out of fuel is paused and resumed with its cursor in scalar slots; its result does not depend on where it was paused.

**Work per step.** No step of a match or of a build does work that grows with a size taken from data.

| Work | One step is |
|---|---|
| Reading, comparing or writing an integer field | The field, at most 64 bits |
| Making a view, skipping a field | Constant |
| Examining a `pad` field when matching, zeroing one when building | A chunk of at most 64 bytes, counted from the first bit of the field |
| Copying a `bytes` or `bits` operand into a built value | A chunk of at most 64 bytes |

Each chunk is charged as bulk work (design section 11) and keeps the position reached in a scalar slot, so the engine can pause between any two chunks. This holds whether the compiler emits a loop of ordinary instructions or one resumable instruction. For `<<n:u32be, _:pad(n)>>` the header `00 02 00 00` announces 131,072 bits of padding. Presence comes before content, so nothing is examined until the sender has delivered all 16 KiB; then the receiving app spends 256 charged steps on it, and every other app waits for at most one of them.

A build can be paused during its write. The value under construction is not visible until the write is complete: in a region or the heap it is one pointer-free object that only the builder holds (design section 6), and in a writer it lies beyond the count. No other process can reach either. A process that ends during a build leaves no value and no counted bytes behind.

A writer has a deadline, like a loan (design section 13). Expiry ends the process with `LoanExpired` at a step boundary, which may fall between two chunks of an append; the count is then where the last completed append left it, and the block is discarded.

## Costs

| Operation | Cost |
|---|---|
| `parse` of a complete frame | One comparison of the input length with the known extent for each time the extent grows (two for a telemetry frame); at most one read of each integer field; one size, start or end check for each that is not static (two for a telemetry frame: the size and the end of the body); no read of a payload that is only borrowed; no allocation |
| `parse` of a prefix | The same up to the first incomplete field, then one `Need` |
| A caller that waits for `Need` | One `parse` each time the known extent has arrived: two for a telemetry frame after the first attempt |
| A `pad` field of n bits, matched or built | ⌈n / 512⌉ steps |
| A build into a writer | Each operand evaluated once; each payload byte copied once, into the block; no allocation |
| A build into a region or the heap | The same, with one reservation of the exact size |

The least possible is one read per field that has a value and one copy per byte, and the design meets it. The counting tests are in [Tests M7 derives](#tests-m7-derives); their figures are upper bounds, so an implementation that reads less passes.

## Worked vectors

Bytes are hexadecimal. Bits are numbered from the first bit of the input. Unless a row says otherwise, the input is a `bits` value that starts on a byte boundary of its owner.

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
| `A7 55 02 01` | `Bad (Literal, 8)` | Content checks are made in field order |
| The 4 bits `0101` | `Need 44` | An incomplete field is not tested |
| `A7` and the 2 bits `01` | `Need 38` | The same, for the version |
| `A7` and the 3 bits `010` | `Bad (Literal, 8)` | The version is complete at bit 11, and is read from a byte the input holds only in part |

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

**Fragmented input.** When a transport offers its input as two spans, the first vector is stored with its first j bytes in one span and the rest in the other, for every j from 0 to 9, and the result is the `Done` of the first row every time. For j of 7 and 8 the body lies in both spans. The test then commits and refills the transport's input, and a `body` bound before the commit either still reads `10 20 30` or cannot be used; which of the two is decided at G7b. This test arrives with the first two-span cursor; M7 has only contiguous views.

### Layout R: errors in competition

`<<n:u8, _:pad(4), w:u4, head:bits(w), body:bytes(n - 1 max 8)>>`. The fields are `n` at bits 0 to 8, the padding 8 to 12, `w` 12 to 16, `head` from 16 for `w` bits, and `body` after it for `n − 1` bytes. The size of `body` reads `n`, the first field. The start of `body` reads `w`, and its end reads `n` and `w`. The layout sizes its last field from its first, so the size of `body` falls due before the size of `head`.

| Input | `parse` result | Shows |
|---|---|---|
| No bytes | `Need 16` | The extent stops before `head`, whose size is unknown |
| `02` | `Need 8` | The size of `body` is known, and the extent still stops before `head` |
| `02` and the 4 bits `0000` | `Need 4` | |
| `00` | `Bad (Length, 0)` | `n − 1` is negative; found with one byte of input |
| `0A` | `Bad (Length, 0)` | 9 is above the `max` of 8 |
| `0A F3` | `Bad (Length, 0)` | The padding and the alignment are wrong too; the length fell due first |
| `02 F3` | `Bad (Padding, 8)` | The alignment is wrong too; the padding is checked when its field is taken, before `w` is |
| `02 03` | `Bad (Alignment, 12)` | `body` would start at bit 19; the offset is the start of `w` |
| `02 08 AB` | `Need 8` | |
| `02 08 AB CD` | `Done`, 32 bits. `head` is the 8 bits `AB`, `body` is `CD`. | |
| `02 00 CD` | `Done`, 24 bits. `head` is empty. | A zero-width field |
| `01 00` | `Done`, 16 bits. `head` and `body` are empty. | |
| `09 00` | `Need 64` | |

### Layout S: size before start

`<<w:u8, head:bits(w), body:bytes(w max 2)>>`. The size, the start and the end of `body` all fall due at `w`.

| Input | `parse` result | Shows |
|---|---|---|
| `03` | `Bad (Length, 0)` | 3 is above 2, and `body` would start at bit 11; the size is checked before the start |
| `02` | `Bad (Alignment, 0)` | The size passes and the start fails: `body` would start at bit 10 |
| `10` | `Bad (Length, 0)` | `body` would start on a byte boundary |
| `00` | `Done`, 8 bits | |

### Layout T: checks due at one field

`<<n:u8, 0:u8, h:bits(n), x:u16le, y:bytes(n max 1)>>`. Seven checks fall due at `n`, in this order: the size and the end of `h`, the start and the end of `x`, and the size, the start and the end of `y`.

| Input | `parse` result | Shows |
|---|---|---|
| No bytes | `Need 16` | |
| `02` | `Bad (Alignment, 0)` | Three errors compete. `x` would start at bit 18, `n` is above the `max` of `y`, and the literal has not arrived. `x` comes before `y`, and both come before the literal is awaited. |
| `02 FF` | `Bad (Alignment, 0)` | `Bad` is final; the wrong literal at bit 8 is never examined |
| `08` | `Bad (Length, 0)` | `x` starts at bit 24, so the size of `y` is reached |
| `00` | `Need 24` | Every field is placed: the extent is 32 |
| `00 FF` | `Bad (Literal, 8)` | |
| `00 00 34 12` | `Done`, 32 bits. `x` is 0x1234; `h` and `y` are empty. | |

### Layout U: start before end

`<<w:u8, n:u32be, h:bits(w), p:bytes(n)>>`. The fields are `w` at bits 0 to 8, `n` 8 to 40, `h` from 40 for `w` bits, and `p` after it. The start of `p` reads `w`. Its size and its end read `n`.

| Input | `parse` result | Shows |
|---|---|---|
| `01` | `Bad (Alignment, 0)` | `p` would start at bit 41; found with one byte |
| `01 0F FF FF FF` | `Bad (Alignment, 0)` | `p` would also end at bit 2,147,483,681, beyond `int`. The start check fell due a field earlier. |
| `00` | `Need 32` | |
| `00 0F FF FF FF` | `Bad (Length, 8)` | `p` starts at bit 40 and would end at bit 2,147,483,680 |
| `00 0F FF FF FA` | `Need 2147483600` | The longest `p` the layout allows ends at bit 2,147,483,640 |

### Remainders, the empty layout and large sizes

| Layout | Input | `parse` result |
|---|---|---|
| `<<>>` | No bytes, or `AB` | `Done`, 0 bits |
| `<<h:bits(0)>>` | `AB` | `Done`, 0 bits |
| `<<p:bytes>>` | No bytes | `Done`, 0 bits |
| | The bit `1` | `Need 7` |
| | `AB` | `Done`, 8 bits |
| | `AB` and the 3 bits `101` | `Need 5` |
| `<<a:u8, rest:bits>>` | The 3 bits `101` | `Need 5` |
| | `AB` and the 4 bits `1011` | `Done`, 12 bits. `rest` is 4 bits. |
| `<<n:u32be, _:pad(n)>>` | `00 02 00 00` | `Need 131072` |
| | `00 00 00 10 00 00` | `Done`, 48 bits |
| | `00 00 00 10 00 01` | `Bad (Padding, 32)` |
| | `7F FF FF DF` | `Need 2147483615` |
| | `7F FF FF E0` | `Bad (Length, 0)`: the end does not fit `int` |
| | `80 00 00 00` | `Bad (Length, 0)`: `n` does not fit `int` |
| `<<n:u32be, p:bytes(n)>>` | `0F FF FF FB` | `Need 2147483608` |
| | `0F FF FF FC` | `Bad (Length, 0)` |

### Views off a byte boundary

Layout H is the telemetry header alone, `<<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le>>`. It has no `bytes` field. The view is given by its owner's bytes, its bit offset and its bit length.

| Owner | View | Layout | `parse` result |
|---|---|---|---|
| `53 80` | Bit 1, 8 bits | `<<0xA7:u8>>` | `Done`, 8 bits |
| `D3 FF` | Bit 1, 8 bits | `<<0xA7:u8>>` | `Done`, 8 bits |
| `53 80` | Bit 1, 8 bits | `<<x:bytes(1)>>` | `Bad (Alignment, 0)`: the input cannot lend bytes |
| `14 E8` | Bit 3, 11 bits | H | `Bad (Literal, 8)` |
| `F4 EB` | Bit 3, 11 bits | H | `Bad (Literal, 8)` |
| `14 E6 A0 00 7F DF E0` | Bit 3, 48 bits | H | `Done`, 48 bits. Flags 21, length 3, temperature −2. |
| `F4 E6 A0 00 7F DF FF` | Bit 3, 48 bits | H | The same |
| `F4 E6 A0 00 7F DF FF` | Bit 3, 48 bits | Telemetry | `Bad (Alignment, 0)` |

The 11 bits of the fourth and fifth rows are `A7` and `010`; the 48 bits of the last three are `A7 35 00 03 FE FF`. In each pair the bits around the view are zeros in one owner and ones in the other. The test places the same bits at every offset from 0 to 7.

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
| 9 | One `emit`, then `Buffer.buildInto (w, <<>>)`, returned | `Ok ()`, `Ok ()` | 9 | Sealed: the frame |
| 2 | The nested append of [A failed append](#a-failed-append), returned | `Ok ()` inside, `Ok ()` outside | 2 | Sealed: `01 02` |
| 1 | The nested append, ignored, then `Ok ()` | `Ok ()` inside, `Err Full` outside | 1 | Sealed: `01` |
| 0 | The nested append, returned | `Err TooLarge` inside and outside | 0 | Discarded |
| 16 | `emit` with `flags` 40 | Fault `Overflow` | | Discarded |
| 0 | `emit` with `flags` 40 | Fault `Overflow`, not `Err TooLarge` | | Discarded |

| Builder | Operands | Result |
|---|---|---|
| `<<x:i13, y:u3>>` | `x` −4096, `y` 5 | `80 05` |
| | `x` 4095, `y` 0 | `7F F8` |
| | `x` 4096, or `x` −4097 | Fault `Overflow` |
| `<<d:bytes(n)>>` | `d` of 3 bytes, `n` 2 | Fault `Bounds` |
| | `d` of 3 bytes, `n` −1 | Fault `Bounds` |
| | `d` of 3 bytes, `n` 268,435,456 | Fault `Overflow`: the end is checked before the length |
| `<<a:bytes(m), b:bytes(n + 1)>>` | `m` −1, `n` 2,147,483,647 | Fault `Overflow`, raised by `n + 1` in the first step |
| | `m` −1, `n` 0 | Fault `Bounds`, for the size of `a` |
| `<<a:bytes(m), b:bytes(n div z)>>` | `m` −1, `z` 0 | Fault `DivideByZero` |
| `<<f:u5, _:pad(3), d:bytes(n)>>` | `f` 40, `n` −1 | Fault `Overflow`: the first field fails first |
| `<<d:bytes(n), f:u5, _:pad(3)>>` | `n` −1, `f` 40 | Fault `Bounds` |
| `Bytes.buildIn (r, <<1:u8, d:bytes>>)` | `d` `10 20` | `01 10 20` |
| `Bytes.buildIn (r, <<_:pad(8)>>)` | | `00` |
| `Bits.buildIn (r, <<5:u3>>)` | | 3 bits, stored as `A0` |
| `Bytes.buildIn (r, <<5:u3>>)` | | Compile error: not whole bytes |
| `Bytes.buildIn (r, <<h:bits(w)>>)` | `h` of 3 bits, `w` 3 | Fault `Bounds`: not whole bytes |
| `Bytes.buildIn (r, <<h:bits(w), d:bytes(n)>>)` | `h` of 3 bits, `w` 3, `d` of 1 byte, `n` 1 | Fault `Bounds`: `d` would start at bit 3 |
| | `h` of 1 bit, `w` 1, `n` 268,435,456 | Fault `Bounds`: the start is checked before the end |
| `Bits.buildIn (r, <<x:pad(4), y:u4>>)` | | Compile error: `pad` takes `_` |
| `Bytes.buildIn (r, <<_:u8>>)` | | Compile error: the field has no value |

## Tests M7 derives

Each test is paired with a seeded fault that it must catch. The seed is planted in the code under test, the test is seen to fail, and the seed is removed.

| Test | Passing case | Seeded fault it catches |
|---|---|---|
| Vectors | Every row of the telemetry table gives its result, in the evaluator and in the compiled parser | The size of `body` checked when the cursor reaches `body`: `A7 35 02 01` gives `Need 16` |
| Split points | The three split tables above, at every k | `Need` reported to the end of the current field: k = 8 gives 3. The extent not extended when the length completes: k = 32 gives 16. |
| Incomplete field | `0101` gives `Need 44`; `A7` and `010` gives `Bad (Literal, 8)` | A literal compared on the bits present: `Bad (Literal, 0)`. The presence of a 3-bit field tested in whole bytes: `A7` and `010` gives `Need`. |
| Competition | Every row of layouts R, S, T and U | The size of `body` checked when the cursor reaches `body`: `0A F3` in layout R gives `Bad (Padding, 8)`. Start before size: `03` in layout S gives `Bad (Alignment, 0)`. All sizes before all starts: `02` in layout T gives `Bad (Length, 0)`. End before start: `01 0F FF FF FF` in layout U gives `Bad (Length, 8)`. No start check at run time: `02 03` in layout R gives `Need 11`. The end computed with wrapping arithmetic: `00 0F FF FF FF` in layout U does not give `Bad`. |
| Finality | For generated layouts, with and without a final unsized field, and generated inputs: extending an input that gave `Bad` gives the same `Bad`; after `Need k` no extension shorter than k gives `Done`; without a final unsized field, extending an input that gave `Done` gives the same `Done`; the offset of every failed check is the start of a field that the input holds whole | An offset computed from the input length instead of the field start. An unsized `bytes` on a partial byte reported as `Bad`: its extension gives `Done`. |
| Remainders | Every row of the remainder table | The empty layout treated as an error: `<<>>` gives `Need`. The whole-byte test of an unsized `bytes` removed: one bit gives `Done`. |
| Views | The view table, and the same bits at every offset from 0 to 7 in owners padded with zeros and with ones | A field loaded without its mask: the flags of the row with ones differ. Alignment counted in the owner: layout H at offset 3 gives `Bad (Alignment, …)`. The test of the input removed: the telemetry layout at offset 3 gives `Need 24`, on the way to a `bytes` value off a byte boundary. |
| Reference function | The compiled parser and the evaluator agree with an independent function that lists the checks of a layout, sorts them by the order rule and runs them, on generated layouts and inputs | Any of the seeds above, on layouts no table lists |
| Whole match | `receive` accepts the first vector and rejects the fourth for its trailing byte; `<<>>` matches only the empty subject | The trailing-input check removed: the fourth is accepted |
| Static checks | Every row of the table in [Static checks](#static-checks) and every compile error of the segment and builder tables is refused with its diagnostic; the row with `f` always 40 compiles and faults | A range check moved to compile time after constant propagation: that row is refused. The static start check dropped: `<<x:u1, n:u8, p:bytes(n)>>` compiles. |
| Segments | Every legal pair of the segment table round-trips: the builder of a pattern's text rebuilds the bytes the pattern matched | `_:u8` accepted in a builder and written as zero |
| Builder bytes | The builder table and the frame, into a region, the heap and the test writer | Big and little endian exchanged: `FF FE` in place of `FE FF`. Fields packed from the low bit: `A9` in place of `35`. |
| Builder faults | Each fault row of the builder table, with the fault named; nothing is written before the fault | The range check removed: `flags` 40 gives `Ok ()` and a wrong byte. Sizes computed in the check step: the first `<<a:bytes(m), b:bytes(n + 1)>>` row gives `Bounds`. Length before end: the 268,435,456 row gives `Bounds`. |
| Fault before room | Capacity 0 and `flags` 40 give `Overflow` | Room tested before the checks: `Err TooLarge` |
| Appends | Every row of the writer table, with `Buffer.written` and the sealed bytes, in the evaluator and the VM | The count advanced before the room test: the fifth row seals 18 bytes. `Full` reported where `TooLarge` belongs: the third row gives `Err Full`. The room tested before the operands are evaluated: the outer append of the nested case at capacity 1 returns `Ok ()`. |
| Interrupted append | An append that copies 200 bytes is stopped at every step boundary: the provider sees a count of 0 and discards the block. Paused and resumed at every step boundary, it seals the same 200 bytes. | The count advanced with each chunk: a stop after the first chunk leaves 64 counted bytes |
| Padding work | `<<n:u32be, _:pad(n)>>` with `n` 4,096 and 512 zero bytes gives `Done` in 8 chunk steps, none over 64 bytes; with the last bit set it gives `Bad (Padding, 32)` after the same steps; pausing at every step boundary gives the same results. A builder of `_:pad(n)` with `n` 4,096 writes 512 zero bytes in 8 steps. | The padding examined in one step: a step covers 512 bytes |
| Parse counts | Parsing the first vector compares the input length at most twice, reads at most five integer fields and no byte of the body, and allocates nothing; the parser is `@noheap` | The combined comparison removed: six comparisons. The body touched while matching: three more bytes read. |
| Build counts | Building the 9-byte frame into the test writer writes 9 bytes once and allocates nothing | The payload copied through a temporary: 12 bytes written, or one allocation |

The outcome of an append is a function of the capacity, the count and the length of the value, so the evaluator computes it from the capacity the provider states. It is not an input taken from the run of the VM.

The test writer of M7 is a provider of the writer interface: a scoped operation of the test host that hands its callback a writer over a preallocated block of a stated capacity and gives the test the callback's result, the count and the sealed bytes, or the count at which the block was discarded. It uses nothing a device writer does not.

## Where the design records this

| Place | Content |
|---|---|
| Section 4, Failure model | Each operation declares its own error datatype. The `Bounds` row names the builder checks. |
| Section 7, Syntax | The legal pairs of term and format. A builder binds nothing. Sizes and their validity. Static checks. Byte boundaries; `bytes` values lie on the byte boundaries of their owner. |
| Section 7, Matching a complete value | The checks are those of `parse`; their order cannot be observed. The empty pattern. |
| Section 7, Parsing a prefix | The table of checks, the one rule for offsets, the order rule, the known extent, the remainder, the input, the properties. |
| Section 7, Fragmented input | The two rules that bind every transport. |
| Section 7, Lowering | The schedule fixed at compile time; the two bounds; extraction; the work of one step. |
| Section 7, Construction | Evaluate, check, write; the table of faults and its order; `Buffer.buildInto` returns `Ok ()`. |
| Section 7, Writers | The writer record, `Buffer.buildError`, the three outcomes of an append, where a failed append begins, what holds for every admitted image, the callback's result, the deadline. |
| Section 7, Worked example | The vectors and the split of the first row; `emit` names `Buffer.TooLarge`. |
| Section 13, Output | The callback's result type, its global result, the fault of an expired writer, and a pointer to section 7. |
| Section 20, G9 row | The questions the gate settles. |

Not edited with this note, and left to the coordinator: Appendix A, which lists changes by draft; the G9 row and the M7 items of the implementation plan, which name less than the gate settles; the sections that other gates own and that this note places obligations on, listed next.

## What other gates own

Each entry states what this note relies on or requires. Those marked as obligations are new with this note and are tracker items below.

- **G5.** A writer as a scoped capability with a strict origin, whatever its representation, and a global result for every scoped callback (design section 5). This note relies on it for "no stale alias can write later" and for the error of a writer callback. *Obligation:* negative cases for a writer that leaves through the error of its callback, `fn w => Err w` and an error that holds a closure over `w`. The test writer of M7 gives the test the callback's result, so the same rule covers it.
- **G3 and G4.** The frame record of a scoped call and its cleanup record, by which a block is discarded when a process ends inside a writer callback. *Obligation:* the writer record and the state of a paused write, such that the three statements of [Any admitted image](#any-admitted-image) hold: the record alone holds capacity, count, reserved room and write position; the count is set only to the write position; a resumed write is tied to the same record and re-reads its sources through their owners. *Obligation:* design section 6 states the two view invariants that section 7 uses: a view lies inside its owner, and a `bytes` value has an offset and a length that are multiples of eight.
- **M7.5, the builder instructions.** *Obligation:* every builder instruction has an outcome for every value of its slots; each way a hand-assembled image can depart from the compiler's sequence (a write with no room reserved, a write past the room, a completion with the write unfinished, a writer named after its scope closed, a resumed write whose slots changed) has one stated outcome, which is a verifier refusal, a fault, or a result under which the three statements still hold, with a forbidden sample or a test for each; an append is stopped at every chunk boundary in the tests. The cost table names the examination and the zeroing of padding beside bulk movement, under the same chunk rule (design section 11).
- **G7b.** `Tx.send`: what it does with a sealed block of length zero, what it returns to its caller, the deadline of a writer, sanitizing of reused blocks. The transport's two-span cursor and ring. *Obligation, lifetime:* a field bound from a transport's input denotes the same bits for as long as it can be used, so the transport does not commit, discard or refill bytes that a usable view can still reach; the gate settles whether the input is lent for a scope or kept by another ownership rule, and how a `bytes` field that lies in two spans is one view. The split-point test gains a commit and refill case. *Obligation, reassembly:* a transport declares the longest frame it reassembles and compares the extent `Need` asks for with it before it waits or reserves; over the bound it discards or resynchronizes within a stated byte and work budget; repeated parsing is charged to the receiving app. *Obligation:* the `LoanExpired` row of the fault table in design section 4 names loans only, and section 13 ends a process whose writer is held past its deadline with the same fault.

## Answers to the external review

The review is `records:reviews/2026-12-15-gpt-6.3-astra-g9.md@d813711`. Its verdict was that the note needed another draft. Each finding is answered here with the rule that settles it, or with the reason it is declined or the gate it goes to.

| Finding | Answer |
|---|---|
| H1. One place check can fail in two ways | Accepted. Start and end are separate checks with their own read sets and due fields, ordered size, start, end ([Checks](#checks-and-what-each-reads)). The end is tested as n ≤ (M − s) div u, with no product. [Layout U](#layout-u-start-before-end) has the review's example. A builder checks in the same order, start (`Bounds`) before end (`Overflow`), with a vector for each; the alignment of the destination's end is the Whole check, made once after the last field. |
| H2. Builder size evaluation and size checking disagree | Accepted. The first step evaluates every size completely and raises the fault of its expression; the second step checks only the results. A term is evaluated before the size of its segment. The review's example and two more are in the builder table. |
| H3. The lowering rule cannot perform partial-byte reads | Accepted. Presence is counted in bits of the subject and storage in bytes of the owner; fields are extracted by shift and mask; byte boundaries are counted from the first bit of the subject ([Bits and bytes](#bits-and-bytes)). An unaligned `bytes` result does not exist: a `bytes` value lies on the byte boundaries of its owner, and a `bits` input that cannot lend whole bytes gives `Bad (Alignment, 0)` to a layout with a `bytes` field. The view table and the test at eight offsets follow the review. |
| H4. The stated source-order consequence contradicts the rule | Accepted. The rule stands, the misleading consequence is replaced by three exact ones ([What Bad reports](#what-bad-reports)), and [layout T](#layout-t-checks-due-at-one-field) is the review's vector. One part is answered differently: the review asked for a statement that an offset can lie beyond the input. Under the one rule for offsets it cannot, because every offset is the start of a field the parser has taken. |
| H5. The builder grammar does not define the well-typed builders | Accepted. [Names and types](#names-and-types) has the table of legal pairs and the verdict on each form the review lists. The three questions the review found open are decided (design section 20, Decisions recorded). Two narrow readings in the table are put to the owner below. |
| M1. Known extent is not the shortest frame | Accepted. The claim is removed, and `Need` can grow, not must ([Known extent](#known-extent)). |
| M2. Unrestricted operands break the failed-append guarantee | Accepted, and the owner's decision stands. The guarantee covers the second and third steps; the nested case is worked for three capacities and tested ([A failed append](#a-failed-append)). |
| M3. The two writer errors overlap | Accepted. The three conditions are disjoint, and the record keeps 0 ≤ count ≤ capacity with a capacity that fits `int`. |
| M4. Compile-time failure depends on the compiler's reasoning | Accepted. A check is static when everything it depends on is a constant by syntax; nothing else is a compile error ([Static checks](#static-checks)). `<<x:u1, n:u8, p:bytes(n)>>` is a compile error, because the start of `p` is a check of its own that reads no field. |
| M5. Zero-progress parsing and remainder fields | Accepted in part. The empty layout consumes 0 bits. `Bad` is final for every layout, because an unsized `bytes` on a partial byte is `Need`; remainder layouts have their own tests. Declined: a place for the progress check. The language has no repeating parser, so the sentence that rejected one had nothing to apply to, and it is removed ([question 2](#questions-for-the-owner)). |
| L1. Fault table and error type incomplete | Accepted. The `Bounds` row names the builder checks. The error type of an append is `Buffer.buildError`; the review's placeholder stood for a single resource error type, which the design does not have. An expired writer ends the process with `LoanExpired` (sections 7 and 13); the wording of that row in section 4 goes to G7b. |
| L2. The fixture expresses the previous `Need` rule | Tracked as `telemetry_need_per_extent`: the expectation and the reference parser of `test_bytes.rb` change together, after the owner accepts this note. |
| S1. Writer safety needs an untrusted-image invariant | Accepted for the invariant, which design section 7 states for every admitted image ([Any admitted image](#any-admitted-image)). The representation, the verifier cases and the test that stops an append at every chunk go to M7.5 and to G3 and G4, as the review proposes. |
| S2. Variable-width padding has no bound on work per step | Accepted. Padding is examined and zeroed in chunks of at most 64 bytes, charged and resumable ([Concurrency and failure](#concurrency-and-failure)), with the three tests the review names. |
| S3. A fragmented result needs a lifetime contract | The obligation is stated in design section 7, Fragmented input, and handed to G7b with the commit and refill case. |
| S4. An unbounded `Need` can exceed every transport | The parser's semantics stand. Design section 7 says that `Need` is no promise of storage and requires a declared reassembly bound of every transport; the mechanism goes to G7b. The review's vector is in the remainder table. |
| S5. Callback errors need the same escape protection | The rule exists: the result of every scoped callback is global (design section 5), which covers the error. The negative cases for both forms go to G5. |
| Cut 1. Keep the VM-owned count and unit result | Kept. |
| Cut 2. One definition of parse order | Done: the order rule, and three consequences stated as consequences. |
| Cut 3. Precompute the check schedule | Done: design section 7, Lowering, fixes the schedule at compile time. |
| Cut 4. Keep known extent without the two claims | Done. |
| Cut 5. Remove the exact six-field-read requirement | Done. The counting tests state upper bounds, and a borrowed payload is not read. |
| Cut 6. Build functions as the sole destination syntax | Decided by the owner. |
| Cut 7. `div` and `mod` in sizes with an explicit failure mapping | Decided by the owner; the mapping is in [Sizes](#sizes) and [Evaluate, check, write](#evaluate-check-write). |

Three rules go beyond what the review asked, because each removes a special case the review exposed: the offset of `Alignment` follows the one rule for offsets (H4), an unsized `bytes` on a partial byte is `Need` (M5), and the start check reads only `bits` and `pad` sizes (M4). The reasons are in [Decisions and reasons](#decisions-and-reasons).

## Questions for the owner

Decided (design section 20, Decisions recorded), and this note is written under all three: the operands of a bit builder may be any expression; a size uses `+`, `-`, `*`, `div` and `mod` on `int`, with no call and no conversion; a builder reaches a region only through a build function.

Open. Each parks only the slice it names; M7.1 implements the rest of the segment table.

1. **Is a byte-string literal a legal term?** The grammar says `literal` and the design shows only `0xA7:u8`. Options: (a) a literal is an integer literal, and takes an integer format; (b) a byte-string literal is also a term of a `bytes(n)` field, matched in a pattern and written in a builder. Recommendation: (a). No example or corpus program uses the form, a builder can already name a byte-string constant as a variable, and (b) can be added later without changing anything else.
2. **Is a layout that can consume nothing an error?** The design said "a repeating parser that makes no progress is rejected", and the language has no repeating parser. Options: (a) no rule: `Done` can consume 0 bits, and a loop over `parse` is the program's own; (b) a compile error for a `parse` whose layout can match zero bits. Recommendation: (a). Option (b) would reject the layouts whose fields can all be empty: the empty layout, those with only zero-width fields, and those that are only a remainder, such as `<<rest:bits>>`. They are rare and harmless outside a loop, and the rule would need a definition of "can match zero bits" over size expressions.

## Tracker items

For the coordinator to file; tracker files are outside this note's change.

1. `g9_binary_data_writers`, update: the note is revised after the external review (`records:reviews/2026-12-15-gpt-6.3-astra-g9.md@d813711`) and waits for the owner's review of the revision and of the two questions above. The line taken from the G1 note is answered: byte alignment is an invariant of the type `bytes`, and the run-time test in `GET8` stays as the outcome for a view that no compiled program makes.
2. `telemetry_need_per_extent`, update: the expectation and the reference parser of `spec/bytes/test_bytes.rb` change together.
3. `resource_error_type_unnamed`, close as done: there is no single type; design section 4 states that each operation declares its own error datatype, and section 7 names `Buffer.buildError`.
4. `bounds_fault_row_builders`, close as done: the `Bounds` row of design section 4 names the builder checks.
5. `two_span_parse_test_home`, update: the test also covers a commit and refill while a view of the committed input is held (G7b).
6. New, `writer_record_any_image_invariant`, area `runtime`, high, for G3, G4 and M7.5: the writer record and the builder instructions keep the three statements of "Any admitted image" for every admitted image; a verifier refusal or a fault for each departure from the compiler's sequence; an append stopped at every chunk boundary.
7. New, `transport_view_lifetime_across_commit`, area `runtime`, high, for G7b: a view bound from a transport's input stays true; no commit, discard or refill of bytes a usable view can reach; a `bytes` field that lies in two spans; the commit and refill test.
8. New, `transport_reassembly_bound_for_need`, area `runtime`, medium, for G7b: a transport declares the longest frame it reassembles and tests the extent `Need` asks for against it before it waits; bounded discard or resynchronization.
9. New, `writer_escape_through_callback_error`, area `project`, medium, for G5: negative cases for a writer that leaves through the error of its callback, `fn w => Err w` and an error holding a closure over `w`.
10. New, `view_invariants_unstated_in_section_6`, area `project`, medium, for G4: design section 6 states that a view lies inside its owner and that a `bytes` value has an offset and a length that are multiples of eight; section 7 relies on both.
11. New, `padding_work_cost_rows`, area `project`, low, for G2 and M7.5: cost profile 1 names bulk movement only; the examination and the zeroing of padding use the same chunks and need their rows when the binary families land.
12. New, `loan_expired_row_names_loans_only`, area `project`, low, for G7b: the `LoanExpired` row of design section 4 names loans only, and a writer held past its deadline ends its process with the same fault.
13. New, `byte_string_literal_terms`, area `project`, low, on the owner: byte-string literals as terms (question 1).
14. New, `zero_progress_parse_layout`, area `project`, low, on the owner: a layout that can consume nothing (question 2).
15. New, `parse_layout_static_frame_bound`, area `project`, low, idea (untested): a `parse` layout whose every variable size has a `max` has a longest frame known at compile time, which the build could compare with a transport's reassembly bound; the claim is settled by counting the `parse` layouts without a `max` in the M9b corpus.
16. New, `plan_wording_after_g9`, area `project`, low: the plan's G9 row and items M7.1, M7.4, M7.5 and M7.7 name less than the gate settles: static checks and the segment table (M7.1), padding as bulk work (M7.4, M7.5), the writer record under any admitted image (M7.5), views at eight offsets (M7.7).
