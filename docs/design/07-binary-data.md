# 7 Binary data

Wire formats are written with Erlang-style segment notation inside ordinary patterns and constructors. Widths and byte order are visible in the source. Compared with Erlang, SMLMicro checks construction ranges and deliberately limits variable widths. [B1] [B2] [B3]

## Syntax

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

## Matching a complete value

In a `case`, short input, a failed literal, nonzero padding, an invalid length, a misplaced field and trailing input each reject the current clause. The checks are those of `parse` (below), and a pattern with no remainder field also requires that no input is left, so the empty pattern `<<>>` matches the empty subject and nothing else. Whichever check fails, the clause is rejected, so the order of the checks decides neither which clause is selected nor what it binds, and the compiler may make them in another order, as a decision tree over the clauses does. That order is part of the compiled code: it decides how much fuel a rejected clause spends, and so where a quantum ends or a deadline falls (section 11), and nothing else. The cursor returns to the start and the next clause is tried. Matching has no side effects: a failed clause consumes nothing, allocates nothing and exposes no bindings. Running out of fuel pauses a match. It never selects another clause.

## Parsing a prefix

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

## Fragmented input

A pattern matches one value, and a `bytes` value is contiguous (Syntax). Input that arrives in pieces therefore reaches a pattern only after its transport has made it contiguous, and in 0.1 a transport does that by copying: the adapter of a driver copies what the device produced into a pool block and lends the block (section 13). The ring or the spans behind a transport are never visible to a program, so the result of `parse` cannot depend on where the input was split. That copy is the work of the transport, outside the parser, which copies and allocates nothing. Lending a ring or two spans as they are would need an owner in several pieces, which no consumer of bytes accepts; it is later work, with the direct lending of section 13.

Four rules bind every transport, however it stores its input.

- **Views stay true.** The input is lent for a scope, and a field bound from it is a view that is local to that scope (section 5). A transport lends only bytes that its driver has finished writing, and no more than it lends can be read through the loan (Lowering). While the scope is open, the transport neither writes the lent bytes nor drops or refills them, and when the scope has closed no view of them is left. What the program consumed takes effect when the scope closes (section 13).
- **An input is one run of the stream.** The bytes of one input are consecutive bytes of the stream, in its order, with none missing between them. A transport can lose bytes: a device that cannot stop overwrites or drops in its driver, and a transfer can be cut short (section 13). A loss ends the run. Bytes from before a loss and bytes from after it are never offered in one input, so no `parse` sees a frame that was put together across a gap, which it could not tell from a frame that was sent. Bytes that an adapter drops from the front of what it holds leave no gap: what is left is still a run, and it starts later. `Need` cannot tell bytes that are late from bytes that will never come, so the program is told that a run has ended, by a loss, by a transfer that was cut short or by the end of the stream, no later than it is offered the bytes that follow. A transport learns of a loss from a value that a decision may read, which the loss count of an event ring is not (section 14).
- **An incomplete frame is kept by one side.** Either the program consumes nothing of it, and the transport offers its bytes again together with those that follow them in the same run; or the program copies the bytes it needs into bounded storage of its own before it waits. Bytes kept for a frame are never continued past the end of their run. A loaned view never crosses a `receive` (section 5).
- **A bound on reassembly, compared on totals.** A transport declares the longest frame that it reassembles, B bytes, and holds no more of a frame than that, so the L bytes of an input are at most B. `Need k` on that input says that the frame is at least L + ⌈k / 8⌉ bytes long, so the bits it names can be waited for only when ⌈k / 8⌉ ≤ B − L. The comparison is made in that form, with ⌈k / 8⌉ taken as k div 8 and one more when a remainder is left, so that nothing can overflow. It is made each time a `parse` gives `Need`, before anything is reserved or awaited. It shows that the known extent fits and not that the frame does: the extent can grow when a length arrives, and the comparison after the next `parse` then decides. A transport of 8 bytes that holds `A7 35 00 03` of the frame below gets `Need 40`: five more bytes are fewer than eight, and the nine bytes of the frame still never fit. An input that fails the comparison is not waited for: it is dropped or resynchronized under the byte and work budget of "Parsing a prefix". Every `parse` is ordinary work of the receiving app and is charged to its fuel.

How a transport lends its input and learns what was consumed, which side makes the comparison, where the copy that makes input contiguous is charged, how a program is told that a run has ended, and what becomes of the bytes held from that run are settled with the transport (section 20).

## Lowering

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

## Construction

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

## Writers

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

## Worked example · telemetry frame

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

