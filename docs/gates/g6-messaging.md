# G6 · Messaging

This note settles gate G6 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M8. It fixes the wire encoding of messages and the canonical schema, the mailbox as a queue of records, what a receive needs and why it cannot write outside it, registrations and their tokens, spawn and restart, so that M8 can be built and `spec/mailbox` rewritten from [design](../design.md) section 12 alone. The rules are stated in the design; this note explains them, gives the reasons and the alternatives that were rejected, works the review cases, and lists what `spec/mailbox` and the M8 tests take from them.

A wrong receive reservation is a memory-safety defect. The note is organized around removing the ways in which one can be wrong, not around checking for each.

## Questions

Design section 20 and the tracker item `g6_messaging` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository: round 2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88` and round 3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`.

| Question | Source | Answered in |
|---|---|---|
| Wire encoding and canonical schema | N17 and P9 (round 2); X28 and the numerical audit of section 6.3 (round 3) | [Wire encoding](#wire-encoding), [Canonical schema](#canonical-schema) |
| Decoded bounds, and a bound on the work of encoding and decoding | N17 | [Bounds](#bounds), [The codec](#the-codec) |
| Capacity for markers per configured slot | A2 (round 3, section 2a) | [The mailbox](#the-mailbox) |
| Removal of dead markers and its cost | A1, A4 | [Receive](#receive) |
| The marker-present state; the lifetime of a registration | A3; N18; F05 | [Registrations](#registrations) |
| The reservation for the complete result of each receive form | N16; A5 | [The room a receive needs](#the-room-a-receive-needs) |
| How a decoded object above twelve words is built | B1 (round 3, section 2b), from N07 and X03 | [Decoding is one step](#decoding-is-one-step) |
| Where arrival time is kept for the health interface | F2 (round 3, section 2f) | [Arrival time](#arrival-time) |
| Width and exhaustion of token generations | N19; round 3 section 6.3, "Fuel, time and identity" | [Tokens](#tokens) |
| A receive that returns its origin | N19 | [Origin](#origin) |
| The deadline of `receiveBy` | N23 | [The deadline](#the-deadline) |
| Spawn preflight | N17, P6; the last line of B1 | [Spawn](#spawn) |
| The restart state machine | N22 | [Restart](#restart) |
| `spec/mailbox` | F05 | [Changes to spec/mailbox](#changes-to-specmailbox) |

The third review gives four cases for the gate, and two more of its findings are cases in the same sense. Each is worked under [Review cases](#review-cases).

| Case | What the review shows | Outcome under this note |
|---|---|---|
| A1 | A canceled marker is skipped without being removed, a small message is selected and reserved for, and the marker's slot, registered again with a larger message, fires during the collection. The larger message is taken into the smaller reservation. | No reservation depends on an item, and no item is selected before the step that takes it. The larger message is received into room that holds any message of the type. |
| A2 | A 16-byte mailbox with one registration is filled by a peer before the registration is made, and the firing has nowhere to put its marker. | Space for one marker per configured slot is never available to messages. This particular configuration is refused at admission, because it cannot hold one message beside its marker. |
| A4 | Hundreds of dead markers ahead of one message are skipped inside one receive that is charged for the message alone. | A dead marker is removed in a step of its own that costs 1 fuel. There is at most one per registration slot. |
| A5 | `receiveBy` of a four-slot message returns a boxed `option` of 20 bytes, and a reservation computed from the message is zero. | The receive step produces the message in slots. The `option` is built by ordinary code from an ordinary reservation of five words, and only when the program keeps it. |
| B1 | A message that carries 64 bytes decodes to an object of 18 words, which section 6 builds in two steps and section 12 in one. | The receive step is the one step that creates more than 12 words. Its bound is the message limit. |
| F2 | The record at the head of the ring is 200 ms old while a message behind it has waited 1,099 ms. | The age reported is that of the oldest live item, found among the pending registrations and the first message in the ring. |

## What exists

No messaging code exists.

`spec/mailbox` models the sequence numbers of draft 0.4: a ring of two messages, two registrations that exist from the start, a counter that wraps, and a `receive` that picks the lowest number. Its README lists seven open points; each is closed by a decision here, as listed under [Changes to spec/mailbox](#changes-to-specmailbox).

`spec/budget` already subtracts four bytes of ring for every configured registration (`budget.dl`, the `route_ledger` rule) and counts 8 bytes of framing per message. It compares schemas by name, digest and largest encoded size. It has no check of a mailbox against its own message type, which is why the third review could give a process four registrations and a 12-byte mailbox.

`spec/layout` derives the representation of every datatype. Its case `summary_record` puts the fields of the walkthrough's summary in label order: `flags`, `peak`, `t`. It has no case for the option of a four-slot datatype.

## The construction

Four statements carry the design. Every answer below follows from them.

1. **The ring is a queue of whole records, and only its head is ever read or removed.** A record is a message or a marker. Peers and firings append at the tail. The owner's receive step looks at the head and does one thing to it: decodes it, or removes it because it is dead. Nothing is skipped, searched for or compacted. A slot has at most one marker in the ring, and the ring keeps four bytes for every configured slot out of the reach of messages, so a marker always has a place.

2. **A receive needs room for the largest message of its type, and that amount is fixed when the program is compiled.** It does not depend on the item that arrives. For the heap the compiler reserves it before the receive instruction. The step checks the room itself, in the heap or in a region, and decodes inside it.

3. **Only the engine writes and reads mailbox bytes, with one codec that walks the schema of the mailbox's type.** A record in a mailbox therefore conforms to that mailbox's schema, whatever the code of the sender does, and decoding it creates no more than the schema's bound.

4. **A step decides, then acts.** `send` finds the encoded size, the destination, the limit and the space before it writes a byte. `spawn` finds the size of the argument and a free slot before it touches the slot. A step that refuses has changed nothing, so nothing is rolled back.

What disappears under this construction:

- A reservation computed from an item, and with it the requirement that the item selected stays selected through a collection. That requirement is what N16 broke with sequence numbers and A1 broke with markers.
- A size check of the item against the reservation as a rule of its own. It is the bound that the decoder keeps for every object it creates.
- A reservation rule per receive form, and a result wrapper inside the receive (A5). There is one rule, and wrappers are ordinary allocations.
- A pass over the head item to measure it before decoding it.
- A decoder that can be paused in the middle of a message, with its cursor and its half-built objects (the second choice of B1).
- Skipping. The only thing done to a dead marker is to remove it, at the head.
- Taking marker space at registration and giving it back at cancellation (A2).
- A list, in every process, of the monitors that watch it.
- A rollback path for `spawn`, a way for a restart to fail, and a third copy routine for spawn arguments.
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
| Datatype with more constructors | The number in two bytes, little-endian, then the payload |
| `bytes` | One byte holding the length n, from 0 to 255, then the n bytes |
| `pid` | 8 bytes: the process slot and its generation, each as a `u32` |
| `service` | 4 bytes: the number of the service in its app, as a `u32` |

Signed integers are two's complement. `int` is `i32`, `word` is `u32`, `byte` is `u8`. `bool` is the datatype `false | true`, so it is one byte, 0 or 1. An enum is a datatype whose constructors have no payload, so it is its tag. There is no padding and no alignment.

The summary of the walkthrough, `Summary of {flags : u8, t : i16, peak : u32}`, has one constructor and so no tag. Its fields are sent in label order: `flags` in 1 byte, `peak` in 4, `t` in 2. That is the seven bytes of design section 19, and the third review asked for exactly this to be made normative.

### Decisions and reasons

**Little-endian, packed, widths as declared.** The image format is little-endian for the same reason (design section 10): the target is. Packing by declared width makes the encoded size a property that the programmer controls with types. *Rejected:* sending the slots of the representation, four bytes for every scalar. It would make decoding a copy, but the summary would be 12 bytes, the wire form would change whenever the layout algorithm did, and two images could only exchange messages if they were built with the same layout.

**Record fields in label order.** One record type has one layout in memory (section 6) and one order on the wire, and it is the same order. *Rejected:* the order in which the fields are written in the source. `{a, b}` and `{b, a}` are the same type in SML, and they would have two encodings.

**The tag is as wide as the datatype needs.** One byte up to 256 constructors and two above. *Rejected:* refusing to send a datatype with more than 256 constructors. A new refusal is a change of language scope, and the wider tag costs one field in a table.

**The length of `bytes` is one byte.** No message is longer than 256 bytes, so no byte field in a message is longer than 255. A longer value is found by the sizing walk of `send` before anything is encoded, and the send returns `TooLarge`. If the message limit of the design is ever raised above 256, this row changes with it; images are rebuilt, because nothing is compatible before release.

**One encoding per value.** A decoder that meets a tag at or above the constructor count, a length that runs past the record, or bytes left over treats the record as malformed. It never produces a value from it. Under statement 3 this cannot happen to a record that the engine wrote, so it is an engine fault and not a result.

## Canonical schema

The schema of a message type has two parts, and they have different readers.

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

**The codec table** is what the engine's codec reads, and only the image that carries it uses it. For each part of the wire form, in wire order, it gives the action (read or write an integer of a width, a tag with its constructor count, a byte field) and the place of the value in this image's representation: a slot of the message's slots or a word of one of its objects; for a datatype, whether it is flat, a scalar, a nullable reference or boxed; for a boxed constructor, its shape, or its singleton in the image when it has no payload; for a flat datatype, its width, so that the slots a constructor does not use are written as zero or null. The compiler derives the places from `spec/layout`. The engine does not know the layout algorithm and has no second copy of it.

Beside the two parts the schema records the figures of the next section.

### Decisions and reasons

**Equality of content, not of a digest.** The design asks for it ("not just a hash of a shape"), and a byte comparison at admission is cheaper to get right than a digest and cannot collide.

**Names are part of the form.** Renaming a constructor or a field, or reordering constructors, breaks a binding. Two apps that agree on a shape by accident do not agree on a protocol.

**The canonical form and the codec table are separate.** *Rejected:* one table of nodes that carries both names and places, compared field by field at binding. The codec would step over names and over wrapper nodes that have no wire form on every message, and binding would need a comparison routine that knows which fields to ignore. With two parts the comparison is one call, and the codec table holds only actions.

**The wire actions of a codec table are checked against the canonical form.** The verifier derives the sequence of wire actions from the canonical form and refuses a schema whose codec table has a different sequence. This is what makes statement 3 hold for an image that the compiler did not produce: a table can place values wrongly inside its own process, but it cannot put on the wire anything other than the form it is bound by. The verifier also checks every place against the message's slot width and against the shape table. Each of these rules lands with the schema section in M8.5 and has a forbidden sample.

## Bounds

A message type is used under a limit L: the `max_message_bytes` of the app whose mailbox takes it, at most 256. For each mailbox type, and for the argument type of each spawned class, the compiler computes four figures and writes them in the schema.

| Figure | Definition |
|---|---|
| Smallest encoding, m | The fewest bytes any value of the type encodes to. Every `bytes` field is empty and contributes its length byte. |
| Largest encoding | The most bytes a value encodes to when the type has no `bytes` field. A type with a `bytes` field has no largest encoding of its own, and its messages are limited by L. |
| Objects | The most objects that decoding one value creates: one for each `bytes` field and one for each boxed constructor with a payload, along the worst choice of constructors |
| Words, w | A bound on the words those objects occupy, headers included (below) |

**The bound w.** Let F be the most words that the headers, the count words of byte objects and the payloads of boxed constructors occupy in any one value, and k the most `bytes` fields in any one value. Then

    w = F                                   when k = 0
    w = F + floor((L - m + 3 * k) / 4)      when k > 0

A byte object is a header, a count word and its bytes rounded up to words (section 6). In a message of at most L bytes the byte fields together hold at most L − m bytes, and k fields round up by at most 3 bytes each, which is the second term. The bound is never below what a value needs. It can be a few words above, because m, F and k are each taken over all values and need not belong to the same one.

| Message type | L | Slots | Objects | w |
|---|---:|---:|---:|---:|
| `FrameReady \| Stop` | any | 1 | 0 | 0 |
| `Summary of {flags : u8, t : i16, peak : u32}` | any | 3 | 0 | 0 |
| `Empty \| Stats of u32 * u32 * u32` | any | 4 | 0 | 0 |
| `Data of bytes \| Stop` | 64 | 4 | 1 | 2 + ⌊66/4⌋ = 18 |
| `Data of bytes \| Stop` | 256 | 4 | 1 | 2 + ⌊258/4⌋ = 66 |
| `Empty \| Pair of bytes * u32` | 64 | 1 | 2 | 7 + ⌊66/4⌋ = 23; the largest value needs 22 |

**A type is sendable only if it has at most eight objects and w is at most 128 words, which is 512 bytes.** These are the two limits of design section 12. The second is the room a receive must find. The first bounds the objects that the codec has open at once, so the codec needs no recursion and no stack that grows with the type.

**A wrong figure fails safely.** The figures are used where they are checked: the decoder counts the words it creates against w and stops at the bound. A figure that is too low in some image makes a receive in that image an engine fault. A figure that is too high reserves more than is needed. Neither makes a write outside the room. The same holds when host policy grants an app a lower limit than its image was compiled for: the figures were computed for the higher one and are generous.

## The codec

The engine encodes and decodes. No code of an app writes or reads the bytes of a mailbox.

```text
encode(table, value in slots and objects) -> bytes     // used by send, spawn and registration
size(table, value) -> n                                // the walk of encode that writes nothing
decode(table, bytes, room) -> value in slots and objects    // used by the receive step and the start step
```

All three are one loop over the codec table. The loop keeps the positions of the at most eight objects it has open in a fixed array. It does one action for each part of the wire form, and each action consumes at least one encoded byte, except opening an object, which happens at most eight times. So a walk does at most L + 8 actions and moves at most L bytes. That is the bound on the work of a message that N17 asked for, and it does not depend on how deeply the type is nested: wrappers, `unit` and one-constructor datatypes have no wire form and so no action.

`size` reads constructor tags and the lengths of byte fields and adds the fixed widths. It reads no payload byte. It stops as soon as the sum passes 256, so its work is bounded for a value of any size.

**What the codec checks.** When it encodes, every reference it follows is checked as an instruction's would be (it lies in the process's own block or in the image, and the object has the shape that the table names), and a tag read from a slot is below the constructor count. A value that fails is not well typed, which a compiled program cannot produce; the sender ends with an engine fault and nothing is published. When it decodes, a tag is below the count, a length stays inside the record, the record is used up exactly, every slot written is one of the message's slots, and the words created stay within w.

### Decisions and reasons

**One codec in the engine, driven by tables.** *Rejected:* encoders and decoders generated as bytecode for each type. A generated encoder cannot write into another process's ring over several steps, so it would encode into scratch memory of the sender and a second step would copy the result: two copies and a memory need in the sender, where the design promises one copy and no allocation. A generated decoder would parse whatever a peer's generated encoder wrote, so a compiler defect in one app could fault a process of another. The firmware's C endpoints (design section 14) need an encoder that is not bytecode in any case. With one codec the plan's "generated encoders and decoders" (M8.5) are generated tables.

**The table gives places; the engine does not derive them.** *Rejected:* a codec that reads only the canonical form and computes where values lie. The layout algorithm of section 6 would then exist in OCaml and in C, kept in step by hand.

## The mailbox

### Records

The ring is `mailbox_bytes` long, a multiple of four. A record is a whole number of words. Words are little-endian.

| Record | Words | Content |
|---|---:|---|
| Message | 3 + ⌈n/4⌉ | Word 0: the kind and the encoded length n. Word 1: the sender's identity. Word 2: the arrival time. Then the n encoded bytes, with zero bytes up to the next word. |
| Marker | 1 | The kind and the number of a registration slot |
| Argument | 3 + ⌈n/4⌉ | As a message. It is the argument of `spawn` and only ever the first record of a new process ([Spawn](#spawn)). |

A message of n bytes occupies 12 + 4⌈n/4⌉ bytes. The seven-byte summary occupies 20, a 64-byte message 76, a 256-byte message 268. A record may wrap around the end of the ring at any word boundary; a word never does, because the ring is a whole number of words. The header word keeps the kind in its low two bits, with zero meaning no record, and the length or slot number in its high 16 bits. The layout inside the header word is the implementation's, since no other component reads the ring except through the engine's accessors.

**The sender's identity** is one word, never zero. It is the identity that the firmware catalog gives the sending app or host endpoint, and a message from a process of the receiver's own app carries that app's. A receiver that needs to know which process of its app sent a message has it send its `pid`. The numbering belongs to the admission gate (G8a).

### State and invariants

Beside the ring and the registration slots, a mailbox holds four numbers: `head`, the offset of the first record; `used`, the bytes of all records; `message_bytes`, the bytes of message and argument records; and `messages`, their count. R is the number of registration slots the class configures and B is `mailbox_bytes`.

| Invariant | Holds because |
|---|---|
| `message_bytes` ≤ B − 4R | `send` and `spawn` are the only steps that add to it, and they test it |
| `used` = `message_bytes` + 4 × (slots whose state has a marker in the ring) ≤ B | A firing appends a marker only when the slot's state has none, and there are R slots |
| The `used` bytes from `head` are a sequence of whole records, and every marker names a slot whose state has a marker, one marker per such slot | Records are appended whole and removed whole, at the two ends |
| Every message record has the schema of this mailbox and an encoded length of at most L | `send` is the only step that writes one, and it checks both |
| A process that waits in a receive has `used` = 0 | The receive step waits only when it finds no record, and it removes every record it finds |

Admission adds two checks that make the first invariant useful. B − 4R is at least the size of the largest record that the mailbox's type can produce within L, so a message that is not `TooLarge` always fits an empty mailbox. And `registrations` is at most 256, so a slot number fits the token ([Tokens](#tokens)).

### Operations and their cost

Costs are counted against the least that the operation could do. Fuel is from the message row of cost profile 1 (design section 11) unless a figure is given; the rows this note adds to the profile are listed under [Tracker items](#tracker-items).

| Operation | Passes, copies and allocations | Least needed, and the difference |
|---|---|---|
| `send`, any outcome | One sizing walk that reads tags and byte lengths and no payload. Fuel 2 + ⌈n/32⌉ for an encoded size n, counted up to 256, whatever the outcome. | The sizing walk is what lets `TooLarge` and `Full` be found with nothing written and the charge be exact before the step acts. |
| `send`, success | One encoding walk. Every payload byte is read once and written once, into the receiver's ring. No allocation, no intermediate buffer. Three header words. | One copy. Isolation requires it, and this is where it happens. |
| Receive step, delivery | One decoding walk. Every payload byte is read once and every word of the result written once. Allocations: the message's objects, none for a type with w = 0. No measuring pass and no separate validation pass. | One copy. |
| Receive step, dead marker | One record removed and one slot state changed. Fuel 1. | Nothing, if dead markers did not exist. One is left by each cancellation of a pending registration, so the owner pays for what it canceled. |
| Receive step, empty ring | The process waits, or `receiveBy` takes its timeout branch. Fuel 1. | — |
| Register | One sizing walk and one encoding walk into the slot. One copy, no allocation. | One copy: the slot must own the bytes, because the value may be local. |
| Firing | A state change, a count, a time; a marker of four bytes when the slot has none in the ring. Service work. | The same. |
| Cancel | A state change and the removal of the link to the source. | The same. |
| Delivery of a registration | As a delivery, decoding from the slot. A repeating registration keeps its bytes. | One copy. |
| `spawn` | As a `send` of the argument into the new process's ring, and the slot's control fields. | One copy. |
| Start step of a spawned process | As a delivery of the argument record. | None: this is a second copy of the argument. A direct copy from parent to child would be a third routine beside encode and decode, used by `spawn` alone. |
| End of a process | Its registrations canceled (at most R), the monitors on it found among the app's registration slots, `messages` and the pending slots counted as discarded. The ring's contents are not walked. | The monitor search could be avoided by a list of watchers in each process; see [Registrations](#registrations). |
| Health read | For each process, a look at its R slots and at no more than R markers at the head of its ring. | The same order. |

### Send

`send` is one step.

1. Find the encoded size n with `size`. Charge 2 + ⌈min(n, 256)/32⌉.
2. Resolve the destination. A `pid` whose generation is not that of its slot, a slot that holds no live process, a service with no current incarnation and a revoked route give `Closed`.
3. If n is above the limit of the sender's app or of the destination's app, `TooLarge`.
4. If `message_bytes` + 12 + 4⌈n/4⌉ is above B − 4R, `Full`.
5. Encode into the ring at the tail, write the three header words, add to `used`, `message_bytes` and `messages`. If the receiver waits, make it ready.

A send whose schema is not the schema of the destination's mailbox is an engine fault of the sender, found in step 2. A typed program cannot produce it.

**The charge does not depend on the outcome.** A failed send costs what the same send would cost if it succeeded, so a process cannot probe a full mailbox for less than it pays to fill it, and the cost profile has one row. *Rejected:* a cheaper `Closed`. It would need the destination before the size, and two rows.

**The order of the refusals is fixed**: `Closed`, then `TooLarge`, then `Full`. `TooLarge` needs a destination to have a limit, and it is reported before `Full` because retrying it is useless.

**Records are whole words.** *Rejected:* byte-exact records. The three header words could then straddle the end of the ring at any byte, and every read of a header would be a split read. Whole words cost at most three bytes of padding per message.

### Arrival order

A record's **rank** is the number of records ahead of it. An append gives the new record the highest rank and changes no other. A firing into a slot whose marker is already in the ring adds no record. Each receive step of the owner that finds a record removes the head and lowers every rank by one. So an item is delivered after exactly as many such steps as there were records ahead of it when it arrived, dead markers included. No arrival can delay it, and no item is starved while its owner keeps receiving.

Two messages are always delivered in the order they were sent. A registration that fires into a slot with no marker in the ring is delivered after everything that was in the ring. The one departure is the registration that fires into a slot whose earlier, canceled marker is still in the ring: it is delivered at that marker's place, ahead of records that arrived before it fired. It can pass a given record only if its slot's marker was ahead of that record, so each of the R slots passes a record at most once.

## Registrations

A registration slot is in one of five states. They say three things: whether the slot holds a registration, whether that registration has a firing that is not yet delivered, and whether a marker of the slot is in the ring. The sixth combination, a pending registration with no marker, has no state.

| State | A firing of its registration | Cancel | Its marker reaches the head |
|---|---|---|---|
| Free | — | — | — |
| Free, marker in the ring | — | — | The marker is removed. Free. |
| Idle | Pending, count 1. A marker is appended. | Free | — |
| Idle, marker in the ring | Pending, count 1. The marker in the ring serves. | Free, marker in the ring | The marker is removed. Idle. |
| Pending | Repeating: the count increases, saturating at 65,535. Fires once: ignored. | Free, marker in the ring. The firing is discarded. | The message is delivered with the count, and the marker is removed. Idle if repeating, free if it fires once. |

Registering takes the lowest-numbered slot in either free state and makes it idle, keeping its marker if it has one. With no free slot the operation is a `Quota` fault (design section 4). The message is encoded into the slot, which holds L bytes; a message above L is a `Quota` fault as well. A firing names a token, and a firing whose token is not that of the slot's current registration changes nothing.

A marker is **dead** when its slot is in one of the two states "marker in the ring" that are not pending. A dead marker of an idle slot becomes live again if the slot fires before the marker reaches the head.

The slot also holds the registration's generation, its count, the time of the firing that made it pending, its source (a timer's deadline and period, a device, a request slot, or a watched `pid`) and the encoded message with its length.

### Tokens

A token is 32 bits: the slot number in the low 8 and the slot's generation in the other 24. The generation advances by one each time a registration in the slot ends, by cancellation or by the delivery of one that fires once. It starts at zero in every new incarnation.

**The generation wraps after 2²⁴ registrations in one slot**, which is 4.7 hours at a thousand a second. Wrapping is safe for the engine because of one rule: nothing in the engine holds a token after the registration it names has ended. The slot owns the link to its source. Ending the registration goes through one function that removes the link (takes the timer out of the timer structure, clears the subscription in the driver adapter, cancels the request) and then advances the generation. So when a generation comes round again, the only copy of the old token is one that the process itself kept. Using it is that process's own error, and it can act on a later registration of the same process and on nothing else. This is the rule section 13 states for request handles. Across incarnations no token is accepted, because a source's reference names the process generation as well, and that is checked first (section 13).

The generation check on a firing stays, although under this rule no stale firing should arrive. It is one comparison, and it makes a source that fails to remove its link harmless except once in 2²⁴.

*Rejected:* retiring a slot when its generation is used up, as a process slot is retired. A process that sets one timer per request would lose its slots after some hours and fault with `Quota`. *Rejected:* skipping the values that something still names, as a request generation does. It needs a list of who can hold a token, and the rule above makes that list empty. *Rejected:* a split of 16 and 16 bits. It allows 65,536 slots, which no process needs, and wraps in about a minute at the same rate. *Rejected:* a token of 64 bits. It changes the `origin` datatype and every registration function for a hazard that is confined to the process that causes it.

### Decisions and reasons

**Five states in one enumeration.** A3 asks for a registration state and an independent marker bit. Two fields have six combinations, one of them illegal. One enumeration of five cannot hold the illegal one, and the table above is an exhaustive switch.

**A canceled marker stays until it reaches the head, and its slot can be used again at once.** *Rejected:* removing the marker from the middle of the ring at cancellation. It moves up to `mailbox_bytes` of records. *Rejected:* keeping the slot out of use until its marker has gone. A process that cancels pending timers without receiving in between would run out of slots, and the common pattern of a request with a timeout cancels a pending registration every time the two race.

**A process keeps no list of its watchers.** `monitor` stores the watched `pid` in its own slot. When a process ends, the engine looks through the registration slots of its app for monitors of that incarnation and fires them. That search is bounded by the app's configured registrations and runs once per process end, as mandatory service work. *Rejected:* a list in the watched process. It needs a bound of its own, and cancellation and the end of the watcher would both have to edit another process's state. N18 asks whether canceling a monitor removes its entry there; with no list there is no entry.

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

The start step of a spawned process is the first row applied to the argument record ([Spawn](#spawn)).

### The room a receive needs

**A receive needs room for w words, the bound of its mailbox's type** ([Bounds](#bounds)). It needs the same room whatever is in the mailbox.

| Form | Where the room is | If it is missing |
|---|---|---|
| `receive`, `receiveBy` | In the heap. The compiler emits `RESERVE w` before the receive instruction, or more when it adds a wrapper (below). No `RESERVE` when w = 0. | The reservation collects, and faults with `HeapLimit` if the live data plus w does not fit. |
| `receiveIn` | In the named region, between its bump offset and its ceiling | `RegionLimit` |
| The start step | In the empty heap of the new process | Cannot be: admission checks that a heap space of the class holds w for its argument type |

The reservation is made before the wait and stays open across it. Nothing writes to the memory of a waiting process, so the room is still there when a message arrives. A collection, if the process needs one, runs before it waits and not after an event has arrived for it.

**Proof sketch: no receive writes outside its room.**

1. Before it writes, the step checks that w words are free at the frontier of the destination: the free offset plus 4w does not pass the end of the active heap space, or the bump offset plus 4w does not pass the region's ceiling.
2. The decoder places the objects it creates one after another from that frontier and checks, before each, that the words used plus the object's size do not exceed w.
3. So every word the decoder writes lies in the w free words, for any bytes in the record and any tables in the image.
4. The slots it writes are the destination slots that the instruction names, which the verifier has checked against the frame like any operand span.

That much is memory safety, and it rests on two comparisons in the step and on nothing else: not on which item is at the head, not on the order of arrivals, not on the reservation having been emitted correctly. A step whose check 1 fails for the heap is an engine fault.

5. Every item the step can meet was written by the engine with the schema of this mailbox, and encodes to at most L bytes ([State and invariants](#state-and-invariants); a registration's message is encoded with the same schema and limit).
6. Decoding a value of the type that encodes to at most L bytes creates at most w words ([Bounds](#bounds)).
7. So check 2 never fails for a record that the engine wrote. The step always completes.

**The complete result of each form.** The receive step produces the message, its origin and its count, all in slots. It never builds a wrapper.

| Form | Code around the step | Objects beyond the message's own |
|---|---|---|
| `receive` | `RESERVE w`; receive | None |
| `receiveIn` | Receive into the region | None |
| `receiveBy` | `RESERVE w`; receive with a deadline and a timeout branch | None when the program matches on the result. One `SOME` object when it keeps the option and the option is boxed; the compiler adds its size to the same `RESERVE` and allocates it after the step. |
| `serve` | A loop: open a region, receive into it, call the handler, leave the region | None |
| A form that returns the origin | As above; the origin and the count are already in slots | None for a tuple or record, which is not an object |

A wrapper is an ordinary allocation under the ordinary rule: it is covered by a reservation that is open, and the verifier checks that. A reservation does not end at the receive.

### Decisions and reasons

**Room for the largest message, not for the head.** *Rejected:* computing the need from the item at the head. It needs a pass over the item to measure it, a place to keep the result, an argument that the item stays at the head through a collection, and a check in case the argument is wrong. The reviews broke that argument twice (N16, A1). It also makes `HeapLimit` depend on which message a peer chose to send: a process with 100 bytes free runs for months on small messages and faults on the first large one. Under the rule here a process either has room for any message of its type at every receive or faults at its next receive, whatever arrives. The planning report already states the largest message each mailbox can decode (design section 16), and `max_message_bytes` is the manifest key that lowers it.

The cost is earlier collection. A collection starts when less than w is free instead of less than the next message needs. For a type with w = 0 nothing changes. For `Data of bytes | Stop` under a limit of 64 it starts 72 bytes earlier in a space of 4,092.

**The reservation precedes the wait.** *Rejected:* waiting first and reserving when an item has arrived, with a reservation that ends at every wait. The collection would then run between the arrival of an event and its handling.

**The step checks its own room.** The check duplicates what the reservation establishes, and it is kept because of what it prevents: a missing or short `RESERVE`, from a compiler defect or a hand-built image, would otherwise be a write past the heap.

### Decoding is one step

The receive step decodes the whole message: up to 256 encoded bytes into up to 128 words of objects, which the same step makes visible by advancing the free offset or the bump offset past all of them. Between steps nothing is under construction. Section 6 states this as the one case in which an instruction creates more than 12 words.

The reason is `send`. `send` must be one step, because a ring that held half a message would be a reservation that other senders wait behind, and the design excludes that. It walks the same table over the same value and moves the same bytes as the decode. Splitting the decode into steps would leave the longest step of the message family exactly as long as it is. The bound on both is the message limit, they are charged on one row, and whether that step meets the service target of section 16 is a measurement on the board (see [Tracker items](#tracker-items)). If it does not, the remedies are a lower limit or, for both directions together, encoding into the sender's memory in steps and decoding in steps.

### The deadline

`receiveBy` differs from `receive` in the third row of the step table only.

| When the step runs | The ring | Outcome |
|---|---|---|
| At any time, also past the deadline | Has a message or a pending marker at its head | The item |
| At any time | Has a dead marker at its head | The marker is removed, and the instruction runs again |
| Before the deadline | Empty | The process waits. It is made ready by the first record or by the deadline, which is a wake source (design section 14). |
| At or past the deadline | Empty | `NONE` |

Time is the engine's clock reading for the turn (design section 11). With a deadline of 100, a message that arrives at 101 and a process that next runs at 150, the process receives the message: the test is what is in the mailbox when the process runs. A message that arrives at the same reading as the deadline is received. A late message is never lost, because a timeout removes nothing.

### Origin

The receive step delivers the origin and the count with the message, into slots: `Peer` with the sender's identity from the record, or `Timer`, `Device`, `Request` or `Monitor` with the token of the registration, and the registration's count. The token is read before the delivery releases a registration that fires once, so it is the token the program was given.

A receive form that returns all three therefore needs no state in the mailbox. A tuple or a record is not an object, so such a form allocates nothing more than `receive` does. How that form is spelled in the `PROCESS` signature, and whether `origin` and `missed` remain beside it, is a question of the language surface and is put to the owner below. The engine side is the same under every answer except for three words of mailbox state that `origin` and `missed` read.

## Arrival time

The health interface reports, for each process, the age of the oldest item waiting in its mailbox (design section 14). An item is a message or a pending registration. Its time is kept with it:

- a message's arrival time is word 2 of its record;
- a registration's time is in its slot, set by the firing that made it pending. Later firings that merge do not change it. A marker has no time: the firing that reuses a canceled marker sets the slot's time like any other.

A time is the engine's latest clock reading (design section 11), in milliseconds, in 32 bits. No step reads the clock for it. An age is the difference modulo 2³², exact for an item that has waited less than 49.7 days.

The oldest item is the older of two candidates: the earliest time among the pending slots, and the first message in the ring. Messages are in arrival order among themselves, and the first one lies behind at most R markers, so finding both costs a look at R slots and at most R records.

In F2's trace the slot fires at 0, message A arrives at 1, the slot is canceled at 2 and fires again, registered anew, at 900. At 1,100 the pending slot has time 900 and the first message has time 1. The age is 1,099 ms, and with a heartbeat of 1,000 ms the process is late.

*Rejected:* the time of the record at the head. It is F2's defect. *Rejected:* a time in every marker. A reused marker would carry the time of a canceled firing. *Rejected:* 64 bits of time in every message. It costs four more bytes in each record to move a limit of 49.7 days, and a class with a heartbeat is reported late long before that.

One simpler definition of lateness was considered and is not adopted here, because it changes what `heartbeat_ms` promises and the health policy belongs to G8b: reporting how long a process has gone without taking an item while one waited. It needs one time per mailbox and nothing in any record. It is listed under [Tracker items](#tracker-items).

## Spawn

`spawn` is one step.

1. Find the encoded size n of the argument. Charge as a send.
2. If a message of n bytes could not be sent to a process of the class (n is above the app's limit), return `ArgTooLarge`.
3. If the class has no free slot, return `NoSlot`. A slot whose process is still being torn down, or whose generation is used up, is not free.
4. Make the slot live with its next generation and its control fields in their initial state, encode the argument into its empty ring as an argument record, and return the `pid`.

Nothing is allocated, because the memory of every slot was reserved when the app was loaded. Steps 1 to 3 change nothing, so a refused spawn leaves no trace and there is no rollback. `ArgTooLarge` is tested first: it is a property of the value, and retrying it is useless, while `NoSlot` can pass.

The first step of the new process is the **start step**. It decodes the argument record into the slots of the entry function's frame and into the heap, exactly as a receive step decodes a message, and removes the record. It is charged to the new process. A process started at admission or restarted has a `unit` argument, no record and no start step.

The parent has the `pid` as soon as `spawn` returns and may send to it before the child has run. Those messages are records behind the argument, and the child receives them after its start step.

Admission checks, for every spawned class, that B − 4R holds the largest argument record and that a heap space holds the bound w of the argument type. So step 2 is the only way an argument can fail, and the start step always has its room.

**The argument travels as a record.** *Rejected:* decoding the argument in the `spawn` step. That step would encode and decode, twice the work of the longest message step. *Rejected:* a direct copy from the parent's representation to the child's. It is a third walk beside encode and decode, with its own tests, for an operation that is rare. *Rejected:* a place of its own for the encoded argument. The ring is empty, has the right capacity rule and is already written by `send`.

## Restart

A process slot is in one of five states.

| State | Reported by the health interface as | Meaning |
|---|---|---|
| Free | Not reported | Holds no process. Only a spawned class has free slots. |
| Live | Running or waiting | Holds a process |
| Backoff | Restarting | Its process has ended, and it starts again at a set time |
| Stopped | Stopped | Its process has ended, and it starts again only with its app |
| Retired | Stopped | Its generation is used up (design section 13). Out of use until the app is admitted again. |

**The end of a process** is the same whatever follows. The engine advances the generation of the slot first. From that moment every `pid`, every source's reference and every request identity of the incarnation is stale: a send returns `Closed` and a firing is ignored. Then it fires the monitors on the incarnation, cancels its registrations and requests, hands its transfers to quarantine, returns its blocks, counts `messages` and the pending slots as discarded, and discards the memory. This is mandatory service work, bounded by the class's registrations, the app's request slots and the app's registration slots. Because the generation moves first, the rest can be done in any number of tranches; the slot takes its next state when the last is done. A slot whose generation would wrap becomes retired instead.

| A live process | Policy | The slot becomes |
|---|---|---|
| Returns | `on_exit = "stop"` | Stopped; free in a spawned class |
| Returns | `on_exit = "restart"` | Backoff, if the restart rule allows |
| Faults | `on_fault = "stop"` | Stopped; free in a spawned class |
| Faults | `on_fault = "restart"` | Backoff, if the restart rule allows |
| Faults | `on_fault = "restart-app"` | Backoff, with every other slot of the app, whose processes end too. The app starts again after the wait, if the restart rule allows. |

| Other event | Effect |
|---|---|
| The backoff time of a slot is reached | Live: the process begins at its entry function with a `unit` argument and an empty mailbox |
| `spawn` succeeds | A free slot becomes live |
| The app starts, at first or again | Slots of started classes become live, slots of spawned classes free. Retired slots stay retired on a restart. |
| The app is stopped, by escalation or by the host | Every live process ends, and every slot becomes stopped |

**The restart rule.** A class that can restart has a history: the times of its last n restarts, where n is its `restart_limit`. It is in an engine table outside the app's generation. W is the class's `restart_window_ms`. When a process of the class ends at time t and policy asks for a restart:

1. Count the times in the history that are later than t − W. Call the count c.
2. If c = n, the class has exceeded its limit. The app is stopped and the health interface reports an escalation.
3. Otherwise this is restart k = c + 1 inside the window. Record t in the history, replacing the oldest time. The wait before the process, or the app, starts is W / 2^(n − k + 2), in whole milliseconds.

Each wait is twice the one before. The last one allowed is a quarter of the window, and all n together take less than half of it. For n = 5 and W = 60,000 ms the waits are 937, 1,875, 3,750, 7,500 and 15,000 ms, 29,062 in all.

### Decisions and reasons

**One history per class, and one allowance.** Every slot of the class shares it. A restart is counted whatever caused it: a return under `on_exit`, a fault under `on_fault`, or a fault that restarts the app. A class cannot evade its limit by alternating between returning and faulting, and a class that restarts its app is still counted after the app restarts, because the table is outside the app's generation (N22).

**The window slides, exactly.** The history is n times, so the rule is "more than n restarts in any interval of length W". This is the restart intensity of an Erlang/OTP supervisor. *Rejected:* a counter that is cleared when a window ends. A class could restart 2n times around a window boundary. The table costs one time per allowed restart of each restarting class, which the manifest states.

**The waits are derived from the limit and the window.** A wait that is configured separately can make the limit unreachable: with a limit of 5 in 60 s and a wait of 20 s, a process that fails at once restarts for ever and never escalates. With the derived waits a process that fails at once every time makes its (n + 1)-th end within half a window of its first, finds n times in the history, and escalates. No manifest key is added and no admission check is needed. *Rejected:* a constant wait of W / 2n. It has the same property and does not back off.

**A restart cannot fail.** Activating a slot allocates nothing. A process that faults in its first step is the next end, and it goes through the same table. "Failure while restarting" (N22) is not a state.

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

With 12 bytes of framing the review's configuration, 16 bytes and one registration, leaves 12 bytes for messages. A message of one to four bytes needs 16. Admission refuses the configuration: the mailbox cannot hold one message beside its marker.

The smallest mailbox that is admitted with one registration, for a type whose messages are at most four bytes, is 20 bytes. A peer sends a four-byte message: 16 bytes, and `message_bytes` is at its limit of B − 4R = 16. A second send returns `Full`. The process now makes its registration and the registration fires: the slot is idle with no marker, a marker is appended, and `used` is 20. The four bytes were never available to the peer.

Under the rule the review warns against, with marker space taken when a registration is made, a 32-byte mailbox takes two such messages while no registration exists, and the firing has no place.

### A4 · Dead markers ahead of one message

A process with four registrations lets all four fire, cancels all four and receives. The ring holds four dead markers and then a message. The receive instruction takes five steps: four that remove a marker for 1 fuel each, and one that delivers the message. The process can be paused after any of them, and the ring is then shorter by what was removed. With the most slots a class may have, 256, the removal costs 256 fuel, two turns. A ring that holds nothing but dead markers is emptied in the same way, and the step that finds it empty waits.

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

### B1 · A message that carries 64 bytes

`Data of bytes | Stop` with 64 bytes encodes to 66 bytes, a record of 80. Decoding creates one byte object of 18 words: header, count, 16 words of data. Under a limit of 256 the receive reserves 66 words. The step is charged 2 + ⌈66/32⌉ = 5 fuel and creates the 18 words at once; an ordinary allocation of the same object is two steps and 20 fuel. That difference is a matter for the cost profile's calibration on the board, not for the construction rule.

### F2 · The age of the oldest item

Worked under [Arrival time](#arrival-time).

## Ideas

**`destructive_skip`: confirmed, by reasoning.** The claim is that if a dead marker at the head is removed physically, and its slot loses the marker, before the next item is selected, then no arrival changes a selected head. Proof: after the removals the selected item is the record at the head, and it is a message or the marker of a pending slot. An arrival is a send or a firing. A send appends. A firing into a slot with no marker in the ring appends. A firing into a slot whose marker is in the ring changes that slot's count or makes it pending, and adds no record; if that marker is the head, the slot was pending already and stays so. No arrival removes a record, and only the owner cancels. So the head is the same record, still deliverable, with the same message. The trace of A1 above shows the counterexample gone. The rewritten `spec/mailbox` reproduces the claim exhaustively as the constraint `selected_head_changed`, which fires on a variant that skips without removing.

This note adopts the removal and does not depend on the conclusion: a receive does not hold a selection across a step, and its room does not depend on the item.

**`private_decode`: refuted as a rule for 0.1, by reasoning.** The claim is that a decoded result above twelve words is built privately in bounded steps while the head stays selected. The construction is sound, and with a fixed room it would be simpler than the review had to assume. It is not adopted because it does not shorten the longest step: `send` encodes the same message in one step and cannot be split ([Decoding is one step](#decoding-is-one-step)). It would add a decoder cursor, objects that exist between steps, and a publication step. The measurement that could reopen it is that of the longest message step on the board, and then for encoding and decoding together.

## Changes to spec/mailbox

One item rewrites `spec/mailbox` after this note is reviewed. It stays a Strata specification that explores one mailbox exhaustively over small bounds. Relation, constraint and file names are proposals; the facts and the findings are the requirement.

### What is modeled

One receiving process. The ring is a sequence of at most four records, measured in words. Two registration slots: slot 1 takes a repeating source and slot 2 one that fires once. Slots start free and are registered, canceled and registered again by steps of the model.

| Bound (a fact in `cases/bounds.dl`) | Value | In the design |
|---|---:|---|
| `ring_words` | 11 | `mailbox_bytes` / 4 |
| `slots` | 2 | Up to 256 |
| `framing_words` | 3 | 3 |
| `message_class` | `small`: 1 payload word, decodes to 0 words. `large`: 2 payload words, decodes to 5. `oversize`: above the limit. | Any size up to L |
| `room_words` | 5, the larger of the two | w |
| `saturation` | 3 | 65,535 |
| `generation_modulus` | 4 | 2²⁴ |
| `arrivals` | 5 successful sends and firings on a path with no script | Unbounded |

A small message is a record of 4 words and a large one of 5. Messages may occupy 9 of the 11 words, so the ring holds two small messages or one of each size, beside two markers, and two large ones do not fit. Every capacity rule is reached.

| Step (`kind`) | What it does |
|---|---|
| `send_ok`, `send_full`, `send_too_large`, `send_closed` | The five steps of [Send](#send) with their order of refusals |
| `register` | A free slot, in either free state, becomes idle with a message class and a new token |
| `fire_append`, `fire_reuse`, `merge`, `fire_ignored` | The firing column of the registration table. `fire_ignored` covers a stale token, a free slot and a pending registration that fires once. |
| `cancel` | The cancel column |
| `remove_dead`, `deliver`, `wait`, `timeout` | The rows of the receive step. `deliver` records the item, its origin, its count and the words decoded. |
| `end` | The end of the process: discard and count |

Ghost columns carry the arrival number of every item, as today, and the mechanism never reads them. The accounting relations (`rank`, `owed`, `queued`, `closed`) are derived from the steps and kept out of the state.

Times are modeled in scripted cases only, as small integers on the steps of the script, so that the exhaustive exploration does not multiply by the clock.

### Constraints and broken variants

Each constraint fires on at least one variant, and each variant's test asserts its complete findings by equality, on a scenario and on the exhaustive bounds.

| Constraint | Invariant | Variant on which it fires |
|---|---|---|
| `ring_overfull` | Records never exceed the ring, and messages never exceed the ring less one word per slot | `variant_marker_space_at_registration`: space for a marker is set aside when a slot is registered (A2) |
| `marker_state_mismatch` | A slot's state has a marker in the ring exactly when one marker of the slot is in the ring, and never two | `variant_fire_always_appends`: a firing of an idle slot appends whatever the state (A3) |
| `selected_head_changed` | When the head is a message or a pending slot's marker, no step of a peer or a source changes which record is at the head, its liveness or its message class | `variant_logical_skip`: a dead marker is passed over and left in the ring (A1, and the idea `destructive_skip`) |
| `room_exceeded` | The words a delivery decodes never exceed the room the receive holds | `variant_room_for_head`: the room is the need of the first deliverable item, taken in a step before the delivery, with `variant_logical_skip` |
| `rank_exceeded` | An item is delivered after exactly as many removing steps of its owner as records were ahead of it when it arrived | `variant_merge_moves_marker`: a merged firing moves its marker to the tail |
| `sent_order_broken` | Two messages are delivered in the order sent, and a firing into a slot with no marker in the ring is delivered after every record then in the ring | `variant_marker_at_head`: a firing puts its marker at the head |
| `firing_miscounted` | Below saturation a slot's count is the number of firings taken in and not delivered or canceled | `variant_count_lost` (kept) |
| `stale_firing_acted` | A firing whose token is not the slot's current one changes nothing | `variant_no_generation_check` |
| `closed_registration_active` | After its release or cancellation a registration takes in no firing and delivers nothing | `variant_oneshot_refires`, `variant_cancel_keeps` (kept) |
| `origin_or_count_wrong` | A delivery reports the token and the count of the registration it delivered, or the sender of the message | `variant_token_after_release`: the token is read after the generation advanced |
| `waiting_with_record` | A process that waits has an empty ring | `variant_wait_keeps_dead_markers`: the wait is entered with dead markers in the ring, and a firing that reuses one wakes nobody |
| `timeout_with_item` | A timeout happens only on an empty ring | `variant_deadline_first`: the deadline is tested before the head |
| `no_effect_changed_state` | A refused send, an ignored firing and a timeout leave the state as it was | `variant_full_overwrites` (kept) |
| `send_not_once` | The ring holds each undelivered message of a successful send exactly once | `variant_full_overwrites` (kept) |
| `discard_miscounted`, `waiting_after_end` | The count at the end is the messages and pending slots; nothing waits after it | `variant_end_forgets`, `variant_end_uncounted` (kept) |
| `age_wrong`, on scripted cases | The age reported is that of the oldest live item | `variant_age_of_head` (F2) |

The variants `pending_bits`, `events_first`, `seq_wraps` and `reregister` are deleted with the sequence numbers they break. `timeout_clears` goes or stays with the owner's answer on `origin` and `missed`.

### Cases

Each case is a script and asserts its complete trace and findings. The traces are what the M8.7 tests replay.

| Case | Shows |
|---|---|
| `revived_marker` | The trace of A1, in both runs |
| `filled_before_registration` | A2 on the bounds of the model: messages stop at the ring less two words, and a registration made afterward fires into its place |
| `dead_markers_ahead` | A4 with both slots: two `remove_dead` steps, then the delivery; and the ring of dead markers only, which ends in `wait` |
| `age_after_cancel` | F2's times: 0, 1, 2, 900, read at 1,100 |
| `late_message` | N23: an empty ring past the deadline times out; a message appended at the deadline is delivered |
| `order_abxy`, `order_axyb`, `order_aybx`, `order_xaby` | The four arrival orders of two messages and two firings are four different rings, each delivered in its own order |
| `stop_overtaken` | A `Stop` is passed by a firing that reuses a marker ahead of it, once per slot and no more |
| `refire`, `fire_once`, `monitor_twice`, `end_pending`, `three_sends` | Kept, restated with markers |
| `generation_wraps` | After `generation_modulus` registrations in one slot a kept token names the current registration, and canceling by it cancels that registration. This is the stated behavior, asserted as a trace and not as a finding. |

`four_waiting` is deleted: it showed order across the wrap of the counter, and no counter exists.

### What stays outside

Bytes are not modeled. A message is a class with a size and a need. The wire encoding, the bounds and the codec are checked by the byte corpus of M8.5 and by `spec/layout`, which gains the decoded bound of a type and the cases of the table under [Bounds](#bounds), with `Empty | Stats of u32 * u32 * u32` and its boxed option. `spec/budget` gains the framing of 12 bytes with rounding, the limit of 256 registrations, the two admission checks of a mailbox against its type and the two of a spawned class against its argument, and the restart history as a ledger line. Both are in the tracker list.

The restart machine gets no specification. It is two tables and one formula over a closed set of states: an exhaustive switch in C, the same in the evaluator, and the differential harness between them. Its vectors are in this note and become tests.

### No TLA+ model

Every step in this note is atomic on the one engine thread. The properties are invariants of the state or exact counts along a path (the rank of an item, the count of a registration), and an exhaustive exploration in Strata checks both, as `spec/mailbox` does today. Nothing here needs fairness. The two questions of this area that are orderings in time across contexts belong to other models: an interrupt handler posting while the engine fires registrations is in the ownership model of G7b, and service work competing with turns for the grant, which includes firings and the end of a process, is in the scheduler model of G2.

### The README

The relation, state and case tables follow the changes. The seven open points move to a list of findings closed by this gate, each with the design sentence that closes it: a firing of an ended registration and a second firing of one that fires once are ignored (1); any registration can be canceled (2); no sequence numbers exist, so cancellation and registering again cannot spread them (3); the end counts one per pending registration (4); a receive reserves for its type before it waits (5); sender identities are never zero (6); a monitor of an incarnation that has ended fires at once (7). The row for `spec/mailbox` in the table of design section 18 is rewritten in the same commit.

## Tests M8 derives

Each test has a passing case and a seeded failure that shows the check ran. A seed is an edited input, a hand-assembled image, or a deliberately wrong adapter that the test puts around the function. None needs an option in the runtime's sources.

### Encoding and schema (M8.5)

| Test | Passes when | Seeded failure |
|---|---|---|
| Byte corpus | Every row of the wire table, and every row of the bounds table, encodes to the committed bytes; the summary is `flags`, `peak`, `t` in seven bytes | The summary with its fields in source order gives other bytes |
| Independent decoder | Random values of random sendable types: the evaluator's encoding is decoded by the C codec to the same value, and the C encoding by the evaluator | A table whose tag is two bytes for a three-constructor datatype disagrees |
| One encoding | A record with a tag at the constructor count, a length past the end, or a trailing byte is refused by the decoder, and no slot or word is written | The same record with the defect removed decodes |
| Bound | For random values that encode within L, the words decoded are at most w, and `Data of bytes \| Stop` reaches w exactly | A schema with w lowered by one word: the receive is an engine fault, and a guard word after the room is untouched under ASan |
| Sendable check | A function, a ref, an array, a mailbox, a recursive datatype, nine `bytes` fields and a type of 129 decoded words are each refused with a diagnostic that names the part | Each sample with that part removed compiles |
| Binding | Equal canonical forms bind. A renamed constructor, reordered constructors, a changed width, a `pid` in the type and a different wire version each refuse. | The unedited pair binds |
| Verifier | For each schema rule, a valid schema with one edit is refused with exactly that rule: a codec table whose wire actions differ from the canonical form, a place outside the slots, a place outside its object, a shape that does not exist | The base schema is admitted |
| Work | The codec counts its actions: at most n + 8 for an encoded size n, on a type nested 40 deep | A table with an action that consumes no byte is refused by the verifier |
| Copies | `send` reads and writes each payload byte once and allocates nothing. A delivery writes each word of the result once and allocates the message's objects only. These are the counting tests for the cost table. | An adapter that encodes into a buffer and copies: the count doubles |
| Fuzz | Arbitrary schema sections to the verifier; arbitrary record bytes to the decoder under an admitted schema: no sanitizer report | A corpus entry for each verifier rule is refused with it |

### Ring, send and receive (M8.6)

| Test | Passes when | Seeded failure |
|---|---|---|
| Capacity | Messages are accepted up to B − 4R and the next send is `Full`; a registration made afterward fires and its marker is in the ring (A2) | The same mailbox with no registrations takes one more message |
| Admission | A class whose mailbox, less its markers, cannot hold its largest message is refused: 16 bytes with one registration; 12 bytes with four | 20 bytes with one registration is admitted |
| Wrap | A message that wraps at every word boundary of the ring is read back equal, header and payload | An adapter that reads a record without wrapping returns other bytes at every position but the first |
| Refusals | `Closed` for an ended process, for a `pid` of an earlier incarnation and for a slot in backoff; `TooLarge` at L + 1; `Full`. The ring's bytes and the four numbers are identical before and after each. A send that breaks two rules reports the earlier. | A send of exactly L bytes into room succeeds |
| One charge | Every outcome of a send of n bytes costs 2 + ⌈n/32⌉ | A harness cost table with `Closed` at 2 disagrees |
| Room before the wait | A process with w − 1 words free collects before it waits, and receives the message that then arrives with no further collection, also when a collection is forced at every reservation | The same process with w free words does not collect |
| Step checks its room | A hand-assembled image with `RESERVE w − 1` before a receive, and a heap with exactly w − 1 words free: engine fault, guard word untouched under ASan | `RESERVE w` receives |
| Region | `receiveIn` into a region with less than w free is `RegionLimit`, and the message is still in the mailbox when the fault is taken | A region with w free receives |
| No allocation | A message type with w = 0 is received with the heap's free offset unchanged | The boxed option of A5, kept in a variable, moves it by 20 bytes |
| A5 | The two programs of the case: 0 words and 5 words; the timeout branch allocates nothing | With a message of three slots the kept option is flat, and nothing is allocated |
| Decoding at every limit | Messages of 0, 1, 255 and 256 bytes and of 128 decoded words, with a pause after every step | A message of 257 bytes is `TooLarge` |

### Registrations (M8.7)

| Test | Passes when | Seeded failure |
|---|---|---|
| Specification traces | Every case of `spec/mailbox` is replayed on the C mailbox, and the state after every step equals the specification's row | A trace with one step changed disagrees |
| State table | Every cell of the registration table, driven directly: the state, the count and the ring after it | An adapter that appends a marker on every firing fails the cell "idle, marker in the ring" |
| A4 | 4 and 256 dead markers: one step and 1 fuel each, a pause after every one, then the delivery | The same markers left pending are delivered, not removed |
| Tokens | 2²⁴ registrations in one slot give 2²⁴ different tokens and then the first again; a firing with the previous token is ignored at every point | A firing with the current token is taken |
| Deadline | The table under [The deadline](#the-deadline), including the trace 100, 101, 150 | An empty ring before the deadline waits |
| Age | F2's trace reports 1,099 ms; merged firings keep the first time; a reused marker has the time of its new firing | An adapter that reads the time of the head record reports 200 |
| Quota | Registering with every slot in use, and registering a message of L + 1 bytes, are `Quota` faults | One slot free and L bytes register |
| Saturation | 65,535 firings deliver a count of 65,535, and so does one more | 65,534 deliver 65,534 |

### Spawn and restart (M8.8, M8.9)

| Test | Passes when | Seeded failure |
|---|---|---|
| Spawn decides first | `NoSlot` and `ArgTooLarge` each leave a snapshot of the engine identical to the one before; an argument that is too large for a class with no free slot is `ArgTooLarge` | With a free slot and a fitting argument the snapshot changes and a `pid` is returned |
| Argument first | The child's entry function sees the argument; three messages that the parent sends before the child runs are received after it, in order | A harness that removes the argument record before the child's first step: the start step is an engine fault |
| Admission for spawn | A spawned class whose heap space is below w of its argument type, or whose mailbox cannot hold its largest argument, is refused | One word more is admitted |
| End of a process | After the end a kept `pid` gives `Closed`, a firing of an old registration is ignored, every monitor on the incarnation has fired once, and the discarded count is the messages plus the pending slots | A monitor canceled before the end does not fire |
| Restart rule | n = 5, W = 60,000: the waits are 937, 1,875, 3,750, 7,500 and 15,000 ms; the sixth end inside the window stops the app and reports an escalation; a process that faults in its first step every time escalates in under 30 s | A sixth end after the first time has left the window restarts |
| One allowance | Returns and faults alternate and escalate at the same count. A class with `restart-app` escalates after n app restarts. | Two classes each below their limit do not escalate |
| States | Every row of the two transition tables, with the state the health interface reports | A spawned class with `on_fault = "restart"` is refused at admission |

M8.10's reference ledger predicts every `Full`, `Closed`, `TooLarge`, `NoSlot` and `ArgTooLarge` of a trace from the arithmetic of this note: record sizes, B − 4R, the limits and the free slots.

## What other gates own

| Subject | Fixed here | Owner of the rest |
|---|---|---|
| A reservation across a wait | It stays open while a receive waits, and the receive debits w from it | G4: the reservation balance as the verifier checks it |
| The frame of an entry function | The start step writes the argument's slots | G3: the frame record, what the other slots hold, and how wide a message's slots may be |
| The result "the process waits" of the interpreter | The receive step ends the turn with the process waiting | G2: the engine loop and the wake |
| Funding of firings and of the end of a process | They are service work; the end is mandatory | G2 |
| The clock reading in milliseconds | Arrival times use it | G2: the clock contract |
| Sender identities | One word, never zero, per sending app or host endpoint | G8a: the catalog's numbering |
| Admission checks of this note | Their arithmetic | G8a: where they run; `spec/budget` |
| Engine faults raised here | A send with the wrong schema, a value that does not fit its table, a receive without room, a record that does not decode | G8b: the classes of engine fault and recovery |
| The host's C endpoints | They use the engine's codec with a table of places in a C structure | G8b |
| The health policy | The age of the oldest live item and where its time is kept | G8b |
| Completion registrations and device subscriptions | A slot owns the link to its source and removes it when the registration ends | G7a, G7b |
| A `bytes` value read through a loan | The encoder reads it as any instruction would | G7b |

## Questions for the owner

One decision here changes the language surface.

**The receive that returns its origin.** The engine delivers the origin and the count with every message, in slots. The question is what the `PROCESS` signature offers.

| Option | Signature | Consequence |
|---|---|---|
| A | Add `receiveFrom`, `receiveFromIn` and `receiveFromBy`, which return `{message, origin, missed}` where the plain forms return the message. Remove `origin` and `missed`. | No state "of the message received last". The rules that a timeout leaves it unchanged and that it is `Peer 0` before the first message go, and with them the hazard N19 describes, a library that receives on its caller's mailbox and changes what `origin` reports. Six receive functions instead of three and two accessors. |
| B | Add the three forms and keep `origin` and `missed`. | Both ways exist. Three words of state per mailbox and the rules above stay. |
| C | Keep `origin` and `missed` only. | Nothing is added. N19's hazard stays, documented. |

Recommendation: A. The names follow `recvVecFrom` of the SML Basis sockets. Until this is answered the design keeps `origin` and `missed` as they are. The parked slice is small: the spelling of the three forms, the two accessors and their three words of state. Everything else in M8.7 is independent of the answer.

Four decisions are not forks, but they change what a programmer or an integrator sees, and the owner may want to look at them first.

- A receive needs room for the largest message of its type, so `HeapLimit` and `RegionLimit` at a receive do not depend on the message that arrived ([The room a receive needs](#the-room-a-receive-needs)).
- A message's framing is 12 bytes, not 8, and records are padded to four bytes: a 512-byte mailbox with four registrations holds 24 summaries, not 33 ([Records](#records)).
- A class has at most 256 registrations, and registering with none free or with a message above the limit is a `Quota` fault ([Registrations](#registrations)).
- The waits between restarts are derived from `restart_limit` and `restart_window_ms` ([Restart](#restart)).

## Tracker items

Found while writing this note and not settled by it. None is filed yet.

1. **`spec/mailbox` lags this note.** The rewrite of [Changes to spec/mailbox](#changes-to-specmailbox). Area `spec`. It records the verdicts of `destructive_skip` and `private_decode` on `g6_messaging`.
2. **`spec/budget` lags this note.** Framing of 12 bytes and rounding to four; `registrations` at most 256; `mailbox_bytes` a multiple of four; a mailbox, less its markers, holds the largest record of its type; a spawned class's mailbox and heap hold its largest argument; the restart history as a ledger line; schema agreement as equality of canonical forms. Closes the second and third configurations of `budget_accepts_inconsistent_limits`. Area `spec`.
3. **`spec/layout` gains the decoded bound.** The figures of [Bounds](#bounds) as derived relations, with the cases of its table and the boxed option of A5. Area `spec`.
4. **Cost profile rows.** Design section 11 has one row for send, receive and spawn. It needs: a receive step that removes a dead marker, 1; a receive step that finds nothing, 1; the statement that a send costs the same whatever it returns; the start step, as a delivery; registering, as a send of its message; canceling. The same rows go to `spec/isa` when the family lands. Section 4's `Quota` row should name registration slots and a registration's message beside timers and requests. Section 11's guarantee "Event acceptance" says storage is reserved when the event was registered; it is reserved for every configured slot when the app is loaded. These are design edits outside the sections this gate may change.
5. **Idea: the longest message step fits the service target.** Claim: on the E8, a `send`, a delivery and a `spawn` at the limits (256 encoded bytes, 128 decoded words, eight objects) each stay under the uninterrupted-work target of design section 16; the benchmark of `stop_interval_fits_target`, repeated when the message family lands, settles it. If it fails, lower the limits, or encode and decode in steps in both directions. Add to `stop_interval_fits_target`. Verdict untested.
6. **Idea: lateness as time without a receive.** Claim: reporting how long a process has gone without taking an item while one waited, in place of the age of the oldest item, removes the time word from every message record (framing 8 bytes), the time in every slot, the search at each health read and the 49.7-day limit, and tells a stalled process from an overloaded one, which the age does not; it gives up a bound on the wait of each single item. Settled with the health policy at G8b. Add to `g8b_firmware_integration`. Tag `simplify`. Verdict untested.
7. **An age is reported modulo 2³² ms.** An item that waits more than 49.7 days in a class with no heartbeat is reported with a wrong age. Either accept and document it as a limit, or adopt item 6. Low.
8. **G4: a reservation stays open across a receive's wait**, and the verifier debits w at a receive. Add to `g4_memory_abi_allocation`.
9. **G3: the start step writes the argument's slots into the entry frame**, and a message's slot width is limited by what a frame and a result can hold. Add to `g3_memory_abi_calls`.
10. **G8a: the catalog numbers sender identities**, one per app and host endpoint, from 1; and admission runs the checks of this note. Add to `g8a_admission_activation`.
11. **G8b: the engine faults this note raises**, and C endpoints that use the engine's codec. Add to `g8b_firmware_integration`.
12. **Sendability of an abstract type is not stated.** Section 6 says an abstract type is represented as its implementation is; section 12 does not say whether `Time.instant` can be a field of a message or how the canonical form names it. Low; needs a decision before the Basis uses one in a message.
13. **Plan wording.** M8.5 asks for "generated encoders and decoders"; under this note the compiler generates tables and the engine has one codec. M8.6 asks for "reserve-then-dequeue `receive` with the size check on the decoded result"; the receive reserves for its type and the step checks its room. M8.7's "age of the oldest live occurrence" stands. A plan edit.
14. **Idea: the limit of eight objects could be the only use of a small fixed array.** Claim: the object limit is implied for safety by the 512-byte limit and exists to bound the codec's array of open objects; if the codec addresses objects by a running offset instead, the limit can go. Settled by writing the codec in M8.5. Tag `simplify`. Verdict untested. Low.
15. **Appendix B names the source of the restart rule.** The sliding window over the times of the last n restarts is the restart intensity of an Erlang/OTP supervisor. The appendix entry is added with the design revision that takes this note in.
