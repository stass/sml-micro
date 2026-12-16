# G9 · Binary evaluation order and the writer interface

This note settles gate G9 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M7. It fixes the order in which a parser checks its input and what it reports, which checks the compiler makes, which segments a pattern and a builder may contain, the phases of a build and how each can fail, the interface of a writer, how bits are read safely, how much work one step does, and what a pattern needs from a transport, so that M7 can be built and its wire vectors written from [design](../design.md) sections 7 and 13 alone. The rules are stated in the design; this note explains them, gives the reasons and the alternatives that were rejected, lists the vectors and tests M7 takes from them, and answers the two external reviews of the gate (`records:reviews/2026-12-15-gpt-6.3-astra-g9.md@d813711` and `records:reviews/2026-12-16-gpt-6.3-astra-g9-round2.md@14300bb`).

## Questions

Design section 20 and the tracker item `g9_binary_data_writers` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository. "First review" and "second review" are the two reviews of this gate named above.

| Question | Source | Answered in |
|---|---|---|
| When are the inputs of a size expression available? | N42 (`records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, section N42); section 3.2 item 1 of `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`; second review H1 | [The order rule](#the-order-rule) |
| Which of several competing errors is reported, and at which bit position? | The same two; first review H1 and H4; second review M6 | [The order rule](#the-order-rule), [What Bad reports](#what-bad-reports) |
| What does `Need` report for a prefix that ends inside a field? | Finding 3 of `spec/bytes/README.md`; the tracker item; first review M1; second review M1 | [Known extent](#known-extent) |
| Which checks does the compiler make? | First review M4; second review M4 | [Static checks](#static-checks) |
| What is a byte boundary, may a `bytes` field be cut from a `bits` value, and can a program observe where a value lies in its owner? | First review H3; second review H2 | [Bits and bytes](#bits-and-bytes) |
| How are bits read safely, also in an image that the compiler did not produce? | First review H3; second review S1; the G1 note, "GET8", which hands over the storage test of a view and the bytes of a loan | [Reading through a view](#reading-through-a-view) |
| Which segments are legal, what are the free variables of a builder, and which conversions may its terms use? | N42; first review H5 | [Names and types](#names-and-types) |
| In which order do the operands and the checks of a builder fail, and where is room taken? | First review H2; second review M4 and M5 | [Evaluate, check, write](#evaluate-check-write) |
| What are the result types of `Buffer.buildInto` and of a writer callback? | E4 (round 3, section E4); N24 (round 2, section N24) | [Result types](#result-types) |
| What does a failed append leave behind, and in which step does an append commit? | E4; first review M2 and M3; second review M3 | [A failed append](#a-failed-append) |
| What holds of a writer for an image that the compiler did not produce, and which process may use it? | First review S1; second review S2 | [Any admitted image](#any-admitted-image) |
| Which failures of a builder are faults and which are error values? | Needed to answer the precedence question for builders | [Faults, not error values](#faults-not-error-values) |
| What does a pattern need from a transport? | First review S3 and S4; second review S3 and S4 | [Input from a transport](#input-from-a-transport) |
| How much work is one step, and what does it cost? | First review S2; second review H3 and M2 | [Concurrency and failure](#concurrency-and-failure) |

The reference vector fixes one answer in advance. For the telemetry layout of design section 7, the four bytes `A7 35 02 01` give `Bad (Length, 16)`. The length field says 513 and the payload allows 512. A parser that checks each segment when its cursor reaches it would instead ask for the two bytes of the temperature, which lies between the length and the payload.

## What the questions rest on

The design the reviews read gave the syntax, three parse outcomes, four `Bad` reasons, five wire vectors and the builder functions. N42 found no general statement of when a size is checked, which error wins, or what offset a `Length` error carries. E4 found two result types for one value: `Buffer.buildInto` returned `Ok written`, a writer callback returned `Ok ()` and never a length, and the example `Tx.send (tx, done, fn w => Buffer.buildInto (w, <<…>>))` returned one as the other. The same text named `Builder.append` as a separate streaming interface, and the Basis list of design section 4 has no `Builder` structure.

The design gives each operation its own error datatype in its signature: `sendError` and `spawnError` in section 12. `Buffer.buildInto` had none. There is no single type of resource errors to name.

The byte fixture `spec/bytes/telemetry.txt` holds the five vectors and the line `boundaries 8 11 16 32 48 72`, which reads `Need` as the deficit to the end of the field a prefix ends in. No compiler or runtime code implements bit syntax; M7 writes the first.

Three parts of the design that other gates settled are used here as they stand.

- **The scheduler (design section 11).** The engine's work is a sequence of units. A unit costs between 1 and `MAXSTEP` = 16 fuel, its cost is known before it runs, and it runs only when its whole cost fits. A turn spends at most its credit, which is at most Q = 128 fuel, and a stop request is followed by a return within `POLL` fuel. Bulk movement, zero fill and padding scan cost 2 + ⌈bytes / 8⌉ per chunk. This note states its work in those terms and adds no rule to them.
- **Scoped calls (design section 13).** A writer scope is open from the step of its opening instruction to the step in which its closing instruction commits, which is later than the return of the callback. Only that instruction and the teardown of the process remove the scope's mark.
- **The owner function (design section 9).** The interpreter reaches the bytes of an owner only through one function, for the process that executes the step, and that function gives only initialized bytes that the process was given.

## The construction

Five constructions answer the questions.

**Parsing: every check waits for the fields it reads, and for nothing else.** A layout is a list of fields. Each field has at most five checks, and each check reads a known set of fields. The parser takes the fields in source order and makes each check as soon as the last field it reads has been taken. The first check that fails is the result. Nothing ranks the reasons against each other, and the offset of every `Bad` is the start of the last field its check reads. A check that reads no field is made by the compiler. The length check of the reference vector reads only the length field, so it is made when that field is complete, two fields before the payload it sizes.

**Bits and bytes: the type says which, and the owner cannot be observed.** A `bytes` value is a run of whole bytes of its owner, and a `bits` value is any run of bits. A `bytes` field is cut only from a `bytes` subject, so nothing asks at run time where a `bits` value lies in its owner. The result of a parse is then a function of the type of its input, its bits and their number. `Bad` and `Done` hold for every input that extends the one they were given for, and a transport may store an input at any address.

**Building: evaluate, check, write.** A build evaluates its operands, then checks every field, then asks the destination for room and writes. An operand that cannot be evaluated raises the fault of its own expression. Nothing is written before the third phase. A failed check is a fault. A destination without room is the only failure that the build itself reports, and only a writer reports it as a value.

**Writers: the VM owns the count, and the record belongs to one process.** A writer is a block of fixed capacity and a count of bytes that only a committed append advances, and that is only ever set to a position up to which the block has been written. The bytes counted are always exactly the appends that returned `Ok ()`. Sealing reads the count; the program never states a length. A writer value names its record only for the process that holds the writer's scope open.

**Reading: every load is tested on its own, and work comes in chunks.** Whether a field is present is counted in bits of the subject. Whether its bits can be loaded is tested for that load, in the step that makes it, against what the one owner function says the executing process may read. That a view lies inside its owner is an invariant of the compiler and not a test of the VM. A field is cut out of the bytes that hold it by shift and mask. No step does work that grows with a size taken from data: padding and payload copies proceed in chunks of at most 512 bits, and a chunk is one unit of the scheduler.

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

A **constant** is an integer literal or the name of a top-level `val` of an integer type. A check is **static** when everything it depends on is a constant. In a pattern that is a check that reads no field: a size that names only constants, the start of a field with no `bits` or `pad` field of variable size before it, the end of a field with no variable size up to it. The length of a builder is static when every size in it is and it has no unsized field.

A static check is made by the compiler, with the arithmetic of the run-time check, and a static check that fails is a compile error. Every other check is made at run time, whatever the compiler can work out about the values. Each row below has the verdict stated.

| Program | Verdict |
|---|---|
| `<<x:u1, n:u8, p:bytes(n)>>` | Compile error: `p` starts at bit 9. Its start check reads no field; only its end check reads `n`. |
| `<<n:u8, a:bytes(n), x:u1, b:bytes(2)>>` | Compile error: `b` starts one bit after a byte boundary whatever `n` is, because `a` holds whole bytes |
| `<<p:bytes(3 max 2)>>` | Compile error: a constant size above its `max` |
| `<<h:bits(k - 2)>>`, with a top-level `val k = 1` | Compile error: a constant size that is negative |
| `<<x:bytes(1)>>`, or the telemetry layout, over a `bits` subject | Compile error: a `bytes` field needs a `bytes` subject ([Bits and bytes](#bits-and-bytes)) |
| `<<w:u8, h:bits(w), p:bytes(1)>>` | Compiles. The start of `p` reads `w` and is checked at run time. |
| A builder with the term `f:u5`, where every call passes 40 | Compiles, and faults with `Overflow` when it runs. The compiler may warn. |
| A builder with the term `40:u5` | Compile error: a literal outside its field |
| `Bytes.buildHeap (<<_:pad(8168)>>)` | Compile error: 1,021 bytes, above the 1,020 of a heap byte string (design section 6) |
| `Bytes.buildHeap (<<_:pad(n)>>)`, with `n` 8,168 | Compiles, and faults with `ObjectTooLarge` when it runs |

The compiler may leave out a run-time check that it can show to pass. That changes no result; it changes the fuel the code spends, as every choice of the compiler does. It never turns a run-time failure into a compile error: which programs compile is decided by the rule above and by nothing an optimizer knows.

### The order rule

Every size, start and end check that is not static has a **due field**: of the fields it reads, the one that comes last in the layout. The parser takes the fields in source order.

1. To take a field, it tests presence. If the input does not reach the end of the field, the result is `Need`. Otherwise it checks the content and gives the binder its value. The end of the field is known by then, because its end check reads only fields before it.
2. After it has taken a field, it makes every check that is due at that field: in the source order of the fields the checks belong to, and for one field in the order size, start, end.
3. When no field is left, the result is `Done` with the end of the last field, which is 0 for a layout with no field.

The first check that fails gives the result.

**One calculation gives the order**, once, when the layout is compiled, in one pass over the fields.

- The compiler resolves the names of each size. The due field of a size check is the greatest field position among the binders that the size names, wherever in the expression they stand and however often. A constant names no field, and a size with no binder is static.
- It keeps two running maxima along the layout. The one over the sizes of the `bits` and `pad` fields gives the due field of each start check, and the one over all sizes gives the due field of each end check.
- It emits every check into the group of its due field, in the source order of the fields the checks belong to, and for one field in the order size, start, end.

Nothing is sorted or searched at run time, and no check runs before a binder that it reads has its value. The due field is not the last name written in a size: in `<<a:u8, b:u8, p:bytes(b + a max 1)>>` the size ends with `a` and is due at `b`, the later of its two fields ([Operand order](#operand-order)).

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

A field is **placed** when its end check has passed. The placed fields are always a run from the start of the layout, because the end check of a field reads everything that the end checks before it read. The **known extent** is the end of the last placed field. `Need k` reports the known extent, as it stands when the first incomplete field is met, less the length of the input.

For the telemetry layout the known extent is 48 bits until the length field is taken and 48 + 8n bits afterward. An 8-bit prefix therefore gets `Need 40`, and a 32-bit prefix of a frame with a 3-byte payload gets `Need 40` as well. The second of these is where a parser that compares once goes wrong: the input of 32 bits is short of the extent of 48 by 16, the length field is nevertheless complete, taking it moves the extent to 72, and the first incomplete field is the temperature. The answer is 72 − 32, and a deficit kept from the first comparison would be 16.

The known extent is a lower bound on the frame, and it is not the length of the shortest frame the fields taken so far allow. In [layout R](#layout-r-errors-in-competition) the input `02` proves that `body` holds one byte, yet `body` lies behind `head`, whose size is not known, so the extent stays at 16 and the result is `Need 8`. `Need` can grow when a length arrives and does not have to: a length of zero adds nothing.

A final unsized field takes what is left of the input and is always present, and `Done` then consumes the whole input. What an unsized `bytes` field takes is whole bytes, because its subject is a `bytes` value and its start has passed the start check.

### What Bad reports

`Bad (reason, offset)` says that no input that extends this one can match. The offset is **the start of the last field that the failed check reads**: the field whose value settles the failure.

| Failed check | Reason | The field at the offset |
|---|---|---|
| Size | `Length` | The last field the size names |
| Start | `Alignment` | The last field named by the size of a `bits` or `pad` field before the misplaced field: the width that moves it off a byte boundary |
| End | `Length` | The last field named by a size up to and including the field's own |
| Content, literal | `Literal` | The literal's field |
| Content, padding | `Padding` | The padding field |

The parser has taken the field at the offset, so the offset of a `Bad` always lies inside the input, at the start of a field that the input holds whole.

Precedence among competing errors is the order rule and nothing more. Three consequences are easy to get wrong.

- A size, start or end check comes before the presence and the content of every field after its due field, even of a field that lies before the one the check belongs to. The reference vector is one case. [Layout T](#layout-t-checks-due-at-one-field) is another: its one-byte prefix `02` is rejected for the start of the fourth field while the literal in the second field has not arrived.
- Content checks are made in field order. `A7 55 02 01` has a wrong version and an oversized length, and the result is `Bad (Literal, 8)`: the version is taken, and fails, before the length field is.
- Among the checks due at one field, the order is by the field a check belongs to, then size, start, end. The start of an earlier field is tested before the size of a later one ([layout T](#layout-t-checks-due-at-one-field)), the size of a field before its start ([layout S](#layout-s-size-before-start)), and the start of a field before its end, whether the two are due at different fields ([layout U](#layout-u-start-and-end-due-at-different-fields)) or at the same one ([layout W](#layout-w-start-before-end-at-one-field)).

### Sizes

A size is written with names, integer literals, parentheses and checked arithmetic. A name has an integer type, of any width, and stands for its value, and the size is computed in `int` whatever the types of the names. `n - 4` with `n : u16` equal to 2 is therefore −2 and invalid, where `u16` arithmetic would wrap to 65534.

In a pattern a name is resolved once, when the pattern is compiled. A name that a binder of the pattern has is that binder, and the binder must belong to an earlier field: `<<p:bytes(n), n:u8>>` is a compile error, also when a constant `n` is in scope. Any other name is a constant.

Four decisions sit in those paragraphs.

- **One arithmetic for every size.** The design requires underflow and overflow of a size to be rejected, and unsigned arithmetic in the language is modular (design section 4). Sizes therefore cannot use the arithmetic of their binders' types. Computing in checked `int` gives one rule, and it lets `bytes(n)` take a `u16` binder in the pattern and an `int` variable in the builder of the telemetry example without a conversion.
- **A binder that does not fit `int` makes the size invalid.** A `u32` length of 2³¹ or more describes no view the runtime can hold.
- **A pattern size names only binders of its own pattern and constants.** The reason is that every size error at run time then has a length field to point at; a size over an enclosing variable would need an offset of its own kind. A program that needs such a size slices the input first.
- **A binder shadows a constant of its name, wherever it stands.** Otherwise moving a field behind the size that names it would silently change the size to the constant.

The operators are `+`, `-`, `*`, `div` and `mod` (design section 20, Decisions recorded). An operation overflows when its result, floored for `div` and `mod` (design section 4), does not fit `int`. The signed minimum divided by −1 overflows, and its remainder by −1 is 0, a valid size. An implementation that gets a remainder from a quotient tests before it divides. Every way a size can fail to be valid has one outcome: `Bad (Length, o)` in a pattern, and in a builder the fault of [Evaluate, check, write](#evaluate-check-write).

No limit of the app applies to a pattern size. A parsed field is a view of input that already exists, so its size is bounded by its `max`, by `int` and by the input, and the last of these gives `Need`, never `Bad`. A builder's limit is the room in its destination.

### Bits and bytes

**A byte boundary is counted from the first bit of the subject.** It is a position that is a multiple of eight. The start check of a little-endian integer or a `bytes` field uses that count and nothing else.

**A `bytes` value is whole bytes of its owner, in one piece.** Its bit offset in its owner and its bit length (design section 6) are multiples of eight, and it is contiguous. This is an invariant of the type, which every operation that yields a `bytes` value keeps, and it is what lets a copy, a driver or a native kernel take a `bytes` value as an address and a count. A `bits` value has any offset and any length.

**A `bytes` field needs a `bytes` subject.** A pattern with a `bytes` field over a `bits` subject is a compile error. The diagnostic names the two ways to write it: `bits(8 * n)` for the field, or a match of the `bytes` value that the bits were cut from. With that rule the start check says everything about the place of a `bytes` field. The subject lies on the byte boundaries of its owner because of its type, the field starts on a byte boundary of the subject because its start check passed, and so the field lies on the byte boundaries of the owner. No test at run time looks at the owner.

**Bits become bytes only through a build.** A build copies its operands, so `Bytes.buildIn (r, <<h:bits>>)` makes bytes of a `bits` value of whole bytes, wherever `h` lies. No operation yields a `bytes` value that shares storage with a `bits` value. The other direction is free: a `bytes` value converts to `bits` without a copy.

**So the place of a value in its owner cannot be observed.** What a match, a parse or a build makes of a `bytes` or a `bits` value depends on its type, on its bits and on their number. The eight bits `A7` give the same result as the whole of the owner `A7` and as the view at bit 1 of the owner `53 80` or `D3 FF`. `<<_:u7, p:bits(8)>>` matches the same fifteen bits at bit 1 of the owner `00 A7` and at bit 2 of the owner `00 53 80`. It binds a `p` at bit 8 of the first owner and at bit 9 of the second, both are the eight bits `A7`, and nothing a program does with `p` tells the two apart. A value can therefore be copied, sent in a message, or stored again by a transport, at another address and another bit offset, with no change in what a program computes from it.

### Reading through a view

**Presence** is logical. Before a field of w bits is read at cursor p, the code has established that w ≤ length − p, in bits of the subject. The 3-bit version field of the 11-bit input `A7` and `010` passes that test and is read.

**Storage** is tested for each load, on the bits that this load reads. It is never a test of a view as a whole. Every step that loads through a view resolves the owner in that step, with the one function that maps an owner word, for the process that executes the step, to what this process may read through it (design section 9). The function gives an extent of bits, or nothing.

| Owner | Extent |
|---|---|
| A finished byte object or a byte constant | All of its bytes |
| An independently built bit string | Its logical length. The unused low bits of its last byte are outside it. |
| A loan descriptor | The bytes that were lent, and no more, while the generation of the loan is live |
| A value under construction, null, a word that denotes no bytes of this process | Nothing |

A load reads its bits when all of them lie inside the extent, at positions computed without wrapping, and otherwise the step faults with `Bounds`. A load of bytes also requires an offset that is a multiple of eight, as `GET8` does (design section 9).

**Two operations are handed a view whole**, and they are named here because the G1 note asks for them apart: a native import, which takes a view as an address and a count (design section 13), and `send`, which copies a view into a message (design section 12). For each of them the one load is every bit of the view, so the test of that load covers the whole view, and a `bytes` view must then have a length of whole bytes as well. A view that fails is a `Bounds` fault at an import, and at a `send` the failure that section 12 states. Every other load is of one field or of one chunk of a bulk operation, and is tested by itself.

**The bits of an extent do not change while the process can read them.** An object is not written after the step that completes it. A transport does not write what it has lent, and bytes that a driver is still filling are not lent ([Input from a transport](#input-from-a-transport)). A match that is paused therefore reads the same bits when it goes on, and that is what makes its result independent of where it was paused. The execution contract claims nothing for bytes that change under a running process (the G1 note, "GET8"); under this rule no process reads such bytes.

**Making a view loads nothing and resolves nothing.** A field is cut from its subject by the presence test and one addition to the offset, which faults with `Bounds` if it wraps. The field is a part of its subject, so it reaches nothing that the subject does not reach.

**That a view lies inside the extent of its owner is an invariant of the compiler**, as it is that a `bytes` view is whole bytes. The VM tests loads, not views. Every operation of the language that yields a view keeps both: an owner taken whole, a slice, whose bounds are checked, a field, which is a part of its subject, and a build, which makes a new owner. In a compiled program the storage test therefore does not fail. In an image that the compiler did not produce, the three slots of a view can hold any words, and the two tests of each load are all that safety rests on.

Three views at offset 0 of the four-byte owner `11 22 33 44`, whose extent is 32 bits, show the two tests apart. They are the views of the G1 note, read here by fields as well as by `GET8`. A field that is absent gives `Need`, or rejects its clause in a `case`; `GET8` has no such result and faults with `Bounds`. The views of 24 and of 12 bits are ones a compiled program makes. The view of 40 bits is not.

| View | Load | Presence, in the view | Storage, in the extent | Outcome |
|---|---|---|---|---|
| 40 bits | Byte 3, bits 24 to 32 | Present | Inside | `44` |
| | Byte 4, bits 32 to 40 | Present | Outside | Fault `Bounds`, for a field and for `GET8` |
| 24 bits | Byte 2, bits 16 to 24 | Present | Inside | `33` |
| | Byte 3, bits 24 to 32 | Absent | Not tested | `Need 8` for the `x` of `<<_:bytes(3), x:u8>>`; `GET8` faults with `Bounds` |
| 12 bits | Byte 0, bits 0 to 8 | Present | Inside | `11` |
| | The 4 bits from bit 8 | Present | Inside | 2, the `b` of `<<a:u8, b:u4>>` |
| | Byte 1, bits 8 to 16 | Absent | Not tested | `Need 4` for the `b` of `<<a:u8, b:u8>>`; `GET8` faults with `Bounds` |

The outcomes below are for slots that no compiled program makes, and the binary instructions of M7 must have them.

| View | Operation | Outcome |
|---|---|---|
| The view of 40 bits above | `<<p:bytes(5)>>` | `Done`, 40 bits. Nothing is loaded, and `p` claims the same 40 bits: bytes 0 to 3 can be read through `p`, and byte 4 cannot. |
| | `<<_:bytes(4), x:u8>>` | Fault `Bounds` at the load of `x`. The skipped field loads nothing. |
| The same owner, offset 40, 0 bits | `<<>>`, or `<<h:bits(0)>>` | `Done`, 0 bits. An empty view loads nothing, wherever it claims to lie. |
| The 3-bit string `101`, stored as `A0`, offset 0, 8 bits | `<<x:u3>>` | `x` is 5 |
| | `<<x:u8>>` | Fault `Bounds`: the extent is 3 bits |
| Any owner, offset 2³² − 8, 16 bits | `<<_:u8, r:bits(8)>>` | Fault `Bounds` where `r` is made: its offset wraps |
| The four-byte owner, offset 4, 8 bits | A load of a byte | Fault `Bounds`: not on a byte boundary |
| Null, or the owner word of another process | Any load | Fault `Bounds` |

This is the rule `GET8` has (design section 9): each load is tested on its own, and a view that claims more than its owner gives reads the part that the owner gives and faults beyond it.

**Extraction.** A field is cut out of the bytes that hold its bits by shift and mask. Bits of those bytes that are not the field's never reach the result: the bits of a neighboring field, the bits of the owner before the first bit of the subject, and the bits after its last.

### Properties

An input **extends** another when it has the same type and begins with the bits of the other. The order rule and [Bits and bytes](#bits-and-bytes) give three properties, for every layout and every input, and the tests check each.

- **`Bad` is final.** If an input gives `Bad (r, o)`, every input that extends it gives the same `Bad (r, o)`. The parser makes the same checks in the same order on the longer input and stops at the same one.
- **`Need` is a lower bound.** After `Need k`, no input that extends this one by fewer than k bits gives `Done`. The known extent never shrinks as fields are taken, and `Done` requires the input to reach it.
- **`Done` is final** for a layout with no final unsized field, with the same bindings and the same bits consumed. With a final unsized field, an input that extends this one gives `Done` with the whole of it.

A `Bad` is also as early as fields allow: it is reported on the shortest prefix that holds every field the failed check reads.

`Done` can consume no bits: the layout with no field does, and so does a layout whose fields all have zero width. The language has no repeating parser, so nothing in the compiler or the runtime tests for progress. A program that loops over a stream advances by `used`, and a layout that can consume nothing needs its own way out of the loop.

In a `case` the same checks apply and a pattern with no final unsized field also requires that no input is left. Every failure rejects the clause, so the order of the checks decides neither which clause is selected nor what it binds, and a compiler may make the checks of a `case` in another order, as a decision tree does. The order it chooses is part of the compiled code: it decides how much fuel a rejected clause spends, and so where a quantum ends or a deadline falls (design section 11).

### Decisions and reasons

**A check is made when the fields it reads are complete.** Rejected alternatives:

- *Check each segment when the cursor reaches it.* This is the plain sequential lowering. It gives `Need 16` on the reference vector, and on a layout with a variable field between a length and the field it sizes it waits for that whole field before rejecting a length that was already known to be invalid.
- *Rank the reasons*, for example `Length` over `Literal`. A ranking needs every check evaluated before any result, says nothing about two errors of one reason, and makes the result on a prefix change as later fields arrive, which breaks the finality of `Bad`.
- *Settle the layout strictly in source order, ahead of reading.* This agrees with the rule whenever sizes name binders in the order of the fields they size. In `<<a:u8, x:bytes(a), b:u8, z:bytes(b), y:bytes(a max 4)>>` it delays the check of `a` against 4 until `b` has arrived. The rule chosen has no such exception and costs the same.
- *All sizes due at a field before all starts and ends due there.* It needs two passes over the later fields where the rule needs one, and it reports the size of a far field before the place of a near one.

**The due field is the greatest field position among the binders a check reads.** Rejected: *the last name written in the size.* The two agree for a size of one name. For `b + a` the last name is the earlier field, and the check would run before `b` has a value; for `n + k` with a constant `k` the last name is no field at all.

**Start and end are separate checks.** One place check with two ways to fail has two answers for `0F FF FF FF` in [layout W](#layout-w-start-before-end-at-one-field): the field starts off a byte boundary and would end beyond `int`. The two conditions read different fields in general, so they are two checks with two due fields, and the order rule orders them like any others.

**The start check reads only `bits` and `pad` sizes.** Rejected: *it reads every size before the field.* A byte-oriented layout such as `<<n:u16be, a:bytes(n), crc:u16le>>` would then carry a run-time alignment check that can never fail, and a layout such as the second row of [Static checks](#static-checks), which can never match, would compile. The narrower read set is also earlier: a misplaced field is found as soon as the width that misplaces it arrives.

**A field is tested only when it is complete.** Four bits `0101` cannot become `A7`, yet the result is `Need 44` and the literal fails when its byte is whole. Testing partial fields would make the bit the unit of every check and offset, for an error that arrives at most one field earlier.

**`Need` reports the known extent.** `spec/bytes/README.md` (Finding 3) lists three readings: to the end of the field the prefix ends in, to the next byte boundary, and to the known extent. The reasons for the third:

- *It is defined by the wire format, not by how the pattern is cut into segments.* `<<x:u16be>>` and `<<hi:u8, lo:u8>>` describe the same two bytes. On empty input the reading per field gives `Need 16` for the first and `Need 8` for the second. The known extent gives 16 for both.
- *It is the work a caller needs.* `parse` commits nothing and starts from bit 0 each time. A caller that waits for the bits `Need` names parses a telemetry frame twice after its first attempt, at 48 bits and at the end of the body. Under the reading per field it parses six times, once per field, and rereads every earlier field each time. Under the reading per byte it parses once per byte.
- *It is a quantity a transport can wait for.* The reading per field gives `Need 3` after the magic byte. A transport delivers bytes, so the caller would round up and wait for the next byte in any case.
- *It is what the sentence the fixture quotes describes.* "`Need` gives the deficit in bits to the next boundary the parser can know about; it can grow once a length field arrives" has a meaning only if the boundary is the furthest one known: per field, nothing grows when a length arrives.
- *It costs no error latency.* Which prefixes give `Bad` is the same under all three readings. A caller that wants an error at the earliest field parses whenever input arrives. `Need` is a lower bound for `Done`, not an instruction to wait.

The sentence "a fixed field reports a deficit to its end before its literal is tested", which the fixture read as support for the reading per field, orders presence before content inside one field. That order stands.

**One rule for every offset.** The reference vector fixes 16, the start of `n`, for an oversized payload, and not 48, the start of the payload: the length field is where the bad value is, and the start of the sized field is not always known when the size fails. The same holds for a misplaced field: its position follows from a width read earlier, and that width is the bad value. Rejected: *`Alignment` at the start of the misplaced field.* That offset can lie beyond the end of the input, and "the field at fault" would mean the cause for `Length` and the victim for `Alignment`. `Literal` and `Padding` report the start of their own field, which is the field their check reads; an offset to the first wrong bit would be the only offset finer than a field.

**Byte boundaries are counted in the subject, `bytes` values are whole bytes of their owner, and a `bytes` field needs a `bytes` subject.** Rejected alternatives:

- *Count boundaries in the owner.* The same bits would parse differently at different offsets of their owner, and a start check that reads no field would depend on the input after all.
- *Let a `bytes` value start at any bit of its owner.* Every consumer of bytes (indexing, bulk copy, `send`, a native kernel, an import that takes a buffer) would need a shifting path or a refusal of its own.
- *Allow a `bytes` field over a `bits` subject and test the subject at run time*, so that an input off a byte boundary of its owner gives `Bad (Alignment, 0)`. The bit offset of a `bits` value in its owner, modulo eight, is then part of what the value means. The 8-bit view at bit 1 of the owner `53 80` gives `Bad` under `<<x:bytes(1)>>` and the 9-bit value `A7` and `0`, which begins with the same bits, gives `Done`. The `p` of the two fifteen-bit views in [Bits and bytes](#bits-and-bytes) parses under `<<x:bytes(1)>>` in one program and fails in the other. `Bad` would be final only among inputs at the same offset, a transport that copies an incomplete frame to a fresh buffer could change what it means, and every copy, message and optimization that moves a `bits` value would have to keep its offset. The error would also have no field to point at, the one exception to the rule for offsets.
- *Fault when a `bytes` field is bound from a `bits` value off a byte boundary.* The offset of such a value can come from data, as in `rest` of `<<w:u8, h:bits(w), rest:bits>>`, so malformed input would end the process.

The rule chosen costs one thing: a program that holds only a `bits` value gets no `bytes` view out of it. It binds the field as `bits`, and where it needs bytes it builds them, which is a copy; or it matches the `bytes` value that the bits were cut from in one pattern, where a misplaced `bytes` field is a `Bad (Alignment, o)` at the width that misplaces it. The conformance test that splits the telemetry frame at every bit uses the layout as it is written for a `bits` subject ([Split points](#split-points)). The rule is a rejection of a form the grammar admits, so it is put to the owner ([question 3](#questions-for-the-owner)).

**Storage is tested at each load, and a view is not checked where it is made.** Rejected: *every operation that makes or accepts a view checks it against its owner.* In an image that the compiler did not produce, a view is three slots that ordinary instructions can fill, so no check at a making establishes anything about the views that exist; only the load is a place that every access passes. A check at the making would also fetch the metadata of an owner for a field that the program only passes on. Rejected as well: *a load faults when its view as a whole does not lie inside its owner.* The view of 40 bits over four bytes would then have two answers for its byte 0, a fault here and the byte itself under `GET8`. The rule chosen is the one `GET8` has: each load is tested on the bits it reads. That a view lies inside its owner stays what it is for the compiler, an invariant that its operations keep.

**Static means constant by syntax.** Rejected: *a check the compiler can decide is a compile error.* Which programs compile would then depend on inlining and constant propagation, and would change with the optimizer.

## Building

### Names and types

A segment pairs a term with a format. These pairs are legal, and any other is a compile error that names the form to write instead.

| Format | Term in a pattern | Term in a builder |
|---|---|---|
| `uN`, `iN`, with an optional `be` or `le` | A binder; `_`, which skips the field unread; an integer literal | A variable or a parenthesized expression of the binder's type; an integer literal |
| `bytes(size)`, `bits(size)`, with an optional `max` | A binder; `_` | A variable or a parenthesized expression of the type of the format, `bytes` or `bits`, whose length must equal the size |
| `bytes`, `bits`, in the last segment only | A binder, which gets the rest of the subject; `_` | A variable or a parenthesized expression of the type of the format, which is written whole |
| `pad(size)` | `_` only | `_` only |

The forms the grammar admits and the table does not:

| Form | Verdict |
|---|---|
| `_:pad(8)` in a builder | Legal: one zero byte |
| `data:bytes` as the last segment of a builder | Legal: all of `data`. The size is not stated, so no length check is made. |
| `data:bytes` before the last segment | Compile error, in a pattern and in a builder: state a size |
| `p:bytes(n)` or `p:bytes` in a pattern over a `bits` subject | Compile error: a `bytes` field needs a `bytes` subject; write `bits(8 * n)`, or match the `bytes` value |
| `x:pad(4)`, `0:pad(4)` | Compile error: padding has no value; write `_` |
| `_:u8`, `_:bytes(n)`, `_:bits(n)` in a builder | Compile error: the field has no value; write `_:pad(…)` for zeros |
| A bare literal with `bytes` or `bits` | Compile error: a literal is an integer literal ([question 1](#questions-for-the-owner)) |
| A parenthesized expression in a pattern | Compile error |
| A size that names a `bytes` or `bits` value | Compile error: a name in a size has an integer type |
| A size that names a binder of a later field | Compile error: a forward reference |
| A pattern with no `bytes` field whose subject has a type that inference leaves open | Compile error: annotate the subject as `bytes` or `bits` |

A pattern with no `bytes` field takes a subject of either type. Inference finds which, and a subject whose type stays ambiguous needs an annotation, as a numeric overload does (design section 4). The choice changes no result, because a `bytes` value and the `bits` value of the same bits parse alike under such a pattern.

A builder binds nothing. Every name in a term or a size is a variable of the enclosing scope, resolved as in any expression. The free variables of a builder are the free variables of its terms and sizes. This is the reading under which the telemetry builder of design section 7 is well formed: `n` comes from the enclosing `let` and appears in a term and in a size.

The term of an integer field has the type the same field binds in a pattern: the smallest of 8, 16, 32 and 64 bits that contains the width, with the field's signedness. `flags:u5` takes a `u8`, `x:i13` an `i16`, `(U16.fromInt n):u16be` a `u16`. The example already follows this: it converts `n` with `U16.fromInt` where an implicit conversion would have let it write `n:u16be`. The reason is the language's rule against implicit mixed-width arithmetic, and it gives a round trip: a builder takes the values a pattern of the same text binds. The unsized last field follows from the same round trip: the pattern `<<h:u8, rest:bytes>>` binds two values, and the builder of the same text writes them back.

No conversion is special to a builder. A term is an expression, and it uses the conversions of design section 4 with their own behavior: `fromInt` faults, `toU16` returns an option, `truncate` drops high bits. A parenthesized expression of type `bytes` is a term like any other, whatever the expression is. A size is not a term: it is computed in `int` as for a pattern, and its names may have any integer type.

A builder occurs only as the argument of a build function. "Every builder names its destination" (design section 7) leaves no place for a builder that is a value on its own, and `at` does not apply to one (design section 5).

### Evaluate, check, write

A build runs in three phases.

1. **Evaluate.** The destination and then the operands are evaluated once, into slots, as the fields of a tuple are: terms and sizes in source order, the term of a segment before its size. A size is evaluated completely here. A name of another integer type is converted to `int`, and the operators are the checked ones, so a size that cannot be computed raises the fault that the same expression raises anywhere: `Overflow` for a name that does not fit and for arithmetic that leaves `int`, `DivideByZero` for a zero divisor. A fault in this phase is the fault of the operand expression.
2. **Check.** The values the first phase produced are checked: the fields in source order, each for its size, its start, its end and its value, in that order, and then the value as a whole. The first check that fails is a fault. A static check has been made by the compiler.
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
| `Bytes.buildHeap` | Fault `ObjectTooLarge` or `HeapLimit` (design section 6); a compile error when the length is static and above 1,020 bytes |
| `Buffer.buildInto` | `Err TooLarge` or `Err Full`; the writer is as the third phase found it |

Precedence follows from the phases: an operand fault, then the first failed check, then the destination.

**Where room is taken.** For a writer the room is tested in the third phase and nowhere else. An append that would fault therefore never returns an error value, because `Err Full` has to mean that a valid value did not fit. A region is asked in the third phase as well. A build into the heap whose length is not static computes the length from sizes that have passed their checks, so it reserves in the third phase by necessity. A build into the heap of static length may take its room from the reservation of the straight-line group of allocations it stands in, which is made before the group (design section 6).

```sml
val a = Bytes.buildHeap (<<1:u8>>)
val b = Bytes.buildHeap (<<f:u5, _:pad(3)>>)
```

With `f` 40 the evaluator makes `a` and then faults with `Overflow`. The compiled code does the same, or, when the heap has room for one of the two objects only and the two builds share a reservation, it faults with `HeapLimit` before `a` is made. That is the contract of design section 5 for every resource fault: the VM agrees with the evaluator or stops earlier with a resource fault, and it never produces a different result. A resource fault is never a value, so no program can branch on which of the two it met.

**Slots.** Every operand keeps its slots, three for a view, from its evaluation until the write is complete. That is what "validation before any write" costs: a builder needs slots for all of its operands at once. A function whose builder needs more slots than a frame has is refused when it is compiled, with the diagnostic of every function that needs more than 256 slots (design section 9). A builder with 86 operands that are views needs 258 slots for them alone. The compiler does not evaluate an operand twice, write one before all are checked, or allocate to make room.

The split between the first two phases is what gives `Bytes.buildIn (r, <<a:bytes(m), b:bytes(n + 1)>>)` one answer. With `m` −1 and `n` the largest `int`, the first phase faults with `Overflow` at `n + 1`, and the negative size of `a` is never checked. With `m` −1 and `n` 0 the first phase completes and the second faults with `Bounds`.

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

- `Buffer.buildInto` returns `Ok ()`, `Err TooLarge` when the value is longer than the capacity of the block, and `Err Full` when it fits the block and is longer than the room left. The two errors mean what they mean for `send`: never, and not at this moment. A program that fills blocks with records needs the difference. After `Err Full` the same record fits an empty block of this capacity, and after `Err TooLarge` it fits no block of this capacity.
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

The writer record holds the capacity and the count, with 0 ≤ count ≤ capacity and a capacity that fits `int`. With n the length of the built value in bytes, the third phase of an append reads the count as it stands when that phase begins and has exactly one outcome.

| Condition | Result |
|---|---|
| n > capacity | `Err TooLarge` |
| capacity − count < n ≤ capacity | `Err Full` |
| n ≤ capacity − count | `Ok ()`, and the count grows by n |

A 9-byte value offered to an empty block of 8 bytes meets the first row only. An append of no bytes meets the third row on any writer.

**The commit step.** An append commits in one step, the step that completes its write. That step sets the count to the end of the value and gives the result `Ok ()`. Before it the count is what the earlier appends left, whatever has been written beyond it; from it on the count includes this append. An append that returns an error does so in the step that tests the room, which writes nothing. Hence the invariant: **the bytes counted are, at every moment, exactly the values of the appends that have committed, in the order in which they did.**

Two things can happen to a process between two steps, and they differ. A process is **paused** when its quantum runs out or the run returns to its host. Its state is saved and it goes on later at the same step boundary. A process is **ended** by a fault of its own, by the expiry of a scope it holds, or with its app. It runs no instruction again, and the teardown abandons its open scopes (design sections 11 and 13).

| Event | Count | Block |
|---|---|---|
| An append returns `Err TooLarge` or `Err Full` | As the third phase found it. The room is tested before any byte is written. | Still with the writer |
| An append faults in its checks | As the second phase found it | Discarded: the fault ends the process |
| The process is paused during the write | Unchanged until the commit step | Still with the writer; the write goes on |
| The process is ended before the commit step of an append | What the earlier appends left; bytes beyond it may have been written | Discarded, and sanitized before another app can use it (design section 7) |
| The process is ended after the commit step, before the closing instruction of the scope commits | Includes the append | Discarded: the operation is abandoned, whatever the callback returned (design section 13) |
| The closing instruction commits on `Ok ()` | | Sealed at the count |
| The closing instruction commits on an `Err` | | Discarded |

For an append of 200 bytes to an empty writer the write is four chunks, of 64, 64, 64 and 8 bytes. A process ended at any step boundary before the fourth leaves a count of 0. Ended between the fourth and the closing instruction it leaves a count of 200, and the block is discarded all the same.

**Where the guarantee begins.** "A failed append leaves nothing behind" is a statement about the second and third phases. The first phase evaluates the operands, and an operand may be any expression (design section 20, Decisions recorded), including an append to the same writer:

```sml
Buffer.buildInto (w,
  <<(case Buffer.buildInto (w, <<1:u8>>) of Ok () => 2 | Err _ => 3):u8>>)
```

The inner append is a complete append of its own. It commits before the outer one tests the room, and the invariant above holds throughout.

| Capacity | Inner append | Outer append | Count | Counted bytes |
|---|---|---|---|---|
| 2 | `Ok ()` | `Ok ()` | 2 | `01 02` |
| 1 | `Ok ()` | `Err Full` | 1 | `01` |
| 0 | `Err TooLarge` | `Err TooLarge` | 0 | None |

With capacity 1 the writer changes while the outer call runs, and the outer call returns an error. The byte was written by an append that returned `Ok ()`; the append that failed wrote nothing. An operand's effects are its own. They can change what the third phase finds, and they cannot change what it writes, because every operand has its value before the first byte is written.

The case the third review asked about: a first append succeeds, a second returns an error, and the callback ignores it and returns `Ok ()`. The block is sealed with the first append and nothing else. This is not a wrong result reported as right. Every byte sent was written by an append that succeeded, and the program was told which append did not.

Rejected alternative: *a failed append poisons the writer*, so that later appends fail and the scope discards the block whatever the callback returns. It protects a program that drops an error. It also forbids the one use a sequence of appends has, which is to add records until one does not fit and send the rest; that program would have to compute each record's size by hand before appending, repeating the layout the builder already states.

### Any admitted image

The rules above are rules of the source language, and the compiler keeps them. The safety of a block must not rest on that: the interpreter gives every instruction an outcome for every value of the slots it reads (design section 9), and the builder instructions are held to the same standard. For every admitted image, whatever instructions it executes, four statements hold.

- **Whose writer.** A writer value is resolved by one function, as an owner word is. For the process that executes the step, it gives the record of a writer whose scope this process holds open, and it gives nothing for any other word: the writer of another process, a writer whose scope has closed, also when its record or its block serves a later scope, a word that never named a writer. `Buffer.written`, the test of the room, every write and every step of a write that resumes resolve their writer in the step that uses it. An operation whose writer resolves to nothing faults, having read and written nothing. The closing instruction and the teardown of a process resolve no program value: they reach the record through the mark of its scope, which the program cannot write (design section 13).
- **Where it writes.** The VM writes to a block only at the position that its record holds, and inside the room that the record reserved for the append in progress. No instruction supplies a position or a count.
- **What is counted.** The count is only ever set to a position up to which every byte has been written, whole, through this record since the block was acquired. A block is sealed at the count, so no byte that an earlier holder left in the block is sent.
- **What it reads.** Every step of a write reads its sources through their views, by the rule of [Reading through a view](#reading-through-a-view), and resolves each again in the step that reads it. A value under construction is not a source: no owner word denotes a value that a build is writing until the step that completes it, so bytes that no build has finished are never read or copied, by the process that builds them or by any other.

The third statement is the one that prevents disclosure, and it is a property of the construction: a count that follows the write position cannot cover a byte that was not written. The first is what keeps one process out of the block of another. Without it a write could satisfy the other three, staying inside a reservation and advancing only over written bytes, and still land in a block that its process does not hold. A hand-assembled image can still complete an append early or leave one out. It then sends fewer of its own bytes, which hurts nobody else.

The representation of the record, how a writer value names it, the state a paused write keeps and the fault of each refusal are settled with the builder instructions of M7.5 and at the memory and ownership gates ([What other gates own](#what-other-gates-own)).

### The two ideas

**`unit_result_and_written`: confirmed.** Claim: `Buffer.buildInto` returns unit on success for every destination and `Buffer.written` reads the count; the telemetry builder and the `Tx.send` example typecheck unchanged under it. Evidence: the typing table above. The `Tx.send` example is well typed as it stands. `emit` keeps its shape and its result type, with one edit the claim did not foresee: it writes its error as `Buffer.TooLarge`, because the constructor belongs to `Buffer.buildError` and not to a type shared by all operations. The count has one copy, in the writer record.

**`count_result_discarded`: refuted.** Claim: `Buffer.buildInto` keeps its count result and a writer callback discards it explicitly; the same two examples settle which reads better. Evidence: with `Buffer.buildInto : local writer * <<…>> -> (int, Buffer.buildError) result`, `emit` is well typed, and the `Tx.send` example is not: its `fn` has type `local writer -> (int, Buffer.buildError) result` where the callback needs `(unit, 'e) result`. It has to become `fn w => Result.map (fn _ => ()) (Buffer.buildInto (w, <<…>>))` at every send. The returned count would also be the length of one append, while the sealed length is the total of all of them, so a program with two appends would hold two numbers called "written" that differ.

## Input from a transport

Design section 7, "Fragmented input", states what a pattern is owed by whatever delivers its input. Three decisions are behind it.

**The input of a pattern is one contiguous `bytes` view.** A pattern matches a value, and a `bytes` value is an address and a count. A transport that holds its input in a ring or in several spans makes it contiguous before it lends it, and in 0.1 it does so by copying: the adapter of a driver copies what the device produced into a pool block and lends the block (design section 13, "Streams and DMA"). No split is visible to a program, so the result of `parse` cannot depend on one. Rejected: *a cursor over two spans that a pattern reads directly.* The body `10 20 30` of the first telemetry vector, stored with `10` at the end of one span and `20 30` at the start of the other, has no address and count, so either the `bytes` field is not a `bytes` value or every consumer of bytes learns about owners in pieces. Nothing in 0.1 lends storage that is not contiguous: lending a span of a DMA ring directly is later work in section 13, and an owner in pieces belongs with it.

**Views stay true because they are local.** The input is lent for a scope, and a field bound from it is a view that is local to that scope (design section 5). While the scope is open the transport neither writes the lent bytes nor drops or refills them; when it has closed, no view is left. What the program consumed takes effect when the scope closes, which is the commit of its closing instruction (design section 13). An incomplete frame is kept by one side: the program consumes nothing of it and is offered the same bytes again, contiguous with those that follow, or it copies the bytes it needs into bounded storage of its own.

**The bound on reassembly is compared on totals.** `Need k` is an increment, and the limit of a transport is a total. A transport declares the longest frame it reassembles, B bytes. With L bytes of a frame held, `Need k` says that the frame is at least L + ⌈k / 8⌉ bytes long, and it can be waited for only when ⌈k / 8⌉ ≤ B − L. The comparison is made in that form, in which nothing can overflow, before anything is reserved or awaited. The input of a transport is a `bytes` value, so L is whole bytes and no bit offset enters the comparison.

| Held | L | B | `Need` | Decision |
|---|---|---|---|---|
| `A7 35 00 03`, telemetry | 4 | 8 | 40 bits, 5 bytes | 5 is more than 8 − 4: the frame of 9 bytes never fits, and is not awaited |
| `A7 35 00 03`, telemetry | 4 | 9 | 40 bits, 5 bytes | 5 is at most 9 − 4: awaited |
| `7F FF FF DF`, `<<n:u32be, _:pad(n)>>` | 4 | 1,024 | 2,147,483,615 bits, 268,435,452 bytes | Not awaited |

The first row is the case a comparison of the increment gets wrong: five more bytes are fewer than eight. A frame that is not awaited is dropped or resynchronized under the byte and work budget of design section 7, and every `parse` is charged to the receiving app.

Which side makes the comparison, the transport from a need that the callback states or the program from the bound that the transport declares, is the transport's interface and goes to G7b with the rest ([What other gates own](#what-other-gates-own)).

## Concurrency and failure

Parsing reads an immutable view and commits nothing. A parse that runs out of fuel is paused and resumed with its cursor in scalar slots; its result does not depend on where it was paused.

**Work per step.** No step of a match or of a build does work that grows with a size taken from data.

| Work | One step is | Fuel, cost profile 1 |
|---|---|---|
| Reading, comparing or writing an integer field | The field, at most 64 bits | 2 up to 32 bits, 4 up to 64 |
| Making a view, skipping a field | Constant | The row of its instruction |
| A bulk operation: examining a `pad` field, zeroing one, copying a `bytes` or `bits` operand into a built value | One chunk of at most 512 bits | 2 + ⌈bytes / 8⌉, with the bytes of the chunk rounded up: 10 for a full chunk, 3 for one bit, 2 for an empty chunk |

**Chunks are counted in bits.** A bulk operation over n bits runs in chunks of 512 bits counted from its first bit, the last one shorter: ⌈n / 512⌉ chunks, and one empty chunk when n is zero. The chunks follow from n alone, whatever the grant, the alignment or the helper used, so the fuel of an operation is a function of its length. A `pad` field of a constant size of at most 64 bits may instead be treated as an integer field of zeros.

**Storage is touched in bytes, and the two counts differ.** A chunk of b bits that does not start on a byte boundary can lie in ⌈b / 8⌉ + 1 bytes of its source and as many of its destination: 65 for a full chunk. Its first and last byte can hold bits that are not its own. A read masks them away, and a write leaves them as they are. In `<<x:u1, _:pad(512), y:u7>>` the padding is one chunk of 512 bits in 65 bytes, sharing its first byte with `x` and its last with `y`; a build with `x` 1 and `y` 127 gives `80`, 63 zero bytes and `7F`, and a match of those bytes gives `Done`. A 64-bit integer at bit 1 lies in nine bytes. The charge of a chunk is the same at every alignment, so the cost floor of design section 11 is measured on the worst one, a full chunk shifted between 65 source and 65 destination bytes ([What other gates own](#what-other-gates-own)).

**In the scheduler's terms.** A chunk is one unit of its process (design section 11). Its cost is known before it runs, from the length of the operation and the position reached, and it is at most 10 fuel, less than `MAXSTEP`. The position is kept in a scalar slot, so between two chunks there is a step boundary like any other, where the process can be paused and can be ended. This note claims nothing about how long another app waits. That follows from section 11 as for any work of an app: a turn spends up to its credit, and a stop request is followed by a return within `POLL` fuel. With Q at 128, a turn of full credit runs twelve full chunks, 120 fuel, and ends because the thirteenth does not fit the 8 that are left. No chunk yields, and none needs to.

For `<<n:u32be, _:pad(n)>>` the header `00 02 00 00` announces 131,072 bits of padding. Presence comes before content, so nothing is examined until the sender has delivered all 16 KiB; then the receiving app spends 256 chunks on it, 2,560 fuel of its own turns.

A build can be paused during its write. The value under construction is not visible until the write is complete: in a region or the heap no owner word denotes it before the step that completes it ([Any admitted image](#any-admitted-image)), and in a writer it lies beyond the count. No other process can reach either. A process that ends during a build leaves no value and no counted bytes behind.

A writer has a deadline, like a loan (design section 13). Expiry ends the process with `LoanExpired` at a step boundary, which may fall between two chunks of an append, or between the return of the callback and the closing instruction. The count is then what the committed appends made it, and the block is discarded.

## Costs

| Operation | Cost |
|---|---|
| `parse` of a complete frame | One comparison of the input length with the known extent for each time the extent grows (two for a telemetry frame); at most one read of each integer field, with one resolution of the subject for each read; one size, start or end check for each that is not static (two for a telemetry frame: the size and the end of the body); no read of a payload that is only borrowed; no allocation |
| `parse` of a prefix | The same up to the first incomplete field, with a presence test for each field taken after a comparison failed, then one `Need` |
| A caller that waits for `Need` | One `parse` each time the known extent has arrived: two for a telemetry frame after the first attempt |
| A bulk operation over n bits | ⌈n / 512⌉ chunks, and one when n is zero |
| A build into a writer | Each operand evaluated once; each payload byte copied once, into the block; no allocation |
| A build into a region or the heap | The same, with one reservation of the exact size |

The least possible is one read per field that has a value and one copy per byte, and the design meets it. Resolving the owner at each load is the least that holds for every admitted image, because a view is three slots that any instruction can write. The counting tests are in [Tests M7 derives](#tests-m7-derives); their figures are upper bounds, so an implementation that reads less passes.

## Worked vectors

Bytes are hexadecimal. Bits are numbered from the first bit of the input. The input of a layout with a `bytes` field is a `bytes` value. Every other input is a `bits` value, and its place in its owner does not matter.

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

In the whole-frame `case` of the design's `receive`, the fourth input is rejected by the first clause for its trailing byte.

Layout H is the header alone, `<<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le>>`. It has no `bytes` field, so it takes a `bits` input of any length.

| Input | `parse` result under H | Shows |
|---|---|---|
| The 4 bits `0101` | `Need 44` | An incomplete field is not tested |
| `A7` and the 2 bits `01` | `Need 38` | The same, for the version |
| `A7` and the 3 bits `010` | `Bad (Literal, 8)` | The version is complete at bit 11, and is read from a byte the input holds only in part |

### Split points

The first vector, cut after its first j bytes, for every j from 0 to 9:

| j | Result |
|---|---|
| 0 to 3 | `Need (48 − 8j)` |
| 4 to 8 | `Need (72 − 8j)` |
| 9 | `Done`, 72 bits |

The same frame is cut at every bit under layout B, the telemetry layout as it is written for a `bits` subject: `<<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le, body:bits(8 * n max 4096)>>`. For every k from 0 to 72:

| k | Result |
|---|---|
| 0 to 31 | `Need (48 − k)` |
| 32 to 71 | `Need (72 − k)` |
| 72 | `Done`, 72 bits |

The known extent is 48 for the first range and 72 for the second. The line `boundaries 8 11 16 32 48 72` of `spec/bytes/telemetry.txt` and the rule beside it ("the least boundary above k") cannot state this: with boundaries 48 and 72 that rule gives `Need (48 − k)` for k from 32 to 47, where the result is `Need (72 − k)`. The fixture needs pairs: from 0 bits the extent is 48, from 32 bits it is 72.

Two more inputs are cut the same way under layout B, because their results change from `Need` to `Bad`:

| Input | k | Result |
|---|---|---|
| `A7 35 02 01` | 0 to 31 | `Need (48 − k)` |
| | 32 | `Bad (Length, 16)` |
| `A7 55` | 0 to 10 | `Need (48 − k)` |
| | 11 to 16 | `Bad (Literal, 8)` |

### Layout R: errors in competition

`<<n:u8, _:pad(4), w:u4, head:bits(w), body:bytes(n - 1 max 8)>>`. The fields are `n` at bits 0 to 8, the padding 8 to 12, `w` 12 to 16, `head` from 16 for `w` bits, and `body` after it for `n − 1` bytes. The size of `body` reads `n`, the first field. The start of `body` reads `w`, and its end reads `n` and `w`. The layout sizes its last field from its first, so the size of `body` falls due before the size of `head`.

| Input | `parse` result | Shows |
|---|---|---|
| No bytes | `Need 16` | The extent stops before `head`, whose size is unknown |
| `02` | `Need 8` | The size of `body` is known, and the extent still stops before `head` |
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

### Layout U: start and end due at different fields

`<<w:u8, n:u32be, h:bits(w), p:bytes(n)>>`. The fields are `w` at bits 0 to 8, `n` 8 to 40, `h` from 40 for `w` bits, and `p` after it. The start of `p` reads `w`. Its size and its end read `n`.

| Input | `parse` result | Shows |
|---|---|---|
| `01` | `Bad (Alignment, 0)` | `p` would start at bit 41; found with one byte |
| `01 0F FF FF FF` | `Bad (Alignment, 0)` | `p` would also end at bit 2,147,483,681, beyond `int`. The start check fell due a field earlier. |
| `00` | `Need 32` | |
| `00 0F FF FF FF` | `Bad (Length, 8)` | `p` starts at bit 40 and would end at bit 2,147,483,680 |
| `00 0F FF FF FA` | `Need 2147483600` | The longest `p` the layout allows ends at bit 2,147,483,640 |

### Layout W: start before end at one field

`<<n:u32be, h:bits(n), p:bytes(n)>>`. The fields are `n` at bits 0 to 32, `h` from 32 for `n` bits, and `p` after it for `n` bytes. Five checks fall due at `n`, in this order: the size and the end of `h`, and the size, the start and the end of `p`.

| Input | `parse` result | Shows |
|---|---|---|
| No bytes | `Need 32` | |
| `0F FF FF FF` | `Bad (Alignment, 0)` | `n` is 268,435,455. `h` ends at bit 268,435,487, so `p` starts off a byte boundary, and `p` would end at bit 2,415,919,127, beyond `int`. Both checks are due at `n`, and the start comes first. |
| `10 00 00 00` | `Bad (Length, 0)` | `p` starts at bit 268,435,488, on a byte boundary, and would end beyond `int` |
| `00 00 00 01` | `Bad (Alignment, 0)` | `p` would start at bit 33 |
| `00 00 00 08` | `Need 72` | |
| `00 00 00 00` | `Done`, 32 bits | |

### Operand order

The due field of a size is the last field among its binders, not the last name written.

| Layout | Input | `parse` result | Shows |
|---|---|---|---|
| `<<a:u8, b:u8, p:bytes(b + a max 1)>>` | No bytes | `Need 16` | |
| | `01` | `Need 8` | The size waits for `b` |
| | `02` | `Need 8` | `a` alone is above the `max`, and the check still waits for the field it reads |
| | `01 00` | `Need 8` | |
| | `01 01` | `Bad (Length, 8)` | The offset is the start of `b` |
| | `02 00` | `Bad (Length, 8)` | |
| | `01 00 EE` | `Done`, 24 bits. `p` is `EE`. | |
| `<<a:u8, b:u8, p:bytes(a + b - a max 1)>>` | `01` | `Need 8` | A name that occurs twice |
| | `01 02` | `Bad (Length, 8)` | |
| `<<n:u8, x:u8, p:bytes(n + k max 4)>>`, with a top-level `val k = 1` | `04` | `Bad (Length, 0)` | A constant names no field: the size is due at `n` and fails with one byte |
| | `03` | `Need 40` | `p` is placed: the extent is 48 |

### Remainders, the empty layout and large sizes

| Layout | Input | `parse` result |
|---|---|---|
| `<<>>` | No bytes, or `AB` | `Done`, 0 bits |
| `<<h:bits(0)>>` | `AB` | `Done`, 0 bits |
| `<<p:bytes>>` | No bytes | `Done`, 0 bits |
| | `AB` | `Done`, 8 bits |
| `<<a:u8, rest:bits>>` | The 3 bits `101` | `Need 5` |
| | `AB` and the 4 bits `1011` | `Done`, 12 bits. `rest` is 4 bits. |
| `<<n:u32be, _:pad(n)>>` | `00 02 00 00` | `Need 131072` |
| | `00 00 00 00` | `Done`, 32 bits |
| | `00 00 00 10 00 00` | `Done`, 48 bits |
| | `00 00 00 10 00 01` | `Bad (Padding, 32)` |
| | `7F FF FF DF` | `Need 2147483615` |
| | `7F FF FF E0` | `Bad (Length, 0)`: the end does not fit `int` |
| | `80 00 00 00` | `Bad (Length, 0)`: `n` does not fit `int` |
| `<<n:u32be, p:bytes(n)>>` | `0F FF FF FB` | `Need 2147483608` |
| | `0F FF FF FC` | `Bad (Length, 0)` |
| `<<n:i32be, d:i32be, _:pad(n mod d)>>` | `80 00 00 00 FF FF FF FF` | `Done`, 64 bits: the remainder of the signed minimum by −1 is 0 |
| | `FF FF FF F9 00 00 00 02` | `Need 1`: −7 `mod` 2 is 1, because `mod` floors |
| | `00 00 00 05 00 00 00 00` | `Bad (Length, 32)`: a zero divisor |
| `<<n:i32be, d:i32be, _:pad(n div d)>>` | `80 00 00 00 FF FF FF FF` | `Bad (Length, 32)`: the quotient does not fit `int` |
| | `FF FF FF F9 00 00 00 02` | `Bad (Length, 32)`: −7 `div` 2 is −4 |
| `<<x:u1, _:pad(512), y:u7>>` | `80`, 63 zero bytes, `7F` | `Done`, 520 bits. `x` is 1, `y` is 127. |
| | `80`, 62 zero bytes, `01`, `7F` | `Bad (Padding, 1)` |

### Views off a byte boundary

The view is given by its owner's bytes, its bit offset and its bit length. Every layout here is free of `bytes` fields; a `bytes` field over these views is a compile error.

| Owner | View | Layout | `parse` result |
|---|---|---|---|
| `53 80` | Bit 1, 8 bits | `<<0xA7:u8>>` | `Done`, 8 bits |
| `D3 FF` | Bit 1, 8 bits | `<<0xA7:u8>>` | `Done`, 8 bits |
| `14 E8` | Bit 3, 11 bits | H | `Bad (Literal, 8)` |
| `F4 EB` | Bit 3, 11 bits | H | `Bad (Literal, 8)` |
| `14 E6 A0 00 7F DF E0` | Bit 3, 48 bits | H | `Done`, 48 bits. Flags 21, length 3, temperature −2. |
| `F4 E6 A0 00 7F DF FF` | Bit 3, 48 bits | H | The same |
| `00 A7` | Bit 1, 15 bits | `<<_:u7, p:bits(8)>>` | `Done`, 15 bits. `p` lies at bit 8 of its owner, and `<<x:u8>>` over `p` gives 0xA7. |
| `00 53 80` | Bit 2, 15 bits | `<<_:u7, p:bits(8)>>` | `Done`, 15 bits. `p` lies at bit 9 of its owner, and `<<x:u8>>` over `p` gives 0xA7. |

The 11 bits of the third and fourth rows are `A7` and `010`; the 48 bits of the fifth and sixth are `A7 35 00 03 FE FF`. In each pair the bits around the view are zeros in one owner and ones in the other. The test places the same bits at every offset from 0 to 7.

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
| 16 | `emit` with `flags` 40 and the 3-byte `data` | Fault `Overflow` | | Discarded |
| 0 | `emit` with `flags` 40 and the 3-byte `data` | Fault `Overflow`, not `Err TooLarge` | | Discarded |
| 600 | `emit` with `flags` 40 and a `data` of 513 bytes, returned | `Err Buffer.TooLarge`, from the test in `emit`; the builder is not reached, so nothing faults | 0 | Discarded |

| Builder | Operands | Result |
|---|---|---|
| `<<x:i13, y:u3>>` | `x` −4096, `y` 5 | `80 05` |
| | `x` 4095, `y` 0 | `7F F8` |
| | `x` 4096, or `x` −4097 | Fault `Overflow` |
| `<<d:bytes(n)>>` | `d` of 3 bytes, `n` 2 | Fault `Bounds` |
| | `d` of 3 bytes, `n` −1 | Fault `Bounds` |
| | `d` of 3 bytes, `n` 268,435,456 | Fault `Overflow`: the end is checked before the length |
| `<<a:bytes(m), b:bytes(n + 1)>>` | `m` −1, `n` 2,147,483,647 | Fault `Overflow`, raised by `n + 1` in the first phase |
| | `m` −1, `n` 0 | Fault `Bounds`, for the size of `a` |
| `<<a:bytes(m), b:bytes(n div z)>>` | `m` −1, `z` 0 | Fault `DivideByZero` |
| `<<_:pad(n mod d)>>` | `n` −2,147,483,648, `d` −1 | No bytes |
| `<<_:pad(n div d)>>` | `n` −2,147,483,648, `d` −1 | Fault `Overflow` |
| `<<f:u5, _:pad(3), d:bytes(n)>>` | `f` 40, `n` −1 | Fault `Overflow`: the first field fails first |
| `<<d:bytes(n), f:u5, _:pad(3)>>` | `n` −1, `f` 40 | Fault `Bounds` |
| `Bytes.buildIn (r, <<1:u8, d:bytes>>)` | `d` `10 20` | `01 10 20` |
| `Bytes.buildIn (r, <<_:pad(8)>>)` | | `00` |
| `Bytes.buildIn (r, <<x:u1, _:pad(512), y:u7>>)` | `x` 1, `y` 127 | `80`, 63 zero bytes, `7F` |
| `Bits.buildIn (r, <<5:u3>>)` | | 3 bits, stored as `A0` |
| `Bytes.buildIn (r, <<5:u3>>)` | | Compile error: not whole bytes |
| `Bytes.buildIn (r, <<h:bits(w)>>)` | `h` of 3 bits, `w` 3 | Fault `Bounds`: not whole bytes |
| `Bytes.buildIn (r, <<h:bits>>)` | `h` the eight bits `A7`, at bit 1 or at bit 2 of its owner | `A7` |
| `Bytes.buildIn (r, <<h:bits(w), d:bytes(n)>>)` | `h` of 3 bits, `w` 3, `d` of 1 byte, `n` 1 | Fault `Bounds`: `d` would start at bit 3 |
| | `h` of 1 bit, `w` 1, `n` 268,435,456 | Fault `Bounds`: the start is checked before the end |
| `Bytes.buildHeap (<<_:pad(8160)>>)` | | 1,020 zero bytes |
| `Bytes.buildHeap (<<_:pad(8168)>>)` | | Compile error: above the 1,020 bytes of a heap byte string |
| `Bytes.buildHeap (<<_:pad(n)>>)` | `n` 8,168 | Fault `ObjectTooLarge` |
| `Bits.buildIn (r, <<x:pad(4), y:u4>>)` | | Compile error: `pad` takes `_` |
| `Bytes.buildIn (r, <<_:u8>>)` | | Compile error: the field has no value |

## Tests M7 derives

Each test is paired with a seeded fault that it must catch. The seed is planted in the code under test, the test is seen to fail, and the seed is removed.

| Test | Passing case | Seeded fault it catches |
|---|---|---|
| Vectors | Every row of the telemetry tables gives its result, in the evaluator and in the compiled parser | The size of `body` checked when the cursor reaches `body`: `A7 35 02 01` gives `Need 16` |
| Split points | The byte split of the first vector, and the three bit splits under layout B, at every position | `Need` reported to the end of the current field: k = 8 gives 3. The extent not extended when the length completes: k = 32 gives 16. |
| Growing extent | `A7 35 00 03` gives `Need 40` | The deficit of a failed comparison kept while fields are taken: `Need 16` |
| Incomplete field | Under layout H, `0101` gives `Need 44`, and `A7` and `010` gives `Bad (Literal, 8)` | A literal compared on the bits present: `Bad (Literal, 0)`. The presence of a 3-bit field tested in whole bytes: `A7` and `010` gives `Need`. |
| Competition | Every row of layouts R, S, T, U and W | The size of `body` checked when the cursor reaches `body`: `0A F3` in layout R gives `Bad (Padding, 8)`. Start before size: `03` in layout S gives `Bad (Alignment, 0)`. All sizes before all starts: `02` in layout T gives `Bad (Length, 0)`. End before start for one field at one due field: `0F FF FF FF` in layout W gives `Bad (Length, 0)`. The start of `p` made due with its end: `01` in layout U gives `Need 32`. No start check at run time: `02 03` in layout R gives `Need 11`. The end computed with wrapping arithmetic: `00 0F FF FF FF` in layout U does not give `Bad`. |
| Operand order | Every row of [Operand order](#operand-order) | The due field taken from the last name written in a size: `01 01` under the first layout does not give `Bad (Length, 8)`. A constant treated as a field: `04` under the third does not give `Bad (Length, 0)`. |
| Finality | For generated layouts, with and without a final unsized field, and generated inputs, each extended by whole bytes for a `bytes` subject and by bits for a `bits` subject: an input that extends one that gave `Bad` gives the same `Bad`; after `Need k` no extension shorter than k gives `Done`; without a final unsized field, an extension of an input that gave `Done` gives the same `Done`; the offset of every `Bad` is the start of a field that the input holds whole | An offset computed from the input length instead of the field start. A literal compared before its field is complete: `0101` under layout H gives `Bad`, and its extension `A7` gives `Need`. |
| Remainders | Every row of the remainder table | The empty layout treated as an error: `<<>>` gives `Need`. `mod` computed through a quotient: the signed minimum by −1 gives `Bad`. `mod` truncated: −7 by 2 gives `Bad`. The padding compared in whole bytes: the valid 65 bytes give `Bad (Padding, 1)`. |
| Views | The view table, and the same bits at every offset from 0 to 7 in owners padded with zeros and with ones | A field loaded without its mask: the flags of the row with ones differ. Alignment counted in the owner: layout H at offset 3 gives `Bad (Alignment, …)`. A `bits` field read from the byte boundary before it: the two `p` differ. |
| Views and loads | The three views over four bytes give the outcome of every row of the first table of [Reading through a view](#reading-through-a-view), for a field and for `GET8`. In a hand-assembled image, every row of the second table has its outcome. | Storage tested for the view as a whole: byte 3 of the view of 40 bits faults. The storage test left out of a field load: byte 4 is read from behind the owner. The extent of a bit string taken in whole bytes: `<<x:u8>>` over the 3-bit string gives a value. The offset added without a check: `r` is made at offset 0. The owner looked up without its process: the bytes of the other process are read. |
| Reference function | The compiled parser and the evaluator agree with an independent function that lists the checks of a layout, takes as the due field of each the greatest field position among the binders it reads, orders them by the order rule and runs them, on generated layouts and inputs with sizes of several names in every order | Any of the seeds above, on layouts no table lists |
| Whole match | `receive` accepts the first vector and rejects the fourth for its trailing byte; `<<>>` matches only the empty subject | The trailing-input check removed: the fourth is accepted |
| Static checks | Every row of the table in [Static checks](#static-checks) and of the two segment tables has the verdict stated for it: the compile errors are refused with their diagnostics, the legal forms compile, and the row with `f` always 40 compiles and faults | A range check moved to compile time after constant propagation: that row is refused. The static start check dropped: `<<x:u1, n:u8, p:bytes(n)>>` compiles. The subject rule dropped: `<<x:bytes(1)>>` over a `bits` subject compiles. |
| Round trip | For every format, a pattern whose terms are binders and literals, and the builder of the same text: the builder rebuilds from the bound values the bytes the pattern matched | Big and little endian exchanged in the builder only: the rebuilt bytes differ |
| Skipped fields | `<<_:u8>>` and `<<_:bytes(2), x:u8>>` match and read nothing of the skipped field; the same text is refused as a builder | `_:u8` accepted in a builder and written as zero |
| Builder bytes | The builder table and the frame, into a region, the heap and the test writer | Big and little endian exchanged: `FF FE` in place of `FE FF`. Fields packed from the low bit: `A9` in place of `35`. A chunk written in whole bytes: `<<x:u1, _:pad(512), y:u7>>` gives a first byte `00`. |
| Builder faults | Each fault row of the builder table, with the fault named; nothing is written before the fault | The range check removed: `flags` 40 gives `Ok ()` and a wrong byte. Sizes computed in the check phase: the first `<<a:bytes(m), b:bytes(n + 1)>>` row gives `Bounds`. Length before end: the 268,435,456 row gives `Bounds`. |
| Operand limit | A builder with 86 operands that are views is refused with the frame-limit diagnostic; a builder with 16 operands that have effects runs each once, in source order, before the first byte is written | The limit not applied to builder operands: the image is refused at admission. An operand evaluated again at the write: its effect is seen twice. |
| Fault before room | Capacity 0 and `flags` 40 give `Overflow` | Room tested before the checks: `Err TooLarge` |
| Appends | Every row of the writer table, with `Buffer.written` and the sealed bytes, in the evaluator and the VM | The count advanced before the room test: the fifth row seals 18 bytes. `Full` reported where `TooLarge` belongs: the third row gives `Err Full`. The room tested before the operands are evaluated: the outer append of the nested case at capacity 1 returns `Ok ()`. |
| Interrupted append | A callback appends 200 bytes to an empty test writer of capacity 256 and returns `Ok ()`. With the process ended at each step boundary in turn, by the expiry of the writer's deadline: before the commit step the provider reports a discard at count 0; from the commit step to the commit of the closing instruction it reports a discard at count 200; nothing is sealed in either. With a 9-byte append committed first, the counts are 9 and 209. With the process paused and resumed at every step boundary, the block is sealed with the same 200 bytes as in an uncut run. | The count advanced with each chunk: an end after the first chunk reports 64. The block sealed at the return of the callback: an end between that return and the closing instruction seals 200 bytes. |
| Chunks | `<<n:u32be, _:pad(n)>>` with `n` 4,096 and 512 zero bytes gives `Done` in 8 chunks of 512 bits at 10 fuel each; with the last bit set it gives `Bad (Padding, 32)` after the same chunks; with `n` 0 the padding is one empty chunk at 2 fuel; with `n` 513 it is two chunks, at 10 and 3 fuel. The padding of `<<x:u1, _:pad(512), y:u7>>` is one chunk at 10 fuel, matched and built. A builder of `_:pad(n)` with `n` 4,096 writes 512 zero bytes in 8 chunks. Single-step mode gives the same results and the same fuel. | The padding examined in one step: a step covers 4,096 bits. Chunks counted from a byte boundary of the owner: the padding at bit 1 takes two chunks. |
| Parse counts | Parsing the first vector compares the input length at most twice, reads at most five integer fields with at most five resolutions of the subject and no byte of the body, and allocates nothing; the parser is `@noheap` | The combined comparison removed: six comparisons. The body touched while matching: three more bytes read. |
| Build counts | Building the 9-byte frame into the test writer writes 9 bytes once and allocates nothing | The payload copied through a temporary: 12 bytes written, or one allocation |
| Heap room | `Bytes.buildHeap` of 1,020 bytes of static length builds; of 1,021 it is a compile error; of a dynamic 1,021 it faults with `ObjectTooLarge`. The two builds of [Evaluate, check, write](#evaluate-check-write) with `f` 40 give `Overflow`, or `HeapLimit` when the heap has room for one object only, and never a value for `b`. | The static cap not checked: the 1,021-byte build compiles and faults when it runs |

The outcome of an append is a function of the capacity, the count and the length of the value, so the evaluator computes it from the capacity the provider states. It is not an input taken from the run of the VM.

The test writer of M7 is a provider of the writer interface: a scoped operation of the test host that hands its callback a writer over a preallocated block of a stated capacity and with a stated deadline, and gives the test the callback's result, the count and the sealed bytes, or the count at which the block was discarded. It uses nothing a device writer does not.

The negative cases for a writer that another process or another scope holds need the builder instructions and two live scopes, and are listed with M7.5 under [What other gates own](#what-other-gates-own).

## Where the design records this

| Place | Content |
|---|---|
| Section 4, Failure model | Each operation declares its own error datatype. The `Bounds` row names the builder checks. |
| Section 7, Syntax | The legal pairs of term and format. A `bytes` field needs a `bytes` subject. A builder binds nothing. Sizes, the resolution of their names and their validity. Static checks, the static heap cap among them. Byte boundaries. `bytes` values are whole bytes of their owner and contiguous; bits become bytes only through a build; the place of a value in its owner cannot be observed. |
| Section 7, Matching a complete value | The checks are those of `parse`; what their order decides and what it does not. The empty pattern. |
| Section 7, Parsing a prefix | The table of checks, the one rule for offsets, the order rule with the due field of a size, the known extent, the remainder, what the result depends on and the three properties. |
| Section 7, Fragmented input | Contiguous input, and the three rules that bind every transport, with the comparison on totals. |
| Section 7, Lowering | The schedule fixed at compile time by one calculation; `Need` from the extent as it stands; the two bounds, with storage tested for each load against the extent that the owner function gives; the two operations that take a view whole; that a view lies inside its owner, as an invariant of the compiler; that the bits of an extent do not change; extraction; chunks in bits, their charge and their bytes of storage. |
| Section 7, Construction | Evaluate, check, write; the slots of the operands; where room is taken; the table of faults and its order; a value under construction is read by nothing. |
| Section 7, Writers | The writer record, `Buffer.buildError`, the three outcomes of an append, the commit step, where a failed append begins, the four statements for every admitted image, the callback's result, paused and ended, the deadline. |
| Section 7, Worked example | The vectors and the two splits of the first row; `emit` names `Buffer.TooLarge`, and its flags fault only where the builder is reached. |
| Section 13, Output | The callback's result type, its global result, whose writer a writer value names, sealing by the closing instruction, the fault of an expired writer, and a pointer to section 7. |
| Section 20, G9 row | The questions the gate settles, the note and both reviews. |

Not edited with this note, and left to the coordinator: Appendix A, which lists changes by draft; the G9 row and the M7 items of the implementation plan, which name less than the gate settles; the sections that other gates own and that this note places obligations on, listed next.

## What other gates own

Each entry states what this note relies on or requires. Those marked as obligations are tracker items below.

- **G5.** A writer as a scoped capability with a strict origin, whatever its representation, and a global result for every scoped callback (design section 5). This note relies on it for "no stale alias can write later" and for the error of a writer callback. The negative cases for a writer that leaves through the error of its callback, `fn w => Err w` and an error that holds a closure over `w`, are G5's, and the tracker item `writer_escape_through_callback_error` follows them into `spec/locality`. The test writer of M7 gives the test the callback's result, so the same rule covers it. Section 5 calls the check of a handle when it is used a second line that does not confine a writer; the first statement of [Any admitted image](#any-admitted-image) is that second line, for images that the compiler did not produce.
- **G1.** Used as it stands: `GET8` tests one load at a time, and that a view fits its owner is the invariant of the compiler (design section 9). This note gives every binary load that rule, and names apart the two operations that are handed a view whole. It answers the two things the G1 note leaves to this gate and to G7b: a view of a loaned or driver-filled buffer reads the extent that was lent and no more, and no process reads bytes that change while it can read them ([Reading through a view](#reading-through-a-view)).
- **G3.** Settled, and used as it stands: a scoped call is three consecutive instructions, the middle one a call of the callback's closure, the scope is open until its closing instruction commits, only that instruction and the teardown of the process remove the scope's mark, and no frame or frame record holds a cleanup obligation (design section 13). Nothing is asked of it.
- **G2 and design section 11.** Used as they stand: units of at most `MAXSTEP`, the credit of a turn, `POLL`, and the row of cost profile 1 for bulk movement, zero fill and padding scan. *Obligation:* that row counts chunks as "64 bytes long counted from its first byte". For operations that are counted in bits, the chunk is 512 bits counted from the first bit and is charged on its bytes rounded up; the row is worded so when the instruction rows land. The cost floor for a bulk chunk is measured at the worst alignment, a full chunk shifted between 65 source and 65 destination bytes, and if that path exceeds the floor the profile shortens the chunk or raises its charge.
- **G4.** *Obligation, the owner function for real objects:* for the process that executes the step it gives the extent of the table in [Reading through a view](#reading-through-a-view): all bytes of a finished byte object or a constant, the logical bit length of a bit string, and nothing for a value under construction. Section 6 says that a builder's object "is complete from the start even though its bytes are not final". That sentence is about what the collector needs. The construction state that G4 defines must cover a builder's destination, so that no instruction that loads through an owner accepts it before the step that completes the build. *Obligation, the writer record:* its representation, such that the four statements of [Any admitted image](#any-admitted-image) hold. Nothing is asked of section 6 for the two invariants of views: design section 7 states them itself, as invariants of the compiler and of the type `bytes`, and cites section 6 for neither.
- **M7.3, views as three-slot values.** *Obligation:* every instruction that loads through a view resolves the owner in the step that loads and tests that load alone. It has the outcomes of the two tables in [Reading through a view](#reading-through-a-view), those for slots that no compiled program makes included: an overclaimed view, a zero-length view outside the extent, a skipped field over the overclaimed part, a bit string under a longer view, an offset near 2³², a view off a byte boundary given to a load of bytes, null and the owner word of another process.
- **M7.5, the builder instructions.** *Obligation:* every builder instruction has an outcome for every value of its slots. Each way a hand-assembled image can depart from the compiler's sequence has one stated outcome, which is a verifier refusal, a fault named in the instruction's row, or a result under which the four statements still hold, with a forbidden sample or a test for each: a write with no room reserved, a write past the room, a completion with the write unfinished, a resumed write whose slots changed, a writer value of another process whose scope is open, a writer value of another open scope of the same process that has no append in progress, a writer value of a closed scope whose record or block serves a later scope, and a read of a destination object between two chunks of its build. The commit step is one step that sets the count and gives `Ok ()`. A process is ended at every step boundary of an append, on both sides of the commit step and of the closing instruction. The rows of `spec/isa` for the padding scan, the zero fill and the operand copy state chunks in bits and the charge of a partial and of an empty chunk.
- **M7.6, the Basis.** *Obligation:* no function of `Bytes` or `Bits` yields a `bytes` value that shares storage with a `bits` value.
- **G7b.** `Tx.send`: what it does with a sealed block of length zero, what it returns to its caller, the deadline of a writer, sanitizing of reused blocks. The identity of a scope, against which a writer value is resolved, and its reuse. *Obligation, input:* a transport lends its input as one contiguous `bytes` view for a scope; while the scope is open it neither writes the lent bytes nor drops or refills them; what the callback consumed takes effect at the commit of the closing instruction; bytes that were not consumed are offered again, contiguous with those that follow; the copy that makes input contiguous is bounded, and the gate says where it is charged. The test delivers the first telemetry vector in two pieces, cut after every byte from 0 to 9, and each time the program is offered one view that parses to the `Done` of the contiguous frame. *Obligation, reassembly:* a transport declares the longest frame it reassembles, and a frame is awaited only when ⌈k / 8⌉ ≤ B − L, computed in that form before anything is reserved or awaited; the gate decides which side makes the comparison; a frame that does not fit is dropped or resynchronized within a stated byte and work budget; repeated parsing is charged to the receiving app. The rows of the table in [Input from a transport](#input-from-a-transport) are its cases. *Obligation, loans:* the owner function gives for a loan descriptor the extent that was lent, under a live generation, and nothing else. Every byte of that extent was written before the loan was made and is not written while its scope is open; bytes that a driver is still filling are not lent. *Obligation:* the `LoanExpired` row of the fault table in design section 4 names loans only, and section 13 ends a process whose writer is held past its deadline with the same fault.
- **Design section 4, Numbers.** *Obligation:* the fault table names the signed minimum divided by −1 as `Overflow` and is silent on its remainder. Section 7 fixes the remainder as 0 for a size. Section 4 states it for every expression, so that a size in a builder, which is an ordinary expression, and a size in a pattern agree by one sentence.

## Answers to the external review

The first review is `records:reviews/2026-12-15-gpt-6.3-astra-g9.md@d813711`. Its verdict was that the note needed another draft. Each finding is answered here with the rule that settles it, or with the reason it is declined or the gate it goes to.

| Finding | Answer |
|---|---|
| H1. One place check can fail in two ways | Accepted. Start and end are separate checks with their own read sets and due fields, ordered size, start, end ([Checks](#checks-and-what-each-reads)). The end is tested as n ≤ (M − s) div u, with no product. [Layout U](#layout-u-start-and-end-due-at-different-fields) has the review's example. A builder checks in the same order, start (`Bounds`) before end (`Overflow`), with a vector for each; the alignment of the destination's end is the Whole check, made once after the last field. |
| H2. Builder size evaluation and size checking disagree | Accepted. The first phase evaluates every size completely and raises the fault of its expression; the second phase checks only the results. A term is evaluated before the size of its segment. The review's example and two more are in the builder table. |
| H3. The lowering rule cannot perform partial-byte reads | Accepted. Presence is counted in bits of the subject and storage is tested at each load; fields are extracted by shift and mask; byte boundaries are counted from the first bit of the subject ([Bits and bytes](#bits-and-bytes), [Reading through a view](#reading-through-a-view)). An unaligned `bytes` result does not exist: a `bytes` field is cut only from a `bytes` subject, and both lie on the byte boundaries of the owner. The view table and the test at eight offsets follow the review. |
| H4. The stated source-order consequence contradicts the rule | Accepted. The rule stands, the misleading consequence is replaced by three exact ones ([What Bad reports](#what-bad-reports)), and [layout T](#layout-t-checks-due-at-one-field) is the review's vector. One part is answered differently: the review asked for a statement that an offset can lie beyond the input. Under the one rule for offsets it cannot, because every offset is the start of a field the parser has taken. |
| H5. The builder grammar does not define the well-typed builders | Accepted. [Names and types](#names-and-types) has the table of legal pairs and the verdict on each form the review lists. The three questions the review found open are decided (design section 20, Decisions recorded). The readings that remain open are put to the owner below. |
| M1. Known extent is not the shortest frame | Accepted. The claim is removed, and `Need` can grow, not must ([Known extent](#known-extent)). |
| M2. Unrestricted operands break the failed-append guarantee | Accepted, and the owner's decision stands. The guarantee covers the second and third phases; the nested case is worked for three capacities and tested ([A failed append](#a-failed-append)). |
| M3. The two writer errors overlap | Accepted. The three conditions are disjoint, and the record keeps 0 ≤ count ≤ capacity with a capacity that fits `int`. |
| M4. Compile-time failure depends on the compiler's reasoning | Accepted. A check is static when everything it depends on is a constant by syntax; nothing else is a compile error ([Static checks](#static-checks)). `<<x:u1, n:u8, p:bytes(n)>>` is a compile error, because the start of `p` is a check of its own that reads no field. |
| M5. Zero-progress parsing and remainder fields | Accepted in part. The empty layout consumes 0 bits. `Bad` is final for every layout, and an unsized `bytes` field always holds whole bytes, because its subject does. Declined: a place for the progress check. The language has no repeating parser, so the sentence that rejected one had nothing to apply to, and it is removed ([question 2](#questions-for-the-owner)). |
| L1. Fault table and error type incomplete | Accepted. The `Bounds` row names the builder checks. The error type of an append is `Buffer.buildError`; the review's placeholder stood for a single resource error type, which the design does not have. An expired writer ends the process with `LoanExpired` (sections 7 and 13); the wording of that row in section 4 goes to G7b. |
| L2. The fixture expresses the previous `Need` rule | Tracked as `telemetry_need_per_extent`: the expectation and the reference parser of `test_bytes.rb` change together, after the owner accepts this note. |
| S1. Writer safety needs an untrusted-image invariant | Accepted for the invariant, which design section 7 states for every admitted image ([Any admitted image](#any-admitted-image)). The representation, the verifier cases and the test that ends an append at every step go to M7.5 and G4, as the review proposes. |
| S2. Variable-width padding has no bound on work per step | Accepted. Padding is examined and zeroed in chunks of at most 512 bits, charged and resumable ([Concurrency and failure](#concurrency-and-failure)), with the three tests the review names. |
| S3. A fragmented result needs a lifetime contract | Accepted. The input of a pattern is contiguous and lent for a scope, and its views are local to that scope ([Input from a transport](#input-from-a-transport)); what the transport owes goes to G7b. |
| S4. An unbounded `Need` can exceed every transport | The parser's semantics stand. Design section 7 says that `Need` is no promise of storage and requires a declared reassembly bound of every transport, compared on totals; the mechanism goes to G7b. The review's vector is in the remainder table. |
| S5. Callback errors need the same escape protection | The rule exists: the result of every scoped callback is global (design section 5), which covers the error. The negative cases for both forms go to G5. |
| Cut 1. Keep the VM-owned count and unit result | Kept. |
| Cut 2. One definition of parse order | Done: the order rule, and three consequences stated as consequences. |
| Cut 3. Precompute the check schedule | Done: design section 7, Lowering, fixes the schedule at compile time. |
| Cut 4. Keep known extent without the two claims | Done. |
| Cut 5. Remove the exact six-field-read requirement | Done. The counting tests state upper bounds, and a borrowed payload is not read. |
| Cut 6. Build functions as the sole destination syntax | Decided by the owner. |
| Cut 7. `div` and `mod` in sizes with an explicit failure mapping | Decided by the owner; the mapping is in [Sizes](#sizes) and [Evaluate, check, write](#evaluate-check-write). |

Two rules go beyond what that review asked, because each removes a special case it exposed: the offset of `Alignment` follows the one rule for offsets (H4), and the start check reads only `bits` and `pad` sizes (M4). The reasons are in [Decisions and reasons](#decisions-and-reasons).

## Answers to the external review, round 2

The second review is `records:reviews/2026-12-16-gpt-6.3-astra-g9-round2.md@14300bb`. Its verdict was another draft, keeping the dependency-based parsing rule, the three-phase construction and the VM-owned count. All three are kept. Each finding was checked against the design as it stands, with the scheduler of design section 11, the scoped calls of section 13 and the owner function of section 9.

| Finding | Answer |
|---|---|
| H1. The schedule construction can use a binder before it exists | Right, and fixed. The due field of a size is the greatest field position among the binders it names; a constant names no field. One calculation gives every due field ([The order rule](#the-order-rule)), the reference function of the tests uses the same definition, and [Operand order](#operand-order) has the review's layout, a repeated name and a trailing constant. Name resolution is stated, because the definition rests on it ([Sizes](#sizes)). |
| H2. Owner alignment breaks finality and transport independence | Right. Fixed by removing the rule, not by qualifying the properties: a `bytes` field needs a `bytes` subject, so no run-time test looks at the owner, and the place of a value in its owner cannot be observed ([Bits and bytes](#bits-and-bytes)). Both of the review's examples are compile errors. The finality properties hold for every input that extends another, with no condition on offsets, and the exception to the offset rule is gone with the check that needed it. The review's proposal, to keep the rule and make the offset modulo eight part of the value, is declined: it makes two equal bit strings differ, and it puts an obligation on every copy, message, reassembly and optimization that moves a `bits` value. The reasons and the cost of the rule chosen are in [Decisions and reasons](#decisions-and-reasons). The rule rejects a form, so it is [question 3](#questions-for-the-owner) for the owner. |
| H3. The one-chunk waiting guarantee contradicts the scheduler | Right. A full chunk costs 10 fuel and a turn can hold 128, so twelve chunks can run in one turn. The claim is deleted from the note and from design section 7. What is stated is the largest piece of work that cannot be divided, a chunk of at most 512 bits, one unit of at most 10 fuel, and that its position is saved; waiting is referred to section 11, and no chunk yields ([Concurrency and failure](#concurrency-and-failure)). The remark on a `case` is corrected in the same way: the order of its checks decides no result, and it does decide the fuel a rejected clause spends and so where a quantum or a deadline falls ([Properties](#properties)). |
| M1. The presence comparison and a growing extent | Right, and fixed in design section 7, Lowering: a comparison that fails shows only that some field is incomplete; the parser goes on taking fields and making the checks due at each, and `Need` is computed from the extent as it stands at the first incomplete field. `A7 35 00 03` is worked in [Known extent](#known-extent) and has a test of its own. |
| M2. Logical chunks and physical accesses differ | Right. Chunks are defined in bits of the value, 512 at most, counted from the first bit of the operation. The bytes of storage a chunk touches are stated apart, 65 at most on each side, with masking on a read and preservation of the neighboring bits on a write. The charge of a partial and of an empty chunk is stated. The review's builder is a vector in both directions. Two parts go to others: the wording of the row in design section 11, which counts in bytes, and the measurement of the worst alignment against the cost floor ([What other gates own](#what-other-gates-own)). |
| M3. The interrupted-append test expects the wrong count | Right. The commit step is defined, the table of [A failed append](#a-failed-append) separates a process that is paused from one that is ended and separates the end before the commit step, the end between it and the closing instruction, and the commit of the closing instruction. The test ends the process on both sides of both. |
| M4. Reservation grouping can change builder fault precedence | Right about the gap, and answered without the proposed boundary. The static cap of a heap byte string is among the static checks. Where room is taken is defined: a writer and a region in the third phase; a heap build of dynamic length in the third phase, by necessity; a heap build of static length from the reservation of its group, as design section 6 has it. The claim that a build which would fault never reports a full destination is narrowed to writers, where the room is a value. Declined: making the end of validation a boundary for reservations. A `HeapLimit` that comes before a fault of a check is what design section 5 allows of every resource fault, no program can branch on it, and the boundary would cost a reservation for every static build in straight-line code. |
| M5. Arbitrarily many operands need a compilation limit | Right. The operands keep their slots until the write is complete, and a function whose builder needs more slots than a frame has is refused with the existing frame-limit diagnostic ([Evaluate, check, write](#evaluate-check-write)). No staging mechanism is added. |
| M6. The competition seed does not test the precedence it claims | Right. [Layout W](#layout-w-start-before-end-at-one-field) has the start and the end of one field due at one field, and the seed that exchanges them is caught there. Layout U is kept for the two due at different fields, with a seed of its own. |
| L1. Two test obligations contradict the segment table | Right. The static test checks the verdict stated for each row. Round trips are generated over patterns whose terms are binders and literals, and skipped fields have their own acceptance and rejection test. |
| L2. The arithmetic boundary for `mod` | Right. Design section 7 states when an operation of a size overflows: the signed minimum divided by −1 does, and its remainder by −1 is 0. Vectors pin both, and that `mod` floors. The statement for every expression belongs to design section 4, "Numbers", which this change does not edit; it is a tracker item. |
| L3. Statements that drifted | Right, all four. After `Err Full` the record fits an empty block of this capacity, and `TooLarge` is about this capacity. The G3 entry names marks and the engine's table of scopes. The cost profile already names zero fill and padding scan; what remains is the instruction rows and the wording in bits. The flags of `emit` fault only where the builder is reached, with a vector for 513 bytes. |
| S1. Per-byte load bounds do not establish the validity of a view | Right that the note left the overclaimed view with two answers. It has one, and it is the answer `GET8` has: storage is tested for each load, on the bits that this load reads, and never for a view as a whole. Making a view loads and resolves nothing, so the `p` of the review's example is made, claims 40 bits, and gives up exactly the four bytes its source does. The views of 40, 24 and 12 bits over four bytes are worked in [Reading through a view](#reading-through-a-view). The extent is counted in bits, so the five unused bits of a three-bit string are outside it, and the offset is added with a check. Declined: an invariant established where a view is made or accepted. In an image that the compiler did not produce, ordinary instructions can fill the three slots, so only the load is a place that every access passes. That a view lies inside its owner is an invariant of the compiler, which design section 7 states with the operations that keep it. The negative cases the review lists are the second table of that section. What the owner function gives for real objects and for loans goes to G4 and G7b. |
| S2. Writer correctness needs authorization | Right. The statements for every admitted image are four, and the first is authority: a writer value is resolved for the executing process to the record of a scope that this process holds open, in `Buffer.written`, in the test of the room, in every write and in every resumed step, and the closing instruction and the teardown reach the record through the mark ([Any admitted image](#any-admitted-image)). A value under construction is not a source until the step that completes it. The representation, the fault of each refusal and the negative cases go to M7.5, G4 and G7b, with the cases named. |
| S3. The reassembly comparison must use the total | Right. ⌈k / 8⌉ ≤ B − L, in that form, before anything is reserved or awaited, with the review's eight-byte example ([Input from a transport](#input-from-a-transport)). No bit offset enters it, because the input of a transport is a `bytes` value. |
| S4. The fragmented-view answer leaves a representation conflict | Right, and decided as the review favors: the input of a pattern is one contiguous view, and a transport copies to make it so. The promise of an address and a count stands for every `bytes` value. The cursor over two spans is removed from design section 7; an owner in pieces is later work with direct lending. G7b owes the copy, its bound and its charge. |
| Cut 1. One dependency calculation | Done ([The order rule](#the-order-rule)). |
| Cut 2. Keep the writer API small | Kept: `Buffer.buildInto`, `Buffer.written`, `Ok ()` and two errors. |
| Cut 3. Remove the scheduling claims | Done. |
| Cut 4. Keep contiguous `bytes` | Done. |
| Cut 5. Keep zero-consumption layouts legal | This is the recommendation of [question 2](#questions-for-the-owner), which stays with the owner. |
| Cut 6. Keep bare literals restricted to integers | This is the recommendation of [question 1](#questions-for-the-owner). The clarification is made: a parenthesized expression of type `bytes` is a builder term under the general rule. |
| Cut 7. Remove duplicated generalizations | Done where a restatement was broader than its rule: the exception for the input, the `Need` of an unsized `bytes`, the claim on waiting, and in design section 7 the bullet that restated when a length is checked. The properties are stated once, over "extends". |

## Questions for the owner

Decided (design section 20, Decisions recorded), and this note is written under all three: the operands of a bit builder may be any expression; a size uses `+`, `-`, `*`, `div` and `mod` on `int`, with no call and no conversion; a builder reaches a region only through a build function.

Open. Each parks only the slice it names; M7.1 implements the rest of the segment table. The note and the design text are written under the recommendation of each.

1. **Is a bare byte-string literal a legal term?** The grammar says `literal` and the design shows only `0xA7:u8`. Options: (a) a literal is an integer literal, and takes an integer format; (b) a byte-string literal is also a term of a `bytes(n)` field, matched in a pattern and written in a builder. Recommendation: (a), which the second review supports. No example or corpus program uses the form, and (b) can be added later without changing anything else. The question is about the bare term and about patterns: in a builder, a parenthesized expression of type `bytes` is a legal term under the general rule, whatever the expression is.
2. **Is a layout that can consume nothing an error?** The design said "a repeating parser that makes no progress is rejected", and the language has no repeating parser. Options: (a) no rule: `Done` can consume 0 bits, and a loop over `parse` is the program's own; (b) a compile error for a `parse` whose layout can match zero bits. Recommendation: (a), which the second review supports. Option (b) would reject the layouts whose fields can all be empty: the empty layout, those with only zero-width fields, and those that are only a remainder, such as `<<rest:bits>>`. They are rare and harmless outside a loop, and the rule would need a definition of "can match zero bits" over size expressions.
3. **May a `bytes` field be cut from a `bits` value?** Options: (a) no: a `bytes` field needs a `bytes` subject, and a pattern with one over a `bits` subject is a compile error that names `bits(8 * n)` and the match of the `bytes` value. A program that holds only a `bits` value gets bytes out of it by a build, which copies. (b) Yes, tested at run time against the owner: an input off a byte boundary of its owner gives `Bad (Alignment, 0)`. The bit offset of a `bits` value in its owner, modulo eight, then belongs to the value: equal bits can parse differently, `Bad` is final only among inputs at one offset, and every copy, message and reassembly of a `bits` value must keep its offset. (c) Yes, and a `bytes` value may start at any bit: every consumer of bytes needs a shifting path or a refusal. Recommendation: (a). It is the only one of the three under which the result of a parse depends on the bits alone, and it removes a run-time check instead of adding a rule to every operation that moves a value. Parked with it: the typing rule of M7.1 for a `bytes` field over a `bits` subject, and the vectors that state it.

## Tracker items

For the coordinator to file; tracker files are outside this note's change. Items that this note leaves as they are, are not listed.

1. `g9_binary_data_writers`, high, update: the note answers the second review (`records:reviews/2026-12-16-gpt-6.3-astra-g9-round2.md@14300bb`), with every finding fixed, declined with a reason, or handed to G4, G7b, M7.3, M7.5, M7.6 or the owner of design sections 4 and 11, and waits for the owner's review and three questions: the two it had, the first with its scope stated (a bare literal; a parenthesized `bytes` expression is a legal builder term), and a new one, whether a `bytes` field needs a `bytes` subject (recommended: yes, a compile error over a `bits` subject). The lines from the G1 note are answered: the storage test is stated per load in design section 7 and in the note, with the views of 40, 24 and 12 bits over four bytes, and the two operations that take a view whole (a native import and `send`) are named apart; section 7 states that a view lies inside its owner as an invariant of the compiler and cites section 6 for it nowhere; a view of a loan reads the extent lent and no more; no process reads bytes that change while it can read them.
2. `telemetry_need_per_extent`, medium, update: the telemetry layout takes a `bytes` subject and is split after every byte; the split at every bit applies to the layout written for a `bits` subject, with `body:bits(8 * n max 4096)`. The pairs (0, 48) and (32, 72) hold for both. The expectation and the reference parser change together.
3. `writer_record_any_image_invariant`, high, update: the statements are four. Added: a writer value resolves, for the executing process, only to the record of a scope that this process holds open, in `Buffer.written`, the test of the room, every write and every resumed step, while the closing instruction and the teardown reach the record through the mark; a value under construction is not a source before the step that completes it; an append commits in one step that sets the count and gives `Ok ()`. Negative cases: the writer of another process, another open scope with no append in progress, a closed scope whose record or block is reused, a read of an unfinished destination, a process ended on both sides of the commit step and of the closing instruction. For G4, G7b (the scope identity) and M7.5.
4. `view_invariants_unstated_in_section_6`, medium, update: design section 7 states both invariants itself, as invariants of the compiler and of the type `bytes`, with the operations that keep them, and cites section 6 for neither, so nothing is asked of section 6 for them. What stays for G4 is the owner function for real objects: it gives all bytes of a finished byte object or constant, the logical bit length of a bit string, the lent extent of a loan under a live generation (G7b), and nothing for a value under construction. Section 6's sentence that a builder's object is complete from the start is limited to the collector, and G4's construction state covers a builder's destination. M7.3 carries the cases of the two tables of the note's "Reading through a view".
5. `transport_view_lifetime_across_commit`, high, update: the representation is settled here: the input of a pattern is one contiguous `bytes` view lent for a scope, and no owner in pieces exists in 0.1. G7b owes: no write, drop or refill of lent bytes while the scope is open; the consumed count applied at the commit of the closing instruction; bytes not consumed offered again, contiguous with those that follow; the bounded copy that makes input contiguous, and where it is charged.
6. `transport_reassembly_bound_for_need`, medium, update: the comparison is on totals: with L bytes held, a bound of B bytes and `Need k`, a frame is awaited only when ⌈k / 8⌉ ≤ B − L, computed in that form before anything is reserved or awaited. G7b decides which side compares. Cases: 8 bytes holding `A7 35 00 03` do not wait on `Need 40`; 9 bytes do.
7. `two_span_parse_test_home`, low, update: no pattern takes spans. The test is the transport's: the first telemetry vector delivered in two pieces, cut after every byte, is offered as one contiguous view and parses as the contiguous frame. It lives with the first transport of M9b.
8. `padding_work_cost_rows`, low, update: chunks are counted in bits, 512 from the first bit of the operation, charged 2 + ⌈bytes / 8⌉ on the bytes of the chunk rounded up, with one empty chunk for an empty operation. The row of design section 11 says "64 bytes long counted from its first byte" and is worded in bits when the rows of `spec/isa` for scan, zero fill and operand copy land (M7.5). The cost floor is measured at the worst alignment, a full chunk shifted between 65 source and 65 destination bytes, at the board checkpoint.
9. `plan_wording_after_g9`, low, update: also the subject rule for `bytes` fields and the due field of a size (M7.1), storage tested at each load and the cases for views that no compiled program makes (M7.3), chunks in bits (M7.4, M7.5), the commit step and the authority of a writer value (M7.5), no `bytes` value that shares storage with a `bits` value (M7.6).
10. `counting_accessors_host_build`, medium, update: G9's counting tests also count resolutions of a view and chunks of a bulk operation.
11. New, `remainder_of_minimum_by_minus_one_unstated`, area `project`, low, tag `design`: design section 4 names the signed minimum divided by −1 as `Overflow` and does not say what its remainder is. Section 7 fixes 0 for a size; section 4, "Numbers", states it for `mod` and `rem` in every expression, with the C implementation testing before it divides.
