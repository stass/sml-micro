# G9 · Binary evaluation order and the writer interface

This note settles gate G9 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M7. It fixes the order in which a parser checks its input and what it reports, which checks the compiler makes, which segments a pattern and a builder may contain, the phases of a build and how each can fail, the interface of a writer, how bits are read safely, how much work one step does, and what a pattern needs from a transport, so that M7 can be built and its wire vectors written from [design](../design/README.md) sections 7 and 13 alone. The rules are stated in the design; this note explains them, gives the reasons and the alternatives that were rejected, lists the vectors and tests M7 takes from them, and answers the three external reviews of the gate (`records:reviews/2026-12-15-gpt-6.3-astra-g9.md@d813711`, `records:reviews/2026-12-16-gpt-6.3-astra-g9-round2.md@14300bb` and `records:reviews/2026-12-16-gpt-6.3-astra-g9-round3.md@2364d15`).

## Questions

Design section 20 and the tracker item `g9_binary_data_writers` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository. "First review", "second review" and "third review" are the three reviews of this gate named above, in that order.

| Question | Source | Answered in |
|---|---|---|
| When are the inputs of a size expression available? | N42 (`records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, section N42); section 3.2 item 1 of `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`; second review H1 | [The order rule](#the-order-rule) |
| Which of several competing errors is reported, and at which bit position? | The same two; first review H1 and H4; second review M6 | [The order rule](#the-order-rule), [What Bad reports](#what-bad-reports) |
| What does `Need` report for a prefix that ends inside a field? | Finding 3 of `spec/bytes/README.md`; the tracker item; first review M1; second review M1 | [Known extent](#known-extent) |
| Which checks does the compiler make? | First review M4; second review M4; third review M1 | [Static checks](#static-checks) |
| What is a byte boundary, may a `bytes` field be cut from a `bits` value, and can a program observe where a value lies in its owner? | First review H3; second review H2 | [Bits and bytes](#bits-and-bytes) |
| How are bits read safely, also in an image that the compiler did not produce? | First review H3; second review S1; third review H3 and M6; the G1 note, "GET8", which hands over the storage test of a view and the bytes of a loan | [Reading through a view](#reading-through-a-view) |
| Which segments are legal, what are the free variables of a builder, and which conversions may its terms use? | N42; first review H5 | [Names and types](#names-and-types) |
| In which order do the operands and the checks of a builder fail, where is room taken, and how long may a built value be? | First review H2; second review M4 and M5; third review H2 and M4 | [Evaluate, check, write](#evaluate-check-write) |
| What are the result types of `Buffer.buildInto` and of a writer callback, and what of that result does the provider read? | E4 (round 3, section E4); N24 (round 2, section N24); third review H1 and M5; the G3 note, which leaves the close of a writer to this gate | [Result types](#result-types), [What the provider reads](#what-the-provider-reads) |
| What does a failed append leave behind, and in which step does an append commit? | E4; first review M2 and M3; second review M3 | [A failed append](#a-failed-append) |
| What holds of a writer for an image that the compiler did not produce, and which process may use it? | First review S1; second review S2 | [Any admitted image](#any-admitted-image) |
| Which failures of a builder are faults and which are error values? | Needed to answer the precedence question for builders | [Faults, not error values](#faults-not-error-values) |
| What does a pattern need from a transport? | First review S3 and S4; second review S3 and S4; third review H4 and M3 | [Input from a transport](#input-from-a-transport) |
| How much work is one step, what does it cost, and how is a byte of a built value written? | First review S2; second review H3 and M2; third review M2 and M7 | [Concurrency and failure](#concurrency-and-failure) |

The reference vector fixes one answer in advance. For the telemetry layout of design section 7, the four bytes `A7 35 02 01` give `Bad (Length, 16)`. The length field says 513 and the payload allows 512. A parser that checks each segment when its cursor reaches it would instead ask for the two bytes of the temperature, which lies between the length and the payload.

## What the questions rest on

The design the reviews read gave the syntax, three parse outcomes, four `Bad` reasons, five wire vectors and the builder functions. N42 found no general statement of when a size is checked, which error wins, or what offset a `Length` error carries. E4 found two result types for one value: `Buffer.buildInto` returned `Ok written`, a writer callback returned `Ok ()` and never a length, and the example `Tx.send (tx, done, fn w => Buffer.buildInto (w, <<…>>))` returned one as the other. The same text named `Builder.append` as a separate streaming interface, and the Basis list of design section 4 has no `Builder` structure.

The design gives each operation its own error datatype in its signature: `sendError` and `spawnError` in section 12. `Buffer.buildInto` had none. There is no single type of resource errors to name.

The byte fixture `spec/bytes/telemetry.txt` holds the five vectors and the line `boundaries 8 11 16 32 48 72`, which reads `Need` as the deficit to the end of the field a prefix ends in. No compiler or runtime code implements bit syntax; M7 writes the first.

Three parts of the design that other gates settled are used here as they stand.

- **The scheduler (design section 11).** The engine's work is a sequence of units. A unit costs between 1 and `MAXSTEP` = 16 fuel, its cost is known before it runs, and it runs only when its whole cost fits. A turn spends at most its credit, which is at most Q = 128 fuel, and a stop request is followed by a return within `POLL` fuel. Bulk movement, zero fill and padding scan cost 2 + ⌈bytes / 8⌉ per chunk. This note states its work in those terms and adds no rule to them.
- **Scoped calls (design section 13).** A writer scope is open from the step of its opening instruction to the step in which its closing instruction commits, which is later than the return of the callback. Only that instruction and the teardown of the process remove the scope's mark. The row of a scoped import states three counts, among them c, the result words of the callback that its closing instruction reads. The closing instruction says for every value of those words whether the result is valid. On one that is not it faults before it has any effect, and otherwise it commits. A part of the result that it only passes on is not interpreted (the G3 note, "What the closing instruction checks"). That note leaves to this gate what the close of a writer reads, which values are valid and the fault for the others.
- **The owner function (design section 9).** The interpreter reaches the bytes of an owner only through one function, for the process that executes the step, and that function gives only initialized bytes that the process was given.

## The construction

Five constructions answer the questions.

**Parsing: every check waits for the fields it reads, and for nothing else.** A layout is a list of fields. Each field has at most five checks, and each check reads a known set of fields. The parser takes the fields in source order and makes each check as soon as the last field it reads has been taken. The first check that fails is the result. Nothing ranks the reasons against each other, and the offset of every `Bad` is the start of the last field its check reads. A check that reads no field is made by the compiler. The length check of the reference vector reads only the length field, so it is made when that field is complete, two fields before the payload it sizes.

**Bits and bytes: the type says which, and the owner cannot be observed.** A `bytes` value is a run of whole bytes of its owner, and a `bits` value is any run of bits. A `bytes` field is cut only from a `bytes` subject, so nothing asks at run time where a `bits` value lies in its owner. The result of a parse is then a function of the type of its input, its bits and their number. `Bad` and `Done` hold for every input that extends the one they were given for, and a transport may store an input at any address.

**Building: evaluate, check, write.** A build evaluates its operands, then checks every field, then asks the destination for room and writes. An operand that cannot be evaluated raises the fault of its own expression. Nothing is written before the third phase. A failed check is a fault. A destination without room is the only failure that the build itself reports, and only a writer reports it as a value. Every destination answers the same two questions in the same order: whether it can ever hold a value of this length, and whether it has room for it now.

**Writers: the VM owns the count, and the record belongs to one process.** A writer is a block of fixed capacity and a count of bytes that only a committed append advances, and that is only ever set to a position up to which the block has been written. The bytes counted are always exactly the appends that returned `Ok ()`. Sealing reads the count; the program never states a length. A writer value names its record only for the process that holds the writer's scope open. Of what the callback returns, the provider reads one word, a scalar that says seal or discard. The error is the program's own, so one closing instruction serves every error type.

**Reading: every load is tested on its own, and work comes in chunks.** Whether a field is present is counted in bits of the subject. Whether its bits can be loaded is tested for that load, in the step that makes it, against what the one owner function says the executing process may read. The test is one comparison of a range with that extent, and the same comparison is made of a whole view where native code or a message is handed one, an empty view included. That a view lies inside its owner is an invariant of the compiler and not a test of the VM. A field is cut out of the bytes that hold it by shift and mask. No step does work that grows with a size taken from data: padding and payload copies proceed in chunks of at most 512 bits, and a chunk is one unit of the scheduler.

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

A **constant** is an integer literal or the name of a top-level `val` of an integer type. A size is constant when every name in it is a constant, whatever arithmetic it holds. A term is constant only when it is an integer literal: a name is a variable, also when it names a top-level `val`, and a parenthesized expression is an expression, also when it holds nothing but literals.

Whether a check is **static** is decided by the text of the layout, by one predicate for each check. In a pattern the static checks are those that read no field.

| Check | Static when |
|---|---|
| Size | The size is constant |
| Start | Every `bits` and `pad` field before the field has a constant size |
| End | Every field up to the field, itself included, has a constant size |
| Whether an integer term fits its field | The term is a literal |
| Whether a `bytes` or `bits` operand has the length of its size | Never: the operand is a variable or an expression |
| Whole, in a builder | Every `bits` and `pad` field has a constant size, and the builder has no unsized `bits` field |
| The length of a built value against the largest object of its region or of the heap | Every size is constant, and the builder has no unsized field |

A static check is made by the compiler, with the arithmetic of the run-time check, and a static check that fails is a compile error. Every other check is made at run time. The predicate decides, and not what the compiler or a reader can work out about the values, so a check that arithmetic shows to fail on every input still compiles when its predicate says that it is made at run time. Each row below has the verdict stated.

| Program | Verdict |
|---|---|
| `<<x:u1, n:u8, p:bytes(n)>>` | Compile error: `p` starts at bit 9. Its start check reads no field; only its end check reads `n`. |
| `<<n:u8, a:bytes(n), x:u1, b:bytes(2)>>` | Compile error: `b` starts one bit after a byte boundary whatever `n` is, because `a` holds whole bytes |
| `<<p:bytes(3 max 2)>>` | Compile error: a constant size above its `max` |
| `<<h:bits(k - 2)>>`, with a top-level `val k = 1` | Compile error: a constant size that is negative |
| `<<x:bytes(1)>>`, or the telemetry layout, over a `bits` subject | Compile error: a `bytes` field needs a `bytes` subject ([Bits and bytes](#bits-and-bytes)) |
| `<<w:u8, h:bits(w), p:bytes(1)>>` | Compiles. The start of `p` reads `w` and is checked at run time. |
| `<<n:u8, _:pad(8 * n + 1), p:bytes(1)>>` | Compiles. `p` starts off a byte boundary whatever `n` is, and its start check reads `n`, so it is made at run time: `00` gives `Bad (Alignment, 0)`. The compiler may warn. |
| A builder with the term `f:u5`, where every call passes 40 | Compiles, and faults with `Overflow` when it runs. The compiler may warn. |
| A builder with the term `40:u5` | Compile error: a literal outside its field |
| A builder with the term `(39 + 1):u5`, or `(40):u5` | Compiles, and faults with `Overflow` when it runs: a parenthesized expression is not a literal |
| `Bytes.buildHeap (<<_:pad(8168)>>)` | Compile error: 1,021 bytes, above the 1,020 of a heap byte string (design section 6) |
| `Bytes.buildHeap (<<_:pad(n)>>)`, with `n` 8,168 | Compiles, and faults with `ObjectTooLarge` when it runs |
| `Bytes.buildIn (r, <<_:pad(2097096)>>)` | Compile error: 262,137 bytes, above the 262,136 of a byte object in a region (design section 6) |
| `Bytes.buildIn (r, <<_:pad(n)>>)`, with `n` 2,097,096 | Compiles, and faults with `ObjectTooLarge` when it runs |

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

**A `bytes` field needs a `bytes` subject.** A pattern with a `bytes` field over a `bits` subject is a compile error. The diagnostic names the two ways to write it: a match of the `bytes` value that the bits were cut from, or `bits(8 * n)` for the field. The second is a different layout, and the diagnostic says so. A `bits` field has no start check, so input that the `bytes` field rejects with `Alignment` can be accepted, and its `max` counts bits, so a `max` is multiplied by eight as well. [Layout R](#layout-r-errors-in-competition) with `body:bits(8 * (n - 1) max 64)` as its last field gives `Need 11` for `02 03`, where layout R gives `Bad (Alignment, 12)`. With that rule the start check says everything about the place of a `bytes` field. The subject lies on the byte boundaries of its owner because of its type, the field starts on a byte boundary of the subject because its start check passed, and so the field lies on the byte boundaries of the owner. No test at run time looks at the owner.

**Bits become bytes only through a build.** A build copies its operands, so `Bytes.buildIn (r, <<h:bits>>)` makes bytes of a `bits` value of whole bytes, wherever `h` lies. No operation turns a `bits` value into a `bytes` value without copying it. The other direction is free: a `bytes` value converts to `bits` without a copy. The two then share storage, and nothing follows from that, because the `bits` value is a view like any other.

**So the place of a value in its owner cannot be observed.** What a match, a parse or a build makes of a `bytes` or a `bits` value depends on its type, on its bits and on their number. The eight bits `A7` give the same result as the whole of the owner `A7` and as the view at bit 1 of the owner `53 80` or `D3 FF`. `<<_:u7, p:bits(8)>>` matches the same fifteen bits at bit 1 of the owner `00 A7` and at bit 2 of the owner `00 53 80`. It binds a `p` at bit 8 of the first owner and at bit 9 of the second, both are the eight bits `A7`, and nothing a program does with `p` tells the two apart. A value can therefore be copied, or stored again by a transport, at another address and another bit offset, with no change in what a program computes from it. A `bytes` value can also be sent in a message; a `bits` value is not sendable (design section 12).

### Reading through a view

**Presence** is logical. Before a field of w bits is read at cursor p, the code has established that w ≤ length − p, in bits of the subject. The 3-bit version field of the 11-bit input `A7` and `010` passes that test and is read.

**Storage** is tested where bits are read and where a view is handed whole, and nowhere else. A view that is only made or passed on is not tested. Every step that makes the test resolves the owner in that step, with the one function that maps an owner word, for the process that executes the step, to what this process may read through it (design section 9). An owner word has a meaning only in its process: the same word in two processes denotes what each of them was given, and each reads its own bytes. The function gives an extent of E bits, or nothing.

| Owner | Extent |
|---|---|
| A finished byte object or a byte constant | All of its bytes |
| An independently built bit string | Its logical length. The unused low bits of its last byte are outside it. |
| A loan descriptor | The bytes that were lent, and no more, while the generation of the loan is live |
| A value under construction, null, a word that denotes no bytes of this process | Nothing |

**One comparison is the test in both places.** A range of w bits at position p of the owner lies inside the extent when p ≤ E and w ≤ E − p, with p computed without wrapping. The subtraction cannot wrap once the first comparison has passed. The test fails when the owner resolves to nothing and when the range does not lie inside the extent.

**A load** reads at least one bit, and its range is the bits that it reads: one field, or one chunk of a bulk operation. Each load is tested by itself, and a load that fails the test faults with `Bounds`. A load of bytes also requires an offset that is a multiple of eight, as `GET8` does (design section 9), and it reads whole bytes of the extent, of which there are E div 8. The one byte that stores a bit string of three bits is no byte of its extent, for `GET8` as for a field. A field of no bits and an empty chunk read nothing, so they resolve nothing and test nothing.

**A view is handed whole** by every operation that gives its address to native code, as a native import does (design section 13), or that encodes all of it, as the walk of `send` and of `spawn` does (design section 12). The definition is by what an operation does, so an operation that is added later and does either is covered without being listed. The range is the offset and the length of the view, and it is tested also when the length is zero. A `bytes` view must have an offset and a length of whole bytes as well. For a view that is not empty this is the test of one load of all of its bits. For an empty view it asks what no load asks: that the owner resolves, and that the position lies from 0 to E.

| An empty view | Handed whole |
|---|---|
| At a position from 0 to E of an owner that resolves | Passes. Native code is given the address of that position, which lies in the storage of the owner or at its end, and a count of zero, and reads nothing through it. |
| At a position beyond E | Refused |
| Of an owner that resolves to nothing, null included | Refused |

A view that is refused is a `Bounds` fault at an import, and in the walk it is the failure that section 12 states. The rule for the empty view is needed because "every bit of the view lies inside the extent" is true of a view with no bits wherever it claims to lie, and native code would be given an address that the owner does not have. A compiled program makes no such view: its empty views are slices and fields, which lie inside their subjects.

**The bits of an extent do not change while the process can read them.** An object is not written after the step that completes it. A transport does not write what it has lent, and bytes that a driver is still filling are not lent ([Input from a transport](#input-from-a-transport)). A match that is paused therefore reads the same bits when it goes on, and that is what makes its result independent of where it was paused. The execution contract claims nothing for bytes that change under a running process (the G1 note, "GET8"); under this rule no process reads such bytes.

**Making a view loads nothing and resolves nothing.** A field is cut from its subject by the presence test and one addition to the offset, which faults with `Bounds` if it wraps. The field is a part of its subject, so it reaches nothing that the subject does not reach.

**That a view lies inside the extent of its owner is an invariant of the compiler**, as it is that a `bytes` view is whole bytes. The VM tests loads, not views. Every operation of the language that yields a view keeps both: an owner taken whole, a slice, whose bounds are checked, a field, which is a part of its subject, and a build, which makes a new owner. In a compiled program the storage test therefore does not fail. In an image that the compiler did not produce, the three slots of a view can hold any words, and the tests of each load and of each view that is handed whole are all that safety rests on.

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
| | Handed whole, to a native import or to `send` | Refused: 40 is beyond the extent of 32 bits |
| The same owner, offset 32, 0 bits | Handed whole | Passes. An import is given the address behind the fourth byte and a count of 0. |
| Null, offset 0, 0 bits | `<<>>` | `Done`, 0 bits |
| | Handed whole | Refused: the owner resolves to nothing |
| The 3-bit string `101`, stored as `A0`, offset 0, 8 bits | `<<x:u3>>` | `x` is 5 |
| | `<<x:u8>>` | Fault `Bounds`: the extent is 3 bits |
| | `GET8` of byte 0 | Fault `Bounds`: the extent holds no whole byte |
| Any owner, offset 2³² − 8, 16 bits | `<<_:u8, r:bits(8)>>` | Fault `Bounds` where `r` is made: its offset wraps |
| The four-byte owner, offset 4, 8 bits | A load of a byte | Fault `Bounds`: not on a byte boundary |
| | Handed whole as a `bytes` value | Refused: not whole bytes of the owner |
| Null, or a word that denotes no bytes of the executing process | Any load | Fault `Bounds` |
| One owner word that denotes `11 22 33 44` in one process and `01 02 03 04` in another | A load of byte 0 in each process | `11` in the first and `01` in the second. Each process reads its own bytes, and the interpreter has no way to ask which process a word came from. |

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
- *Allow a `bytes` field over a `bits` subject and test the subject at run time*, so that an input off a byte boundary of its owner gives `Bad (Alignment, 0)`. The bit offset of a `bits` value in its owner, modulo eight, is then part of what the value means. The 8-bit view at bit 1 of the owner `53 80` gives `Bad` under `<<x:bytes(1)>>` and the 9-bit value `A7` and `0`, which begins with the same bits, gives `Done`. The `p` of the two fifteen-bit views in [Bits and bytes](#bits-and-bytes) parses under `<<x:bytes(1)>>` in one program and fails in the other. `Bad` would be final only among inputs at the same offset, a transport that copies an incomplete frame to a fresh buffer could change what it means, and every copy and optimization that moves a `bits` value would have to keep its offset. The error would also have no field to point at, the one exception to the rule for offsets.
- *Fault when a `bytes` field is bound from a `bits` value off a byte boundary.* The offset of such a value can come from data, as in `rest` of `<<w:u8, h:bits(w), rest:bits>>`, so malformed input would end the process.

The rule chosen costs one thing: a program that holds only a `bits` value gets no `bytes` view out of it. It binds the field as `bits`, and where it needs bytes it builds them, which is a copy; or it matches the `bytes` value that the bits were cut from in one pattern, where a misplaced `bytes` field is a `Bad (Alignment, o)` at the width that misplaces it. The conformance test that splits the telemetry frame at every bit uses the layout as it is written for a `bits` subject ([Split points](#split-points)). The rule is a rejection of a form the grammar admits, so it is put to the owner ([question 3](#questions-for-the-owner)).

**Storage is tested at each load, and a view is not checked where it is made.** Rejected: *every operation that makes or accepts a view checks it against its owner.* In an image that the compiler did not produce, a view is three slots that ordinary instructions can fill, so no check at a making establishes anything about the views that exist; only the load is a place that every access passes. A check at the making would also fetch the metadata of an owner for a field that the program only passes on. Rejected as well: *a load faults when its view as a whole does not lie inside its owner.* The view of 40 bits over four bytes would then have two answers for its byte 0, a fault here and the byte itself under `GET8`. The rule chosen is the one `GET8` has: each load is tested on the bits it reads. That a view lies inside its owner stays what it is for the compiler, an invariant that its operations keep.

**A view that is handed whole is tested as a range, empty or not, and the operations are defined by what they do.** Rejected: *the test of one load of all the bits of the view.* It says nothing of a view with no bits, and an empty view at bit 40 of an owner of 32 bits would give an import an address five bytes into storage of four. Rejected: *a list of the operations.* A list of two, a native import and `send`, left out `spawn`, which encodes its argument by the walk of `send`. Rejected: *the same range test for a field of no bits and for an empty chunk.* They read nothing and export nothing, so a test would protect nothing, and `<<>>` over any view would need an owner to resolve.

**Static means constant by syntax.** Rejected: *a check the compiler can decide is a compile error.* Which programs compile would then depend on inlining and constant propagation, and would change with the optimizer. Rejected as well: *a check that elementary arithmetic shows to fail is a compile error*, as the start of `p` in `<<n:u8, _:pad(8 * n + 1), p:bytes(1)>>` is. The rule would have to say which arithmetic the compiler does, and the next layout would lie one step beyond it. Rejected: *a parenthesized expression of literals is a constant.* `(39 + 1)` and `(f 39)` would then differ by what the compiler folds. The cost of the rule chosen is that a layout which can never match, or a term which can never fit, compiles when its check is not static; the compiler may warn, and the first test of the program finds it.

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
| `p:bytes(n)` or `p:bytes` in a pattern over a `bits` subject | Compile error: a `bytes` field needs a `bytes` subject; match the `bytes` value, or write `bits(8 * n)`, which has no start check and counts its `max` in bits |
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
3. **Write.** The destination is asked once for room for the whole value, and it answers two questions in this order: whether it can ever hold a value of this length, and whether it has room for it now. Then the value is written.

| Check | Passes when | Fault |
|---|---|---|
| Size | The size is not negative and not above its `max` | `Bounds` |
| Start | The field starts on a byte boundary, if it is a little-endian integer or `bytes` | `Bounds` |
| End | The end of the field, counted in bits, fits `int` | `Overflow` |
| Value | An integer lies in the range of its field, signed bounds included. A `bytes` or `bits` value has the length its size states. | `Overflow` for an integer, `Bounds` for a length |
| Whole | The value ends on a byte boundary, for every destination except `Bits.buildIn` | `Bounds` |

| Destination | A value it can never hold | No room now |
|---|---|---|
| `Bytes.buildIn`, `Bits.buildIn` | Longer than the largest byte object or bit string of a region: fault `ObjectTooLarge` | Fault `RegionLimit` (design section 5) |
| `Bytes.buildHeap` | Longer than a heap byte string, 1,020 bytes (design section 6): fault `ObjectTooLarge` | Fault `HeapLimit` |
| `Buffer.buildInto` | Longer than the capacity of the block: `Err TooLarge` | `Err Full` |

A static length that a region or the heap can never hold is a compile error ([Static checks](#static-checks)). A writer that returns an error is as the third phase found it.

Precedence follows from the phases: an operand fault, then the first failed check, then the destination, and at the destination "never" before "not now".

**The largest object of a region.** An object header states the payload of an object as a count of words in 16 bits, and a packed object spends one payload word on its count (design section 6). With that header a byte object in a region holds at most 65,534 words of bytes, which is 262,136 bytes, and a bit string holds 2,097,088 bits, in the same storage. A request for one more byte finds room in a region with a ceiling of 300,000 bytes, and no header can describe the object. The figure is G4's, with the header ([What other gates own](#what-other-gates-own)). What a build does at it is settled here, and it adds no case: the heap has the two refusals and their order already, since `ObjectTooLarge` is raised before any collection is attempted (design section 6), a writer has them as `TooLarge` and `Full`, and a region gets the same pair. "Never" comes first because it is a fact about the value alone. A build of a value that no region holds faults in the same way whatever the region has free, on every run and every board. Rejected: *`RegionLimit` for both.* A program whose value is one byte too long for any region would be told that a ceiling is too low.

| Build | Length | Result |
|---|---|---|
| `Bytes.buildIn (r, <<_:pad(n)>>)`, with room in `r` | `n` 2,097,088 | 262,136 zero bytes |
| | `n` 2,097,096 | Fault `ObjectTooLarge` |
| The same, with a ceiling of 1,000 bytes | `n` 2,097,096 | Fault `ObjectTooLarge`, not `RegionLimit` |
| | `n` 16,000 | Fault `RegionLimit` |
| `Bits.buildIn (r, <<_:pad(n)>>)`, with room in `r` | `n` 2,097,088 | A bit string of 2,097,088 zero bits |
| | `n` 2,097,089 | Fault `ObjectTooLarge` |
| `Bytes.buildIn (r, <<_:pad(n), f:u5, _:pad(3)>>)`, with `f` 40 | `n` 2,097,096 | Fault `Overflow`: a check comes before the destination |

**Where room is taken.** For a writer the room is tested in the third phase and nowhere else. An append that would fault therefore never returns an error value, because `Err Full` has to mean that a valid value did not fit. A region is asked in the third phase as well, and nowhere else: with a region that is exhausted and `f` 40, `Bytes.buildIn (r, <<f:u5, _:pad(3)>>)` faults with `Overflow`. A build into the heap whose length is not static computes the length from sizes that have passed their checks, so it reserves in the third phase by necessity. One build may take its room earlier, and no other: a build into the heap of static length, from the reservation of the straight-line group of allocations it stands in, which is made before the group (design section 6).

```sml
val a = Bytes.buildHeap (<<1:u8>>)
val b = Bytes.buildHeap (<<f:u5, _:pad(3)>>)
```

With `f` 40 the evaluator makes `a` and then faults with `Overflow`. The compiled code does the same, or, when the heap has room for one of the two objects only and the two builds share a reservation, it faults with `HeapLimit` before `a` is made. That is the contract of design section 5 for every resource fault: the VM agrees with the evaluator or stops earlier with a resource fault, and it never produces a different result. A resource fault is never a value, so no program can branch on which of the two it met. Section 5 would allow a region to fault early as well. Nothing uses that: a region is asked by the build itself, there is no group to share a reservation with, and one answer for the exhausted region is worth more than a freedom with no user.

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
- The callback returns `Ok ()` to seal the block at the count and an `Err` to discard it. The provider looks only at which of the two it is, and it finds that in one word ([What the provider reads](#what-the-provider-reads)). The error type is the callback's own, as the result type of an `Rx.take` callback is (design section 19). The result is global, like the result of every scoped callback (design section 5), so the writer cannot leave in the error.

Under these types both examples of the design are well typed.

| Example | Typing |
|---|---|
| `emit` (section 7) | `Err Buffer.TooLarge` and `Buffer.buildInto (dst, <<…>>)` both have type `(unit, Buffer.buildError) result`, so the `if` has one type |
| `Tx.send (tx, done, fn w => Buffer.buildInto (w, <<…>>))` (section 13) | The `fn` has type `local writer -> (unit, Buffer.buildError) result`, an instance of `local writer -> (unit, 'e) result` |

The destination of `Buffer.buildInto` is a writer and nothing else. A program-owned mutable buffer as a destination would need a count of its own and a rule against overlap, and no example needs it.

There is no `Builder.append`. An append is one `Buffer.buildInto` on a writer, a stream is a sequence of them, and partial progress is the count. A second streaming interface would have no consumer that the first does not serve.

Rejected: *one error type shared by all resource operations.* A match on the result of an append would have to name `Busy`, `Timeout`, `Closed` and `Stale`, which an append never returns, or hide them behind a wildcard that also hides a case added later.

### What the provider reads

The source type `(unit, 'e) result` has a representation for each error type (design section 6). The closing instruction of a scoped import has one row, with a fixed number c of result words that it reads and a statement, for every value of those words, of whether the result is valid (design section 13). Four instances show what has to be settled between the two.

| Error type | The callback's result | Words |
|---|---|---|
| `unit` | A scalar: 0 for `Ok ()`, 1 for `Err ()` | 1 |
| `Buffer.buildError` | Flat: tag, scalar | 2 |
| `bytes` | Flat: tag, reference, scalar, scalar | 4 |
| `u64 * u64` | Boxed: one reference, with the tag in the shape of the object | 1 |

**The closing instruction of a writer reads one word, the disposition.** It is the first result word of the callback, in slot A + 1 of the scoped call, and it is a scalar: 0 seals the block and 1 discards it. So c is 1 for every operation that provides a writer, whatever the error type.

- **Why the first word.** In the first three rows the first word is the tag of the result, and the tags of `result` are 0 for `Ok` and 1 for `Err`, the numbers of its constructors (design section 6). A compiled callback therefore returns the disposition by returning its result. Nothing is converted and nothing is wrapped.
- **The fourth row is a compile error.** The result of a writer callback must be a scalar or a flat value. A callback whose result would be boxed is refused, and the diagnostic names the fix, which is to wrap the error in a datatype of its own: `datatype wide = Wide of u64 * u64` is boxed, so `(unit, wide) result` is a tag and one reference. A result is boxed when its error occupies more than three slots.
- **Validity.** The disposition is valid when it is 0 or 1. On any other word the closing instruction faults with `Bounds` before it has any effect: nothing is sealed, submitted or released, the mark stays, and the teardown of the process abandons the scope (design section 13, Closing). A callback written by hand can return no word and leave in that slot whatever its frame held, and the instruction has an outcome for every value.
- **The error.** The words of the error follow the disposition, where the return of the callback left them. The closing instruction neither reads nor writes them, and its outcome does not reach them. The code after it reads them as it reads the results of any call, on the path where the outcome says that the callback returned an error. How many they are, and which of them are references, is what the compiler knows of the instance. It is no part of the row of the import.

Two uses of one operation with different error types are therefore the same closing instruction with the same row, and the image states no count.

**The outcome.** What an operation returns to its caller belongs to its signature, and for `Tx.send` that is G7b's. Of the row of every operation that provides a writer this note requires four things: c is 1; the validity rule and the fault are those above; the outcome tells a block that was sealed from one that was discarded; and the outcome leaves the words of the error, from slot A + 2 on, as the return left them. The test writer of M7 gives the program the callback's result as it is.

**What a discard releases.** On the disposition 1 the closing instruction abandons the operation, as the teardown of the process would, and the process goes on. What an abandoned operation releases is defined once, for the teardown (design section 13), and a discard is that release, made in the step of the closing instruction. The block goes back to the pool, and whatever else the opening instruction took is free again: for `Tx.send` the request slot, the registration and the transfer record, with the quota they counted against. Nothing is submitted and no completion is delivered. A callback that finds its record too long for the block can return an error any number of times, and the next send finds its slot. A request has no state for a callback that returned an error; it is released.

Rejected alternatives:

- *A row for each instance, with the layout of its error* (the third review's second option). The verifier and the interpreter take the counts of an import from one table, and no count that an image states takes part (design section 13). An instance would need a row of its own in that table or a count from the image, for words that the instruction only passes on.
- *A closing instruction that also accepts a boxed result*, by resolving the reference and reading the tag in the shape of the object. It is a second form of the instruction, with a validity rule and tests of its own, for errors wider than three slots. It can be added later and changes nothing of the form above.
- *A wrapper that the compiler puts around the callback*, which returns the disposition first. When the callback is not a literal `fn` the wrapper is a closure, and its allocation is hidden in an operation that is used because it allocates nothing.
- *A callback of the one type `local writer -> (unit, Buffer.buildError) result`.* It has one layout of two words. A callback could then discard only by naming a `Full` or a `TooLarge` that no append returned, and a program that stops for a reason of its own could not say which.
- *A block sealed whatever the callback returns, and an operation that empties the writer.* The closing instruction would read nothing. A callback that ends with a failed append would then send what its earlier appends wrote while its caller is told of an error, and the count would no longer only grow.

The limit on the error rejects a form that the type `(unit, 'e) result` admits, so it is put to the owner ([question 4](#questions-for-the-owner)).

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
| The closing instruction commits on `Ok ()`, the disposition 0 | | Sealed at the count |
| The closing instruction commits on an `Err`, the disposition 1 | | Discarded, with everything else that the opening instruction took; the process goes on |
| The closing instruction finds a disposition that is neither | | The fault `Bounds`; discarded by the teardown |
| The process is ended after the closing instruction has committed | | As the close left it: a sealed block stays sealed |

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

The case that E4 asks about: a first append succeeds, a second returns an error, and the callback ignores it and returns `Ok ()`. The block is sealed with the first append and nothing else. This is not a wrong result reported as right. Every byte sent was written by an append that succeeded, and the program was told which append did not.

Rejected alternative: *a failed append poisons the writer*, so that later appends fail and the scope discards the block whatever the callback returns. It protects a program that drops an error. It also forbids the one use a sequence of appends has, which is to add records until one does not fit and send the rest; that program would have to compute each record's size by hand before appending, repeating the layout the builder already states.

### Any admitted image

The rules above are rules of the source language, and the compiler keeps them. The safety of a block must not rest on that: the interpreter gives every instruction an outcome for every value of the slots it reads (design section 9), and the builder instructions are held to the same standard. For every admitted image, whatever instructions it executes, four statements hold.

- **Whose writer.** A writer value is resolved by one function, as an owner word is. For the process that executes the step, it gives the record of a writer whose scope this process holds open, and it gives nothing for any other word: the writer of another process, a writer whose scope has closed, also when its record or its block serves a later scope, a word that never named a writer. `Buffer.written`, the test of the room, every write and every step of a write that resumes resolve their writer in the step that uses it. An operation whose writer resolves to nothing faults, having read and written nothing. The closing instruction and the teardown of a process resolve no program value: they reach the record through the mark of its scope, which the program cannot write (design section 13).
- **Where it writes.** The VM writes to a block only at the position that its record holds, and inside the room that the record reserved for the append in progress. The record holds both. A step that resumes a write therefore continues the append of the record that its writer value resolves to, at the position of that record, and faults when that record has no append in progress. No instruction supplies a position or a count, so with two writers open in one process a step that is given the other writer writes inside that writer's own reservation or not at all.
- **What is counted.** The count is only ever set to a position up to which every byte has been written, whole, through this record since the block was acquired. A block is sealed at the count, so no byte that an earlier holder left in the block is sent.
- **What it reads.** Every step of a write reads its sources through their views, by the rule of [Reading through a view](#reading-through-a-view), and resolves each again in the step that reads it. A value under construction is not a source: no owner word denotes a value that a build is writing until the step that completes it, so bytes that no build has finished are never read or copied, by the process that builds them or by any other.

The third statement is the one that prevents disclosure, and it is a property of the construction: a count that follows the write position cannot cover a byte that was not written. The first is what keeps one process out of the block of another. Without it a write could satisfy the other three, staying inside a reservation and advancing only over written bytes, and still land in a block that its process does not hold. A hand-assembled image can still complete an append early or leave one out. It then sends fewer of its own bytes, which hurts nobody else.

The representation of the record, how a writer value names it, the state a paused write keeps and the fault of each refusal are settled with the builder instructions of M7.5 and at the memory and ownership gates ([What other gates own](#what-other-gates-own)).

### The two ideas

**`unit_result_and_written`: confirmed.** Claim: `Buffer.buildInto` returns unit on success for every destination and `Buffer.written` reads the count; the telemetry builder and the `Tx.send` example typecheck unchanged under it. Evidence: the typing table above. The `Tx.send` example is well typed as it stands. `emit` keeps its shape and its result type, with one edit the claim did not foresee: it writes its error as `Buffer.TooLarge`, because the constructor belongs to `Buffer.buildError` and not to a type shared by all operations. The count has one copy, in the writer record.

**`count_result_discarded`: refuted.** Claim: `Buffer.buildInto` keeps its count result and a writer callback discards it explicitly; the same two examples settle which reads better. Evidence: with `Buffer.buildInto : local writer * <<…>> -> (int, Buffer.buildError) result`, `emit` is well typed, and the `Tx.send` example is not: its `fn` has type `local writer -> (int, Buffer.buildError) result` where the callback needs `(unit, 'e) result`. It has to become `fn w => Result.map (fn _ => ()) (Buffer.buildInto (w, <<…>>))` at every send. The returned count would also be the length of one append, while the sealed length is the total of all of them, so a program with two appends would hold two numbers called "written" that differ.

## Input from a transport

Design section 7, "Fragmented input", states what a pattern is owed by whatever delivers its input. Four decisions are behind it.

**The input of a pattern is one contiguous `bytes` view.** A pattern matches a value, and a `bytes` value is an address and a count. A transport that holds its input in a ring or in several spans makes it contiguous before it lends it, and in 0.1 it does so by copying: the adapter of a driver copies what the device produced into a pool block and lends the block (design section 13, "Streams and DMA"). No split is visible to a program, so the result of `parse` cannot depend on one. Rejected: *a cursor over two spans that a pattern reads directly.* The body `10 20 30` of the first telemetry vector, stored with `10` at the end of one span and `20 30` at the start of the other, has no address and count, so either the `bytes` field is not a `bytes` value or every consumer of bytes learns about owners in pieces. Nothing in 0.1 lends storage that is not contiguous: lending a span of a DMA ring directly is later work in section 13, and an owner in pieces belongs with it.

**Views stay true because they are local.** The input is lent for a scope, and a field bound from it is a view that is local to that scope (design section 5). While the scope is open the transport neither writes the lent bytes nor drops or refills them; when it has closed, no view is left. What the program consumed takes effect when the scope closes, which is the commit of its closing instruction (design section 13). An incomplete frame is kept by one side: the program consumes nothing of it and is offered its bytes again, together with those that follow them in the same run, or it copies the bytes it needs into bounded storage of its own.

**An input is one run of the stream.** Contiguous storage does not make a frame. Its bytes must also have followed each other on the wire, and a transport can lose bytes in the middle of a stream: a device that cannot stop overwrites or drops in its driver, and a transfer can be cut short (design section 13). A **run** is a stretch of the stream that the transport holds with no byte missing inside it. Every input is one run. A loss ends the run, and bytes from before a loss are never offered in one input with bytes from after it.

The telemetry prefix `A7 35 00 03 FE FF 10` gives `Need 16`. The transport then loses the byte `20` and receives `30 A7`, where `A7` begins the next frame.

| Offered | `parse` result | |
|---|---|---|
| `A7 35 00 03 FE FF 10 30 A7`, the prefix and the bytes after the loss in one input | `Done`, 72 bits, with the body `10 30 A7` | A frame that nobody sent, and no bit of the input shows it. This input is never offered. |
| `30 A7`, a new run | `Bad (Literal, 0)` | The program resynchronizes and finds `A7` |

The parser cannot tell the two apart, so the property is the transport's, beside the two it has: the bytes of an input do not change, they are contiguous, and they are one run. Bytes that an adapter drops from the front of what it holds, as it does when its storage is full (design section 13), leave no gap in the rest. The run then starts later, at a place that may lie inside a frame, as the start of any stream may.

Two things follow, and design section 7 states both. A program is told that a run has ended, by a loss, by a transfer that was cut short or by the end of the stream, no later than it is offered the bytes that follow. `Need` says how many bits a frame still lacks and cannot say that they will never come, and a program that keeps an incomplete frame in storage of its own has to learn when to drop it. And a transport learns of a loss from a value that a decision of the engine may read. The loss count of an event ring is not such a value: no decision reads it, so that a run can be replayed (design section 14, and the G2 note). What becomes of the bytes held from a run that has ended, how the program is told, and the budget of the resynchronization are G7b's ([What other gates own](#what-other-gates-own)).

**The bound on reassembly is compared on totals, at every `Need`.** `Need k` is an increment, and the limit of a transport is a total. A transport declares the longest frame it reassembles, B bytes, and holds no more of a frame than that, so the L bytes it holds of a frame are at most B. `Need k` says that the frame is at least L + ⌈k / 8⌉ bytes long, and the bits it names can be waited for only when ⌈k / 8⌉ ≤ B − L. The comparison is made in that form, before anything is reserved or awaited. B − L is not negative, and ⌈k / 8⌉ is taken as k div 8 and one more when a remainder is left, because k + 7 can leave `int`. The input of a transport is a `bytes` value, so L is whole bytes and no bit offset enters the comparison.

The comparison shows that the known extent fits. It does not show that the frame fits, because the known extent is a lower bound on the frame ([Known extent](#known-extent)). It is therefore made after every `parse` that gives `Need`, and a frame is given up at the first comparison that fails. Layout R shows the difference in the last three rows below: the first byte `02` fixes a body of one byte behind a head of unknown size, so no frame that begins with it has fewer than three bytes, and a transport of two bytes still passes the first comparison.

| Held | L | B | `Need` | Decision |
|---|---|---|---|---|
| `A7 35 00 03`, telemetry | 4 | 8 | 40 bits, 5 bytes | 5 is more than 8 − 4: the frame of 9 bytes never fits, and is not awaited |
| `A7 35 00 03`, telemetry | 4 | 9 | 40 bits, 5 bytes | 5 is at most 9 − 4: awaited |
| `7F FF FF DF`, `<<n:u32be, _:pad(n)>>` | 4 | 1,024 | 2,147,483,615 bits, 268,435,452 bytes | Not awaited |
| `02`, layout R | 1 | 2 | 8 bits, 1 byte | 1 is at most 2 − 1: awaited |
| `02 00`, layout R | 2 | 2 | 8 bits, 1 byte | 1 is more than 2 − 2: not awaited |
| `02 08`, layout R | 2 | 2 | 16 bits, 2 bytes | Not awaited |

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

**Chunks are counted in bits.** A bulk operation over n bits runs in chunks of 512 bits counted from its first bit, the last one shorter: ⌈n / 512⌉ chunks, and one empty chunk when n is zero. The chunks follow from n alone, whatever the grant, the alignment or the helper used, so the fuel of an operation that runs to its end is a function of its length. A scan of padding can end sooner: it ends with the first chunk that holds a bit that is not zero. That chunk is charged as any other, on its length, which is known before it runs, and the chunks after it are not run. A `pad` field of 4,096 bits costs one chunk, 10 fuel, when its first bit is set, and eight chunks when only its last bit is. A `pad` field of a constant size of at most 64 bits may instead be treated as an integer field of zeros.

**Storage is touched in bytes, and the two counts differ.** A chunk of b bits that does not start on a byte boundary can lie in ⌈b / 8⌉ + 1 bytes of its source: 65 for a full chunk. Its first and last byte can hold bits that are not its own, and a read masks them away. In `<<x:u1, _:pad(512), y:u7>>` the padding is one chunk of 512 bits in 65 bytes, sharing its first byte with `x` and its last with `y`, and a match of `80`, 63 zero bytes and `7F` gives `Done`. A 64-bit integer at bit 1 lies in nine bytes.

**A write never reads its destination.** Each byte of the destination is written once and whole, when its last bit is known. The bits of a byte that the build has not finished, seven at most, are part of the state of the write, in a scalar slot, and pass from one field or chunk to the next. A full chunk that starts at bit 1 of a byte takes one bit over from the field before it, completes 64 bytes and hands one bit on. Where a value ends inside a byte, which only `Bits.buildIn` allows, the rest of that byte is written as zero. So no bit of a built value comes from what its storage held before.

| Build | Storage before | Storage after |
|---|---|---|
| `Bits.buildIn (r, <<5:u3>>)` | `00` | `A0` |
| | `FF` | `A0`. A write that kept the other bits of the byte would leave `BF`. |
| `Bytes.buildIn (r, <<x:u1, _:pad(512), y:u7>>)`, with `x` 1 and `y` 127 | 65 bytes `FF` | `80`, 63 zero bytes and `7F`, also when the process is paused before and after the chunk |

This is the rule a value under construction has already, that nothing reads it ([Any admitted image](#any-admitted-image)), applied to the build itself, and it makes the count of a writer mean what it says: a byte is counted when it has been written whole. Rejected: *a write that reads a byte, replaces its own bits and writes the byte back.* In fresh storage the bits it keeps are those of an earlier holder, and the write would need to be told which bits of a byte are fresh.

**The cost floor is measured for each charge.** The charge of a chunk is the same at every alignment, and design section 11 measures every path at its worst. A chunk has a path for each of its charges, from 2 to 10, and the floor of each is measured on the worst alignment and on the worst of the paths that have the charge: an empty chunk, a short one, a chunk that completes its operation, one that resumes, and a scan that stops at a bit that is not zero. A short shifted chunk has a small charge and still resolves an owner, masks its first and last byte, and resumes or completes. A full chunk reads at most 65 bytes and completes at most 64 ([What other gates own](#what-other-gates-own)).

**In the scheduler's terms.** A chunk is one unit of its process (design section 11). Its cost is known before it runs, from the length of the operation and the position reached, and it is at most 10 fuel, less than `MAXSTEP`. The position is kept in a scalar slot, so between two chunks there is a step boundary like any other, where the process can be paused and can be ended. This note claims nothing about how long another app waits. That follows from section 11 as for any work of an app: a turn spends up to its credit, and a stop request is followed by a return within `POLL` fuel. With Q at 128, a turn of full credit runs twelve full chunks, 120 fuel, and ends because the thirteenth does not fit the 8 that are left. No chunk yields, and none needs to.

For `<<n:u32be, _:pad(n)>>` the header `00 02 00 00` announces 131,072 bits of padding. Presence comes before content, so nothing is examined until the sender has delivered all 16 KiB; then the receiving app spends at most 256 chunks on it, 2,560 fuel of its own turns.

A build can be paused during its write. The value under construction is not visible until the write is complete: in a region or the heap no owner word denotes it before the step that completes it ([Any admitted image](#any-admitted-image)), and in a writer it lies beyond the count. No other process can reach either. A process that ends during a build leaves no value and no counted bytes behind.

A writer has a deadline, like a loan (design section 13). Expiry ends the process with `LoanExpired` at a step boundary, which may fall between two chunks of an append, or between the return of the callback and the closing instruction. The count is then what the committed appends made it, and the block is discarded.

## Costs

| Operation | Cost |
|---|---|
| `parse` of a complete frame | One comparison of the input length with the known extent for each time the extent grows (two for a telemetry frame); at most one read of each integer field, with one resolution of the subject for each read; one size, start or end check for each that is not static (two for a telemetry frame: the size and the end of the body); no read of a payload that is only borrowed; no allocation |
| `parse` of a prefix | The same up to the first incomplete field, with a presence test for each field taken after a comparison failed, then one `Need` |
| A caller that waits for `Need` | One `parse` each time the known extent has arrived: two for a telemetry frame after the first attempt |
| A bulk operation over n bits | ⌈n / 512⌉ chunks, and one when n is zero; for a scan that fails, the chunks up to the first that holds a bit that is not zero |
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

`<<w:u8, n:u32be, h:bits(w), p:bytes(n)>>`. The fields are `w` at bits 0 to 8, `n` 8 to 40, `h` from 40 for `w` bits, and `p` after it. The start of `p` reads `w`. Its size reads `n`. Its end reads `w` and `n`, and is due at `n`, the later of the two.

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

The result of the callback, as the test writer's closing instruction finds it. The first result word is the disposition, and the words after it are not read ([What the provider reads](#what-the-provider-reads)).

| Error type | The callback returns | Result words | Block | The program gets |
|---|---|---|---|---|
| `unit` | `Ok ()` | 0 | Sealed | `Ok ()` |
| | `Err ()` | 1 | Discarded | `Err ()` |
| `Buffer.buildError` | `Ok ()` | 0, 0 | Sealed | `Ok ()` |
| | `Err Buffer.Full` | 1, 1 | Discarded | `Err Buffer.Full` |
| `bytes` | `Err d`, with `d` the byte constant `10 20` | 1 and the three words of `d` | Discarded | `Err d`, and `d` still reads `10 20` |
| `u64 * u64` | | | | Compile error: the result would be boxed; the diagnostic says to wrap the error in a datatype |
| `wide`, with `datatype wide = Wide of u64 * u64` | `Err (Wide (1, 2))` | 1 and one reference | Discarded | `Err (Wide (1, 2))` |
| Any, in a hand-assembled image | A first result word of 2 | 2 | Discarded by the teardown | Nothing: the closing instruction faults with `Bounds` |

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
| `Bits.buildIn (r, <<5:u3>>)` | | 3 bits, stored as `A0`, whatever the storage held |
| `Bits.buildIn (r, <<(39 + 1):u5, _:pad(3)>>)` | | Fault `Overflow`: the term is an expression, so its check is made at run time |
| `Bytes.buildIn (r, <<5:u3>>)` | | Compile error: not whole bytes |
| `Bytes.buildIn (r, <<h:bits(w)>>)` | `h` of 3 bits, `w` 3 | Fault `Bounds`: not whole bytes |
| `Bytes.buildIn (r, <<h:bits>>)` | `h` the eight bits `A7`, at bit 1 or at bit 2 of its owner | `A7` |
| `Bytes.buildIn (r, <<h:bits(w), d:bytes(n)>>)` | `h` of 3 bits, `w` 3, `d` of 1 byte, `n` 1 | Fault `Bounds`: `d` would start at bit 3 |
| | `h` of 1 bit, `w` 1, `n` 268,435,456 | Fault `Bounds`: the start is checked before the end |
| `Bytes.buildHeap (<<_:pad(8160)>>)` | | 1,020 zero bytes |
| `Bytes.buildHeap (<<_:pad(8168)>>)` | | Compile error: above the 1,020 bytes of a heap byte string |
| `Bytes.buildHeap (<<_:pad(n)>>)` | `n` 8,168 | Fault `ObjectTooLarge` |
| `Bytes.buildIn (r, <<_:pad(n)>>)` | `n` 2,097,088 | 262,136 zero bytes |
| | `n` 2,097,096 | Fault `ObjectTooLarge`, whatever room `r` has |
| `Bits.buildIn (r, <<_:pad(n)>>)` | `n` 2,097,089 | Fault `ObjectTooLarge` |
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
| Finality | For generated layouts, with and without a final unsized field, and generated inputs, each extended by whole bytes for a `bytes` subject and by bits for a `bits` subject: an input that extends one that gave `Bad` gives the same `Bad`; after `Need k` no extension shorter than k gives `Done`; without a final unsized field, an extension of an input that gave `Done` gives the same `Done`; the offset of every `Bad` is the start of a field that the input holds whole. Among the inputs are `A7 55` and its extension `A7 55 02 01` under the telemetry layout, which both give `Bad (Literal, 8)`. | An offset computed from the input length instead of the field start. The reasons ranked, with `Length` above `Literal`: `A7 55` gives `Bad (Literal, 8)` and its extension `A7 55 02 01` gives `Bad (Length, 16)`. |
| Remainders | Every row of the remainder table | The empty layout treated as an error: `<<>>` gives `Need`. `mod` computed through a quotient: the signed minimum by −1 gives `Bad`. `mod` truncated: −7 by 2 gives `Bad`. The padding compared in whole bytes: the valid 65 bytes give `Bad (Padding, 1)`. |
| Views | The view table, and the same bits at every offset from 0 to 7 in owners padded with zeros and with ones | A field loaded without its mask: the flags of the row with ones differ. Alignment counted in the owner: layout H at offset 3 gives `Bad (Alignment, …)`. A `bits` field read from the byte boundary before it: the two `p` differ. |
| Views and loads | The three views over four bytes give the outcome of every row of the first table of [Reading through a view](#reading-through-a-view), for a field and for `GET8`. In a hand-assembled image, every row of the second table has its outcome, with each view that is handed whole given to a native import and to a `send`. Two processes of one image hold different bytes under one owner word and each reads its own, and a third, which holds nothing under that word, faults with `Bounds`. | Storage tested for the view as a whole: byte 3 of the view of 40 bits faults. The storage test left out of a field load: byte 4 is read from behind the owner. The extent of a bit string taken in whole bytes: `<<x:u8>>` over the 3-bit string gives a value, and `GET8` reads its byte 0. The offset added without a check: `r` is made at offset 0. The owner looked up without its process: both processes read the same bytes. The range of a whole view not tested when it is empty: the import is given the address five bytes into the owner of four. A null owner accepted for an empty view: the import is given an address made from null. |
| Reference function | The compiled parser and the evaluator agree with an independent function that lists the checks of a layout, takes as the due field of each the greatest field position among the binders it reads, orders them by the order rule and runs them, on generated layouts and inputs with sizes of several names in every order | Any of the seeds above, on layouts no table lists |
| Whole match | `receive` accepts the first vector and rejects the fourth for its trailing byte; `<<>>` matches only the empty subject | The trailing-input check removed: the fourth is accepted |
| Static checks | Every row of the table in [Static checks](#static-checks) and of the two segment tables has the verdict stated for it: the compile errors are refused with their diagnostics, the legal forms compile, and the row with `f` always 40 compiles and faults | A range check moved to compile time after constant propagation: that row is refused. The static start check dropped: `<<x:u1, n:u8, p:bytes(n)>>` compiles. The subject rule dropped: `<<x:bytes(1)>>` over a `bits` subject compiles. A check decided by arithmetic: `<<n:u8, _:pad(8 * n + 1), p:bytes(1)>>` is refused. A parenthesized expression of literals folded: `(39 + 1):u5` is refused. |
| Round trip | For every format, a pattern whose terms are binders and literals, and the builder of the same text: the builder rebuilds from the bound values the bytes the pattern matched | Big and little endian exchanged in the builder only: the rebuilt bytes differ |
| Skipped fields | `<<_:u8>>` and `<<_:bytes(2), x:u8>>` match and read nothing of the skipped field; the same text is refused as a builder | `_:u8` accepted in a builder and written as zero |
| Builder bytes | The builder table and the frame, into a region, the heap and the test writer, over storage that held zeros and over storage that held ones, uncut and with the process paused at every step boundary of the write | Big and little endian exchanged: `FF FE` in place of `FE FF`. Fields packed from the low bit: `A9` in place of `35`. A chunk written in whole bytes: `<<x:u1, _:pad(512), y:u7>>` gives a first byte `00`. A partial byte merged with what the storage held: `<<5:u3>>` over `FF` is stored as `BF`. The unfinished byte dropped at a pause: the first byte of the padded value is `00` when the process is paused after `x`. |
| Builder faults | Each fault row of the builder table, with the fault named; nothing is written before the fault | The range check removed: `flags` 40 gives `Ok ()` and a wrong byte. Sizes computed in the check phase: the first `<<a:bytes(m), b:bytes(n + 1)>>` row gives `Bounds`. Length before end: the 268,435,456 row gives `Bounds`. |
| Operand limit | A builder with 86 operands that are views is refused with the frame-limit diagnostic; a builder with 16 operands that have effects runs each once, in source order, before the first byte is written | The limit not applied to builder operands: the image is refused at admission. An operand evaluated again at the write: its effect is seen twice. |
| Fault before room | Capacity 0 and `flags` 40 give `Overflow`. `Bytes.buildIn (r, <<f:u5, _:pad(3)>>)` with `f` 40 and a region that is exhausted gives `Overflow`. | Room tested before the checks: `Err TooLarge` from the writer, `RegionLimit` from the region |
| Largest object | The rows of the table in [Evaluate, check, write](#evaluate-check-write): 262,136 bytes and 2,097,088 bits build in a region with room; one byte or one bit more faults with `ObjectTooLarge`, also in a region with a ceiling of 1,000 bytes; the static forms are compile errors | The limit tested after the room: the small region gives `RegionLimit`. The limit not tested: the build of 262,137 bytes makes an object whose header states a payload of 0 words. The static limit not checked: `Bytes.buildIn (r, <<_:pad(2097096)>>)` compiles. |
| Callback results | Every row of the table of callback results, through the test writer, in the evaluator and the VM, with the callbacks of two error types used in one function of one image | The disposition tested as zero or not zero: a first result word of 2 discards the block and nothing faults. The outcome written over the error: `d` arrives with a changed word. The limit on the error not applied: the `u64 * u64` callback compiles, and its close faults when it runs. |
| Discard | A test writer with one block: a callback returns an error three times, and the fourth call gets the block and seals it | The block kept on a discard: the second call is declined |
| Appends | Every row of the writer table, with `Buffer.written` and the sealed bytes, in the evaluator and the VM | The count advanced before the room test: the fifth row seals 18 bytes. `Full` reported where `TooLarge` belongs: the third row gives `Err Full`. The room tested before the operands are evaluated: the outer append of the nested case at capacity 1 returns `Ok ()`. |
| Interrupted append | A callback appends 200 bytes to an empty test writer of capacity 256 and returns `Ok ()`. With the process ended at each step boundary in turn, by the expiry of the writer's deadline: before the commit step the provider reports a discard at count 0; from the commit step to the commit of the closing instruction it reports a discard at count 200; nothing is sealed in either. With a 9-byte append committed first, the counts are 9 and 209. With the process paused and resumed at every step boundary, the block is sealed with the same 200 bytes as in an uncut run. With the process ended after the closing instruction has committed, by a fault of the next instruction, the block stays sealed with the 200 bytes; the expiry of the deadline cannot give this case, because the scope is closed. | The count advanced with each chunk: an end after the first chunk reports 64. The block sealed at the return of the callback: an end between that return and the closing instruction seals 200 bytes. The teardown discarding the block of a scope that has closed: nothing stays sealed. |
| Chunks | `<<n:u32be, _:pad(n)>>` with `n` 4,096 and 512 zero bytes gives `Done` in 8 chunks of 512 bits at 10 fuel each; with the last bit set it gives `Bad (Padding, 32)` after the same chunks; with the first bit set it gives `Bad (Padding, 32)` after one chunk, at 10 fuel; with `n` 0 the padding is one empty chunk at 2 fuel; with `n` 513 it is two chunks, at 10 and 3 fuel. The padding of `<<x:u1, _:pad(512), y:u7>>` is one chunk at 10 fuel, matched and built. A builder of `_:pad(n)` with `n` 4,096 writes 512 zero bytes in 8 chunks. Single-step mode gives the same results and the same fuel. | The padding examined in one step: a step covers 4,096 bits. Chunks counted from a byte boundary of the owner: the padding at bit 1 takes two chunks. The scan run to its end after a bit that is not zero: the padding with its first bit set costs 80 fuel. |
| Parse counts | Parsing the first vector compares the input length at most twice, reads at most five integer fields with at most five resolutions of the subject and no byte of the body, and allocates nothing; the parser is `@noheap` | The combined comparison removed: six comparisons. The body touched while matching: three more bytes read. |
| Build counts | Building the 9-byte frame into the test writer writes 9 bytes once and allocates nothing | The payload copied through a temporary: 12 bytes written, or one allocation |
| Heap room | `Bytes.buildHeap` of 1,020 bytes of static length builds; of 1,021 it is a compile error; of a dynamic 1,021 it faults with `ObjectTooLarge`. The two builds of [Evaluate, check, write](#evaluate-check-write) with `f` 40 give `Overflow`, or `HeapLimit` when the heap has room for one object only, and never a value for `b`. | The static cap not checked: the 1,021-byte build compiles and faults when it runs |

The outcome of an append is a function of the capacity, the count and the length of the value, so the evaluator computes it from the capacity the provider states. It is not an input taken from the run of the VM.

The test writer of M7 is a provider of the writer interface: a scoped operation of the test host that hands its callback a writer over a preallocated block of a stated capacity and with a stated deadline, and gives the test the callback's result, the count and the sealed bytes, or the count at which the block was discarded. Its closing instruction is the one of [What the provider reads](#what-the-provider-reads): it reads the disposition, and the callback's result reaches the program as the results of the call. It uses nothing a device writer does not.

The negative cases for a writer that another process or another scope holds need the builder instructions and two live scopes, and are listed with M7.5 under [What other gates own](#what-other-gates-own).

## Where the design records this

| Place | Content |
|---|---|
| Section 4, Failure model | Each operation declares its own error datatype. The `Bounds` row names the builder checks, the two byte-boundary checks as the checks they are. |
| Section 7, Syntax | The legal pairs of term and format. A `bytes` field needs a `bytes` subject, and what the `bits` form of a field changes. A builder binds nothing. Sizes, the resolution of their names and their validity. Static checks, with one predicate for each check. Byte boundaries. `bytes` values are whole bytes of their owner and contiguous; bits become bytes only through a build; the place of a value in its owner cannot be observed. |
| Section 7, Matching a complete value | The checks are those of `parse`; what their order decides and what it does not. The empty pattern. |
| Section 7, Parsing a prefix | The table of checks, the one rule for offsets, the order rule with the due field of a size, the known extent, the remainder, what the result depends on and the three properties. What a transport may wait for. |
| Section 7, Fragmented input | Contiguous input, and the four rules that bind every transport: views stay true, an input is one run of the stream, an incomplete frame is kept by one side, and the bound on reassembly is compared on totals at every `Need`. |
| Section 7, Lowering | The schedule fixed at compile time by one calculation; `Need` from the extent as it stands; the two bounds, with storage tested by one comparison of a range with the extent that the owner function gives, for each load and for each view that is handed whole, an empty view included; what handing a view whole is; that a view lies inside its owner, as an invariant of the compiler; that the bits of an extent do not change; extraction; chunks in bits, their charge and the end of a scan; how a byte of a built value is written; what the cost floor is measured on. |
| Section 7, Construction | Evaluate, check, write; the slots of the operands; the two questions that every destination answers, with the largest object of a region; where room is taken, and the one build that may take it early; the table of faults and its order; a value under construction is read by nothing. |
| Section 7, Writers | The writer record, `Buffer.buildError`, the three outcomes of an append, the commit step, where a failed append begins, the four statements for every admitted image, the callback's result, its disposition and the limit on its error, paused and ended, the deadline. |
| Section 7, Worked example | The vectors and the two splits of the first row; `emit` names `Buffer.TooLarge`, its flags fault only where the builder is reached, and it may be passed a writer because it is called directly. |
| Section 13, Output | The callback's result type, its global result, whose writer a writer value names. The close of a writer: the one word it reads, its two valid values, the fault for any other, and the words of the error left in place. Sealing, and what a discard releases. The fault of an expired writer. |
| Section 20, G9 row | The questions the gate settles, the note and the three reviews. |

Not edited with this note, and left to the coordinator: Appendix A, which lists changes by draft; the G9 row and the M7 items of the implementation plan, which name less than the gate settles; the `ObjectTooLarge` row of the fault table in section 4, which names the heap only; the sections that other gates own and that this note places obligations on, listed next.

## What other gates own

Each entry states what this note relies on or requires. An obligation is stated here once. The tracker items at the end of the note name the entry and do not repeat it.

- **G5.** A writer as a scoped capability with a strict origin, whatever its representation, and a global result for every scoped callback (design section 5). This note relies on it for "no stale alias can write later" and for the error of a writer callback. The negative cases for a writer that leaves through the error of its callback, `fn w => Err w` and an error that holds a closure over `w`, are G5's, and the tracker item `writer_escape_through_callback_error` follows them into `spec/locality`. The test writer of M7 gives the test the callback's result, so the same rule covers it. Section 5 calls the check of a handle when it is used a second line that does not confine a writer; the first statement of [Any admitted image](#any-admitted-image) is that second line, for images that the compiler did not produce. *Obligation:* section 5 says that a function which takes a capability marks that parameter `local`, and that an unmarked parameter is taken as retained. For a function that is called directly the compiler infers the summary (rule 3 of the same section), and `emit` of design section 7 relies on that: its `dst` has no mark. The sentence is limited to function types and signatures, where rules 4 and 8 apply.
- **G1.** Used as it stands: `GET8` tests one load at a time, that a view fits its owner is the invariant of the compiler, and an owner word has no meaning outside its process (design section 9). The case of the G1 note with one owner word in three processes is the case of [Reading through a view](#reading-through-a-view). This note gives every binary load the rule of `GET8`, and defines by what they do the operations that are handed a view whole. It answers the two things the G1 note leaves to this gate and to G7b: a view of a loaned or driver-filled buffer reads the extent that was lent and no more, and no process reads bytes that change while it can read them.
- **G3.** Used as it stands: a scoped call is three consecutive instructions, the middle one a call of the callback's closure; the scope is open until its closing instruction commits; only that instruction and the teardown of the process remove the scope's mark; no frame or frame record holds a cleanup obligation; the row of a scoped import states the words that its closing instruction reads, and a result that is not valid is a fault that changes nothing (design section 13). [What the provider reads](#what-the-provider-reads) settles what the G3 note leaves to this gate: the close of a writer reads one word, 0 and 1 are valid, and any other word is the fault `Bounds`. *Obligation:* the words that a callback returns beyond those its closing instruction reads are results of the `CALLC`, as those of any call are. They stay in their slots, the outcome does not include them, and they are defined on the path where the callback returned an error and on no other path, the declined one included. Design section 13 speaks of "a callback's result that is part of the outcome", every word of which is written on both paths. G3 confirms that its layout rule, and the verifier's treatment of slots that are defined on one path, admit result words that are no part of the outcome. *A finding for the same owner:* the G3 note tests `Rx.take` with a callback that returns four scalar words and an outcome of five slots. That count belongs to the instance, and the row of an import, which the verifier and the interpreter take from one table, cannot state a count that depends on the instance. A closing instruction that reads a fixed number of words and leaves the rest to the code after it, as here, would give `Rx.take` one row as well. Whether it does is G3's and G7b's.
- **G2 and design section 11.** Used as they stand: units of at most `MAXSTEP`, the credit of a turn, `POLL`, the row of cost profile 1 for bulk movement, zero fill and padding scan, which counts chunks of 512 bits from the first bit of an operation, and the cost floor, which is measured at the worst alignment. Nothing is asked of the text. *Obligation, with the board checkpoint:* the floor of a chunk is measured for each of its charges, on the worst alignment and the worst path that has the charge: an empty chunk, a short one, a chunk that completes its operation, one that resumes, and a scan that stops at a bit that is not zero. A full chunk reads at most 65 bytes and completes at most 64. If a path exceeds the floor, the profile shortens the chunk or raises its charge.
- **G4.** *Obligation, the largest object of a region:* design section 6 says that a byte string in a region "may be as large as the 16-bit size field allows". G4 states the bound as named facts, the largest byte object and the largest bit string of a region, which are 262,136 bytes and 2,097,088 bits with the header as it stands. It gives the allocation of a region object an outcome for a larger request in every admitted image: the request is refused with `ObjectTooLarge` before anything is reserved, ahead of `RegionLimit`. The `ObjectTooLarge` row of the fault table in design section 4, which names the heap only, is reworded with it. If G4 changes the header, the two figures in design section 7 and the vectors of this note follow. *Obligation, the owner function for real objects:* for the process that executes the step it gives the extent of the table in [Reading through a view](#reading-through-a-view), in bits: all bytes of a finished byte object or a constant, the logical bit length of a bit string, and nothing for a value under construction. A load of bytes reads the whole bytes inside that extent, so the byte that stores a three-bit string is not readable through `GET8`; design section 9 words the function as giving bytes and their count, and for a bit string that count is of whole bytes of its logical length. Section 6 says that a builder's object "is complete from the start even though its bytes are not final". That sentence is about what the collector needs. The construction state that G4 defines must cover a builder's destination, so that no instruction that loads through an owner accepts it before the step that completes the build. *Obligation, the writer record:* its representation, such that the four statements of [Any admitted image](#any-admitted-image) hold, with the position and the reservation of an append in progress kept in the record. Nothing is asked of section 6 for the two invariants of views: design section 7 states them itself, as invariants of the compiler and of the type `bytes`, and cites section 6 for neither.
- **G6.** *Obligation:* the walk of `send` and of `spawn` hands a view whole. Its check that "a view lies inside the bytes of its owner" (design section 12) is the range test of [Reading through a view](#reading-through-a-view): the owner resolves, the offset is at most E, the length is at most E less the offset, both are whole bytes, and the test is made for an empty view as well. This note relies on design section 12 for the list of sendable types, which has `bytes` and not `bits`.
- **M7.3, views as three-slot values.** *Obligation:* every instruction that loads through a view resolves the owner in the step that loads and tests that load alone, by the one comparison of a range with the extent. It has the outcomes of the tables in [Reading through a view](#reading-through-a-view), those for slots that no compiled program makes included: an overclaimed view, an empty view outside the extent and one of a null owner, read and handed whole, a skipped field over the overclaimed part, a bit string under a longer view, read by a field and by `GET8`, an offset near 2³², a view off a byte boundary given to a load of bytes and handed whole as bytes, null, a word that denotes nothing in the executing process, and one word that denotes different bytes in two processes.
- **M7.5, the builder instructions.** *Obligation:* every builder instruction has an outcome for every value of its slots. Each way a hand-assembled image can depart from the compiler's sequence has one stated outcome, which is a verifier refusal, a fault named in the instruction's row, or a result under which the four statements still hold, with a forbidden sample or a test for each: a write with no room reserved, a write past the room, a completion with the write unfinished, a resumed write whose slots changed, a writer value of another process whose scope is open, a writer value of another open scope of the same process that has no append in progress, two writers open in one process with a resumed step of the append to one given the other, a writer value of a closed scope whose record or block serves a later scope, and a read of a destination object between two chunks of its build. The commit step is one step that sets the count and gives `Ok ()`. A process is ended at every step boundary of an append, on both sides of the commit step and of the closing instruction, and after the closing instruction has committed. The closing instruction of the test writer reads one word, with the outcomes of [What the provider reads](#what-the-provider-reads). The state of a paused write holds the bits of the unfinished byte, and no write reads its destination. The rows of `spec/isa` for the padding scan, the zero fill and the operand copy state chunks in bits, the charge of a partial and of an empty chunk, and that a scan ends with the first chunk that holds a bit that is not zero.
- **M7.6, the Basis.** *Obligation:* no function of `Bytes` or `Bits` turns a `bits` value into a `bytes` value without copying it. `result` declares `Ok` before `Err`, so that the tag of a callback's result is the disposition.
- **G7b.** `Tx.send`: what it does with a sealed block of length zero, what it returns to its caller, the deadline of a writer, sanitizing of reused blocks. The identity of a scope, against which a writer value is resolved, and its reuse.
  - *Obligation, the row of `Tx.send`:* its closing instruction reads one word, with the validity rule and the fault of [What the provider reads](#what-the-provider-reads); its outcome tells a sealed block from a discarded one and leaves the words of the error, from slot A + 2 on, as the return of the callback left them.
  - *Obligation, a discard:* on the disposition 1 the closing instruction releases what the opening instruction took, as the teardown of a process in the reserved state does: the block, the request slot, the registration and the transfer record, with their quota. Nothing is submitted and no completion is delivered. The state machine of design section 13, "Requests and transfers", says that a transfer is submitted when the callback returns, and gains the transition from reserved to released. The test returns an error from the callback several times under a quota of one request and then sends.
  - *Obligation, input:* a transport lends its input as one contiguous `bytes` view for a scope; while the scope is open it neither writes the lent bytes nor drops or refills them; what the callback consumed takes effect at the commit of the closing instruction; bytes that were not consumed are offered again together with those that follow them in the same run; the copy that makes input contiguous is bounded, and the gate says where it is charged. The test delivers the first telemetry vector in two pieces, cut after every byte from 0 to 9, and each time the program is offered one view that parses to the `Done` of the contiguous frame.
  - *Obligation, one run:* every input is one run of the stream. A loss in the driver or a transfer that was cut short ends the run, and bytes held from before it are never offered in one input with bytes from after it. The transport learns of the loss from a value that a decision may read, and not from the loss count of an event ring; design section 13 has the driver report a loss "in the next notification", and that report reaches the adapter no later than the first bytes that follow the loss. The program is told that a run has ended, by a loss, a cut transfer or the end of the stream, no later than it is offered the bytes that follow. The gate decides what becomes of the bytes held from a run that has ended, how the program is told, and the byte and work budget of the resynchronization. The test is the example of [Input from a transport](#input-from-a-transport): after the loss of one byte the program is never offered the nine bytes that parse to `Done`.
  - *Obligation, reassembly:* a transport declares the longest frame it reassembles, B bytes, and holds no more of a frame than that. After every `parse` that gives `Need k`, the bits are awaited only when ⌈k / 8⌉ ≤ B − L, computed in that form, with the rounding taken from the quotient and the remainder, before anything is reserved or awaited. The gate decides which side makes the comparison. An input that fails it is dropped or resynchronized within a stated byte and work budget, and repeated parsing is charged to the receiving app. The rows of the table in [Input from a transport](#input-from-a-transport) are its cases, those of layout R with a bound of two bytes among them.
  - *Obligation, loans:* the owner function gives for a loan descriptor the extent that was lent, under a live generation, and nothing else. Every byte of that extent was written before the loan was made and is not written while its scope is open; bytes that a driver is still filling are not lent.
  - *Obligation:* the `LoanExpired` row of the fault table in design section 4 names loans only, and section 13 ends a process whose writer is held past its deadline with the same fault.
- **The import stubs of M9a and M9b.** *Obligation:* a stub gives native code the address and the count of a view that has passed the range test, and no other. For an empty view the address lies in the storage of the owner or at its end, and native code reads nothing through an address whose count is zero.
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

## Answers to the external review, round 3

The third review is `records:reviews/2026-12-16-gpt-6.3-astra-g9-round3.md@2364d15`. Its verdict was another draft: the parsing schedule, the subject rule for `bytes` fields, the three-phase construction and the VM-owned count are ready, and the interfaces to scoped calls, to allocation and to the transport are not. The four are kept as they were. Each finding was checked against the design as it stands, with the scoped calls of design section 13 and the G3 note, the object layout of section 6, the streams of section 13 and the intakes of the G2 note. Every finding is right, in whole or in the part that is stated, and none is declined. Where the fix is another gate's, the obligation is in [What other gates own](#what-other-gates-own).

| Finding | Answer |
|---|---|
| H1. The polymorphic writer callback has no defined calling convention | Right: the four instances have four layouts, and the fourth has no tag in its words. Fixed as the review prefers, with a fixed scalar at the VM boundary and the source type kept. The closing instruction of a writer reads one word, the disposition, which is 0 or 1 and is the tag of a scalar or flat `result`; any other word is the fault `Bounds`; the words of the error are results of the call, which the instruction neither reads nor writes ([What the provider reads](#what-the-provider-reads)). One row then serves every instance, and two instances in one image are the same instruction. The price is that a callback whose result would be boxed is a compile error, and since that rejects a form, it is [question 4](#questions-for-the-owner). Declined: the specialized outcome layout, because the counts of an import come from one table that the image does not state. The table of callback results has the review's four instances, the test uses two in one image, and the test writer of M7 returns the callback's result as it is. G3 is asked to confirm that result words beyond those the closing instruction reads may stay as results of the call. |
| H2. A region builder can request an object that has room and cannot be represented | Right. The rule is generalized and loses its special case: every destination answers whether it can ever hold the value before whether it has room now, which is `ObjectTooLarge` before `RegionLimit` for a region, `ObjectTooLarge` before `HeapLimit` for the heap, and `TooLarge` before `Full` for a writer. A static length above the largest object of a region or of the heap is a compile error ([Evaluate, check, write](#evaluate-check-write)). The vectors are 262,136 and 262,137 bytes, and 2,097,088 and 2,097,089 bits. The figure and the refusal by the allocator for every admitted image are G4's, with the `ObjectTooLarge` row of design section 4. |
| H3. Whole-view validation needs a precise empty-view rule | Right. The storage test is stated as one comparison of a range with the extent, p ≤ E and w ≤ E − p, and an operation that is handed a view whole tests the offset and the length of the view by it, also when the length is zero. An empty view passes at a position from 0 to E of an owner that resolves; native code is then given an address in the owner's storage or at its end and a count of zero. A null owner is refused. The operations are defined by what they do, giving an address to native code or encoding all of a view, so `spawn` is covered through the walk it shares with `send` ([Reading through a view](#reading-through-a-view)). Field loads and the making of a view are unchanged, and a field of no bits or an empty chunk tests nothing. G6 owes the same test in its walk, and the import stubs the address. |
| H4. Fragmented input has no continuity rule across a reported loss | Right. Design section 7 has a fourth rule for every transport: an input is one run of the stream, a loss ends the run, and bytes from before a loss are never offered with bytes from after it. The review's example is worked in [Input from a transport](#input-from-a-transport). A program is told that a run has ended, which also answers the safety pass on a frame that ends for good. The transport learns of a loss from a value that a decision may read, because under the G2 note no decision reads the loss count of an event ring. What becomes of the bytes held, how the program is told and the budget are G7b's. |
| M1. The static-check rule permits conflicting readings | Right. Each check has its own predicate, in a table, and the predicate decides also where arithmetic shows that a check must fail ([Static checks](#static-checks)). Both of the review's examples compile and are checked at run time, as the review favors: `<<n:u8, _:pad(8 * n + 1), p:bytes(1)>>` gives `Bad (Alignment, 0)`, and `(39 + 1):u5` faults with `Overflow`. A term is constant only when it is an integer literal. The phrase "a `bytes` field that can never start on a byte boundary" is gone from design section 7. |
| M2. A partial destination byte needs an initialization rule | Right. "A write leaves the neighboring bits as they are" is replaced by its opposite: a write never reads its destination, each byte is written once and whole, and the bits of an unfinished byte are part of the state of the write ([Concurrency and failure](#concurrency-and-failure)). `<<5:u3>>` over storage that held `FF` is `A0`. The tests run over storage of zeros and of ones, with a pause at every step boundary. |
| M3. The reassembly test does not prove that a frame fits | Right. The claim that a frame is awaited only when the whole of it fits is removed from design section 7. The comparison is made after every `parse` that gives `Need`, on the extent then known; L ≤ B is stated as what the transport keeps; the rounding is taken from the quotient and the remainder. Layout R with a bound of two bytes is in the table. |
| M4. The region reservation exception is broader in the design than in the note | Right. Design section 7 limits the early fault to a build of static length into the heap that shares the reservation of its group. A region is asked in the third phase and nowhere else, and the exhausted region with `f` 40 gives `Overflow`. |
| M5. A callback that returns an error needs a reservation transition | Right. A discard is defined as the abandon that the teardown performs, made by the closing instruction: everything that the opening instruction took is released, nothing is submitted and no completion is delivered ([What the provider reads](#what-the-provider-reads); design section 13, Output). The transition in the state machine of "Requests and transfers" and the test under a quota of one request are G7b's; the test writer has the test with one block. |
| M6. The owner-isolation test expects an impossible distinction | Right. The row and the seed are replaced by the two cases the review gives: a word that denotes nothing in the executing process faults, and one word that denotes different bytes in two processes gives each its own. The G1 note has the same case for `GET8`. |
| M7. Padding failure costs and the cost-floor measurement | Right, both. A scan ends with the first chunk that holds a bit that is not zero, and each chunk that runs is charged on its length. The floor is measured for each charge of a chunk, on its worst alignment and worst path. The bound of 65 bytes read is kept, and a chunk completes at most 64. |
| M8. The finality seed does not test finality | Right: `A7` does not extend `0101`. The seed is a ranking of the reasons, which makes `A7 55` and its extension `A7 55 02 01` differ. The incomplete-field test keeps the seed for a literal compared too early. |
| L1. Incomplete read set in layout U | Right. The end of `p` reads `w` and `n` and is due at `n`. |
| L2. The `bits` rewrite changes recognition | Right. The diagnostic and the note say that `bits(8 * n)` is a different layout: it has no start check, and its `max` counts bits. The example is layout R with `02 03`. |
| L3. Claims about moving a `bits` value are too broad | Right. A `bits` value is not sendable, and the note no longer says that it is. What is forbidden is turning a `bits` value into a `bytes` value without a copy; a `bytes` value and the `bits` value made from it share storage. |
| L4. The capability annotation of `emit` | Right that the sentence of design section 5 and `emit` disagree. `emit` is called directly, so its summary is inferred, and the worked example says so. The sentence is G5's to narrow. |
| L5. Stale handoffs | Right. The wording of design section 11 is done and no longer asked for. The instruction rows and the board measurement remain. |
| L6. The fault table overstates alignment | Right. The `Bounds` row names the two checks: a little-endian integer or a `bytes` field that does not start on a byte boundary, and a value for a destination of whole bytes that does not end on one. |
| Safety pass, extent and storage | Right. The extent is counted in bits, a load of bytes reads the whole bytes inside it, and `GET8` over the byte that stores a three-bit string faults. The case is in the table, and the wording of the owner function is G4's. |
| Safety pass, a resumed write | Right. The position and the reservation of an append in progress are in the record, so a resumed step continues the append of the record it resolves. Two writers open in one process are among the negative cases of M7.5. |
| Round 2, M3: a process ended after the close | Added to the interrupted-append test, with a fault as the cause, since a closed scope does not expire. |
| Cut 1. One dependency calculation | Kept. The broader wording of static failure is removed with M1. |
| Cut 2. Keep the `bytes` subject restriction | Kept; it stays [question 3](#questions-for-the-owner). |
| Cut 3. Keep the small writer API | Kept. The callback's representation is settled with no new function. |
| Cut 4. Define whole-view consumers by what they do | Done. |
| Cut 5. Keep zero-consumption layouts legal | The recommendation of [question 2](#questions-for-the-owner). |
| Cut 6. Keep bare literals restricted to integers | The recommendation of [question 1](#questions-for-the-owner). |
| Cut 7. Reduce duplication | Done for the obligations: each is stated once, in [What other gates own](#what-other-gates-own), and the tracker list names the entry. The answers to the first two reviews are kept as they were written. |

Three rules go beyond what the review asked. A destination's two refusals are one rule for all three destinations (H2). A write never reads its destination, which is stronger than an initialization rule for a partial byte (M2). A discard is an abandon, so the request state machine gains no state (M5).

## Questions for the owner

Decided (design section 20, Decisions recorded), and this note is written under all three: the operands of a bit builder may be any expression; a size uses `+`, `-`, `*`, `div` and `mod` on `int`, with no call and no conversion; a builder reaches a region only through a build function.

Open. Each parks only the slice it names; M7.1 implements the rest of the segment table. The note and the design text are written under the recommendation of each. The third review recommends (a) for the first three. The fourth follows from the answer to its finding H1, and no review has seen it.

1. **Is a bare byte-string literal a legal term?** The grammar says `literal` and the design shows only `0xA7:u8`. Options: (a) a literal is an integer literal, and takes an integer format; (b) a byte-string literal is also a term of a `bytes(n)` field, matched in a pattern and written in a builder. Recommendation: (a), which the second and the third review support. No example or corpus program uses the form, and (b) can be added later without changing anything else. The question is about the bare term and about patterns: in a builder, a parenthesized expression of type `bytes` is a legal term under the general rule, whatever the expression is.
2. **Is a layout that can consume nothing an error?** The design said "a repeating parser that makes no progress is rejected", and the language has no repeating parser. Options: (a) no rule: `Done` can consume 0 bits, and a loop over `parse` is the program's own; (b) a compile error for a `parse` whose layout can match zero bits. Recommendation: (a), which the second and the third review support. Option (b) would reject the layouts whose fields can all be empty: the empty layout, those with only zero-width fields, and those that are only a remainder, such as `<<rest:bits>>`. They are rare and harmless outside a loop, and the rule would need a definition of "can match zero bits" over size expressions.
3. **May a `bytes` field be cut from a `bits` value?** Options: (a) no: a `bytes` field needs a `bytes` subject, and a pattern with one over a `bits` subject is a compile error that names the match of the `bytes` value and the `bits(8 * n)` form, with what that form changes. A program that holds only a `bits` value gets bytes out of it by a build, which copies. (b) Yes, tested at run time against the owner: an input off a byte boundary of its owner gives `Bad (Alignment, 0)`. The bit offset of a `bits` value in its owner, modulo eight, then belongs to the value: equal bits can parse differently, `Bad` is final only among inputs at one offset, and every copy and reassembly of a `bits` value must keep its offset. (c) Yes, and a `bytes` value may start at any bit: every consumer of bytes needs a shifting path or a refusal. Recommendation: (a), which the third review calls sound. It is the only one of the three under which the result of a parse depends on the bits alone, and it removes a run-time check instead of adding a rule to every operation that moves a value. Parked with it: the typing rule of M7.1 for a `bytes` field over a `bits` subject, and the vectors that state it.
4. **May the error of a writer callback be wider than three slots?** The callback has the type `local writer -> (unit, 'e) result`, and the closing instruction reads the first word of its result as the disposition. That word is the tag when the result is a scalar or flat, as it is for an error of at most three slots: an enumeration, an enumeration with a scalar, a `bytes` value, a reference to a boxed value. Options: (a) no: a callback whose result would be boxed is a compile error, and the diagnostic says to wrap the error in a datatype of its own, which costs one object when that error is returned. (b) Yes, by a second form of the closing instruction, which resolves a reference and reads the tag in the shape of the object, with a validity rule, verifier cases and tests of its own. (c) Yes, by a row for each instance, which needs counts that the image states or a table row for each error type, against the rule that the counts of an import come from one table (design section 13). (d) The question goes away: the callback has the one type `local writer -> (unit, Buffer.buildError) result`, and a program cannot return an error of its own. Recommendation: (a). An error of more than three slots is rare, the fix is one declaration, and (b) can be added later without changing anything else. Parked with it: the compile error and its negative test in M7.5. The close of a writer and the three instances that are not boxed are built under every option.

## Tracker items

For the coordinator to file; tracker files are outside this note's change. Each line names the item and what changes. The obligation itself is in [What other gates own](#what-other-gates-own), under the entry named. Items that this note leaves as they are, are not listed.

1. `g9_binary_data_writers`, high, update: the note answers the third review (`records:reviews/2026-12-16-gpt-6.3-astra-g9-round3.md@2364d15`) with every finding fixed or handed on, and waits for the owner's review and four questions: the three it had, and whether the error of a writer callback may be wider than three slots (recommended: no, a compile error).
2. `writer_record_any_image_invariant`, high, update: the close of a writer reads one word, 0 or 1, and faults with `Bounds` on any other; the position and the reservation of an append in progress are in the record; added negative cases are two writers open in one process, a disposition of 2, and a process ended after the close. Entries G4 and M7.5.
3. `view_invariants_unstated_in_section_6`, medium, update: the extent is in bits and a load of bytes reads the whole bytes inside it; one owner word in two processes; the range test of a view that is handed whole, empty views included. Entries G4 and M7.3.
4. `transport_view_lifetime_across_commit`, high, update: an input is one run of the stream; a loss ends the run; the program is told that a run has ended; the loss is known from a value that a decision may read. Entry G7b, one run.
5. `transport_reassembly_bound_for_need`, medium, update: the comparison is made after every `Need`; L ≤ B is kept by the transport; the rounding avoids k + 7; layout R with a bound of two bytes is a case. Entry G7b, reassembly.
6. `padding_work_cost_rows`, low, update: the wording of design section 11 is done. What remains is the rows of `spec/isa`, with the end of a scan at its first failing chunk, and the measurement of the floor for each charge of a chunk. Entries G2 and M7.5.
7. `plan_wording_after_g9`, low, update: also the predicates of the static checks (M7.1), the test of a view that is handed whole (M7.3), the largest object of a region and the write that never reads its destination (M7.4, M7.5), the close of a writer and the limit on its callback's error (M7.5).
8. New, `region_binary_object_size_limit`, area `runtime`, medium, tag `design`, needs `g4_memory_abi_allocation`: the largest byte object and bit string of a region as named bounds, the refusal of a larger request with `ObjectTooLarge` ahead of `RegionLimit` for every admitted image, and the `ObjectTooLarge` row of design section 4. Entry G4, the largest object of a region.
9. New, `callback_result_words_outside_outcome`, area `project`, medium, tag `design`, needs `g3_memory_abi_calls`: result words of a callback beyond those its closing instruction reads stay as results of the call and are defined on one path; and the row of `Rx.take`, whose counts in the G3 note depend on the instance. Entry G3.
10. New, `writer_close_and_discard_in_tx_send`, area `runtime`, medium, needs `g7b_asynchronous_ownership`: the row of `Tx.send` and the transition from reserved to released on a callback's error, with the test under a quota of one request. Entry G7b, the row of `Tx.send` and a discard.
11. New, `send_walk_tests_view_as_range`, area `project`, medium, tag `design`, needs `g6_messaging`: the walk of `send` and `spawn` tests a view by the range test, empty views included. Entry G6.
12. New, `import_stub_empty_view_address`, area `runtime`, low: what a stub gives native code for an empty view. Entry on the import stubs.
13. New, `capability_parameter_mark_and_direct_calls`, area `project`, low, tag `design`, needs `g5_locality`: the sentence of design section 5 on marking a capability parameter against the inferred summary of a direct call. Entry G5.
