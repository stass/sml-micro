# G6 · Messaging

This note settles gate G6 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M8. It fixes the wire encoding of messages, the schema and what the verifier establishes of it, the mailbox as a queue of records, what a receive needs and why it cannot write outside it, registrations and their tokens, spawn, the end of a process and restart, so that M8 can be built and `spec/mailbox` rewritten from [design](../design.md) section 12 alone. The rules are stated in the design; this note explains them, gives the reasons and the alternatives that were rejected, works the review cases, and lists what the specifications and the M8 tests take from them.

A wrong receive reservation is a memory-safety defect, and so is a decoded object that the collector cannot walk. The note is organized around removing the ways in which either can happen, not around checking for each.

## Questions

Design section 20 and the tracker item `g6_messaging` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository: round 2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88` and round 3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`. The review of this note itself is `records:reviews/2026-12-16-gpt-6.3-astra-g6.md@69970dc`; its findings are numbered C1 and C2, H1 to H8, M1 to M8 and L1 to L4, and [Answers to the external review](#answers-to-the-external-review) maps each to its place here.

| Question | Source | Answered in |
|---|---|---|
| Wire encoding and canonical schema | N17 and P9 (round 2); X28 and the numerical audit of section 6.3 (round 3); M3 | [Wire encoding](#wire-encoding), [The schema](#the-schema) |
| What the verifier establishes of a schema | C1, C2, H1 | [The schema](#the-schema), [The codec](#the-codec) |
| Decoded bounds, and a bound on the work of encoding and decoding | N17; M1, M2, M4 | [Bounds](#bounds), [The codec](#the-codec) |
| Capacity for markers per configured slot | A2 (round 3, section 2a) | [The mailbox](#the-mailbox) |
| Removal of dead markers and its cost | A1, A4 | [Receive](#receive) |
| The marker-present state; the lifetime of a registration | A3; N18; F05; H7, M5 | [Registrations](#registrations) |
| The reservation for the complete result of each receive form | N16; A5; H2 | [The room a receive needs](#the-room-a-receive-needs) |
| How a decoded object above twelve words is built | B1 (round 3, section 2b), from N07 and X03 | [Decoding is one step](#decoding-is-one-step) |
| Where arrival time is kept for the health interface | F2 (round 3, section 2f); M7 | [Arrival time](#arrival-time) |
| Width and exhaustion of token generations | N19; round 3 section 6.3, "Fuel, time and identity" | [Tokens](#tokens) |
| A receive that returns its origin | N19; H2 | [Origin](#origin), [Questions for the owner](#questions-for-the-owner) |
| The deadline of `receiveBy` | N23; M6 | [The deadline](#the-deadline) |
| Spawn preflight | N17, P6; the last line of B1; H1 | [Spawn](#spawn) |
| The end of a process, and what it costs whom | H5, H6, H8 | [The end of a process](#the-end-of-a-process) |
| The restart state machine | N22; H3, H4 | [Restart](#restart) |
| `spec/mailbox` | F05; M8 | [Changes to spec/mailbox](#changes-to-specmailbox) |

The third review gives four cases for the gate, and two more of its findings are cases in the same sense. Each is worked under [Review cases](#review-cases).

| Case | What the review shows | Outcome under this note |
|---|---|---|
| A1 | A canceled marker is skipped without being removed, a small message is selected and reserved for, and the marker's slot, registered again with a larger message, fires during the collection. The larger message is taken into the smaller reservation. | No reservation depends on an item, and no item is selected before the step that takes it. The larger message is received into room that holds any message of the type. |
| A2 | A 16-byte mailbox with one registration is filled by a peer before the registration is made, and the firing has nowhere to put its marker. | Space for one marker per configured slot is never available to messages. For a message type that has a payload this configuration is refused at admission, because it cannot hold one message beside its marker. |
| A4 | Hundreds of dead markers ahead of one message are skipped inside one receive that is charged for the message alone. | A dead marker is removed in a step of its own that costs 1 fuel. There is at most one per registration slot. |
| A5 | `receiveBy` of a four-slot message returns a boxed `option` of 20 bytes, and a reservation computed from the message is zero. | The receive step produces the message in slots. The `option` is built by ordinary code from an ordinary reservation of five words, and only when the program keeps it. |
| B1 | A message that carries 64 bytes decodes to an object of 18 words, which section 6 builds in two steps and section 12 in one. | The receive step is the one step that creates more than 12 words. Its bound is the message limit. |
| F2 | The record at the head of the ring is 200 ms old while a message behind it has waited 1,099 ms. | The age reported is that of the oldest live item, found among the pending registrations and the first message in the ring. |

## What exists

No messaging code exists.

`spec/mailbox` models the sequence numbers of draft 0.4: a ring of two messages, two registrations that exist from the start, a counter that wraps, and a `receive` that picks the lowest number. Its README lists seven open points; each is closed by a decision here, as listed under [Changes to spec/mailbox](#changes-to-specmailbox).

`spec/budget` already subtracts four bytes of ring for every configured registration (`budget.dl`, the `route_ledger` rule) and counts 8 bytes of framing per message. It compares schemas by name, digest and largest encoded size. It has no check of a mailbox against its own message type, which is why the third review could give a process four registrations and a 12-byte mailbox. It admits a restart window of zero.

`spec/layout` derives the representation of every datatype. Its case `summary_record` puts the fields of the walkthrough's summary in label order: `flags`, `peak`, `t`. It has no case for the option of a four-slot datatype.

The call gate (G3, [its note](g3-memory-abi-calls.md)) fixes what messaging builds on and names what it leaves to this gate. No instruction of a process runs before its frame stack is zero outside its argument words, and where the clearing is done is left to the scheduling gate and to this one, with the condition that what an app can cause is bounded for each period and charged to that app. The arguments of an entry function are words 0 to n − 1 of the stack, a class is admitted only if those words fit the entry frame and the frame fits the stack, and this gate says that the start writes exactly those words, with n taken from the schema. The slots that a receive writes are an operand span, and this gate says that the span comes from the schema. A call passes and returns at most 12 words, and this gate states the limit of a sendable type in slots. The teardown of a process removes its region and scope marks first.

## The construction

Five statements carry the design. Every answer below follows from them.

1. **The ring is a queue of whole records, and only its head is ever decoded or removed.** A record is a message or a marker. Peers and firings append at the tail. The owner's receive step looks at the head and does one thing to it: decodes it, or removes it because it is dead. Nothing is skipped, searched for or compacted. A slot has at most one marker in the ring, and the ring keeps four bytes for every configured slot out of the reach of messages, so a marker always has a place.

2. **A receive needs room for the largest message of its type, and that amount is fixed when the program is compiled.** It does not depend on the item that arrives. For the heap the compiler reserves it before the receive instruction. The step checks the room itself, in the heap or in a region, and decodes inside it.

3. **Only the engine writes and reads mailbox bytes, with one codec that walks one table for the mailbox's type, and the table holds no places.** The table lists the parts of the wire form in order and says how the image represents each datatype. The codec fills the slots of a value in that same order, so an object it creates is written from its first word to its last. The verifier checks the table against the canonical form and against the shapes it names, and derives every figure the engine relies on. A record in a mailbox therefore conforms to that mailbox's schema, whatever the code of the sender does, and decoding it creates complete objects of no more than the schema's bound, whatever compiler wrote the image.

4. **A step decides, then acts.** `send` finds the encoded size, the destination, the limit and the space before it writes a byte, and the walk that finds the size makes every check of the value. `spawn` does the same and finds a slot before it touches one. A step that refuses has changed nothing, so nothing is rolled back, and a step that acts cannot fail halfway.

5. **A process ends in one transition, and the work that grows with what a process owns is paid by its own app.** The transition takes the incarnation out of every path that could reach or run it. Its marks are removed next, which gives back what its open scopes held. The cleanup of the rest is done in the app's own turns before the slot can be used again, and the next process clears the frame stack in its own turns before it runs an instruction. What an end can make anyone else pay is the removal of marks that the process paid to make.

What disappears under this construction:

- A reservation computed from an item, and with it the requirement that the item selected stays selected through a collection. That requirement is what N16 broke with sequence numbers and A1 broke with markers.
- A size check of the item against the reservation as a rule of its own. It is the bound that the decoder keeps for every object it creates.
- A reservation rule per receive form, and a result wrapper inside the receive (A5). There is one rule, and wrappers are ordinary allocations.
- A pass over the head item to measure it before decoding it.
- A decoder that can be paused in the middle of a message, with its cursor and its half-built objects (the second choice of B1).
- Skipping. The only thing done to a dead marker is to remove it, at the head.
- Taking marker space at registration and giving it back at cancellation (A2).
- A place for every part of a value in the codec table, and with it the check that the places of an object cover it exactly once (C2).
- A figure in an image that the engine trusts. Each is derived by the verifier and compared (C1, H1).
- A list, in every process, of the monitors that watch it.
- A rollback path for `spawn`, a way for a restart to fail, and a third copy routine for spawn arguments.
- A slot that is ended but still resolvable (H5), a count taken after the state it counts has gone (H6), and mandatory engine work in proportion to what a process owned (H8).
- The states free, stopped and retired as three things to keep apart, and a backoff of the app held in each of its slots (H4).
- The limit of 49.7 days on a reported age (M7).
- The stored origin and count "of the message received last", if the owner accepts the proposal under [Questions for the owner](#questions-for-the-owner).

## Wire encoding

The wire form of a value follows from its type alone, and one value has exactly one encoding. This is version 1.

| Type | Wire form |
|---|---|
| `u8`, `i8` | 1 byte |
| `u16`, `i16` | 2 bytes, little-endian |
| `u32`, `i32` | 4 bytes, little-endian |
| `u64`, `i64` | 8 bytes, little-endian |
| `unit` | Nothing |
| Tuple | The components in position order |
| Record | The fields in the label order of design section 6: numeric labels by value, then the others by byte comparison |
| Datatype with one constructor | The payload of the constructor |
| Datatype with 2 to 256 constructors | One byte holding the constructor's number in declaration order, then its payload |
| Datatype with 257 to 65,536 constructors | The number in two bytes, little-endian, then the payload |
| Datatype with more constructors | The number in four bytes, little-endian, then the payload |
| `bytes` | One byte holding the length n, from 0 to 255, then the n bytes |
| `pid` | 8 bytes: the process slot and its generation, each as a `u32` |
| `service` | 4 bytes: the number of the service in its app, as a `u32` |

Signed integers are two's complement. `int` is `i32`, `word` is `u32`, `byte` is `u8`. `bool` is the datatype `false | true`, so it is one byte, 0 or 1. An enum is a datatype whose constructors have no payload, so it is its tag. There is no padding and no alignment.

The summary of the walkthrough, `Summary of {flags : u8, t : i16, peak : u32}`, has one constructor and so no tag. Its fields are sent in label order: `flags` in 1 byte, `peak` in 4, `t` in 2. That is the seven bytes of design section 19, and the third review asked for exactly this to be made normative.

### Decisions and reasons

**Little-endian, packed, widths as declared.** The image format is little-endian for the same reason (design section 10): the target is. Packing by declared width makes the encoded size a property that the programmer controls with types. *Rejected:* sending the slots of the representation, four bytes for every scalar. It would make decoding a copy, but the summary would be 12 bytes, the wire form would change whenever the layout algorithm did, and two images could only exchange messages if they were built with the same layout.

**Record fields in label order.** One record type has one layout in memory (section 6) and one order on the wire, and it is the same order. *Rejected:* the order in which the fields are written in the source. `{a, b}` and `{b, a}` are the same type in SML, and they would have two encodings.

**The tag is as wide as the datatype needs, for every count.** One byte up to 256 constructors, two up to 65,536 and four above, so the rule has a row for every datatype that the language admits. A tag is an integer of a stated width in the table, so the third width adds no action to the codec. *Rejected:* refusing to send a datatype with more than 256 constructors, or with more than 65,536. A new refusal is a change of language scope, and the wider tag costs one value of a field.

**The length of `bytes` is one byte.** No message is longer than 256 bytes, so no byte field in a message is longer than 255. A longer value is found by the sizing walk of `send` before anything is encoded, and the send returns `TooLarge`. If the message limit of the design is ever raised above 256, this row changes with it; images are rebuilt, because nothing is compatible before release.

**One encoding per value.** A decoder that meets a tag at or above the constructor count, a length that runs past the record, or bytes left over treats the record as malformed. It never publishes a value from it. Under statement 3 this cannot happen to a record that the engine wrote, so it is a failure of the engine's own invariants and not a result ([Two kinds of failure](#two-kinds-of-failure)).

**An integer on the wire is in range, whatever the slot held.** The encoder writes the low bytes of the slot, as many as the width, and the decoder extends them by the sign of the type. A receiver therefore never holds an integer outside its type, also when the sender's image is not the compiler's.

## The schema

The schema of a message type has two parts, and they have different readers. Beside them it records five figures ([Bounds](#bounds)).

**The canonical form** is a byte string that describes the type and nothing about any image. It is what two apps must agree on. It holds the version of the wire encoding, the qualified name of the message type, and the type as a tree in preorder:

| Node | Content |
|---|---|
| Integer | Width (8, 16, 32 or 64) and whether it is signed |
| `unit`, `bytes`, `pid`, `service` | Nothing more |
| Tuple | The number of components, then each component |
| Record | The number of fields, then each label and its type, in label order |
| Datatype | Its qualified name, the number of constructors, then each constructor's name and its payload type if it has one, in declaration order |

A type abbreviation is written as what it stands for. An instance of a polymorphic datatype is written with its instantiated payloads, so `u32 option` and `u8 option` differ. Names are byte strings with a length. The codes of the node kinds and the exact bytes are facts of `spec/image`, stated with the schema section in M8.5.

**Two schemas agree when their canonical forms are equal byte for byte.** Binding a route compares them with one comparison (design section 12, "Routes between apps"). Sizes and bounds are not part of the canonical form and are not compared, because they are derived from it: equal forms have equal encoded sizes. A canonical form that contains `pid` or `service` does not bind, since neither may cross a route.

**The codec table** is what the engine's codec reads, and only the image that carries it uses it. It is the wire form of the type as a sequence of entries, in wire order. Tuples, records, `unit` and a one-constructor datatype that is flat have no entry: on the wire and in slots alike they are their parts, one after another.

| Entry | On the wire | In the value |
|---|---|---|
| Integer, with its width and sign | 1, 2, 4 or 8 bytes | One slot, or two for 8 bytes |
| `bytes` | The length byte and the bytes | A view: reference, bit offset, bit length. Decoding creates a byte object and makes the view of all of it. |
| `pid` | 8 bytes | Two scalar slots |
| `service` | 4 bytes | One scalar slot |
| Datatype, with its constructor count, its representation, and for each constructor the entries of its payload | The tag, when it has more than one constructor, then the entries of the constructor chosen | As its representation says (next table) |

The entries of a constructor are a run of the table, and a datatype entry says where each run begins, so the codec reaches the constructor it needs without stepping over the others. After a constructor's run the walk continues behind the datatype. A walk therefore only moves forward through the table.

A datatype entry states one of four representations, those of design section 6 that take a slot.

| Representation | Slots | Decoding constructor c | What the verifier requires of the entry |
|---|---:|---|---|
| Scalar | 1 | Writes c | No constructor has an entry |
| Flat, of width W | W | Writes c, then the slots of the constructor's entries, then zero in each slot that is left of the W | W is at most 4, and no constructor's entries make more than W − 1 slots |
| Nullable reference | 1 | Constructor 0 writes null. Constructor 1 writes the slot of its entry. | Two constructors; the first has no entry, and the second has one entry, a boxed datatype |
| Boxed | 1 | With entries: creates an object of the constructor's shape, writes its reference, and writes the slots of the entries into its payload. Without: writes the reference of the constructor's singleton in the image. | Next paragraph |

For a boxed constructor that has entries, the entry names its shape. The verifier requires that the shape exists, that it is a constructor's shape whose tag is c (section 6, "Object layout"), that its payload has exactly as many words as the constructor's entries make slots, and that its reference bitmap marks a word exactly when the slot written there is a reference. The slots that are references are the first slot of a view, the slot of a boxed datatype and the slot of a nullable reference. All others are scalars. A slot of a flat datatype has the kind of whatever a constructor writes there, and the zero that fills an unused slot agrees with either kind, because the all-zero word is null. For a boxed constructor without entries, the entry names the singleton, and the verifier requires an object of that constructor's shape at that place in the constant segment.

**The table holds no places.** The codec keeps one cursor on the value: the next slot. It starts at the first slot of the message, advances by the slots of each entry, moves into the payload of an object when it creates or follows one, and returns to the slot behind the reference when the constructor's run ends. Where a part of a value lies is therefore a consequence of the order of the entries and of nothing else, and the order is the wire order, which is also the order of slots (section 6: tuple components in position order, record fields in label order, a flat datatype's tag before its payload).

### What the verifier establishes

The verifier checks a schema with one forward walk over its table, beside the canonical form. Each rule has a name, the failure it prevents, and a forbidden sample that is derived from an accepted schema and refused with that rule alone. The names are proposals for `spec/image`.

| Rule | Refuses | Prevents |
|---|---|---|
| `schema_table_malformed` | An entry of an unknown kind; a count or the start of a constructor's run that leaves the table or is not where the walk arrives; a tag width other than the one the constructor count gives; datatypes nested deeper than the verifier's stack, which the representations bound | A walk that reads outside the table or does not end |
| `schema_wire_differs` | A table whose entries are not those that its canonical form prescribes: another width or sign, another constructor count, an entry under another constructor, an entry missing or added. A one-constructor datatype of the form matches a boxed entry or no entry. | An image that is bound by one form and sends another. The comparison is of trees, so `A of u8 \| B of u16` and `A of u8 * u16 \| B` differ although their entries read the same in a row. |
| `schema_representation_invalid` | The requirements of the scalar, flat and nullable rows above | A value that occupies other slots than its entry says |
| `schema_shape_differs` | The requirements of a boxed constructor with entries | An object with a word that is never written, or with a reference word that holds a scalar |
| `schema_singleton_invalid` | The requirement of a boxed constructor without entries | A reference to something that is not an object |
| `schema_figure_differs` | A recorded figure that is not the one the verifier derives from the table ([Bounds](#bounds)) | A receive, a spawn or an admission check that relies on a number the image chose |
| `schema_not_sendable` | A type with more than ten slots, more than eight objects, more than 128 words, or no value within the app's limit | A destination span, a codec stack or a step larger than the design allows |

The verifier does not choose a representation and does not know the layout algorithm. It checks that the representation the table states is one that the collector and the codec can rely on. If that is not the representation `spec/layout` gives the type, the table and the code of the same image disagree about slots in a frame. That is a defect of the compiler and is caught by the differential tests; it is the subject of the typed verifier (design section 18), like the agreement of any other instruction's results with the root maps. It cannot make an object ill-formed.

### Decisions and reasons

**Equality of content, not of a digest.** The design asks for it ("not just a hash of a shape"), and a byte comparison at admission is cheaper to get right than a digest and cannot collide.

**Names are part of the form.** Renaming a constructor or a field, or reordering constructors, breaks a binding. Two apps that agree on a shape by accident do not agree on a protocol.

**The canonical form and the codec table are separate.** *Rejected:* one table of nodes that carries both names and places, compared field by field at binding. The codec would step over names and over wrapper nodes that have no wire form on every message, and binding would need a comparison routine that knows which fields to ignore. With two parts the comparison is one call, and the codec table holds only what a walk uses.

**No places.** *Rejected:* a place in the representation for every entry, checked one by one against the slot width and the shape. Each place can be in range while two entries share a word and another word is never written: `Pair of bytes * bytes` has a payload of six words, and a table that puts both views in words 0 to 2 leaves a reference word of the object unwritten (C2). Preventing that needs a check that the places of every object cover it exactly once along every choice of constructors. With a cursor there is nothing to cover: a constructor's entries fill its payload in order, and the verifier compares one count and one bitmap.

**The verifier checks a representation and does not derive one.** *Rejected:* a verifier that computes the layout from the canonical form and compares. The algorithm of section 6 would then exist in OCaml and in C, kept in step by hand. What safety needs is less than the layout: that slots add up, that an object is filled, and that reference words hold references.

**Figures are recorded and compared.** The engine reads the figures at every receive and at admission, so they are in the image. The verifier derives each from the table and refuses a schema that states another, so none is the image's to choose.

## Bounds

A message type is used under a limit L: the `max_message_bytes` of the app whose mailbox takes it, at most 256. For each mailbox type, and for the argument type of each spawned class, the schema records five figures.

| Figure | Definition | Who relies on it |
|---|---|---|
| Slots, s | The slots of a value of the type | The destination span of a receive, and the argument words that a start step writes |
| Smallest encoding, m | The fewest bytes any value encodes to. Every `bytes` field is empty and contributes its length byte. | Admission: the type has a value within the limit |
| Largest encoding, e | The most bytes a value encodes to, for a type with no `bytes` field. A type with one has no e, and its messages are limited by L. | Binding of a route, and the size of a mailbox |
| Objects | The most objects that decoding one value creates: one for each `bytes` field and one for each boxed constructor with a payload | The codec's stack of open objects |
| Words, w | A bound on the words those objects occupy, headers included | The room of a receive |

**The bound w.** A value is built with one constructor of each datatype it passes through. Take any such choice of constructors. Let o be the words of its boxed objects, headers included, k the number of its `bytes` fields, and f its encoded size when every `bytes` field is empty. A byte object is a header, a count word and its bytes rounded up to words (section 6). In a message of at most L bytes the `bytes` fields of this choice hold at most L − f bytes together, and k fields round up by at most 3 bytes each. So a value of this choice occupies at most

    o                                      when k = 0
    o + 2k + floor((L - f + 3k) / 4)       when k > 0 and f <= L

words, and none when f exceeds L and k > 0, because no such value fits a message. **w is the largest of these amounts over all choices.** It is never below what a value needs. It is above it only by the rounding of byte objects and by choices without a `bytes` field that are themselves larger than L.

The figure is computed in one pass over the type, without listing the choices. Each part of the type carries three maxima over the choices beneath it: A, the most object words of a choice with no `bytes` field; D, the most of 4o − f for such a choice; and C, the most of 4o + 11k − f for a choice with a `bytes` field. An integer of b bytes has A = 0 and D = −b, a `pid` and a `service` likewise with 8 and 4, and `bytes` has C = 10. A sequence of parts adds A to A and D to D, and its C is the largest of C₁ + C₂, C₁ + D₂ and D₁ + C₂. A datatype takes the largest over its constructors, after adding the words of a boxed constructor's object to A and four times as many to D and C, and then subtracts the bytes of its tag from D and C. Then w is the larger of A and ⌊(L + C)/4⌋, and a part that has no choice of one kind, or a negative amount, counts as nothing. The other four figures are sums over a sequence and a largest or smallest over the constructors. The rules are relations of `spec/layout`, and the compiler and the verifier are each tested against its vectors.

| Message type | L | s | Objects | w |
|---|---:|---:|---:|---:|
| `FrameReady \| Stop` | any | 1 | 0 | 0 |
| `Summary of {flags : u8, t : i16, peak : u32}` | any | 3 | 0 | 0 |
| `Empty \| Stats of u32 * u32 * u32` | any | 4 | 0 | 0 |
| `Data of bytes \| Stop` | 64 | 4 | 1 | 2 + ⌊(64 − 2 + 3)/4⌋ = 18 |
| `Data of bytes \| Stop` | 256 | 4 | 1 | 2 + ⌊(256 − 2 + 3)/4⌋ = 66 |
| `Empty \| Pair of bytes * u32` | 64 | 1 | 2 | 5 + 2 + ⌊(64 − 6 + 3)/4⌋ = 22, which the largest value needs |
| `Wide` of 64 `u8` fields `\| Blob of bytes` | 256 | 1 | 2 | The larger of 65 for `Wide` and 4 + 2 + ⌊(256 − 2 + 3)/4⌋ = 70 for `Blob`: 70 |
| `bytes * bytes` | 256 | 6 | 2 | 4 + ⌊(256 − 2 + 6)/4⌋ = 69 |
| Nine datatypes `Cn of t(n−1) * u8 * u8 * u8`, from `C1 of u8 * u8 * u8 * u8` | any | 1 | 9 | 45. Refused for its objects. |
| A tuple of 256 `u8` | 256 | 256 | 0 | 0. Refused for its slots. |
| `bytes * u64 * u64` | 1 | 7 | 1 | m = 17. Refused: no value within the limit. |

**A type is sendable under L only if a value of it has at most ten slots and at most eight objects, w is at most 128 words, which is 512 bytes, and m is at most L.**

- *Ten slots.* The slots of a message are argument words of `send` and result words of a receive, and a call passes and returns at most 12 words (design section 9). `send` passes the two slots of a `pid` beside the message, which leaves ten. Without this limit a tuple of 256 `u8` has no object and no decoded word, passes the other three limits, and is a message that no function could take or return. A wider group is declared as a datatype, as section 9 says of every such group, and is then one slot and an object.
- *Eight objects.* This bounds the boxed objects that the codec has open at once, so the codec needs no recursion and no stack that grows with the type: a constructor nested inside eight others is a ninth object.
- *128 words.* This is the room a receive must find, and with the slots it bounds the words that one step writes.
- *m at most L.* This excludes a mailbox to which nothing could ever be sent, and it is what makes L − f well defined for at least one choice.

The limits on objects and words are the two that the design gives a message so that it fits one step. The limits on slots and on m are this gate's.

**No figure is trusted.** The compiler computes the five figures and writes them in the schema. The verifier computes them again from the codec table and the limit in the image, and refuses a schema that states another (`schema_figure_differs`). The engine's own checks stay all the same, because they cost a comparison each and do not depend on a figure being right: the decoder counts the words it creates against the room, the stack of open objects tests its index at every push, and `spawn` tests the record against the ring ([Spawn](#spawn)). When host policy grants an app a lower limit than its image was compiled for, w was computed for the higher one and is generous, and admission tests m against the limit that was granted.

### Decisions and reasons

**The bound follows the choices of constructors.** *Rejected:* taking the most object words, the most `bytes` fields and the smallest encoding each over all values, and combining the three. The result is safe, but the three need not belong to one value. For `Wide | Blob` above it gives 65 + ⌊(256 − 2 + 3)/4⌋ = 129 words and refuses a type whose largest value has 70 (M2). The pass over the type costs three additions and a comparison per part in place of one.

**A choice that cannot fit counts when it has no `bytes` field.** Leaving it out would need the pass to carry the encoded size of every choice. The figure is then above the need only for a type that has a constructor larger than its app's whole limit, which no program can send.

## The codec

The engine encodes and decodes. No code of an app writes or reads the bytes of a mailbox.

```text
size(table, value) -> n                                // used first by send, spawn and registration
encode(table, value in slots and objects) -> bytes     // the same walk, writing
decode(table, bytes, room) -> value in slots and objects    // used by the receive step and the start step
```

All three are one loop over the codec table. The loop holds its position in the table, its position in the bytes, the cursor on the value, and a stack of at most eight cursors: one for each boxed constructor it is inside, to return to when that constructor's run ends. A byte object is created or read in one action and never enters the stack.

**Sizing makes every check of the value.** `size` reads constructor tags and the lengths of byte fields and adds the fixed widths. It reads no payload byte. It follows every reference that `encode` will follow, and checks each as an instruction would (section 9): the reference denotes an object in the process's own block or in the image; for a boxed datatype the object's shape is one that the entry gives a constructor, which is how the constructor is found; a tag read from a slot is below the constructor count; a view is byte-aligned and lies inside the bytes of its owner, by the one function that maps an owner to its bytes, with a loan's generation tested first. It stops as soon as the sum passes 256 and reports the value as oversized. `encode` then walks the same value, which nothing has changed in between, so it cannot fail.

**What decoding checks.** A tag is below the constructor count. A length stays inside the record. The record is used up exactly when the table is. Before an object is created, the words used so far plus its size do not exceed the room. Before a cursor is pushed, the stack is not full.

### Why a decoded object is well formed

For any table that the verifier admits and any bytes whatever:

1. The size of an object is known before a word of it is written: from its shape, which the verifier has checked to exist, or from the length byte of a `bytes` field, which was tested against the record. The decoder tests the size against the room first. So every word written lies in the room.
2. The payload of a boxed object is written by the entries of one constructor, in order from its first word. The verifier has checked that these entries make exactly the payload's words, and a flat datatype inside always writes its whole width, with zero where the constructor has no slot. So every word of the payload is written, once.
3. A word that the shape marks as a reference receives null, the reference of an object that this decode has created inside the room, or the reference of a singleton that the verifier has checked. A word that the shape marks as a scalar receives a scalar.
4. A byte object receives its header, its count and its bytes, padded with zeros, in the action that creates it.
5. The step advances the free offset, or the bump offset, past the objects only after the record has been used up exactly. Up to that moment the objects lie beyond the offset, where nothing that walks memory looks (section 6).

So when the objects become visible, each has a valid header and every reference word in it is null or valid. If the decoder stops at a failed check, nothing has been published: the offset has not moved and the record is still in the ring. Words in the room and in the destination slots may have been written, and nothing outside them.

6. The walk moves forward through the table and consumes at least one byte, or opens an object, at every entry. So it ends, after at most n + 8 entries for a record of n bytes.

### Work

| Walk | Entries visited | Bytes and words moved |
|---|---|---|
| `size` of a value of any size | At most 257 + 8, whatever the limit of the app is: it stops at the first sum above 256 | None |
| `encode` of a message of n bytes | At most n + 8 | n bytes written |
| `decode` of a record of n bytes | At most n + 8 | n bytes read; at most w + s words written, the zeros of unused flat slots included |

This is the bound on the work of a message that N17 asked for. It does not depend on how deeply the type is nested in tuples, records and one-constructor datatypes, which have no entry. The work of a decode is bounded by words as well as by bytes, because a short encoding can select constructors with many slots: 31 one-byte tags can create 125 words. Whether a step of that size fits the service target of section 16 is a measurement ([Tracker items](#tracker-items)).

### Two kinds of failure

A failure that only a wrong image can cause is an **engine fault of the process** that executed the step. It ends that process as any fault of design section 4 does, is reported, and touches nothing else. These are: a value that fails a check of the sizing walk, a `send` or `spawn` whose schema is not that of the destination, and a receive whose room is not there in the heap. A sizing walk that fails is charged as an oversized value.

A failure that no image can cause is a **failure of the engine's own invariants**: a record in a ring that does not decode, or that decodes to more than the room although its table is verified. Its handling belongs to gate G8b. This note requires only that such a decode publishes nothing.

### Decisions and reasons

**One codec in the engine, driven by tables.** *Rejected:* encoders and decoders generated as bytecode for each type. A generated encoder cannot write into another process's ring over several steps, so it would encode into scratch memory of the sender and a second step would copy the result: two copies and a memory need in the sender, where the design promises one copy and no allocation. A generated decoder would parse whatever a peer's generated encoder wrote, so a compiler defect in one app could fault a process of another. The firmware's C endpoints (design section 14) need an encoder that is not bytecode in any case. With one codec the plan's "generated encoders and decoders" (M8.5) are generated tables.

**A stack of eight, tested at every push.** The stack holds what the walk needs to leave a boxed constructor: where its parent continues. The sender's objects cannot hold that, since they may be constants of the image or bytes of a loan. Eight entries suffice because a constructor inside eight open ones would be a ninth object, and the verifier derives the count of objects itself. The test at the push is what protects the array if that derivation is ever wrong. *Rejected:* an array indexed by the count that the schema records. Nine nested constructors with a recorded count of eight pass every check of sizes and write a ninth entry (C1).

## The mailbox

### Records

The ring is `mailbox_bytes` long, a multiple of four. A record is a whole number of words. Words are little-endian.

| Record | Words | Content |
|---|---:|---|
| Message | 3 + ⌈n/4⌉ | Word 0: the kind, the encoded length n and the sender's identity. Words 1 and 2: the arrival time, the 64 bits of the engine's clock. Then the n encoded bytes, with zero bytes up to the next word. |
| Marker | 1 | The kind and the number of a registration slot |
| Argument | 3 + ⌈n/4⌉ | As a message. It is the argument of `spawn` and only ever the first record of a new process ([Spawn](#spawn)). |

A message of n bytes occupies 12 + 4⌈n/4⌉ bytes. A message with no bytes, such as `unit`, occupies 12, the seven-byte summary 20, a 64-byte message 76, a 256-byte message 268. A record may wrap around the end of the ring at any word boundary; a word never does, because the ring is a whole number of words. Word 0 keeps the kind in its low two bits, with zero meaning no record. The layout of the rest of word 0 is the implementation's, since no other component reads the ring except through the engine's accessors.

**The sender's identity** is a number from 1 to 65,535, never zero. It is the identity that the firmware catalog gives the sending app or host endpoint, and a message from a process of the receiver's own app carries that app's. `Peer` reports it as a `u32`. The engine vouches for that much and no more. A protocol in which a receiver must know which process of its app sent a message has the sender put its `pid` in the message; that `pid` is the sender's statement, and any process of the app that holds the `pid` can make it. The numbering belongs to the admission gate (G8a).

### State and invariants

Beside the ring and the registration slots, a mailbox holds four numbers: `head`, the offset of the first record; `used`, the bytes of all records; `message_bytes`, the bytes of message and argument records; and `messages`, their count. R is the number of registration slots the class configures and B is `mailbox_bytes`.

| Invariant | Holds because |
|---|---|
| `message_bytes` ≤ B − 4R | `send` and `spawn` are the only steps that add to it, and they test it |
| `used` = `message_bytes` + 4 × (slots whose state has a marker in the ring) ≤ B | A firing appends a marker only when the slot's state has none, and there are R slots |
| The `used` bytes from `head` are a sequence of whole records, and every marker names a slot whose state has a marker, one marker per such slot | Records are appended whole and removed whole, at the two ends |
| Every message record has the schema of this mailbox and an encoded length of at most L | `send` is the only step that writes one, and it checks both |
| A process that waits in a receive has `used` = 0 | The receive step waits only when it finds no record, and it removes every record it finds |
| The mailbox of a slot that is not live does not change until its cleanup takes it | A send to it is `Closed`, a firing for it is stale, and its owner does not run ([The end of a process](#the-end-of-a-process)) |

Admission adds three checks that make the first invariant useful. The smallest encoding m of the mailbox's type is at most L. B − 4R is at least 12 + 4⌈min(L, e)/4⌉, the record of the largest message that the type and the limit allow, where a type with a `bytes` field has no e and L stands; so a message that is not `TooLarge` always fits an empty mailbox. And `registrations` is at most 256, so a slot number fits the token ([Tokens](#tokens)). The figures m and e are those the verifier has derived.

### Operations and their cost

Costs are counted against the least that the operation could do. Fuel is from the message row of cost profile 1 (design section 11) unless a figure is given; the rows this note adds to the profile are listed under [Tracker items](#tracker-items).

| Operation | Passes, copies and allocations | Least needed, and the difference |
|---|---|---|
| `send`, any outcome | One sizing walk that reads tags and byte lengths and no payload. Fuel 2 + ⌈min(n, 256)/32⌉ for an encoded size n, so 10 for every value above 256 bytes, whatever the outcome. | The sizing walk is what lets `TooLarge` and `Full` be found with nothing written and the charge be exact before the step acts. |
| `send`, success | One encoding walk. Every payload byte is read once and written once, into the receiver's ring. No allocation, no intermediate buffer. Three header words. | One copy. Isolation requires it, and this is where it happens. |
| Receive step, delivery | One decoding walk. Every payload byte is read once and every word of the result written once. Allocations: the message's objects, none for a type with w = 0. No measuring pass and no separate validation pass. | One copy. |
| Receive step, dead marker | One record removed and one slot state changed. Fuel 1. | Nothing, if dead markers did not exist. One is left by each cancellation of a pending registration, so the owner pays for what it canceled. |
| Receive step, empty ring | The process waits, or `receiveBy` takes its timeout branch. Fuel 1. | — |
| Register | A search of at most R slot states for the lowest free one, one sizing walk and one encoding walk into the slot. One copy, no allocation. Charged as a send of the message. | One copy: the slot must own the bytes, because the value may be local. |
| Firing | A state change, a count, a time; a marker of four bytes when the slot has none in the ring. One transition for a timer that is any number of periods late. Service work. | The same. |
| Cancel | A state change and the removal of the link to the source, which is stopped. | The same. |
| Delivery of a registration | As a delivery, decoding from the slot. A repeating registration keeps its bytes. | One copy. |
| `spawn` | As a `send` of the argument into the new process's ring, and the slot's control fields. The slot is taken from the head of the class's list of empty slots, with no search. | One copy. |
| Start of a process, the clearing | Every word of the frame stack written once, in steps of at most 16 words, in the new process's turns. | The words that the previous process of the slot wrote. Clearing only those is a recorded idea. |
| Start step of a spawned process | As a delivery of the argument record. | None: this is a second copy of the argument. A direct copy from parent to child would be a third routine beside encode and decode, used by `spawn` alone. |
| End of a process, the detachment | One state change and the generation. | The same. |
| End of a process, the marks | Each region and scope mark removed once, innermost first. Mandatory service work. | The same. |
| End of a process, the cleanup | In steps of at most 8 slots that are charged to its app. The monitors on it found among the app's registration slots; its registrations and requests ended; `messages` and the pending slots counted as discarded. The ring's contents are not walked. | The monitor search could be avoided by a list of watchers in each process; see [Registrations](#registrations). |
| Health read | For each process, a look at its R slots and at no more than R + 1 record headers from the head of its ring. Nothing is decoded or removed. | The same order. |

### Send

`send` is one step.

1. Find the encoded size n with `size`, which makes every check of the value. Charge 2 + ⌈min(n, 256)/32⌉.
2. Resolve the destination. A `pid` that names no slot of the app, whose slot is not live or whose generation is not that of the slot; a service with no live process; and a revoked route give `Closed`.
3. If n is above the limit of the sender's app or of the destination's app, `TooLarge`.
4. If `message_bytes` + 12 + 4⌈n/4⌉ is above B − 4R, `Full`.
5. Encode into the ring at the tail, write the three header words, add to `used`, `message_bytes` and `messages`. If the receiver waits, make it ready.

A send whose schema is not the schema of the destination's mailbox is an engine fault of the sender, found in step 2. A typed program cannot produce it.

**The charge does not depend on the outcome.** A failed send costs what the same send would cost if it succeeded, so a process cannot probe a full mailbox for less than it pays to fill it, and the cost profile has one row. *Rejected:* a cheaper `Closed`. It would need the destination before the size, and two rows.

**The order of the refusals is fixed**: `Closed`, then `TooLarge`, then `Full`. `TooLarge` needs a destination to have a limit, and it is reported before `Full` because retrying it is useless.

**Records are whole words.** *Rejected:* byte-exact records. The three header words could then straddle the end of the ring at any byte, and every read of a header would be a split read. Whole words cost at most three bytes of padding per message.

### Arrival order

A record's **rank** is the number of records ahead of it. An append gives the new record the highest rank and changes no other. A firing into a slot whose marker is already in the ring adds no record. Each receive step of the owner that finds a record removes the head and lowers every rank by one. So a record of rank r leaves the ring in the (r + 1)-th such step after it arrived: r removals precede its own, dead markers included. No arrival can delay it, and no record in the ring is starved while its owner keeps receiving.

Two messages are always delivered in the order they were sent. A registration that fires into a slot with no marker in the ring is delivered after everything that was in the ring. The one departure is the registration that fires into a slot whose earlier, canceled marker is still in the ring: it is delivered at that marker's place, ahead of records that arrived before it fired. It can pass a given record only if its slot's marker was ahead of that record, so each of the R slots passes a record at most once.

**What the queue does not promise.** The statement above is about records that are in the ring. It promises nothing to a sender that finds the ring full. Take a mailbox with room for one record, a process A that sends `Data`, a process B that sends `Stop` and the owner, all three running in turn: A's send succeeds, B's returns `Full`, the owner receives `Data`, and so on for ever. Every process gets its turns and `Stop` never enters the mailbox. A protocol that must get a control message through sets capacity aside for it, with credits (design section 12, "Knowing that a peer has gone").

## Registrations

A registration slot is in one of five states. They say three things: whether the slot holds a registration, whether that registration has a firing that is not yet delivered, and whether a marker of the slot is in the ring. The sixth combination, a pending registration with no marker, has no state.

A firing carries a number of ticks, k. It is 1 for every source except a repeating timer that is served late (below).

| State | A firing of k ticks of its registration | Cancel | Its marker reaches the head |
|---|---|---|---|
| Free | — | — | — |
| Free, marker in the ring | — | — | The marker is removed. Free. |
| Idle | Pending, count k. A marker is appended. | Free | — |
| Idle, marker in the ring | Pending, count k. The marker in the ring serves. | Free, marker in the ring | The marker is removed. Idle. |
| Pending | Repeating: the count increases by k. Fires once: ignored. | Free, marker in the ring. The firing is discarded. | The message is delivered with the count, and the marker is removed. Idle if repeating, free if it fires once. |

A count saturates at 65,535. Registering takes the lowest-numbered slot in either free state and makes it idle, keeping its marker if it has one. With no free slot the operation is a `Quota` fault (design section 4). The message is encoded into the slot, which holds L bytes; a message above L is a `Quota` fault as well. A firing names a token, and a firing whose token is not that of the slot's current registration changes nothing.

A marker is **dead** when its slot is in one of the two states "marker in the ring" that are not pending. A dead marker of an idle slot becomes live again if the slot fires before the marker reaches the head.

The slot also holds the registration's generation, its count, the time of the firing that made it pending, its source (a timer's deadline and period, a device, a request slot, or a watched `pid`) and the encoded message with its length.

**A timer fires in one transition, however late.** When the engine serves a repeating timer with deadline d and period p at clock reading t, with d ≤ t, it fires the registration once with k = 1 + ⌊(t − d)/p⌋ ticks and sets the deadline to d + k × p, which is the first one after t. A timer with a period of 10 ms that is first served at 35 ms fires with three ticks, is delivered with a count of 3, so `missed` is 2, and is next due at 40 ms. The work does not grow with the time the engine slept. A period is at least one tick of the engine's clock: `Timer.every` takes a period of zero as one tick, so the division is defined and a timer cannot be due again at the reading that served it. Deadlines are kept in the full width of the clock.

### Tokens

A token is 32 bits: the slot number in the low 8 and the slot's generation in the other 24. The generation advances by one each time a registration in the slot ends, by cancellation or by the delivery of one that fires once. It starts at zero in every new incarnation.

**A token is a number that means something to one incarnation only.** It is not a capability and the engine does not treat it as one. A process can put a token in a message like any `u32`, and a restarted process is given the same numbers as its predecessor, since its generations start at zero again. Canceling by a token that names no current registration of the calling process, whatever its bits, changes nothing. Canceling by a token that happens to name a current registration cancels that one; it is one of the caller's own.

**The generation wraps after 2²⁴ registrations in one slot**, which is 4.7 hours at a thousand a second. Wrapping is safe for the engine because of one rule: nothing in the engine holds a token after the registration it names has ended. The slot owns the link to its source, and ending the registration removes the link before the generation advances (next subsection). So when a generation comes round again, the only copy of the old token is one that the process itself kept. Using it is that process's own error, and it can act on a later registration of the same process and on nothing else. This is the rule section 13 states for request handles. Across incarnations no token is accepted, because a source's reference names the process generation as well, and that is checked first (section 13).

The generation check on a firing stays, although under this rule no stale firing should arrive. It is one comparison, and it makes a source that fails to remove its link harmless except once in 2²⁴.

*Rejected:* retiring a slot when its generation is used up, as a process slot is retired. A process that sets one timer per request would lose its slots after some hours and fault with `Quota`. *Rejected:* skipping the values that something still names, as a request generation does. It needs a list of who can hold a token, and the rule above makes that list empty. *Rejected:* a split of 16 and 16 bits. It allows 65,536 slots, which no process needs, and wraps in about a minute at the same rate. *Rejected:* a token of 64 bits. It changes the `origin` datatype and every registration function for a hazard that is confined to the process that causes it.

### The end of a registration

A registration ends in one of two ways. One function performs both, and nothing else frees a slot.

| Way | When | The slot | The source |
|---|---|---|---|
| Delivered | The message of a registration that fires once is delivered | Free. The generation advances. | The link is removed, and the source is left as it is. A timer that fired once is spent. A monitor's incarnation has ended. A request keeps its result, and its block if it has one, until the program observes it through its handle (section 13). |
| Canceled | The program cancels by the token; or the process ends | Free, or free with its marker in the ring. The generation advances. A pending firing is discarded, and the function reports that it was. | The link is removed, and the source is stopped. A timer leaves the timer structure. A device subscription is cleared. A request is canceled if it is outstanding, and its result is discarded if it has completed, so that the request slot and its block are released either way (section 13). |

Delivery detaches and cancellation stops. A notification that has been consumed therefore leaves its request to be observed: the normal path of an input request is completion, delivery of the completion message, a scoped call that reads the block, and release of the block and the request slot when that call returns. A cancellation never leaves a completed request behind with nobody to tell: the program that cancels the registration has said that it does not want the result.

What section 13 does with the request and its transfer in each case belongs to the ownership gate (G7b), with three traces across the two models: a notification consumed and the result then observed; a cancellation while the request is outstanding, racing its completion; and a cancellation after completion and before delivery.

### Decisions and reasons

**Five states in one enumeration.** A3 asks for a registration state and an independent marker bit. Two fields have six combinations, one of them illegal. One enumeration of five cannot hold the illegal one, and the table above is an exhaustive switch.

**A canceled marker stays until it reaches the head, and its slot can be used again at once.** *Rejected:* removing the marker from the middle of the ring at cancellation. It moves up to `mailbox_bytes` of records. *Rejected:* keeping the slot out of use until its marker has gone. A process that cancels pending timers without receiving in between would run out of slots, and the common pattern of a request with a timeout cancels a pending registration every time the two race.

**A firing carries its ticks.** *Rejected:* one firing for each tick that a late timer missed. After a long sleep the engine would replay every tick, and the time to serve one timer would have no bound (M5).

**A process keeps no list of its watchers.** `monitor` stores the watched `pid` in its own slot. When a process ends, its cleanup looks through the registration slots of its app for monitors of that incarnation and fires them. That search is bounded by the app's configured registrations, runs once per process end, and is paid for by the app ([The end of a process](#the-end-of-a-process)). *Rejected:* a list in the watched process. It needs a bound of its own, and cancellation and the end of the watcher would both have to edit another process's state. N18 asks whether canceling a monitor removes its entry there; with no list there is no entry.

**Exhaustion and an oversized message are `Quota` faults.** The registration functions return a token and have no error result. Both conditions are the process's own: its manifest sets the number of slots and the limit.

## Receive

A receive is one resumable instruction. Each time it runs it looks at the head of the ring and takes one step.

| The head is | The step | Fuel | The instruction |
|---|---|---:|---|
| A message, or the marker of a pending slot | Decodes the item into the room, writes the message's slots, its origin and its count, and removes the record | 2 + ⌈n/32⌉ | Completes |
| A dead marker | Removes it and changes its slot's state | 1 | Runs again |
| Nothing | The process waits; or, for `receiveBy` at or past its deadline, the instruction takes its timeout branch | 1 | Runs again when the process is made ready; or completes |

The progress of the instruction is the ring itself, so nothing is saved between its steps. The cost of a step is known from the head record before the step begins.

A process that waits has an empty ring, because the step removes every record it finds before it can find nothing. The first record appended therefore makes the process ready, and there is no other wake condition for a message.

No receive instruction names a mailbox. A process has one mailbox, a value of type `'m mailbox` occupies no slot, and every operation on a mailbox acts on the mailbox of the process that executes it. So no image, whatever its code, receives from the mailbox of another process or registers into it.

**The destination is an operand span that comes from the schema.** A receive instruction names its schema and the first slot of its destination. The span is the s slots of the schema's type and, where the form returns them, the two of the origin and the one of the count. Its width is not an operand: admission takes it from the validated schema and refuses the instruction under `slot_out_of_frame` if any slot of the span lies outside the frame (design section 9). The step tests that the schema is that of the mailbox of the process that runs it, and a receive with another schema is an engine fault of that process. So the slots a step writes are the span that admission checked, for every image.

The start step of a spawned process is the first row applied to the argument record ([Spawn](#spawn)).

### The room a receive needs

**A receive needs room for w words, the bound of its mailbox's type** ([Bounds](#bounds)). It needs the same room whatever is in the mailbox.

| Form | Where the room is | If it is missing |
|---|---|---|
| `receive`, `receiveBy` | In the heap. The compiler emits `RESERVE w` before the receive instruction, or more when it builds a wrapper (below). No `RESERVE` when both are zero. | The reservation collects, and faults with `HeapLimit` if the live data plus w does not fit. |
| `receiveIn` | In the named region, between its bump offset and its ceiling | `RegionLimit` |
| The start step | In the empty heap of the new process | Cannot be: admission checks that a heap space of the class holds w for its argument type |

The reservation is made before the wait and stays open across it. Nothing writes to the memory of a waiting process, so the room is still there when a message arrives. A collection, if the process needs one, runs before it waits and not after an event has arrived for it.

**Proof sketch: no receive writes outside its room.**

1. Before it writes, the step checks that w words are free at the frontier of the destination: the free offset plus 4w does not pass the end of the active heap space, or the bump offset plus 4w does not pass the region's ceiling.
2. The decoder places the objects it creates one after another from that frontier and checks, before each, that the words used plus the object's size do not exceed w.
3. So every word of an object that the decoder writes lies in the w free words, for any bytes in the record and any table in the image.
4. The slots it writes are the destination span of the instruction, which admission has checked against the frame with the width that the schema gives, and the step has tested that the schema is the mailbox's.

That much is memory safety, and it rests on three comparisons in the step and one check at admission: not on which item is at the head, not on the order of arrivals, not on the reservation having been emitted correctly. A step whose check 1 fails for the heap is an engine fault of the process. That what the decoder writes is well formed is shown under [The codec](#why-a-decoded-object-is-well-formed).

5. Every item the step can meet was written by the engine with the schema of this mailbox, and encodes to at most L bytes ([State and invariants](#state-and-invariants); a registration's message is encoded with the same schema and limit).
6. Decoding a value of the type that encodes to at most L bytes creates at most w words ([Bounds](#bounds)), and w is the verifier's figure.
7. So check 2 never fails for a record that the engine wrote. The step always completes.

**The complete result of each form.** The receive step produces the message, its origin and its count, all in slots. It never builds a wrapper. Whatever object the program's use of the result requires is built by ordinary code after the step, and the compiler adds its size to the `RESERVE` before the receive. The size follows from the type of the result as the compiler has elaborated it and as section 6 represents it, and from whether the program keeps the value or only matches on it. With s the slots of the message:

| Form | The step writes | Object built afterward | `RESERVE` |
|---|---|---|---|
| `receive` | s slots | None | w |
| `receiveIn` | s slots, into the region's room | None | None |
| `receiveBy`, matched on at once | s slots, or it takes the timeout branch | None | w |
| `receiveBy`, the option kept, s ≤ 3 | s slots | None: the option is flat, a tag and the s slots, or a nullable reference | w |
| `receiveBy`, the option kept, s > 3 | s slots | `SOME`: 1 + s words | w + 1 + s |
| `serve` | As `receiveIn`, once per iteration | None | None |
| A form that returns the origin, without a deadline | s + 3 slots | None: a record is not an object | w |
| A form that returns the origin, with a deadline, matched on at once | s + 3 slots, or the timeout branch | None | w |
| A form that returns the origin, with a deadline, the option kept, s ≥ 1 | s + 3 slots | `SOME` of a record of s + 3 slots: s + 4 words | w + s + 4 |

The origin is two slots and the count one. A record of four or more slots under `option` is boxed (section 6), which is the last row: for a message of one slot such as `u32`, a kept `receiveBy` builds nothing and a kept origin-returning form builds 5 words; for the four-slot message of A5 they build 5 and 8.

A wrapper is an ordinary allocation under the ordinary rule: it is covered by a reservation that is open, and the verifier checks that. A reservation does not end at the receive.

The slots that a form returns are result words in the sense of design section 9, and the 12-word limit of a call applies to the receive forms and to `send` as to any function. That is where the limit of ten slots on a sendable type comes from ([Bounds](#bounds)). A form that returns the origin returns three more slots, so it takes a message of at most nine.

### Decisions and reasons

**Room for the largest message, not for the head.** *Rejected:* computing the need from the item at the head. It needs a pass over the item to measure it, a place to keep the result, an argument that the item stays at the head through a collection, and a check in case the argument is wrong. The reviews broke that argument twice (N16, A1). It also makes `HeapLimit` depend on which message a peer chose to send: a process with 100 bytes free runs for months on small messages and faults on the first large one. Under the rule here a process either has room for any message of its type at every receive or faults at its next receive, whatever arrives. The planning report already states the largest message each mailbox can decode (design section 16), and `max_message_bytes` is the manifest key that lowers it.

The cost is earlier collection. A collection starts when less than w is free instead of less than the next message needs. For a type with w = 0 nothing changes. For `Data of bytes | Stop` under a limit of 64 it starts 72 bytes earlier in a space of 4,092.

**The reservation precedes the wait.** *Rejected:* waiting first and reserving when an item has arrived, with a reservation that ends at every wait. The collection would then run between the arrival of an event and its handling.

**The step checks its own room.** The check duplicates what the reservation establishes, and it is kept because of what it prevents: a missing or short `RESERVE`, from a compiler defect or a hand-built image, would otherwise be a write past the heap.

**One rule for wrappers, read off the type.** *Rejected:* a fixed amount per receive form. The amount depends on the message's slots and on the form's result type together, and a table of forms that states it apart from the type goes wrong at the first form that is added: the option of a record that carries the origin is boxed where the option of the message alone is flat (H2).

### Decoding is one step

The receive step decodes the whole message: up to 256 encoded bytes into up to 128 words of objects, which the same step makes visible by advancing the free offset or the bump offset past all of them. Between steps nothing is under construction. Section 6 states this as the one case in which an instruction creates more than 12 words.

`send` must be one step, because a ring that held half a message would be a reservation that other senders wait behind, and the design excludes that. A decode in several steps would add a decoder cursor that survives between steps, objects that exist half-built, and a publication step. For a message that is mostly bytes it would also shorten nothing, since the `send` of the same message moves the same bytes in one step.

That argument does not cover every message. A decode can write far more words than its record has bytes, when short tags select constructors with many slots, and no `send` does as much. The longest step of the message family is therefore a decode, bounded by 256 bytes read and w + s words written. It is charged by its bytes, on the message row. Whether it meets the service target of section 16 is a measurement on the board, for the largest message in bytes and for the largest in words ([Tracker items](#tracker-items)). If it does not, the remedies in order are a charge that counts w, a lower limit, and decoding in steps.

### The deadline

`receiveBy` differs from `receive` in the third row of the step table only.

| When the step runs | The ring | Outcome |
|---|---|---|
| At any time, also past the deadline | Has a message or a pending marker at its head | The item |
| At any time | Has a dead marker at its head | The marker is removed, and the instruction runs again |
| Before the deadline | Empty | The process waits. It is made ready by the first record or by the deadline, which is a wake source (design section 14). |
| At or past the deadline | Empty | `NONE` |

Time is the clock value of the engine's last observation (design section 11). With a deadline of 100, a message that arrives at 101 and a process that next runs at 150, the process receives the message: the test is what is in the mailbox when the step runs. Two things that happen at one clock reading are ordered by the order of the engine's steps: a message appended before the step is received, also at the reading of the deadline, and one appended after a step that returned `NONE` waits for the next receive. A late message is never lost, because a timeout removes nothing.

Because an item is returned also past the deadline, a `receiveBy` that is called again with the same deadline while other messages keep arriving never returns `NONE`. A loop that handles unrelated messages while it waits for a reply compares the clock with its deadline itself. The request pattern of the Basis (M8.11) does so.

### Origin

The receive step delivers the origin and the count with the message, into slots: `Peer` with the sender's identity from the record, or `Timer`, `Device`, `Request` or `Monitor` with the token of the registration, and the registration's count. The token is read before the delivery ends a registration that fires once, so it is the token the program was given.

A receive form that returns all three therefore needs no state in the mailbox. A tuple or a record is not an object, so such a form allocates nothing more than `receive` does, except under a kept `option`, as the table above shows. How that form is spelled in the `PROCESS` signature, and whether `origin` and `missed` remain beside it, is a question of the language surface and is put to the owner below. The engine side is the same under every answer except for three words of mailbox state that `origin` and `missed` read.

## Arrival time

The health interface reports, for each process, the age of the oldest item waiting in its mailbox (design section 14). An item is a message or a pending registration. Its time is kept with it:

- a message's arrival time is in words 1 and 2 of its record;
- a registration's time is in its slot, set by the firing that made it pending. Later firings that merge do not change it. A marker has no time: the firing that reuses a canceled marker sets the slot's time like any other.

A time is the clock value of the engine's last observation when the item was written (design section 11): the port's count of ticks, 64 bits, which never wraps (design section 14). No step reads the clock for it. An age is a difference of two such values and is exact for any wait.

The engine observes when a run is entered and after every turn, so inside a run a time is at most a turn old. Between two runs it can be much older. A host endpoint's `post` (design section 14) happens between runs, so this note requires that it makes an observation before it sends: a message that the host posts after the engine has been idle for an hour then carries the time of the post, not the time of the engine's last run. A message that the host hands to `enqueue` is stamped when the engine performs the send: the age is that of an item in a mailbox, not in the host's queue. Where a host call observes is the scheduling gate's to state.

The oldest item is the older of two candidates: the earliest time among the pending slots, and the first message in the ring. Messages are in arrival order among themselves, and the first one lies behind at most R markers, so finding both costs a look at R slots and at no more than R + 1 record headers. The read decodes nothing and removes nothing.

In F2's trace the slot fires at 0, message A arrives at 1, the slot is canceled at 2 and fires again, registered anew, at 900. At 1,100 the pending slot has time 900 and the first message has time 1. The age is 1,099 ms, and with a heartbeat of 1,000 ms the process is late.

*Rejected:* the time of the record at the head. It is F2's defect. *Rejected:* a time in every marker. A reused marker would carry the time of a canceled firing. *Rejected:* 32 bits of time. An age then wraps, after 49.7 days at one tick per millisecond, and an item that was never taken looks new again: a class with a heartbeat of one second would be reported healthy 500 ms after the wrap (M7). The whole clock value fits the three framing words, because a sender's identity needs sixteen bits and not a word.

One simpler definition of lateness was considered and is not adopted here, because it changes what `heartbeat_ms` promises and the health policy belongs to G8b: reporting how long a process has gone without taking an item while one waited. It needs one time per mailbox and nothing in any record. It is listed under [Tracker items](#tracker-items).

## Spawn

`spawn` is one step.

1. Find the encoded size n of the argument with `size`, which makes every check of the value. Charge as a send.
2. If n is above the app's limit, or the record of n bytes, 12 + 4⌈n/4⌉, is above B − 4R of the class, return `ArgTooLarge`.
3. If the class has no empty slot, return `NoSlot`.
4. Take an empty slot. Encode the argument into its ring as an argument record and set its control fields to their initial values. Then make the slot live, which is one store, and return the `pid`: the slot and the generation it has.

Nothing is allocated, because the memory of every slot was reserved when the app was loaded. Steps 1 to 3 change nothing, so a refused spawn leaves no trace and there is no rollback. Step 4 cannot fail: the walk of step 1 has made every check that the encoding could fail, and the value has not changed. The slot becomes live last, so no `pid`, service or scheduler reaches a slot whose argument is half written. `ArgTooLarge` is tested first: it is a property of the value, and retrying it is useless, while `NoSlot` can pass. A `spawn` whose schema is not that of the class's argument is an engine fault of the caller, like a `send` to a mailbox of another type.

The empty slots of a spawned class form a list, and `spawn` takes its first, so finding one costs the same for a class of two slots and of two thousand. A slot joins the list when its cleanup is done ([The end of a process](#the-end-of-a-process)); a slot that is ending, or whose generation is used up, is not on it. The generation of a slot advances when its process ends, not when the next one starts, so the new `pid` carries the generation as it stands.

The parent has the `pid` as soon as `spawn` returns and may send to it before the child has run. Those messages are records behind the argument, and the child receives them after its start step.

### The start of a process

A slot becomes live by `spawn`, by the start of its app or by a restart, and each sets a constant number of control fields. What a new process does before its first instruction is its own work, in its own turns.

| Order | Work | Steps | Charged to |
|---|---|---|---|
| 1 | **Clearing.** Every word of the frame stack is made zero. | ⌈S/16⌉, of at most 16 words each, at 1 + ⌈words/2⌉ fuel | The new process |
| 2 | **The start step**, for a spawned process. It decodes the argument record into the heap and into the s slot words of the argument, which are words 0 to s − 1 of the stack, exactly as a receive step decodes a message, and removes the record. | 1 | The new process, as a delivery |
| 3 | The first instruction of the entry function | | |

**No instruction of a process runs on a stack that is not zero.** This is the requirement of design section 9, and the clearing is where it is met: once, in the same place, for a first start, a restart and a spawn. A process that is clearing spends its turns on it, as a process that is collecting spends its turns on the collector (design section 11). The fuel is its app's. For the 384 words of the envelope in design section 16 it is 24 steps and 216 fuel.

**The start step writes exactly s words.** s is the count of slots that the verifier derives from the schema of the class's argument, and it is the same number that the admission of the class compares with the frame of the entry function and with the stack (`entry_arguments_exceed_frame`, `entry_frame_exceeds_stack`, section 9). The step writes words 0 to s − 1 and no other word of the stack. A value of type `'m mailbox` occupies no slot ([Receive](#receive)), so the argument words of an entry function are those of its argument. A process started with its app or restarted has a `unit` argument, no record and no start step: after the clearing its stack is zero in every word.

No flag says that a spawned process has not started. Its pending step is the start step exactly when its stack is clear and the record at the head of its ring is an argument record.

Admission checks four things for every spawned class, with the figures the verifier has derived for the argument type: its smallest encoding is at most L; B − 4R holds the record of its largest argument, 12 + 4⌈min(L, e)/4⌉; one heap space holds its bound w; and its s slot words fit the entry frame, by the two rules of section 9. In an admitted app, therefore, step 2 of `spawn` refuses only an argument above the limit, and the start step always has its room. The test of the record against the ring in step 2 is kept all the same. It is one comparison, and it is what stands between a wrong figure and a write past the ring: give a class a 16-byte mailbox with no registrations and a `u8` message type, an argument of type `u64` and a limit of 8 bytes. The argument's record is 20 bytes. Admission refuses the class. An image whose schema states a largest argument of 4 bytes is refused by the verifier, and a `spawn` that met such a class would return `ArgTooLarge` and write nothing.

### Decisions and reasons

**The argument travels as a record.** *Rejected:* decoding the argument in the `spawn` step. That step would encode and decode, twice the work of the longest message step. *Rejected:* a direct copy from the parent's representation to the child's. It is a third walk beside encode and decode, with its own tests, for an operation that is rare. *Rejected:* a place of its own for the encoded argument. The ring is empty, has the right capacity rule and is already written by `send`.

**The stack is cleared at the start, by the process that will use it.** This is the recommendation of the G3 note. The work is paid from the fuel of the app that started the process, so the app's share bounds how often it happens, with no rule added: a class with one slot can spawn a child that returns at once, again and again, and each round pays for its own clearing before the child runs a step. *Rejected:* clearing in the teardown of the process that dirtied the stack. The loader would have to clear as well, for the first start, so the requirement would rest on two places; and a slot that is never used again would be cleared for nothing. Stopping at the highest word that the previous process could have written is an idea recorded at the call and scheduling gates.

## The end of a process

A process ends when it returns from its entry function, when it faults, a passed scope deadline included (design section 13), and when its app halts ([Restart](#restart)). The end has three parts, and they have different payers.

### Detachment

Detachment is one transition on the engine thread, the same whatever ended the process. It is part of the step, the observation or the halt that ends the process, and costs nothing of its own.

1. The slot leaves the state live and becomes **ending**. Its generation advances.
2. What follows the cleanup is decided and recorded in the slot: nothing, or a restart at a time ([Restart](#restart)). A fault also records its report.

From this transition on, the incarnation is out of every path that could reach or run it, because each path tests the one state:

| Path | Outcome |
|---|---|
| `send` to a `pid` of the incarnation | `Closed`: the slot is not live. After a later spawn into the slot, `Closed` because the generation differs. |
| `Service.send`, `Service.whereis`, a route into the app, a host endpoint's `post` | The service has no live process: `Closed`, or no `pid` |
| The scheduler | A slot that is ending runs no step of bytecode |
| A firing, a completion or a confirmation addressed to the incarnation | It names a process generation that the slot does not have, and is ignored (design section 13) |
| `monitor` on a `pid` of the incarnation | Fires at once: the incarnation has ended |

Nothing can append to the mailbox of a slot that is not live, fire into its registration slots or publish into its requests, and its owner does not run. So the mailbox, the slots and the requests stay as the end left them until the cleanup takes them.

### Marks

The first work after the detachment is to remove the region and scope marks of the process, from the innermost outward. Removing the mark of a scope resolves the scope by abandoning it: a loan goes back to its driver and a writer's block to its pool (design section 13). This is the mandatory teardown of design section 11: nothing else runs while it is pending. It is bounded by the marks a process has, which are engine configuration, sixteen in the envelope, and at most `loans` of them are scopes. Every mark was made by an instruction that the process paid for.

The marks go first so that what a driver or a pool is waiting for is given back at once, whatever the app's fuel, and so that the cleanup of requests and blocks meets nothing that an open scope still holds.

### Cleanup

The cleanup is a fixed sequence of parts. Each is resumable, and its progress is a cursor in the slot.

| Part | What it does | Steps |
|---|---|---|
| Monitors | Looks through the registration slots of the app and fires each monitor that names the ended incarnation | ⌈A/8⌉, of at most 8 slots each |
| Registrations | Ends each registration of the process as canceled ([The end of a registration](#the-end-of-a-registration)), and adds one to the discarded count for each pending firing that the function reports | ⌈R/8⌉ |
| Requests | Looks through the request slots of the app, cancels the requests of the process and discards the results it never observed (design section 13) | ⌈P/8⌉ |
| Mailbox | Adds `messages` to the discarded count and empties the ring | 1 |
| Rest | Resets the heap and the scratch. The slot takes its next state. | 1 |

A is the number of registration slots of the app, R of the class and P the app's `pending_io`. A step that visits slots costs 1 + the slots it visits, as a collection step that visits roots does in cost profile 1. The **cleanup cost** of a class is the sum, at most A + ⌈A/8⌉ + R + ⌈R/8⌉ + P + ⌈P/8⌉ + 2 fuel. For a process of the envelope in design section 16, with A = 8, R = 4 and P = 2, it is 9 + 5 + 3 + 1 + 1 = 19 fuel. The planning report states it for every class, beside the fuel of clearing its stack.

**The count is exact.** Nothing changes a detached mailbox, so what the cleanup finds is the state at the end, whenever it gets there. Each registration slot is ended once, by the one function that ends a registration, which reports a pending firing from the state it finds before it changes it. The ring is counted once, by its `messages`. A process that ends with one repeating timer pending at a count of three and an otherwise empty ring is counted as one discarded item. An argument record that its process never decoded is a record like a message and is counted as one.

**A monitor fires once.** A monitor registered before the end is idle when the cleanup finds it, and fires. One registered on the stale `pid` afterward fires at once, is pending or already delivered when the cleanup passes, and a second firing of a registration that fires once is ignored.

### Who pays

A slot that is ending and has no mark left is ready. It takes its turns in its app's rotation and spends them on cleanup steps, as a process that is collecting spends its turns on the collector (design section 11). The fuel is the app's own: it comes from the app's deficit and period allowance like the fuel of its bytecode.

| What an end costs | Amount | Who pays |
|---|---|---|
| Detachment | A constant | Nobody separately: it is the outcome of the step that returned or faulted, which was paid for, of an observation, or of a halt |
| Marks | At most the marks of one process, of which at most `loans` resolve a scope | Mandatory service work, from the host's grant. Each mark was made by an instruction the app paid for. |
| The same for every live process, when an app halts | At most the app's process slots times the above | Mandatory service work, once for each halt. The restart rule and the host bound the halts. |
| Cleanup | The cleanup cost of the class | The app, in its own turns |
| Clearing the stack for the next process | 1 + ⌈words/2⌉ for each 16 words | The app, in the turns of that process |

So the work that ending a process can take from another app, or from the engine's service accounts, is the removal of marks that the process paid to make, and nothing that grows with what the process owned. And the rate is bounded by what the app pays: a slot is empty again, and can be spawned into or restarted, only when its cleanup has been paid for, and the process that follows runs no step before it has paid for its stack.

Take a parent that spawns a worker with a `unit` argument whose entry function returns at once, in a loop. Each round costs the app the `spawn`, the clearing of the worker's stack, the worker's return and its cleanup cost, and it costs nobody else anything: the worker has no mark, and the detachment is the outcome of the step that returned. With one worker slot the parent's next `spawn` returns `NoSlot` until the app has spent the cleanup.

Nothing outside the app waits for a cleanup. Senders have `Closed` from the detachment. Drivers and pools have what the open scopes held, from the marks. The blocks and transfer records behind the process's requests are covered by the app's own quotas (design section 13), so holding them a little longer takes from that app alone. The watchers of a monitor are processes of the same app and need the same fuel to run. An app that has used its period allowance cleans up in its next period, and an app that has halted stays in the scheduler's rotation until its slots are empty.

### Decisions and reasons

**One state says that a process has ended.** *Rejected:* advancing the generation first and leaving the slot live until the teardown is done. The generation makes old `pid`s stale, but a service resolves to the slot, not to a generation, and a host `post` between two engine calls would be admitted into a mailbox that is about to be discarded (H5).

**The app pays for what grows with its process.** *Rejected:* the whole end as mandatory service work that draws on the host's grant. A process that costs two fuel to spawn and three to end would then cause a search of every registration slot of its app, at any rate the app can spawn, at the expense of every other app's share of the host's window (H8). The quotas bound one such search; they do not bound how many an app can cause in a period. *Rejected:* a quota of ends per period beside it. It is a new manifest key, the work would still be unpaid, and the right value depends on the sizes that the cleanup cost already states. *Rejected:* charging the cleanup at `spawn`. It can be above the largest step, and a restarted process is not spawned.

**Only the marks are mandatory.** They are the one part of an end that somebody outside the app waits for, and the one part whose size the process has already paid for, mark by mark.

**The count comes from the function that ends a registration.** *Rejected:* canceling the registrations and then counting the pending ones. The cancellation has made them free, and the count is zero (H6).

## Restart

### States

A process slot is in one of four states.

| State | Reported by the health interface as | Meaning |
|---|---|---|
| Empty | Stopped, in a started class; not reported, in a spawned class | Holds no process. Its ring is empty and it has no registration, request or mark. |
| Live | Running or waiting | Holds a process |
| Ending | Restarting, when a restart follows; otherwise as empty | Its process has ended and its cleanup is not done |
| Backoff | Restarting | As empty, and its process starts again at a set time |

The generation of a slot advances at every detachment. A slot whose generation has reached its last value is **retired**: it is never made live again until the app is admitted again (design section 13). Retirement is read from the generation and is not a state, so no transition can lose it, and no incarnation ever carries the last value.

An app, as far as this section goes, is **running** or **halted**. A halted app has a time at which it starts again, or none: then it is stopped, and only the host starts it.

| Event | Slot before | Slot after |
|---|---|---|
| The app starts, at first or again | Empty, in a started class, not retired | Live |
| `spawn` succeeds | Empty, in a spawned class, not retired | Live |
| The process returns or faults, or its app halts | Live | Ending, by detachment |
| The cleanup is done, a restart was decided and the app is running | Ending | Backoff |
| The cleanup is done, otherwise | Ending | Empty |
| Its time is reached | Backoff | Live |
| Its app halts | Backoff | Empty |

A process that becomes live begins as [The start of a process](#the-start-of-a-process) says, with an empty mailbox and no inherited handle; one that is started or restarted has a `unit` argument.

| A live process | Policy | Decision at the detachment |
|---|---|---|
| Returns | `on_exit = "stop"` | Nothing follows |
| Returns | `on_exit = "restart"` | The restart rule: a restart at a time, or an escalation |
| Faults | `on_fault = "stop"` | Nothing follows |
| Faults | `on_fault = "restart"` | The restart rule: a restart at a time, or an escalation |
| Faults | `on_fault = "restart-app"` | The restart rule: the app halts until a time, or an escalation |
| Ends because its app halts | Any | Nothing follows, and the end counts as no restart |

| Event | The app |
|---|---|
| A process faults under `restart-app` and the rule allows | Halts until the time the rule gives |
| An escalation, or a stop by the host | Halts with no time: stopped |
| A halt | Its generation advances, so every identity that other apps and drivers hold for it is stale at once (design section 13). Every live process is detached. Every slot in backoff becomes empty. |
| Its time is reached and every one of its slots is empty | Starts: the slots of its started classes become live |

**Precedence.** A stopped app stays stopped: an escalation or a stop by the host replaces a time that a restart had set, and no later event sets one. While an app is halted no policy is consulted, no restart is counted and no slot enters backoff. A retired slot is never made live; an app that needs one to start stays stopped and is reported so. Exhaustion of a generation, escalation and a host stop therefore all end in the same place, and only the host leaves it.

A class whose processes are created by `spawn` cannot be restarted, because the runtime does not keep the argument: both `on_fault` and `on_exit` must be `stop` for it. Its slots are never in backoff, and they become live by `spawn` only.

### The restart rule

Each process of a class that can restart has an allowance: n restarts, its `restart_limit`, in any stretch W, its `restart_window_ms`, **of the time it has been alive**. An incarnation is alive from its first step, which is its start step or its first instruction, to its end. The slot keeps T, the sum of these times over its incarnations, and a history: the values of T at its last n restarts. Both are in an engine table outside the app's generation, in the units of the engine's clock, which does not wrap (design section 14). When an incarnation ends and its policy asks for a restart:

1. Add the time the incarnation was alive to T.
2. Count the values in the history that are above T − W. Call the count c.
3. If c = n, the process has used its allowance. The app is stopped, and the health interface reports an escalation.
4. Otherwise record T in the history, replacing the oldest value. The wait before the process, or the app, starts is W / 2^(n − c + 1), rounded down, and zero when n − c + 1 is 64 or more.

For n = 5 and a window of 60,000 ms the waits are 937, 1,875, 3,750, 7,500 and 15,000 ms on a clock of one tick per millisecond. Each is about twice the one before, and the last one allowed is a quarter of the window. Admission requires a window of at least one millisecond. With a window of zero no value is ever above T − W, and nothing would escalate.

Time that a process spends ended, being cleaned, in backoff, waiting for its first turn or clearing its stack is not time alive. A process that fails in its first step every time has T = 0 throughout. Its first n ends find fewer than n values in the history, and the next finds n and escalates: after exactly n restarts, however long each took to be scheduled.

The review's case is an app with `fuel_per_10ms = 16`, a limit of 1 and a window of 10 ms, whose process faults in its first step. The first end finds an empty history, records 0 and waits 10 / 4 = 2 ms. The process reaches its first step some periods later and faults. T is still 0, the history holds 0, which is above 0 − 10, so c = 1 = n and the app is stopped. Measured on the wall clock the two ends are more than 10 ms apart, the earlier lies outside the window, and the loop would run for ever.

### Decisions and reasons

**The window is measured in time alive.** *Rejected:* the times of the engine's clock. Between an end and the first step of the next incarnation lie the wait, the cleanup, the clearing and however long the app goes without fuel or the host without calling the engine. None of that is the process's doing, and all of it widens the distance between two ends, so a loop whose every incarnation fails at once can stay under any limit (H3). On time alive, what the limit bounds is what the manifest says: restarts per stretch of running.

**One allowance for each process.** Time alive belongs to a process, so its history does. A class with several started processes gives each the allowance that the class states. A restart is counted whatever caused it: a return under `on_exit`, a fault under `on_fault`, or a fault that restarts the app. A process cannot evade its limit by alternating between returning and faulting, and one that restarts its app is still counted after the app restarts, because the table is outside the app's generation (N22). *Rejected:* one history for the class, on a clock that stands still while any process of the class waits to start. It needs a counter and two more times for the class and counts the restarts of unrelated processes as simultaneous.

**The window slides, exactly.** The history is n values, so the rule is "more than n restarts in any W of time alive". This is the restart intensity of an Erlang/OTP supervisor, on another clock. *Rejected:* a counter that is cleared when a window ends. A process could restart 2n times around a window boundary. *Rejected:* a count of incarnations in a row that each ended before W, cleared by one that stays alive for W. It is one number in place of n, but it makes the window a minimum lifetime: a process that fails every W/2 is inside an allowance of two in W and would still be stopped at its second end. That changes what the two manifest keys say.

**The waits are derived from the limit and the window.** No manifest key is added. A wait cannot hide a loop, because waiting is not time alive; the waits exist to slow a failing process down. *Rejected:* a constant wait of W / 2n. It does not back off.

**A restart cannot fail.** Activating a slot allocates nothing. A process that faults in its first step is the next end, and it goes through the same table. "Failure while restarting" (N22) is not a state.

**The app's wait is the app's.** *Rejected:* putting every slot of an app that restarts into backoff. A slot that leaves backoff becomes live with a `unit` argument, and an app that starts makes the slots of its spawned classes empty: a worker slot of a spawned class would have two contradictory ways out of the same state, one of them with an argument of the wrong type (H4).

**Empty is one state.** A free slot of a spawned class and a stopped slot of a started class are the same condition, and the class says which operation fills it. *Rejected:* free, stopped and retired as three states. Stopping an app would have to remember, for each slot, which of the three it was in.

**What a restart does not wait for.** A new incarnation starts at its time whether or not the devices of the old one are quiet. Its imports return `Busy` or `Stale` until they are, which is an ordinary result (design section 13). Routes into an app are bindings of host policy and not identities of an incarnation: they survive a restart of the app, return `Closed` while the service has no process, and reach the new one afterward. Monitors do not survive, because both ends of a monitor are processes of the app.

## Review cases

### A1 · A canceled marker revived by a larger message

The ring holds the marker of slot S and then a small message A. The type's bound is w = 5 words. A decodes to no object, and the message of the second registration, B, to five words.

| Step | Ring | Slot S | Remark |
|---|---|---|---|
| Start | marker S, A | Pending | |
| The process cancels S | marker S, A | Free, marker in the ring | The marker is dead |
| The process registers B in S | marker S, A | Idle, marker in the ring | |
| The process reaches `RESERVE 5` and collects | marker S, A | Idle, marker in the ring | The reservation is for the type |
| S fires during the collection | marker S, A | Pending, count 1 | The marker in the ring serves |
| The receive step runs | A | Idle | It delivers B into the 5 reserved words |
| The next receive step | empty | Idle | It delivers A |

If S does not fire, the first receive step removes the dead marker for 1 fuel, and the second delivers A. In neither run is a reservation too small, and in neither is anything selected before the step that takes it. B is delivered ahead of A, which arrived first; this is the one departure from arrival order that the design states.

### A2 · A mailbox filled before its registration is made

Take a message type with a payload of one to four bytes, `u32` say. With 12 bytes of framing the review's configuration, 16 bytes and one registration, leaves 12 bytes for messages, and a message needs 16. Admission refuses the configuration: the mailbox cannot hold one message beside its marker. For a type whose messages have no bytes, such as `unit`, a record is 12 bytes and the same configuration is admitted; a peer can fill the 12 bytes and the marker still has its four.

The smallest mailbox that is admitted with one registration for `u32` messages is 20 bytes. A peer sends a message: 16 bytes, and `message_bytes` is at its limit of B − 4R = 16. A second send returns `Full`. The process then makes its registration and the registration fires: the slot is idle with no marker, a marker is appended, and `used` is 20. The four bytes were never available to the peer.

Under the rule the review warns against, with marker space taken when a registration is made, a 32-byte mailbox takes two such messages while no registration exists, and the firing has no place. Under the rule here it takes one, 16 of its 28 bytes, and the second send is `Full`.

### A4 · Dead markers ahead of one message

A process with four registrations lets all four fire, cancels all four and receives. The ring holds four dead markers and then a message. The receive instruction takes five steps: four that remove a marker for 1 fuel each, and one that delivers the message. The process can be paused after any of them, and the ring is then shorter by what was removed. With the most slots a class may have, 256, the removal costs 256 fuel: two turns when each has the full credit of 128, and more when the turns are smaller. A ring that holds nothing but dead markers is emptied in the same way, and the step that finds it empty waits.

### A5 · receiveBy of a four-slot message

`datatype msg = Empty | Stats of u32 * u32 * u32` is flat, four scalar slots, and w = 0. `msg option` is boxed: `SOME` is a header and four payload words, 20 bytes.

```sml
case Process.receiveBy (box, t) of
  SOME (Stats (a, b, c)) => ...
| SOME Empty => ...
| NONE => ...
```

compiles to the receive step with a timeout branch. The step writes four slots or branches. No object is built and no `RESERVE` is emitted.

```sml
val r = Process.receiveBy (box, t)      (* r is stored or passed on *)
```

compiles to `RESERVE 5`, the receive step, and on the branch that received, an allocation of the `SOME` object from those five words. The reservation covers the complete result, 0 + 5 words, and it was made before the wait.

A form that also returns the origin has the result type `{message : msg, origin : origin, missed : int} option`. Its record is seven slots, so a kept result is a `SOME` object of eight words and the reservation is `RESERVE 8`. For a message of type `u32` the same form keeps an object of five words where `receiveBy` keeps a flat option and no object.

### B1 · A message that carries 64 bytes

`Data of bytes | Stop` with 64 bytes encodes to 66 bytes, a record of 80. Decoding creates one byte object of 18 words: header, count, 16 words of data. Under a limit of 256 the receive reserves 66 words. The step is charged 2 + ⌈66/32⌉ = 5 fuel and creates the 18 words at once; an ordinary allocation of the same object is two steps and 20 fuel. That difference is a matter for the cost profile's calibration on the board, not for the construction rule.

### F2 · The age of the oldest item

Worked under [Arrival time](#arrival-time).

## Ideas

**`destructive_skip`: confirmed, and nothing rests on it.** The claim is that if a dead marker at the head is removed physically, and its slot loses the marker, before the next item is selected, then no arrival changes a selected head. Proof: after the removals the selected item is the record at the head, and it is a message or the marker of a pending slot. An arrival is a send or a firing. A send appends. A firing into a slot with no marker in the ring appends. A firing into a slot whose marker is in the ring changes that slot's count or makes it pending, and adds no record; if that marker is the head, the slot was pending already and stays so. No arrival removes a record, and only the owner cancels. So the head is the same record, still deliverable, with the same message. The third review reports the same from an exploration of 1,292 states.

This note adopts the removal, as the only thing ever done to a dead marker. It does not use the conclusion: a receive holds no selection across a step, and its room does not depend on the item. `spec/mailbox` therefore carries no constraint for it, and A1 stays as a trace.

**`private_decode`: not adopted, and still open.** The claim is that a decoded result above twelve words is built privately in bounded steps while the head stays selected. The construction is sound. It is not adopted for 0.1 because of what it adds: a decoder cursor between steps, objects that exist half-built, and a publication step ([Decoding is one step](#decoding-is-one-step)). The measurement of the longest message step on the board decides, and it includes the decode that writes many words from few bytes.

**`object_limit_from_codec_only`: confirmed.** The claim is that the limit of eight objects serves only an array in the codec. The array is the stack of boxed constructors that a walk is inside, and a byte object never enters it. What the stack needs is that such constructors nest at most eight deep. The limit on the count gives that, and nothing else in this note uses the count. Whether the limit becomes one on nesting is a question of language scope and is put to the owner below.

## Changes to spec/mailbox

One item rewrites `spec/mailbox` after this note is accepted. It stays a Strata specification that explores one mailbox exhaustively over small bounds. Relation, constraint and file names are proposals; the facts and the findings are the requirement.

### What is modeled

One receiving process. The ring is a sequence of at most four records, measured in words. Two registration slots, which start free. Each `register` step chooses whether the registration repeats or fires once, and its message class, so a slot is used for one kind and later for the other. A registration is identified by a ghost number given in order of registering, not by its slot.

| Bound (a fact in `cases/bounds.dl`) | Value | In the design |
|---|---:|---|
| `ring_words` | 11 | `mailbox_bytes` / 4 |
| `slots` | 2 | Up to 256 |
| `framing_words` | 3 | 3 |
| `message_class` | `small`: 1 payload word, decodes to 0 words. `large`: 2 payload words, decodes to 5. `oversize`: above the limit. | Any size up to L |
| `room_words` | 5, the larger of the two | w |
| `ticks` | 1 or 2 in one firing | Any number |
| `saturation` | 3 | 65,535 |
| `generation_modulus` | 4 | 2²⁴ |
| `arrivals` | 5 successful sends and firings on a path with no script | Unbounded |

A small message is a record of 4 words and a large one of 5. Messages may occupy 9 of the 11 words, so the ring holds two small messages or one of each size, beside two markers, and two large ones do not fit. Every capacity rule is reached.

| Step (`kind`) | What it does |
|---|---|
| `send_ok`, `send_full`, `send_too_large`, `send_closed` | The five steps of [Send](#send) with their order of refusals |
| `register` | A free slot, in either free state, becomes idle with a kind, a message class and a new token |
| `fire_append`, `fire_reuse`, `merge`, `fire_ignored` | The firing column of the registration table, with a number of ticks. `fire_ignored` covers a stale token, a free slot and a pending registration that fires once. |
| `cancel` | The cancel column |
| `reserve` | The receive takes its room: `room_words` |
| `remove_dead`, `deliver`, `wait`, `timeout` | The rows of the receive step. `deliver` records the item, its origin, its count and the words decoded. |
| `end` | The end of the process: the registrations are ended as canceled and the discarded items are counted |

Ghost columns carry the arrival number of every item, as today, and the mechanism never reads them. The accounting relations (`rank`, `owed`, `queued`, `closed`) are derived from the steps and kept out of the state. The room is state: `reserve` sets it and `deliver` is judged against it.

Times are modeled in scripted cases only, as small integers on the steps of the script, so that the exhaustive exploration does not multiply by the clock.

### Constraints and broken variants

Each constraint fires on at least one variant, and each variant's test asserts its complete findings by equality, on a scenario and on the exhaustive bounds.

| Constraint | Invariant | Variant on which it fires |
|---|---|---|
| `ring_overfull` | Records never exceed the ring, and messages never exceed the ring less one word per slot | `variant_marker_space_at_registration`: space for a marker is set aside when a slot is registered (A2) |
| `marker_state_mismatch` | A slot's state has a marker in the ring exactly when one marker of the slot is in the ring, and never two | `variant_fire_always_appends`: a firing of an idle slot appends whatever the state (A3) |
| `room_exceeded` | The words a delivery decodes never exceed the room that the last `reserve` took | `variant_room_for_head`: `reserve` takes the need of the first deliverable item then in the ring. In A1 that is the small message, and the delivery after the firing decodes five words. |
| `rank_not_kept` | A record leaves the ring in the step of its owner that is one more than the records ahead of it when it arrived | `variant_merge_moves_marker`: a merged firing moves its marker to the tail. `variant_logical_skip`: a dead marker is passed over and left in the ring. |
| `undrained` | With no arrival, as many receive steps as the ring has records empty it | `variant_logical_skip` (kept from the present model, restated) |
| `sent_order_broken` | Two messages are delivered in the order sent, and a firing into a slot with no marker in the ring is delivered after every record then in the ring | `variant_marker_at_head`: a firing puts its marker at the head |
| `firing_miscounted` | A slot's count is the ticks taken in and not delivered or canceled, and the saturation value when they are more | `variant_count_lost` (kept) |
| `kind_not_its_own` | A registration behaves as the kind it was registered with, whatever its slot held before | `variant_kind_of_slot`: a slot keeps the kind of its first registration |
| `stale_firing_acted` | A firing whose token is not the slot's current one changes nothing | `variant_no_generation_check` |
| `closed_registration_active` | After its release or cancellation a registration takes in no firing and delivers nothing | `variant_oneshot_refires`, `variant_cancel_keeps` (kept) |
| `origin_or_count_wrong` | A delivery reports the token and the count of the registration it delivered, or the sender of the message | `variant_token_after_release`: the token is read after the generation advanced |
| `waiting_with_record` | A process that waits has an empty ring | `variant_wait_keeps_dead_markers`: the wait is entered with dead markers in the ring, and a firing that reuses one wakes nobody |
| `timeout_with_item` | A timeout happens only on an empty ring | `variant_deadline_first`: the deadline is tested before the head |
| `no_effect_changed_state` | A refused send, an ignored firing and a timeout leave the state as it was | `variant_full_overwrites` (kept) |
| `send_not_once` | The ring holds each undelivered message of a successful send exactly once | `variant_full_overwrites` (kept) |
| `discard_miscounted`, `waiting_after_end` | The count at the end is the messages and the pending slots at that moment; nothing waits after it | `variant_end_forgets`, `variant_end_uncounted` (kept); `variant_end_counts_after_cancel`: the end cancels and then counts (H6) |
| `age_wrong`, on scripted cases | The age reported is that of the oldest live item | `variant_age_of_head` (F2) |

There is no constraint that a selected head stays selected. Nothing in the design selects an item before the step that takes it, so the property has no consumer; the trace of A1 is a case, and `variant_room_for_head` is what shows that a room taken from an item is wrong.

The variants `pending_bits`, `events_first`, `seq_wraps` and `reregister` are deleted with the sequence numbers they break. `timeout_clears` goes or stays with the owner's answer on `origin` and `missed`.

### Cases

Each case is a script and asserts its complete trace and findings. The traces are what the M8.7 tests replay.

| Case | Shows |
|---|---|
| `revived_marker` | The trace of A1, in both runs, with its `reserve` step |
| `filled_before_registration` | A2 on the bounds of the model: messages stop at the ring less two words, and a registration made afterward fires into its place |
| `dead_markers_ahead` | A4 with both slots: two `remove_dead` steps, then the delivery; and the ring of dead markers only, which ends in `wait` |
| `age_after_cancel` | F2's times: 0, 1, 2, 900, read at 1,100 |
| `late_message` | N23: an empty ring past the deadline times out; a message appended before the step at the reading of the deadline is delivered |
| `late_timer` | A firing of two ticks into an idle slot is one step and is delivered with a count of 2; into a pending slot at a count of 2 it saturates at 3 |
| `slot_changes_kind` | A slot that held a repeating registration is canceled and registered to fire once: its second firing is ignored, and the other way round it merges |
| `full_keeps_sender_out` | One sender's message is accepted and another's is `Full` in every round while the owner receives: the stated behavior, asserted as a trace and not as a finding |
| `order_abxy`, `order_axyb`, `order_aybx`, `order_xaby` | The four arrival orders of two messages and two firings are four different rings, each delivered in its own order |
| `stop_overtaken` | A `Stop` is passed by a firing that reuses a marker ahead of it, once per slot and no more |
| `end_pending` | A repeating registration pending at a count of 3 and an empty ring: the end counts one |
| `refire`, `fire_once`, `monitor_twice`, `three_sends` | Kept, restated with markers |
| `generation_wraps` | After `generation_modulus` registrations in one slot a kept token names the current registration, and canceling by it cancels that registration. This is the stated behavior, asserted as a trace and not as a finding. |

`four_waiting` is deleted: it showed order across the wrap of the counter, and no counter exists.

### What stays outside

Bytes are not modeled. A message is a class with a size and a need. The wire encoding, the codec and the schema rules are checked by the byte corpus and the verifier samples of M8.5, and the schema section with its rules is stated in `spec/image` there. `spec/layout` gains the five figures of [Bounds](#bounds) as derived relations, with the rows of its table, the slots of `pid` and `service`, and the options of A5 and of a record that carries the origin. `spec/budget` gains the framing of 12 bytes with rounding, the limit of 256 registrations, the three admission checks of a mailbox against its type and the four of a spawned class against its argument, a restart window of at least one, the restart history as a ledger line for each process, and the cleanup cost and the clearing cost of each class. All are in the tracker list.

## A specification of the lifecycle

The states of a process slot and of its app, the detachment, the cleanup and the restart rule are a protocol in which the generations, the cleanup that takes several steps, the clock and the history meet. They get a Strata specification of their own before M8.9, proposed as `spec/lifecycle`, explored exhaustively over small bounds. It is separate from `spec/mailbox` because it has other state, and it takes from the mailbox only two numbers: the messages and the pending registrations at an end.

| Bound | Value | In the design |
|---|---:|---|
| Apps | 1 | Any number |
| Started class | 1 process, `restart` or `restart-app`, limit 2, window 3 clock units | Any |
| Spawned class | 2 slots | Any |
| Cleanup | 2 steps | The cleanup cost of the class |
| Clearing | 2 steps | The words of the frame stack |
| Marks | At most 1, a scope | Sixteen, of which `loans` are scopes |
| Generations | 3 values, so that retirement is reached | 2³² |
| Clock | Small integers, advanced by a step | Milliseconds |

Its steps are the rows of the tables under [Restart](#restart), the removal of a mark, a cleanup step, a clearing step, a first step, a clock step, a host stop and start, and probes that record what a send, a service resolution and a monitor see.

| Constraint | Invariant | Variant on which it fires |
|---|---|---|
| `reached_after_end` | No send, service resolution or step of bytecode reaches a slot that is not live | `variant_generation_only`: the end advances the generation and leaves the slot live until its cleanup is done (H5) |
| `dirty_slot_live` | A slot becomes live only from empty or from backoff | `variant_reuse_while_ending` |
| `step_before_clearing` | No step of a program runs before the clearing of its stack is done | `variant_clear_in_background`: the process runs while its stack is being cleared |
| `cleanup_before_marks` | No cleanup step and no step of any process runs while an ended process has a mark | `variant_marks_last` |
| `spawned_slot_started` | A slot of a spawned class becomes live by `spawn` only | `variant_backoff_in_every_slot`: a restart of the app puts every slot in backoff (H4) |
| `retired_slot_live` | A slot whose generation is the last value is never live | `variant_stop_forgets_retirement` |
| `end_miscounted` | The discarded count of an end is the messages and the pending registrations at its detachment | `variant_count_after_cancel` (H6) |
| `monitor_not_once` | Every monitor on an incarnation fires exactly once | `variant_fire_at_cleanup_only`: a monitor registered after the detachment fires again when the cleanup passes |
| `loop_not_stopped` | A process whose incarnations are alive for no time is restarted exactly as often as its limit, whatever the clock does between an end and a first step | `variant_wall_clock_window`: the history holds clock readings (H3) |
| `stopped_app_started` | A stopped app starts only by the host | `variant_restart_time_survives_stop` |
| `halted_end_counted` | An end in a halted app counts as no restart and sets no backoff | `variant_halt_counts` |
| `app_started_dirty` | An app starts only when every one of its slots is empty | `variant_start_at_time_only` |

Its cases are the traces of the review's examples: the loop that fails in its first step under a starved app; the supervisor that faults under `restart-app` beside an empty worker slot; a host `post` between the detachment and the cleanup; and an escalation, a host stop and an exhausted generation that meet a pending restart of the app.

### No TLA+ model

Every step in this note is atomic on the one engine thread. The properties are invariants of the state or exact counts along a path (the rank of an item, the count of a registration, the restarts of a process), and an exhaustive exploration in Strata checks both, as `spec/mailbox` does. Nothing here needs fairness. The questions of this area that are orderings in time across contexts belong to other models: an interrupt handler posting while the engine fires registrations is in the ownership model of G7b, and work competing with turns for the grant, which includes firings, the removal of marks, cleanup turns and clearing turns, is in the scheduler model of G2. G2's model takes two cases from this note: a parent that spawns a child that returns at once, in a loop, beside an unrelated app that stays ready; and a cleanup or a clearing that meets an exhausted period allowance.

### The READMEs

The relation, state and case tables of the `spec/mailbox` README follow the changes. Its seven open points move to a list of findings closed by this gate, each with the design sentence that closes it: a firing of an ended registration and a second firing of one that fires once are ignored (1); any registration can be canceled (2); no sequence numbers exist, so cancellation and registering again cannot spread them (3); the end counts one per pending registration (4); a receive reserves for its type before it waits (5); sender identities are never zero (6); a monitor of an incarnation that has ended fires at once (7). The rows for `spec/mailbox` and the lifecycle in the table of design section 18 are written in the same commits.

## Tests M8 derives

Each test has a passing case and a seeded failure that shows the check ran. A seed is an edited input, a hand-assembled image, or a deliberately wrong adapter that the test puts around the function. None needs an option in the runtime's sources. A harness that hands the codec a table past the verifier exists for tests only: runnable tables are a type that only the verifier constructs.

### Encoding and schema (M8.5)

| Test | Passes when | Seeded failure |
|---|---|---|
| Byte corpus | Every row of the wire table, with datatypes of 256, 257 and 65,537 constructors, and every row of the bounds table, encodes to the committed bytes; the summary is `flags`, `peak`, `t` in seven bytes | The summary with its fields in source order gives other bytes |
| Independent decoder | Random values of random sendable types: the evaluator's encoding is decoded by the C codec to the same value, and the C encoding by the evaluator | An evaluator adapter that writes a two-byte tag for a three-constructor datatype disagrees |
| In range | A `u8` slot that holds 0x1FF is sent as 0xFF, and an `i8` byte 0xFF is received as −1 | An adapter that sends the four bytes of the slot makes a record that does not decode |
| One encoding | A record with a tag at the constructor count, a length past the end, or a trailing byte does not decode: the free offset, the bump offset and the ring are as before, and guard words around the room and around the destination slots are untouched | The same record with the defect removed decodes |
| Bound | For random values that encode within L, the words decoded are at most w; `Data of bytes \| Stop` and `Empty \| Pair of bytes * u32` reach w exactly; `Wide \| Blob` has w = 70 under 256 | A decoder that is given a room of w − 1 words through the harness stops before the object that does not fit, and a guard word after the room is untouched under ASan |
| Sendable check | A function, a ref, an array, a mailbox, a writer, a recursive datatype, a tuple of eleven `u32` and one of 256 `u8`, nine `bytes` fields, nine nested boxed constructors, a type of 129 decoded words and a type whose smallest encoding is above the limit are each refused with a diagnostic that names the part | Each sample with that part removed compiles, and a tuple of ten `u32` does |
| Binding | Equal canonical forms bind. A renamed constructor, reordered constructors, a changed width, a `pid` in the type and a different wire version each refuse. | The unedited pair binds |
| Verifier | For each rule of [What the verifier establishes](#what-the-verifier-establishes), a valid schema with one edit is refused with exactly that rule. Among the samples: the table of `A of u8 * u16 \| B` under the canonical form of `A of u8 \| B of u16`; `Pair of bytes * bytes` with a shape of six words under entries that make three; a shape whose bitmap marks the length word of a view; nine nested constructors recorded as eight objects; w recorded one word low; the largest argument of a spawned class recorded as 4 where it is 8 | The base schema is admitted |
| Well formed | For random admitted schemas and arbitrary record bytes: after every decode that succeeds, a walk of the destination from the old offset finds complete objects whose reference words are null or valid; after every decode that fails, the offset is where it was | A harness decoder that omits the zeros of a flat datatype leaves a stale word in a reference position, and the walk reports it |
| Stack | Eight nested boxed constructors are sized, encoded and decoded | Nine, given to the codec through the harness: the ninth push is refused in each of the three walks, and guard words beside the stack are untouched |
| Work | The codec counts the entries it visits: at most n + 8 for encoding and decoding n bytes, on a type nested 40 deep in tuples and records; at most 265 for sizing a value of any size, also under a limit of 1 on a type with sixteen optional fields | A table with a datatype entry that consumes no byte and opens no object is refused by the verifier |
| Copies | `send` reads and writes each payload byte once and allocates nothing. A delivery writes each word of the result once and allocates the message's objects only. These are the counting tests for the cost table. | An adapter that encodes into a buffer and copies: the count doubles |
| Fuzz | Arbitrary schema sections to the verifier; arbitrary record bytes to the decoder under an admitted schema; arbitrary slots and heaps to the sizing walk: no sanitizer report | A corpus entry for each verifier rule is refused with it |

### Ring, send and receive (M8.6)

| Test | Passes when | Seeded failure |
|---|---|---|
| Capacity | A 32-byte mailbox with one registration and `u32` messages accepts one message, 16 of its 28 bytes, and the next send is `Full`; a registration made afterward fires and its marker is in the ring (A2) | The same mailbox with no registration takes the second message |
| Admission | A class whose mailbox, less its markers, cannot hold the largest message of its type is refused: 16 bytes with one registration and `u32` messages; 12 bytes with four registrations and `unit` messages. A class whose type has no value within the limit is refused. | 20 bytes with one registration and `u32` messages is admitted, and so is 16 bytes with one registration and `unit` messages |
| Wrap | A message that wraps at every word boundary of the ring is read back equal, header and payload | An adapter that reads a record without wrapping returns other bytes at every position but the first |
| Refusals | `Closed` for an ended process, for a slot that is ending, for a `pid` of an earlier incarnation, for a `pid` that names no slot and for a slot in backoff; `TooLarge` at L + 1; `Full`. The ring's bytes and the four numbers are identical before and after each. A send that breaks two rules reports the earlier. | A send of exactly L bytes into room succeeds |
| One charge | Every outcome of a send of n bytes costs 2 + ⌈min(n, 256)/32⌉; values of 257 and of 1,000 bytes cost 10 | A harness cost table with `Closed` at 2 disagrees |
| Ill-formed value | A send of a value with null where a boxed datatype stands, with a reference outside the block, with an object of a shape that the entry does not give, with a tag at the constructor count, and with a view past its owner each ends the sender with an engine fault and a charge of 10; the receiver's ring and numbers are as before | The well-formed value is sent |
| Room before the wait | A process with w − 1 words free collects before it waits, and receives the message that then arrives with no further collection, also when a collection is forced at every reservation | The same process with w free words does not collect |
| Step checks its room | A hand-assembled image with `RESERVE w − 1` before a receive, and a heap with exactly w − 1 words free: engine fault, guard word untouched under ASan | `RESERVE w` receives |
| Destination span | A hand-assembled receive whose destination span ends one slot past its frame is refused at admission with `slot_out_of_frame`; one that names a schema other than its mailbox's is an engine fault at the step, and no slot is written | The span that ends at the last slot is admitted and receives |
| Region | `receiveIn` into a region with less than w free is `RegionLimit`, and the message is still in the mailbox when the fault is taken | A region with w free receives |
| No allocation | A message type with w = 0 is received with the heap's free offset unchanged | The boxed option of A5, kept in a variable, moves it by 20 bytes |
| A5 | The two programs of the case: 0 words and 5 words; the timeout branch allocates nothing. If the forms that return the origin are adopted: a kept result reserves 5 words for a `u32` message and 8 for the four-slot message. | With a message of three slots the kept option is flat, and nothing is allocated |
| Decoding at every limit | Messages of 0, 1, 255 and 256 bytes, of 128 decoded words, and of 31 one-byte tags that decode to 125 words, with a pause after every step | A message of 257 bytes is `TooLarge` |

### Registrations (M8.7)

| Test | Passes when | Seeded failure |
|---|---|---|
| Specification traces | Every case of `spec/mailbox` is replayed on the C mailbox, and the state after every step equals the specification's row | A trace with one step changed disagrees |
| State table | Every cell of the registration table, driven directly, with one tick and with several: the state, the count and the ring after it | An adapter that appends a marker on every firing fails the cell "idle, marker in the ring" |
| A4 | 4 and 256 dead markers: one step and 1 fuel each, a pause after every one, then the delivery | The same markers left pending are delivered, not removed |
| Late timer | A timer of 10 ms that is first served at 35 ms fires in one transition with three ticks: one delivery, a count of 3, `missed` 2, next due at 40 ms. Served 10⁹ periods late it is still one transition, with a count of 65,535. A period of zero acts as one tick. | An adapter that fires once for each missed tick takes three transitions |
| Tokens | 2²⁴ registrations in one slot give 2²⁴ different tokens and then the first again; a firing with the previous token is ignored at every point; canceling by the token of an ended registration, by a slot number at or above R and by a token of an earlier incarnation changes nothing | A firing with the current token is taken, and a cancel by it frees the slot |
| The end of a registration | Three traces: a completion is delivered and its result then observed; a completion registration is canceled while its request is outstanding; one is canceled after the request completed and before delivery. In the first the request and its block are held until the observation. In the other two the request slot and the block are released. | An adapter that cancels the request at delivery fails the first: the observation finds no result |
| Deadline | The table under [The deadline](#the-deadline), including the trace 100, 101, 150; a loop of `receiveBy` with a passed deadline returns items for as long as they arrive | An empty ring before the deadline waits |
| Age | F2's trace reports 1,099 ms; merged firings keep the first time; a reused marker has the time of its new firing; an item that has waited 2³² + 500 ticks is reported with that age; a host `post` after an hour without a call of the engine is stamped with the time of the post | An adapter that reads the time of the head record reports 200, and one that keeps 32 bits of time reports 500 |
| Quota | Registering with every slot in use, and registering a message of L + 1 bytes, are `Quota` faults | One slot free and L bytes register |
| Saturation | 65,535 firings deliver a count of 65,535, and so does one more | 65,534 deliver 65,534 |

### Spawn, end and restart (M8.8, M8.9)

| Test | Passes when | Seeded failure |
|---|---|---|
| Spawn decides first | `NoSlot` and `ArgTooLarge` each leave a snapshot of the engine identical to the one before; an argument that is too large for a class with no free slot is `ArgTooLarge`; an ill-formed argument ends the parent and leaves the slot empty | With a free slot and a fitting argument the snapshot changes and a `pid` is returned |
| Spawn checks the ring | Through a harness that admits the class of the example under [Spawn](#spawn) unchecked, `spawn` of the `u64` returns `ArgTooLarge` and the 16-byte ring is untouched | The same class with a 20-byte mailbox takes the argument |
| Argument first | The child's entry function sees the argument; three messages that the parent sends before the child runs are received after it, in order | A harness that removes the argument record before the child's first step: the entry function runs with a zero argument |
| Exactly s words | After the start step of a class whose argument has s slots, words 0 to s − 1 of the stack hold the argument and every other word is zero, for s from 0 to 10; a class whose entry frame has fewer than s slots is refused at admission | A harness start step that writes s + 1 words leaves a nonzero word at s |
| Zero stack | A process started in a slot whose previous process wrote every word of the stack reads zero in every slot it has not written; no instruction and no start step runs before the last clearing step, with a pause after every one; the clearing is ⌈S/16⌉ steps charged to the new process | A harness that makes the slot runnable after the first clearing step: the entry function reads a word of its predecessor |
| Admission for spawn | A spawned class whose heap space is below w of its argument type, whose mailbox cannot hold its largest argument, or whose argument type has no value within the limit is refused | One word more is admitted |
| Detachment | After the end and before any cleanup step: a kept `pid`, the service and a host `post` give `Closed`, `whereis` gives no `pid`, a firing of an old registration is ignored, and the mailbox is byte for byte as the end left it | A harness that advances the generation and leaves the slot live admits the post |
| Marks first | A process that ends inside a writer's callback inside a loan's: the loan is back with its driver and the writer's block with its pool, innermost first, before any cleanup step and before any step of another process, also when the app has no fuel left in the period | A harness that runs the cleanup first: the cleanup of requests meets a block that an open scope still holds |
| Count | A process that ends with a repeating timer pending at a count of 3 reports one discarded item; with two messages and one pending firing, three; a child that ends before its start step, one | A harness that cancels before it counts reports none |
| Monitors | Every monitor on the incarnation fires once, also one that is registered between the detachment and the cleanup | A monitor canceled before the end does not fire |
| An end is paid | A parent that spawns a worker that returns at once, for N rounds, beside another app that stays ready: the first app is charged N times the spawn, the clearing, the return and the cleanup cost of the class, the service accounts are charged nothing, the other app receives its share of every round, and with one worker slot every `spawn` before the cleanup is done returns `NoSlot`. This is the counting test for the cost of an end and of a start. | A harness that runs the cleanup and the clearing as service work: the app's charge is short by N times their cost |
| Clean slot | After a cleanup the ring is empty and no registration, request or mark remains; a `spawn` into the slot writes a constant number of words outside the ring | A harness cleanup that skips the registrations: the next process has one slot fewer |
| Restart rule | n = 5, W = 60,000: the waits are 937, 1,875, 3,750, 7,500 and 15,000 ms; a process that faults in its first step is restarted exactly five times, also when every first step comes 100 s late; the case with `fuel_per_10ms = 16`, a limit of 1 and a window of 10 ms escalates at its second end | A process that stays alive for more than W between its ends is restarted every time |
| One allowance | Returns and faults alternate and escalate at the same count. A process with `restart-app` escalates after n restarts of the app. | Two processes each below their limit do not escalate |
| States | Every row of the transition tables, with the state the health interface reports. A supervisor that faults under `restart-app` while a worker slot is empty: after the wait the supervisor is live and both worker slots are empty. A retired slot is still retired after a stop and a start of its app. A host stop during the app's wait leaves it stopped. | A spawned class with `on_fault = "restart"` is refused at admission, and so is a window of zero |

M8.10's reference ledger predicts every `Full`, `Closed`, `TooLarge`, `NoSlot` and `ArgTooLarge` of a trace, and the fuel of every cleanup and clearing, from the arithmetic of this note: record sizes, B − 4R, the limits, the empty slots, the cleanup cost and the words of a stack.

## What other gates own

| Subject | Fixed here | Owner of the rest |
|---|---|---|
| A reservation across a wait | It stays open while a receive waits, the receive debits w from it, and a wrapper built afterward is an ordinary allocation from it | G4: the reservation balance as the verifier checks it |
| The byte object that a decode creates | Header, count and bytes as design section 6 lays them out | G4: how an image names the shape of a byte string |
| The frame of an entry function | The start step writes exactly the s slot words of the argument, at words 0 to s − 1, with s from the validated schema. A mailbox value occupies no slot. The start step is charged to the new process as a delivery. | G3: the admission of a class (`entry_arguments_exceed_frame`, `entry_frame_exceeds_stack`) and what the other slots hold |
| The zero frame stack | A process clears its stack in its own turns before its start step and its first instruction, charged to its app | G2: the clearing turn as a kind of turn. G3 and G2: the idea of clearing only up to the highest word the previous process could have written. |
| The slots a receive writes | The span is the slots of the schema's type, with the origin and the count where the form returns them; the step tests the schema against the mailbox's | G3: `slot_out_of_frame` for an operand span |
| The width of a sendable type | At most ten slots | G3: the 12 words of a call |
| Marks at the end of a process | They are removed first, innermost outward, as the mandatory part of the teardown | G3, G7b: how removing a mark resolves its scope |
| The result "the process waits" of the interpreter | The receive step ends the turn with the process waiting | G2: the engine loop and the wake |
| Funding of the end of a process | The removal of marks is the mandatory teardown of design section 11. The cleanup is work of the app, done in the turns of the slot that is ending. | G2: the cleanup turn as a kind of turn, what happens at an exhausted allowance and in a stopped app, the two model cases, and the wording of section 11 |
| Firings | They are service work, and a timer that is served late fires in one transition | G2: the service classes and their budget |
| The clock | Arrival times and time alive are clock values of the last observation, 64 bits. A host `post` must observe before it sends. | G2: the clock contract and where a host call observes. G8b: the inbound queue of `enqueue`. |
| Sender identities | A number from 1 to 65,535 per sending app or host endpoint | G8a: the catalog's numbering |
| Admission checks of this note | Their arithmetic, on the figures the verifier derives | G8a: where they run, the start of an app whose slots are not all empty, and an app with a retired slot in a started class; `spec/budget` |
| Failures raised here | Engine faults of a process, and failures of the engine's own invariants ([Two kinds of failure](#two-kinds-of-failure)) | G8b: the classes of engine fault and recovery |
| The host's C endpoints | They use the engine's codec with a table for a C structure | G8b |
| The health policy | The age of the oldest live item and where its time is kept | G8b |
| Completion registrations and device subscriptions | A slot owns the link to its source; delivery detaches and cancellation stops | G7a, G7b: the request and the transfer in the three traces of [The end of a registration](#the-end-of-a-registration) |
| A `bytes` value read through a loan | The sizing walk reads it as any instruction would | G7b |

The G3 note leaves five things to this gate, and each has its answer above: the start step writes exactly the slot words of the argument, a number taken from the validated schema ([The start of a process](#the-start-of-a-process)); the destination of a receive is an operand span that admission derives from the schema ([Receive](#receive)); a sendable type has at most ten slots ([Bounds](#bounds)); the teardown of a process removes its marks first ([Marks](#marks)); and no instruction runs before the stack of its process is zero, with the clearing charged to the app that started the process and bounded by its share ([The start of a process](#the-start-of-a-process)).

## Answers to the external review

The review is `records:reviews/2026-12-16-gpt-6.3-astra-g6.md@69970dc`. Each finding is taken as a claim and checked against the design; the table says what the note states in answer, what is declined and why, and what goes to another gate.

| Finding | Verdict | Answer |
|---|---|---|
| C1. The decoder's eight-object array has no independent safety bound | Right | The array is a stack of the boxed constructors a walk is inside. The verifier derives the count of objects from the table, refuses a schema that records another (`schema_figure_differs`) or has more than eight (`schema_not_sendable`), and every push in `size`, `encode` and `decode` tests the index. The nine nested datatypes are a row of the bounds table, a verifier sample and the seeded failure of the stack test. [Bounds](#bounds), [The codec](#the-codec) |
| C2. Valid wire actions and in-range places do not establish a well-formed object | Right | The codec table holds no places. The codec fills slots in the order of the entries, so a constructor's entries write its payload from the first word to the last, and the verifier compares their slots with the shape's size and their kinds with its bitmap (`schema_shape_differs`). `Pair of bytes * bytes` with both views on words 0 to 2 cannot be written down; what can, a six-word shape under three slots of entries, is refused. The wire comparison is of trees, so the two layouts with the same row of actions differ (`schema_wire_differs`). The walk moves forward only and is bounded. The verifier checks a representation and holds no layout algorithm. [The schema](#the-schema), [Why a decoded object is well formed](#why-a-decoded-object-is-well-formed) |
| H1. Spawn preflight trusts a figure that may be wrong | Right | `spawn` tests the argument's record against the ring of the class in its own step. Admission uses the figures the verifier derives. The sizing walk makes every check of the value, so the encoding cannot fail, and the slot becomes live in one store after its ring and control fields are complete. The start step writes exactly the argument's slot words. [Spawn](#spawn) |
| H2. The result of `receiveFromBy` can exceed its reservation | Right | The reservation is w plus the size of whatever object the compiler builds from the step's result, read off the elaborated type. The table of forms has the row: a kept option of a record with the origin is an object of s + 4 words. The 12-word limit of a call applies to the receive forms. The examples go to `spec/layout` and to the A5 test. The owner's question carries the evidence. [The room a receive needs](#the-room-a-receive-needs) |
| H3. A restart loop that fails at once never escalates | Right | The window is measured in the time a process has been alive, so the wait, the cleanup and the time an app goes without fuel do not widen it. A process that fails in its first step is restarted exactly n times. A window of zero is refused at admission, and the wait is defined for every limit. The review's case is worked. [The restart rule](#the-restart-rule) |
| H4. App restart gives spawned and retired slots contradictory transitions | Right | The wait of an app that restarts is a state of the app. Backoff is a state of a started process that restarts alone. Free and stopped are one state, empty, and retirement is read from the generation, so no transition can lose it. The precedence of exhaustion, escalation, host stop and app restart is stated. [States](#states) |
| H5. Advancing a generation does not make teardown invisible | Right | A process ends in one transition that puts its slot in the state ending. Every path that resolves or runs a process tests that state. The cleanup proceeds in steps afterward, and the slot is empty, or in backoff, only when it is done. [Detachment](#detachment) |
| H6. The teardown order loses pending-event accounting | Right | The function that ends a registration reports a pending firing from the state it finds, and the cleanup adds the reports. Nothing changes a detached mailbox, so the count is of the state at the end. An argument record that was never decoded counts as one. [Cleanup](#cleanup) |
| H7. Releasing a completion registration and canceling a request have incompatible lifetimes | Right, and partly another gate's | A registration ends as delivered or as canceled. Delivery removes the link and leaves the request to be observed; cancellation cancels an outstanding request and discards the result of a completed one. The request and transfer side of the three cases is handed to G7b as cross-model traces. [The end of a registration](#the-end-of-a-registration) |
| H8. Mandatory teardown lets a cheap operation induce expensive engine work | Right | What stays mandatory is the removal of marks, each made by an instruction the process paid for. The search for monitors and the ending of registrations and requests are cleanup, done in the app's own turns and charged to it, with a stated cost per class, and a slot is usable again only when that is paid. The stack is cleared by the next process in its own turns before it runs a step. Both bound the rate by the app's fuel. `spawn` takes a slot from a list, with no search. The schedule with a spawn and return loop beside a ready app is a test here and a model case handed to G2, which also confirms the cleanup and clearing turns. [Who pays](#who-pays), [The start of a process](#the-start-of-a-process) |
| M1. The decoded bound is undefined for some permitted configurations | Right, declined in one part | A type is sendable under L only if its smallest encoding is at most L, and admission tests that against the limit granted. w is defined per choice of constructors, with a choice that cannot fit counting as nothing. Declined: the largest encoding that a type can attain within L is not computed. It would need the set of sizes each type can take. Admission asks instead for a mailbox that holds min(L, e) bytes, which is never too little: for `Stop \| Pair of bytes * u32` under a limit of 5 it asks for 20 bytes where 16 would do. [Bounds](#bounds), [State and invariants](#state-and-invariants) |
| M2. The conservative bound rejects types far below the limit | Right | w follows the choices of constructors and is above the need only by rounding. The review's type has w = 70 and is sendable. [Bounds](#bounds) |
| M3. Two-byte tags do not cover every constructor count | Right | A datatype with more than 65,536 constructors has a tag of four bytes. [Wire encoding](#wire-encoding) |
| M4. The codec work bound is false for rejected sends | Right | The bounds of sizing, encoding and decoding are stated apart. Sizing stops at the first sum above 256 whatever the app's limit is, and every value above 256 bytes is charged 10. [Work](#work) |
| M5. A periodic timer's missed ticks have no bounded transition | Right | A firing carries its ticks. A late timer fires once with all of them, the count saturates, and the deadline moves past the clock reading in one step. A period is at least one tick of the clock. [Registrations](#registrations) |
| M6. Sender starvation and protocol timeout starvation remain possible | Right | The progress statement is about records in the ring. That a sender may find the ring full for ever, and that `receiveBy` returns items past its deadline, are stated with what a protocol does about each. [Arrival order](#arrival-order), [The deadline](#the-deadline) |
| M7. The health timestamp can make a stalled process appear healthy | Right, and partly another gate's | A time is the whole 64-bit clock value, in the three framing words a message already has, so no age wraps. This note requires that a host `post` observes the clock before it sends. Design section 11 lists the observations, so where a host call observes is handed to G2, and the inbound queue to G8b. [Arrival time](#arrival-time) |
| M8. The proposed mailbox model cannot demonstrate several properties | Right | The model has a `reserve` step and the room as state, so `room_exceeded` has a variant that breaks it. A registration has an identity of its own and a slot changes kind. `firing_miscounted` includes the saturated value and `undrained` is kept. `selected_head_changed` is not a constraint. The idea `destructive_skip` is confirmed by reasoning and by the third review's exploration, not by a specification that does not exist. [Changes to spec/mailbox](#changes-to-specmailbox) |
| L1. The malformed-record test contradicts single-pass decoding | Right | A failed decode publishes nothing: the offset and the ring are as before, and nothing outside the room and the destination slots is written. The test says so. |
| L2. The admission and capacity vectors omit qualifications | Right | The vectors name their message type, and the capacity comparison uses the 32-byte ring. [A2](#a2--a-mailbox-filled-before-its-registration-is-made) |
| L3. Registration metadata does not fit the illustrative envelope | Right | The illustration of design section 16 gives a registration 96 bytes: 32 of state, which holds the time of its firing and a timer's deadline and period, and 64 of message. |
| L4. Some exact claims need narrower wording | Right | The health read looks at no more than R + 1 record headers. A record of rank r leaves in the (r + 1)-th step. A tie at one clock reading is decided by the order of the engine's steps. Waits are about twice the one before. 256 dead markers take two turns of full credit. |
| Security pass: untrusted images | Right | No figure of an image is trusted, and the table's branch structure is compared as a tree. |
| Security pass: wire bytes and views | Right | Failure is stated in terms of publication. A view is checked against its owner's bytes in the sizing walk, before anything is copied. |
| Security pass: a `pid` in a message | Right | The engine vouches for the sending app or endpoint. A `pid` in a message is the sender's statement. [Records](#records) |
| Security pass: resource exhaustion | Right | H8 above. The measurement of the message step covers the decode with many words, repeated oversized sends and the cleanup with the most monitors; see the tracker list. |
| Security pass: tokens | Right | A token is a number local to one incarnation. A cancel by a token that names no current registration of the caller changes nothing. [Tokens](#tokens) |
| Cut 1, 2. Keep the queue and the reservation by type | Kept | |
| Cut 3. Choose origin option A | The owner's | The question is put again with the review's evidence. |
| Cut 4. Remove per-slot app-restart backoff | Done | H4 above. |
| Cut 5. Reconsider the separate object-count limit | Partly the owner's | The count is the rule of the design, and the verifier establishes it. Its only consumer is the stack, which needs a bound on nesting. Replacing the rule is a matter of language scope and is the second question to the owner. An array cannot go altogether: leaving a boxed constructor of the sender's value needs the place of its parent, and the sender's objects cannot hold it. |
| Cut 6. Keep one-step decoding provisionally | Kept, with the claim corrected | A decode can do more work than any send. The step is measured for the largest message in bytes and in words. [Decoding is one step](#decoding-is-one-step) |
| Cut 7. Remove `selected_head_changed` | Done | M8 above. |
| Cut 8. A small executable model of restart and teardown | Done | [A specification of the lifecycle](#a-specification-of-the-lifecycle) |

## Questions for the owner

Two decisions here change the language surface.

**1. The receive that returns its origin.** The engine delivers the origin and the count with every message, in slots. The question is what the `PROCESS` signature offers.

| Option | Signature | Consequence |
|---|---|---|
| A | Add `receiveFrom`, `receiveFromIn` and `receiveFromBy`, which return `{message, origin, missed}` where the plain forms return the message, and a `serveFrom` whose handler is given the same record. Remove `origin` and `missed`. | No state "of the message received last". The rules that a timeout leaves it unchanged and that it is `Peer 0` before the first message go, and with them the hazard N19 describes, a library that receives on its caller's mailbox and changes what `origin` reports. Eight functions instead of six. A program that keeps the result of `receiveFromBy`, and does not match on it at once, allocates an object of s + 4 words for every message that has a slot: 5 words for `u32`, where a kept `receiveBy` allocates none, and 8 for the four-slot message of A5, where it allocates 5. A message used with these forms has at most nine slots, since the result of a function has twelve words. |
| B | Add the four forms and keep `origin` and `missed`. | Both ways exist. Three words of state per mailbox and the rules above stay. Ten functions. |
| C | Keep `origin` and `missed` only. | Nothing is added and nothing more is allocated. N19's hazard stays, documented. |

Recommendation: A. The external review prefers it as well, with the reservation computed from the result type, which this note does. The allocation is paid only by a program that stores the option; the usual `case` on the result builds nothing. The names follow `recvVecFrom` of the SML Basis sockets. Until this is answered the design keeps `origin` and `missed` as they are. The parked slice is small: the spelling of the forms, the two accessors and their three words of state. Everything else in M8.7 is independent of the answer.

**2. The limit on the objects of a message.** The design allows a message type at most eight objects. This note finds one consumer of that number, the codec's stack, and the stack needs only that boxed constructors nest at most eight deep.

| Option | Rule | Consequence |
|---|---|---|
| A | A type is sendable if boxed constructors nest at most eight deep, and w is at most 128 words | Every type that is sendable under the count stays so. A record with nine `bytes` fields, or with nine boxed fields side by side, becomes sendable. The codec's work bound becomes n + 64 entries, since 128 words hold at most 64 objects. |
| B | Keep "at most eight objects" | Nothing changes. The verifier derives the count; the rule refuses types for a reason the codec does not have. |
| C | No rule beside the 128 words | The stack has 64 entries, half a kilobyte of native stack in every walk. |

Recommendation: A. Until this is answered the design keeps eight objects. The parked slice is one figure and one comparison of the sendable check.

Ten decisions are not forks, but they change what a programmer or an integrator sees, and the owner may want to look at them first.

- A receive needs room for the largest message of its type, so `HeapLimit` and `RegionLimit` at a receive do not depend on the message that arrived ([The room a receive needs](#the-room-a-receive-needs)).
- A message's framing is 12 bytes, not 8, and records are padded to four bytes: a 512-byte mailbox with four registrations holds 24 summaries, not 33 ([Records](#records)).
- A class has at most 256 registrations, and registering with none free or with a message above the limit is a `Quota` fault ([Registrations](#registrations)).
- The waits between restarts are derived from `restart_limit` and `restart_window_ms`. The window is measured in the time a process has been alive, and each process of a class has the allowance. One history of clock times for a class, the rule the review examined, does not stop a process that fails at once every time (H3) ([Restart](#restart)).
- The cleanup of a process that has ended is paid from its app's fuel, in its app's turns, and so is the clearing of the stack of a process that starts. Design section 11 calls tearing a process down mandatory service work that does not wait for an app's fuel; under this note that is the removal of its marks, and the scheduling gate aligns the wording ([Who pays](#who-pays), [The start of a process](#the-start-of-a-process)).
- A sendable type has at most ten slots. A wider group of values is declared as a datatype ([Bounds](#bounds)).
- A sender's identity is at most 65,535 ([Records](#records)).
- Admission refuses a class whose mailbox type or argument type has no value within the app's message limit, and a restart window of zero ([Bounds](#bounds), [The restart rule](#the-restart-rule)).
- A repeating timer with a period of zero has a period of one tick ([Registrations](#registrations)).
- A value of type `'m mailbox` occupies no slot, and no instruction names a mailbox ([Receive](#receive)).

## Tracker items

Found while writing this note and not settled by it. Tracker files are outside this change, so none is filed or edited here; updates to items that exist are listed with them.

1. **`g6_messaging`.** Its question becomes the two under [Questions for the owner](#questions-for-the-owner), with the ten decisions. Verdicts: `destructive_skip` confirmed, with the evidence under [Ideas](#ideas); `private_decode` stays untested and waits for `message_step_fits`. The body names the review of the note and what the gate also settles: what the verifier establishes of a schema, the end of a process, and the clock of the restart window.
2. **`mailbox_spec_lags_g6`** (`spec`, high). The rewrite of [Changes to spec/mailbox](#changes-to-specmailbox): 18 constraints, each with a broken variant, and 17 scripted cases; no `selected_head_changed`; a `reserve` step; a registration with its own identity and kind; ticks. `spec/layout` gains the five figures, the slots of `pid` and `service`, and the two options.
3. **A specification of the lifecycle** (new; `spec`, high; needs `g6_messaging`). `spec/lifecycle` as under [A specification of the lifecycle](#a-specification-of-the-lifecycle), before M8.9.
4. **`budget_spec_lags_g6`** (`spec`, medium). Beside what it lists: the smallest encoding against the limit; the mailbox against min(L, e); a restart window of at least one; the restart history for each process; the cleanup cost and the clearing cost of each class in the ledger and the planning report; a registration of 96 bytes in the illustration; sender identities up to 65,535. Closes the second and third configurations of `budget_accepts_inconsistent_limits`.
5. **`design_text_after_g6`** (`design`, medium). Beside what it lists: section 11's cost rows for a cleanup step, a clearing step and the start step, its table and sentences in which the whole teardown of a process is mandatory service work, its engine loop, which gives an ended process no further turn, and its table of observations, which has no host call; section 10's list of what the verifier checks, which gains the schema rules; section 18's table, which gains the lifecycle specification; section 4's fault table, which has no row for an engine fault; Appendix B, where the restart intensity of an Erlang/OTP supervisor is measured in time alive; plan M8.9, which gains the cleanup and the lifecycle specification.
6. **`codec_object_limit`** (`simplify`, low). The idea `object_limit_from_codec_only` is confirmed. The item waits for the owner's answer to question 2.
7. **`capability_not_sendable_in_messaging`** (`design`, high). Closed by the sentence in design section 12, "Sendable types".
8. **`stop_interval_fits_target`, idea `message_step_fits`.** The measurement covers a `send` of 256 bytes; a delivery of 256 bytes into 66 words; a delivery of 31 one-byte tags into 125 words; a walk through eight nested constructors; the sizing of a value far above the limit, repeated; and a cleanup with the most monitors. If the decode with many words fails the target, the remedies in order are a term for w in the charge of a delivery, lower limits, and `private_decode`. Verdict untested.
9. **`g2_engine_ports_scheduling`.** From this note: the cleanup turn and the clearing turn, charged to the app, as the metered half of its idea `detach_then_meter`, with only the removal of marks left mandatory; the behavior at an exhausted allowance and in a stopped app; the two model cases; a host `post` observes before it sends; a timer served late fires in one transition; the frame stack is cleared at the start, as the G3 note recommends, and `zero_to_high_water` stays an idea.
10. **`g7b_asynchronous_ownership`.** The three traces of [The end of a registration](#the-end-of-a-registration); the marks of an ended process are removed before its cleanup, as mandatory work.
11. **`g8a_admission_activation`.** The catalog numbers sender identities from 1 to at most 65,535; admission runs the checks of this note on the verifier's figures; the loader need not clear a frame stack; an app starts only when every slot is empty; an app with a retired slot in a started class stays stopped.
12. **`g8b_firmware_integration`.** The two kinds of failure and which fault a process ends with; C endpoints that use the engine's codec; `enqueue` stamps a message when the engine sends it. The line on an age that wraps at 2³² ms goes: a time is the whole clock value. The idea `lateness_without_receive` stays untested; what it would still remove is the time in every record and slot and the search at a health read.
13. **`g4_memory_abi_allocation`.** A reservation stays open across a receive's wait, the verifier debits w at a receive, and wrappers are allocations from the same reservation; how an image names the shape of a byte string.
14. **`g3_memory_abi_calls`.** What its note leaves to this gate is answered: the start step writes exactly s words; a receive's span comes from the schema and the step tests the schema; a sendable type has at most ten slots; marks go first; the stack is cleared at the start in the process's own turns. A mailbox value occupies no slot, so the argument words of a class are those of its argument.
15. **Idea: search for monitors only when a process is watched** (new; `performance`, low). Claim: a bit in the process slot, set by the first `monitor` on the incarnation, lets the cleanup skip the search of the app's registration slots for a process that nobody watches; the cleanup cost of a class with the most registrations, measured with and without, settles it. Verdict untested.
16. **Sendability of an abstract type is not stated.** Section 6 says an abstract type is represented as its implementation is; section 12 does not say whether `Time.instant` can be a field of a message or how the canonical form names it. Recorded in `design_text_after_g6`. Low; needs a decision before the Basis uses one in a message.
