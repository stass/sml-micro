# G6 · Messaging

This note settles gate G6 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M8. It fixes the wire encoding of messages, the schema and what the verifier establishes of it, the mailbox as a queue of records, what a receive needs and why it cannot write outside it, registrations and their tokens, spawn, the end of a process and restart, so that M8 can be built and `spec/mailbox` rewritten from [design](../design/README.md) section 12 alone. The rules are stated in the design; this note explains them, gives the reasons and the alternatives that were rejected, works the review cases, and lists what the specifications and the M8 tests take from them.

A wrong receive reservation is a memory-safety defect, and so is a decoded object that the collector cannot walk. The note is organized around removing the ways in which either can happen, not around checking for each.

## Questions

Design section 20 and the tracker item `g6_messaging` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository: round 2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88` and round 3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`. This note itself has two reviews. The first is `records:reviews/2026-12-16-gpt-6.3-astra-g6.md@69970dc`; its findings are numbered C1 and C2, H1 to H8, M1 to M8 and L1 to L4, and [Answers to the external review](#answers-to-the-external-review) maps each to its place here. The second is `records:reviews/2026-12-16-gpt-6.3-astra-g6-round2.md@2db4690`. Its findings carry the same letters, so they are written here with a leading 2, as 2C1 or 2H5, and [Answers to the external review, round 2](#answers-to-the-external-review-round-2) maps each.

| Question | Source | Answered in |
|---|---|---|
| Wire encoding and canonical schema | N17 and P9 (round 2); X28 and the numerical audit of section 6.3 (round 3); M3; 2M2; the locality gate (G5), which leaves the size of an expanded schema to this gate | [Wire encoding](#wire-encoding), [The schema](#the-schema) |
| What the verifier establishes of a schema | C1, C2, H1; 2H3, 2M1, 2M2 | [The schema](#the-schema), [The codec](#the-codec) |
| Which description a step uses | 2C1, 2H4 | [One descriptor for each step](#one-descriptor-for-each-step) |
| Decoded bounds, and a bound on the work of encoding and decoding | N17; M1, M2, M4; 2H1, 2H3 | [Bounds](#bounds), [The codec](#the-codec) |
| What a messaging step costs | 2H2 | [The price of a step](#the-price-of-a-step) |
| Capacity for markers per configured slot | A2 (round 3, section 2a) | [The mailbox](#the-mailbox) |
| Removal of dead markers and its cost | A1, A4 | [Receive](#receive) |
| The marker-present state; the lifetime of a registration | A3; N18; F05; H7, M5; 2H4, 2H5 | [Registrations](#registrations) |
| What the end of a registration does to a request, its transfer and its block | H7; 2C2, 2M3, 2M4 | [The end of a registration](#the-end-of-a-registration) |
| The reservation for the complete result of each receive form | N16; A5; H2 | [The room a receive needs](#the-room-a-receive-needs) |
| How a decoded object above twelve words is built | B1 (round 3, section 2b), from N07 and X03 | [Decoding is one step](#decoding-is-one-step) |
| Where arrival time is kept for the health interface | F2 (round 3, section 2f); M7; 2L2 | [Arrival time](#arrival-time) |
| Width and exhaustion of token generations | N19; round 3 section 6.3, "Fuel, time and identity"; 2L1 | [Tokens](#tokens) |
| A receive that returns its origin | N19; H2 | [Origin](#origin), [Questions for the owner](#questions-for-the-owner) |
| The deadline of `receiveBy` | N23; M6 | [The deadline](#the-deadline) |
| Spawn preflight | N17, P6; the last line of B1; H1; 2M5, 2M7 | [Spawn](#spawn) |
| The end of a process, and what it costs whom | H5, H6, H8; 2H5, 2H6, 2M4 | [The end of a process](#the-end-of-a-process) |
| The restart state machine | N22; H3, H4; 2H6, 2H7, 2H8 | [Restart](#restart) |
| `spec/mailbox` and the specification of the lifecycle | F05; M8; 2M6 | [Changes to spec/mailbox](#changes-to-specmailbox), [A specification of the lifecycle](#a-specification-of-the-lifecycle) |

The third review gives four cases for the gate, and two more of its findings are cases in the same sense. Each is worked under [Review cases](#review-cases).

| Case | What the review shows | Outcome under this note |
|---|---|---|
| A1 | A canceled marker is skipped without being removed, a small message is selected and reserved for, and the marker's slot, registered again with a larger message, fires during the collection. The larger message is taken into the smaller reservation. | No reservation depends on an item, and no item is selected before the step that takes it. The larger message is received into room that holds any message of the type. |
| A2 | A 16-byte mailbox with one registration is filled by a peer before the registration is made, and the firing has nowhere to put its marker. | Space for one marker per configured slot is never available to messages. For a message type that has a payload this configuration is refused at admission, because it cannot hold one message beside its marker. |
| A4 | Hundreds of dead markers ahead of one message are skipped inside one receive that is charged for the message alone. | A dead marker is removed in a step of its own that costs 1 fuel. There is at most one per registration slot. |
| A5 | `receiveBy` of a four-slot message returns a boxed `option` of 20 bytes, and a reservation computed from the message is zero. | The receive step produces the message in slots. The `option` is built by ordinary code from an ordinary reservation of five words, and only when the program keeps it. |
| B1 | A message that carries 64 bytes decodes to an object of 18 words, which section 6 builds in two steps and section 12 in one. | The receive step is the one step that creates more than 12 words. Its bound is the message limit. |
| F2 | The record at the head of the ring is 200 ms old while a message behind it has waited 1,099 ms. | The age reported is that of the oldest live item, found among the pending registrations and the first message in the ring. |

The second review of this note gives traces of its own: two descriptions of one type, a cancellation while the hardware owns a block, a message posted before a paused receive, a process that ends with a marker in its ring, the halt of an app, two readings of the restart clock, and a slot at its last generation. Each is worked under [Cases of the second review](#cases-of-the-second-review).

## What exists

No messaging code exists.

`spec/mailbox` models the sequence numbers of draft 0.4: a ring of two messages, two registrations that exist from the start, a counter that wraps, and a `receive` that picks the lowest number. Its README lists seven open points; each is closed by a decision here, as listed under [Changes to spec/mailbox](#changes-to-specmailbox).

`spec/budget` already subtracts four bytes of ring for every configured registration (`budget.dl`, the `route_ledger` rule) and counts 8 bytes of framing per message. It compares schemas by name, digest and largest encoded size. It has no check of a mailbox against its own message type, which is why the third review could give a process four registrations and a 12-byte mailbox. It admits a restart window of zero and a restart limit of up to 65,535 (`budget.dl`, the `restart_bound` relation).

`spec/layout` derives the representation of every datatype. Its case `summary_record` puts the fields of the walkthrough's summary in label order: `flags`, `peak`, `t`. It has no case for the option of a four-slot datatype.

The call gate (G3, [its note](g3-memory-abi-calls.md)) fixes what messaging builds on and names what it leaves to this gate. No instruction of a process runs before its frame stack is zero outside its argument words. The arguments of an entry function are words 0 to n − 1 of the stack, and they are the parameter words of that function, all of them and no other: the entry function of a class has no closure parameter, and a binding that is both the entry of a class and a value is compiled as two functions (G3 note, "The start of a process"). A class is admitted only if those words fit the entry frame and the frame fits the stack, and this gate says that the start writes exactly those words, with n taken from the schema. The slots that a receive writes are an operand span, and this gate says that the span comes from the schema. A call passes and returns at most 12 words, and this gate states the limit of a sendable type in slots. The teardown of a process removes its region and scope marks first.

The scheduling gate (G2, [its note](g2-engine-ports-scheduling.md)) fixes what this note must fit, in design section 11. The engine's work is a sequence of units of 1 to 16 fuel. The cost of a pending unit holds for the state it was asked in: a unit of another worker or a host call can change it, and the engine then asks again, so asking must be cheap. A process slot is one worker whatever it is doing, and it stops being ready only by a unit of its own: a slot whose process has ended stays ready, with its cleanup pending. Three kinds of work are mandatory: ending the holder of a scope that is due, ending the processes of an app that has halted, and removing the marks of a process that has ended. A halt changes the state and the generation of the app and nothing else. The cleanup of an ended process and the clearing of a stack are units of the slot in its app's turns. An observation detaches nothing, a scope lasts at least one tick, so none is due in the step that opens it, and the source of timers serves what is due by deadline and then by app slot, process slot and registration slot.

The locality gate (G5, [its note](g5-locality.md), "Leaves") bounds a type at 256 leaves and 4,096 nodes. Its counts stop at the name of a datatype, and it records that a description which writes declarations out, as the canonical form of a message type does, needs a count of its own. That count is in [The schema](#the-schema).

## The construction

Six statements carry the design. Every answer below follows from them.

1. **The ring is a queue of whole records, and only its head is ever decoded or removed.** A record is a message or a marker. Peers and firings append at the tail. The owner's receive step looks at the head and does one thing to it: decodes it, or removes it because it is dead. Nothing is skipped, searched for or compacted. A slot has at most one marker in the ring, and the ring keeps four bytes for every configured slot out of the reach of messages, so a marker always has a place.

2. **A step takes everything local from one descriptor, the one its instruction names.** A descriptor is an entry of the image's schema section: the canonical form of a message type, its codec table and its figures. The operand span of the step, its room, the price of a step that writes and the table it walks all come from that one entry, and the step requires it to be the descriptor of the mailbox it touches. Two images agree on a message type by their canonical forms and by nothing else. That is compared once, when a route is bound, and each side then encodes or decodes by its own descriptor.

3. **A receive needs room for the largest message of its type, and the price of every step is known from one word.** The room is fixed when the program is compiled and does not depend on the item that arrives. For the heap the compiler reserves it before the receive instruction, and the step checks the room itself, in the heap or in a region, and decodes inside it. A step that takes a record is priced by the length in that record's first word. A step that writes a message is priced by its type, because the size of a value is not in one word. So the engine never walks a value or a record to learn a price.

4. **Only the engine writes and reads mailbox bytes, with one codec that walks one table, and the table holds no places.** The table lists the parts of the wire form in order and says how the image represents each datatype. The codec fills the slots of a value in that same order, so an object it creates is written from its first word to its last. The verifier checks the table against the canonical form and against the shapes it names, and derives every figure the engine relies on. A record in a mailbox is therefore the wire form of a value of that mailbox's type, whatever the code of the sender does, and decoding it creates complete objects of no more than the descriptor's bound, whatever compiler wrote the image.

5. **A step decides, then acts.** `send` finds the encoded size, the destination, the limit and the space before it writes a byte, and the walk that finds the size makes every check of the value. `spawn` does the same and finds a slot before it touches one, and an operation that registers finds its slot and makes the checks of its source before it takes either. A step that refuses has changed nothing, so nothing is rolled back, and a step that acts cannot fail halfway.

6. **A process ends in one transition, an app halts in one change, and the work that grows with what a process owns is paid by its app.** The transition takes the incarnation out of every path that could reach or run it, and the halt does the same for every process of the app at once, because every path tests the state of the app with the state of the slot. The marks of an ended process are removed next, which gives back what its open scopes held. The cleanup of the rest is done in the app's own turns before the slot can be used again, and the next process clears the frame stack in its own turns before it runs an instruction. No unit does work in proportion to the slots of an app. What an end can make anyone else pay is the removal of marks, and what a halt can is one visit of each process slot.

What disappears under this construction:

- A reservation computed from an item, and with it the requirement that the item selected stays selected through a collection. That requirement is what N16 broke with sequence numbers and A1 broke with markers.
- A size check of the item against the reservation as a rule of its own. It is the bound that the decoder keeps for every object it creates.
- A reservation rule per receive form, and a result wrapper inside the receive (A5). There is one rule, and wrappers are ordinary allocations.
- A pass over the head item to measure it before decoding it.
- A span that admission takes from one description while the step writes through another (2C1). A step has one descriptor.
- A walk over a value that the engine makes, uncharged, only to learn what a `send` costs. The price of a step that writes a message is that of its type.
- A decoder that can be paused in the middle of a message, with its cursor and its half-built objects (the second choice of B1).
- Skipping. The only thing done to a dead marker is to remove it, at the head.
- Taking marker space at registration and giving it back at cancellation (A2).
- A place for every part of a value in the codec table, and with it the check that the places of an object cover it exactly once (C2).
- A figure in an image that the engine trusts. Each is derived by the verifier and compared (C1, H1).
- A tag of four bytes. A canonical form has a bounded number of nodes, so no sendable datatype has the constructors that would need it.
- A step of this gate that returns a block to a pool or frees a transfer record (2C2). Ending a registration releases a request by its identity, and the ownership rules of design section 13 decide what becomes of the hardware's side.
- A list, in every process, of the monitors that watch it.
- A rollback path for `spawn`, a way for a restart to fail, and a third copy routine for spawn arguments.
- A slot that is ended but still resolvable (H5), a count taken after the state it counts has gone (H6), and mandatory engine work in proportion to what a process owned (H8).
- A registration state that outlives its process (2H5). The cleanup returns every registration slot to the state it had when the app was loaded.
- Work in one step or one host call in proportion to the process slots of an app, at a halt and at a start, and a restart history of any length (2H6).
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
| Datatype with more constructors | The number in two bytes, little-endian, then the payload |
| `bytes` | One byte holding the length n, from 0 to 255, then the n bytes |
| `pid` | 8 bytes: the process slot and its generation, each as a `u32` |
| `service` | 4 bytes: the number of the service in its app, as a `u32` |

Signed integers are two's complement. `int` is `i32`, `word` is `u32`, `byte` is `u8`. `bool` is the datatype `false | true`, so it is one byte, 0 or 1. An enum is a datatype whose constructors have no payload, so it is its tag. There is no padding and no alignment.

The summary of the walkthrough, `Summary of {flags : u8, t : i16, peak : u32}`, has one constructor and so no tag. Its fields are sent in label order: `flags` in 1 byte, `peak` in 4, `t` in 2. That is the seven bytes of design section 19, and the third review asked for exactly this to be made normative.

### Decisions and reasons

**Little-endian, packed, widths as declared.** The image format is little-endian for the same reason (design section 10): the target is. Packing by declared width makes the encoded size a property that the programmer controls with types. *Rejected:* sending the slots of the representation, four bytes for every scalar. It would make decoding a copy, but the summary would be 12 bytes, the wire form would change whenever the layout algorithm did, and two images could only exchange messages if they were built with the same layout.

**Record fields in label order.** One record type has one layout in memory (section 6) and one order on the wire, and it is the same order. *Rejected:* the order in which the fields are written in the source. `{a, b}` and `{b, a}` are the same type in SML, and they would have two encodings.

**The tag is one byte up to 256 constructors and two above.** A canonical form has at most 4,096 nodes and every constructor is one of them ([The schema](#the-schema)), so a sendable datatype has fewer than 4,096 constructors and the two widths cover every datatype that can be sent. A tag is an integer of a stated width in the table, so the second width adds no action to the codec. *Rejected:* refusing to send a datatype with more than 256 constructors. The wider tag costs one value of a field. *Rejected:* a third width, of four bytes, for more than 65,536 constructors. No sendable datatype reaches it, and a row that nothing can reach has no test that means anything.

**The length of `bytes` is one byte.** No message is longer than 256 bytes, so no byte field in a message is longer than 255. A longer value is found by the sizing walk of `send` before anything is encoded, and the send returns `TooLarge`. If the message limit of the design is ever raised above 256, this row changes with it; images are rebuilt, because nothing is compatible before release.

**One encoding per value.** A decoder that meets a tag at or above the constructor count, a length that runs past the record, or bytes left over treats the record as malformed. It never publishes a value from it. Under statement 3 this cannot happen to a record that the engine wrote, so it is a failure of the engine's own invariants and not a result ([Two kinds of failure](#two-kinds-of-failure)).

**An integer on the wire is in range, whatever the slot held.** The encoder writes the low bytes of the slot, as many as the width, and the decoder extends them by the sign of the type. A receiver therefore never holds an integer outside its type, also when the sender's image is not the compiler's.

## The schema

The schema section of an image holds one **descriptor** for each message type that the image uses: the mailbox type of each class, the argument type of each spawned class and the type of each route. A descriptor has three parts, and they have different readers: a canonical form, a codec table and five figures ([Bounds](#bounds)). A descriptor is identified by its index in its image, and every instruction that encodes or decodes names one ([One descriptor for each step](#one-descriptor-for-each-step)).

**The canonical form** is a byte string that describes the type and nothing about any image. It is what two apps must agree on. It holds the version of the wire encoding, the qualified name of the message type, and the type as a tree in preorder:

| Node | Content |
|---|---|
| Integer | Width (8, 16, 32 or 64) and whether it is signed |
| `unit`, `bytes`, `pid`, `service` | Nothing more |
| Tuple | The number of components, at least two, then each component |
| Record | The number of fields, at least one, then each label and its type, in label order |
| Datatype | Its qualified name, the number of constructors, at least one, then each constructor's name and its payload type if it has one, in declaration order |

A type abbreviation is written as what it stands for. An instance of a polymorphic datatype is written with its instantiated payloads, so `u32 option` and `u8 option` differ. A name is a byte string of at most 255 bytes, with its length. The codes of the node kinds and the exact bytes are facts of `spec/image`, stated with the schema section in M8.5.

**A form is bounded before anything walks it.** The **nodes** of a form are the nodes of its tree and the constructors of its datatypes: one for each integer, `unit`, `bytes`, `pid`, `service`, tuple, record and datatype, and one for each constructor. Its **depth** counts a node as one level below the tuple, record or constructor that holds it, and a constructor as one level below its datatype. A form has at most 4,096 nodes and at most 32 levels.

The bound is needed because a form writes a datatype out wherever it occurs, so the size of a form is not bounded by the size of the program. Take

```sml
datatype c  = C
datatype d1 = D1 of c * c
datatype d2 = D2 of d1 * d1      (* and so on *)
```

A value of any of these types occupies no slot and no byte, so no limit on slots, objects, words or encoded size sees it. The form of `c` has 2 nodes, that of `d1` has 7, and each further declaration doubles the count and adds 3, so `d9` has 2,557 nodes and `d10` has 5,117: ten short declarations are refused for their nodes, at 32 levels, which the depth still allows. With tuples of ten components in place of pairs the fourth declaration has 23,333 nodes at 14 levels, so a bound on the depth alone would not do. A bound on the nodes alone would not do either: a chain of 4,000 nested records is within it and would ask the verifier for a stack of that length. The locality gate bounds a type at 256 leaves and 4,096 nodes, but its counts stop at the name of a datatype (G5 note, "Leaves"), so they do not bound a form.

The compiler computes the nodes and the depth of a message type from its declarations, each datatype instance once and each count kept with it, with checked arithmetic that stops at the bound. It refuses the type before it builds a form or a table, with a diagnostic that names the type and the count. The verifier counts as it reads, in one loop with a stack of 32 entries and checked arithmetic on every count and length, and refuses a form at its node 4,097 or at its level 33. Its work is bounded by the bytes of the form, which are in the image.

**Two schemas agree when their canonical forms are equal byte for byte.** Binding a route compares them with one comparison (design section 12, "Routes between apps"). That is **wire agreement**, and it is all that two images have in common. Equal forms have equal encodings, so encoded sizes are not compared. Slots, objects and decoded words are not properties of a form. They follow from the representation that each image's own table states and from that image's limit, so two images with equal forms may differ in all three, and neither ever uses the other's. A canonical form that contains `pid` or `service` does not bind, since neither may cross a route.

**The codec table** is what the engine's codec reads, and only the image that carries it uses it. It is the wire form of the type as a sequence of entries, in wire order. Tuples, records, `unit` and a one-constructor datatype that is flat have no entry: on the wire and in slots alike they are their parts, one after another.

| Entry | On the wire | In the value |
|---|---|---|
| Integer, with its width and sign | 1, 2, 4 or 8 bytes | One slot, or two for 8 bytes |
| `bytes` | The length byte and the bytes | A view: reference, bit offset, bit length. Decoding creates a byte object and makes the view of all of it. |
| `pid` | 8 bytes | Two scalar slots |
| `service` | 4 bytes | One scalar slot |
| Datatype, with its constructor count, its representation, where the walk continues behind it, and for each constructor where its entries begin | The tag, when it has more than one constructor, then the entries of the constructor chosen | As its representation says (next table) |
| End mark, after the entries of each constructor: the slots that the constructor leaves unused of a flat datatype's width, and where the walk continues | Nothing | The unused slots. A decode writes zero in them, and the other walks pass over them. |

The entries of a constructor are a **run** of the table. The runs of a datatype follow its entry in constructor order, and a constructor without a payload has none. A datatype entry says where each run begins. Every run ends in an **end mark**, which says where the walk continues: at the entry behind the last run of its datatype. So the codec reaches the constructor it needs without stepping over the others, and leaves it without having remembered where it came from. A walk only moves forward through the table, and it visits one end mark for each datatype entry it visits, or none when the constructor chosen has no run.

The second review asks where a walk continues after a flat constructor (2M1), with

```sml
datatype inner = I of u8 | J of u8 * u8
datatype outer = A of inner | B of u8 * u16
datatype msg   = P of outer * u8
```

`inner` is flat with three slots, `outer` is flat with four, and `msg`, whose payload has five, is boxed. The table of `msg` is, in order: `msg`; `outer`; `inner`; `u8`; the end mark of `I` (one slot unused, continue at the end mark of `A`); `u8`; `u8`; the end mark of `J` (none unused, continue at the end mark of `A`); the end mark of `A` (none unused, continue at the last `u8`); `u8`; `u16`; the end mark of `B` (one unused, continue at the last `u8`); `u8`; the end mark of `P`. Decoding the four bytes of `P (A (I 7), 9)` visits `msg`, `outer`, `inner`, the first `u8`, the end mark of `I`, which writes one zero, the end mark of `A`, the last `u8` and the end mark of `P`: eight positions, in table order, with one cursor on the stack, for `msg`.

A datatype entry states one of four representations, those of design section 6 that take a slot.

| Representation | Slots | Decoding constructor c | What the verifier requires of the entry |
|---|---:|---|---|
| Scalar | 1 | Writes c | Two or more constructors, and none has a run |
| Flat, of width W | W | Writes c, then the slots of the constructor's entries, then zero in each slot that is left of the W | Two or more constructors. W is at most 4. No run makes more than W − 1 slots, and every end mark states the slots its run leaves of them. |
| Nullable reference | 1 | Constructor 0 writes null. Constructor 1 writes the slot of its entry. | Two constructors; the first has no run, and the run of the second is one entry, a boxed datatype |
| Boxed | 1 | With a run: creates an object of the constructor's shape, writes its reference, and writes the slots of the run into its payload. Without: writes the reference of the constructor's singleton in the image. | Next paragraph. A boxed datatype with one constructor has a run. |

So a datatype entry has two or more constructors, and then a tag on the wire, or it is a boxed datatype with one constructor and a payload, and then an object to open. Every other one-constructor datatype is flat and has no entry. This is what bounds a walk ([Why a decoded object is well formed](#why-a-decoded-object-is-well-formed)).

For a boxed constructor that has a run, the entry names its shape. The verifier requires that the shape exists, that it is a constructor's shape whose tag is c (section 6, "Object layout"), that its payload has exactly as many words as the run makes slots, and that its reference bitmap marks a word exactly when the slot written there is a reference. The slots that are references are the first slot of a view, the slot of a boxed datatype and the slot of a nullable reference. All others are scalars. A slot of a flat datatype has the kind of whatever a constructor writes there, and the zero that fills an unused slot agrees with either kind, because the all-zero word is null. For a boxed constructor without a run, the entry names the singleton, and the verifier requires an object of that constructor's shape at that place in the constant segment.

**The table holds no places.** The codec keeps one cursor on the value: the next slot. It starts at the first slot of the message, advances by the slots of each entry and by the unused slots of each end mark, moves into the payload of an object when it creates or follows one, and returns to the slot behind the reference at the end mark of that constructor's run. Where a part of a value lies is therefore a consequence of the order of the entries and of nothing else, and the order is the wire order, which is also the order of slots (section 6: tuple components in position order, record fields in label order, a flat datatype's tag before its payload).

### One descriptor for each step

Wire agreement says that two descriptions put the same bytes on the wire. It says nothing about slots. The second review (2C1) takes

```sml
datatype msg = M of u32 * u32
```

and two descriptions of it that the verifier admits, since it checks a representation and does not derive one:

| Description | Representation | Slots | Words decoded |
|---|---|---:|---:|
| A | Flat, so no entry for `msg`: two integers | 2 | 0 |
| B | Boxed | 1 | 3 |

Both have the same canonical form and the same eight bytes on the wire. If a receive could take its operand span from B and decode by A, admission would check one slot and the step would write two.

**So every instruction that encodes or decodes names one descriptor of its own image, and that descriptor alone gives the step everything local**: the operand span that admission checks against the frame, the room w that the verifier debits from the reservation and that the step checks, the price of a step that writes, and the table that the codec walks. No step reads a slot count from one descriptor and a table from another, because it has only one.

What the step requires of the other side is that it has the same descriptor, which inside one image is a comparison of two indices:

| Instruction | Its descriptor must be |
|---|---|
| A receive, of any form | The descriptor of the mailbox of the process that executes it |
| An operation that registers: a timer, a notification, a completion, a monitor | The descriptor of the mailbox of the process that executes it |
| `send` to a `pid` or to a service of the app | The descriptor of the destination's mailbox |
| `send` to the service of a route | The descriptor that the image declares for the route. Binding has compared its canonical form with that of the destination's mailbox, in the other image. |
| `spawn` | The descriptor of the argument of the class |
| The start step, which no instruction names | It uses the descriptor of the argument of its class |

A step whose descriptor is another is an engine fault of the process that executes it ([Two kinds of failure](#two-kinds-of-failure)), raised before the step writes a word or takes a slot. A typed program cannot produce it, since the compiler emits one descriptor for a type.

Across a route the two sides have two descriptors, and that is as it should be. The sender's step sizes and encodes by the sender's table, which reads the sender's representation. The receiver's step decodes by the receiver's table and into the receiver's representation, within the receiver's w. What joins them is the bytes, and each verified table puts on the wire exactly what its canonical form prescribes. An app whose image describes `msg` as A can send to an app whose image describes it as B.

### What the verifier establishes

The verifier checks a descriptor with one forward walk over its form and its table. Each rule has a name, the failure it prevents, and a forbidden sample that is one edit away from an accepted descriptor and breaks that rule alone. The rules are tried in the order of the table, on the form and then on the table, and the first that fails is the one reported. The names are proposals for `spec/image`.

| Rule | Refuses | Prevents |
|---|---|---|
| `schema_form_malformed` | A form with an unknown node code; a tuple with fewer than two components, a record with no field, a datatype with no constructor; a count, a name or a subtree that leaves the form; bytes left over | A reader that runs outside the form; a tag that no value can have; two spellings of `unit` |
| `schema_form_too_large` | A form with more than 4,096 nodes or more than 32 levels | A stack in the verifier that grows with the image; a descriptor whose reading time and table positions have no stated bound; a verifier that admits what the compiler refuses to build |
| `schema_table_malformed` | An entry of an unknown kind; a count, the start of a run or the continuation of a datatype or of an end mark that leaves the table or is not where the walk arrives; a tag width other than the one the constructor count gives | A walk that reads outside the table or does not end |
| `schema_wire_differs` | A table whose entries are not those that its canonical form prescribes: another width or sign, another constructor count, an entry under another constructor, an entry missing or added. A one-constructor datatype of the form matches a boxed entry or no entry. | An image that is bound by one form and sends another. The comparison is of trees, so `A of u8 \| B of u16` and `A of u8 * u16 \| B` differ although their entries read the same in a row. |
| `schema_representation_invalid` | The requirements of the scalar, flat and nullable rows above; an end mark whose unused slots are not what its run leaves of the width; a datatype entry with one constructor that is not boxed or has no run | A value that occupies other slots than its entry says; an entry that reads no byte and opens no object, which the bound on a walk excludes (2H3) |
| `schema_shape_differs` | The requirements of a boxed constructor with a run | An object with a word that is never written, or with a reference word that holds a scalar |
| `schema_singleton_invalid` | The requirement of a boxed constructor without a run | A reference to something that is not an object |
| `schema_figure_differs` | A recorded figure that is not the one the verifier derives from the table ([Bounds](#bounds)) | A receive, a spawn or an admission check that relies on a number the image chose |
| `schema_not_sendable` | A type with more than ten slots, more than eight objects, more than 128 words, or no value within the app's limit | A destination span, a codec stack or a step larger than the design allows |

The table nests no deeper than its form, so the stack of 32 serves the walk over both.

The verifier does not choose a representation and does not know the layout algorithm. It checks that the representation the table states is one that the collector and the codec can rely on. If that is not the representation `spec/layout` gives the type, the table and the code of the same image disagree about slots in a frame: the step fills the span that its descriptor gives, and other instructions of the function read those slots as something else. That is a defect of the compiler and is caught by the differential tests; it is the subject of the typed verifier (design section 18), like the agreement of any other instruction's results with the root maps. It cannot make an object ill-formed, and it cannot make a step write outside its span.

### Decisions and reasons

**Equality of content, not of a digest.** The design asks for it ("not just a hash of a shape"), and a byte comparison at admission is cheaper to get right than a digest and cannot collide.

**Names are part of the form.** Renaming a constructor or a field, or reordering constructors, breaks a binding. Two apps that agree on a shape by accident do not agree on a protocol.

**Between images agreement is of forms; inside an image it is identity.** *Rejected:* a receive that tests whether the schema it names agrees with the schema of its mailbox, by their forms. Descriptions A and B above agree, and the step would write two slots where admission checked one. *Rejected:* a verifier rule that an image holds one descriptor for a form. The identity test already confines a second one to an engine fault of the process that mixes them, and a rule would add a comparison of every pair of forms to prevent nothing more.

**The form is written out, and bounded.** *Rejected:* a form that defines each datatype once and refers to it by number. Its size would follow the program, and no bound on nodes would be needed. But the codec table would have to share runs in the same way, or be as large as the written-out form, and a shared run does not know where it continues: every datatype a walk is inside, flat ones included, would need a return on a stack, some 35 entries in place of eight, and the table would not be read forward only. The bound costs one count in the compiler and one counter in the verifier, and refuses types that nobody sends.

**A run says where it ends.** *Rejected:* a stack entry for every datatype that a walk is inside, popped when a counter of its entries runs out. Flat datatypes nest three deep between two boxed ones, so the stack would grow from eight entries to about 35 and every entry of every walk would count against the innermost. An end mark is one entry of the table, checked once by the verifier, and visited once.

**The canonical form and the codec table are separate.** *Rejected:* one table of nodes that carries both names and places, compared field by field at binding. The codec would step over names and over wrapper nodes that have no wire form on every message, and binding would need a comparison routine that knows which fields to ignore. With two parts the comparison is one call, and the codec table holds only what a walk uses.

**No places.** *Rejected:* a place in the representation for every entry, checked one by one against the slot width and the shape. Each place can be in range while two entries share a word and another word is never written: `Pair of bytes * bytes` has a payload of six words, and a table that puts both views in words 0 to 2 leaves a reference word of the object unwritten (C2). Preventing that needs a check that the places of every object cover it exactly once along every choice of constructors. With a cursor there is nothing to cover: a constructor's entries fill its payload in order, and the verifier compares one count and one bitmap.

**The verifier checks a representation and does not derive one.** *Rejected:* a verifier that computes the layout from the canonical form and compares. The algorithm of section 6 would then exist in OCaml and in C, kept in step by hand. What safety needs is less than the layout: that slots add up, that an object is filled, that reference words hold references, and that the step which fills a span is the step whose span was checked.

**Figures are recorded and compared.** The engine reads the figures at every receive and at admission, so they are in the image. The verifier derives each from the table and refuses a descriptor that states another, so none is the image's to choose.

## Bounds

A message type is used under a limit L: the `max_message_bytes` of the app whose mailbox takes it, at most 256. For each descriptor, that of a mailbox type and that of the argument type of a spawned class alike, the schema records five figures.

| Figure | Definition | Who relies on it |
|---|---|---|
| Slots, s | The slots of a value of the type | The operand span of every step that names the descriptor, and the argument words that a start step writes |
| Smallest encoding, m | The fewest bytes any value encodes to. Every `bytes` field is empty and contributes its length byte. | Admission: the type has a value within the limit |
| Largest encoding, e | The most bytes a value encodes to, for a type with no `bytes` field. A type with one has no e, and its messages are limited by L. | Binding of a route, the size of a mailbox, and the price of a step that writes |
| Objects | The most objects that decoding one value creates: one for each `bytes` field and one for each boxed constructor with a payload | The codec's stack of open objects, and the bound on the entries of a walk |
| Words, w | A bound on the words those objects occupy, headers included | The room of a receive |

**The bound w.** A value is built with one constructor of each datatype it passes through. Take any such choice of constructors, whether or not a message can carry a value of it. Let o be the words of its boxed objects, headers included, k the number of its `bytes` fields, and f its encoded size when every `bytes` field is empty. A byte object is a header, a count word and its bytes rounded up to words (section 6). In a message of at most L bytes the `bytes` fields of this choice hold at most L − f bytes together, and k fields round up by at most 3 bytes each. The **amount** of the choice is

    o                                      when k = 0
    o + 2k + floor((L - f + 3k) / 4)       when k > 0

where the division rounds toward minus infinity. **w is the largest amount over all choices, and zero if that is negative.**

A value that fits a message occupies at most the amount of its choice, so w is never below what a value needs. It can be above it in two ways. The rounding of byte objects is counted in full, also when few bytes are left for them. And a choice counts whether or not any message can carry it. The second review's example is `Stop | Pair of bytes * u32` under a limit of 5: `Pair` has o = 5, k = 1 and f = 6, so no message carries it, and its amount is 5 + 2 + ⌊(5 − 6 + 3)/4⌋ = 7. The figure is 7 where the only value that can be sent needs none (2H1). That is deliberate: it is what makes the definition and the calculation one number ([Decisions and reasons](#decisions-and-reasons-2)).

The figure is computed in one pass over the type, without listing the choices. Each part of the type carries three values, each of them a signed integer or absent: A, the most object words of a choice with no `bytes` field; D, the most of 4o − f for such a choice; and C, the most of 4o + 11k − f for a choice with a `bytes` field. A value is absent when the part has no choice of that kind, and an absent value enters no sum and no maximum. Nothing is clamped on the way: D is negative for every part that holds only integers, and it must stay so.

| Part | A | D | C |
|---|---|---|---|
| Integer of b bytes; `pid`, with b = 8; `service`, with b = 4 | 0 | −b | Absent |
| `unit` | 0 | 0 | Absent |
| `bytes` | Absent | Absent | 10 |
| A sequence of two parts: a tuple, a record, a payload | A₁ + A₂ | D₁ + D₂ | The largest of C₁ + C₂, C₁ + D₂ and D₁ + C₂ |
| Datatype with a tag of t bytes | The largest A of its constructors | The largest D of its constructors, less t | The largest C of its constructors, less t |

A constructor has the values of its payload, and 0, 0 and absent when it has none. A boxed constructor with a payload first adds the words q of its object to A, and 4q to D and to C. Then w is the largest of 0, A and ⌊(L + C)/4⌋, leaving out what is absent. This is the definition: o + 2k + ⌊(L − f + 3k)/4⌋ equals ⌊(L + 4o + 11k − f)/4⌋, and rounding down keeps the order of the choices. The other four figures are sums over a sequence and a largest or smallest over the constructors. The rules are relations of `spec/layout`, and the compiler and the verifier are each tested against its vectors.

| Message type | L | s | Objects | w |
|---|---:|---:|---:|---:|
| `FrameReady \| Stop` | any | 1 | 0 | 0 |
| `Summary of {flags : u8, t : i16, peak : u32}` | any | 3 | 0 | 0 |
| `Empty \| Stats of u32 * u32 * u32` | any | 4 | 0 | 0 |
| `Data of bytes \| Stop` | 64 | 4 | 1 | 2 + ⌊(64 − 2 + 3)/4⌋ = 18 |
| `Data of bytes \| Stop` | 256 | 4 | 1 | 2 + ⌊(256 − 2 + 3)/4⌋ = 66 |
| `Empty \| Pair of bytes * u32` | 64 | 1 | 2 | 5 + 2 + ⌊(64 − 6 + 3)/4⌋ = 22, which the largest value needs |
| `Stop \| Pair of bytes * u32` | 5 | 1 | 2 | 5 + 2 + ⌊(5 − 6 + 3)/4⌋ = 7, where a value needs 0 |
| `Wide` of 64 `u8` fields `\| Blob of bytes` | 256 | 1 | 2 | The larger of 65 for `Wide` and 4 + 2 + ⌊(256 − 2 + 3)/4⌋ = 70 for `Blob`: 70 |
| `Stop \| Big` of `bytes` and 123 `u8` fields | 124 | 1 | 2 | 127 + 2 + ⌊(124 − 125 + 3)/4⌋ = 129, where a value needs 0. Refused for its words. |
| `bytes * bytes` | 256 | 6 | 2 | 4 + ⌊(256 − 2 + 6)/4⌋ = 69 |
| Nine datatypes `Cn of t(n−1) * u8 * u8 * u8`, from `C1 of u8 * u8 * u8 * u8` | any | 1 | 9 | 45. Refused for its objects. |
| A tuple of 256 `u8` | 256 | 256 | 0 | 0. Refused for its slots. |
| `bytes * u64 * u64` | 1 | 7 | 1 | m = 17. Refused: no value within the limit. |
| `d10` of [The schema](#the-schema) | any | 0 | 0 | 0. Refused for the 5,117 nodes of its form. |

**A type is sendable under L only if its canonical form has at most 4,096 nodes and 32 levels, a value of it has at most ten slots and at most eight objects, w is at most 128 words, which is 512 bytes, and m is at most L.**

- *Nodes and levels.* They bound the form and the table before anything builds or walks them ([The schema](#the-schema)).
- *Ten slots.* The slots of a message are argument words of `send` and result words of a receive, and a call passes and returns at most 12 words (design section 9). `send` passes the two slots of a `pid` beside the message, which leaves ten. Without this limit a tuple of 256 `u8` has no object and no decoded word, passes the other limits, and is a message that no function could take or return. A wider group is declared as a datatype, as section 9 says of every such group, and is then one slot and an object.
- *Eight objects.* This bounds the boxed objects that the codec has open at once, so the codec needs no recursion and no stack that grows with the type: a constructor nested inside eight others is a ninth object. It also bounds the entries that a walk visits beyond the bytes it reads ([Work](#work)).
- *128 words.* This is the room a receive must find, and with the slots it bounds the words that one step writes.
- *m at most L.* This excludes a mailbox to which nothing could ever be sent.

The limits on objects and words are the two that the design gives a message so that it fits one step. The limits on the form, on slots and on m are this gate's.

**No figure is trusted.** The compiler computes the five figures and writes them in the descriptor. The verifier computes them again from the codec table and the limit in the image, and refuses a descriptor that states another (`schema_figure_differs`). The engine's own checks stay all the same, because they cost a comparison each and do not depend on a figure being right: the decoder counts the words it creates against the room, the stack of open objects tests its index at every push, and `spawn` tests the record against the ring ([Spawn](#spawn)). When host policy grants an app a lower limit than its image was compiled for, w was computed for the higher one and is generous, the price r below is computed from the limit that was granted, and admission tests m against that limit.

### The price of a step

The engine asks a worker for the cost of its pending unit before it runs it, and under design section 11 it asks again whenever another unit or a host call may have changed the answer. Asking is not charged, and it lies in the stretch of work between two polls that the stop bound of design section 16 counts. **So the price of every step of this note is known from one word, and nothing is walked to learn it.**

| Step | Price | Known from |
|---|---|---|
| A receive step that takes an item of n bytes; the start step, which takes the argument record | 2 + ⌈n/32⌉ | The length in the first word of the record at the head, or in the registration slot that the marker at the head names |
| A receive step that removes a dead marker, waits or times out | 1 | The head of the ring |
| `send`, `spawn`, an operation that registers | r = 2 + ⌈M/32⌉ | The instruction's descriptor |

M is the **largest message** of a descriptor: the smaller of L and e, and L for a type with a `bytes` field. Both formulas are the message row of cost profile 1 (design section 11), at the bytes of the record and at the bytes of the largest message, so a price is from 2 to 10. r is not a sixth figure. The engine computes it from e and the limit when it admits the image.

| Descriptor | L | M | r |
|---|---:|---:|---:|
| `unit` | any | 0 | 2 |
| `FrameReady \| Stop` | any | 1 | 3 |
| `Summary of {flags : u8, t : i16, peak : u32}` | any | 7 | 3 |
| `Empty \| Stats of u32 * u32 * u32` | any | 13 | 3 |
| `Data of bytes \| Stop` | 64 | 64 | 4 |
| `Data of bytes \| Stop` | 256 | 256 | 10 |

**The price of a pending receive can change, and only upward** (2H2). A process is paused before its receive with an empty ring, and its pending step, the wait, costs 1. The host posts a 256-byte message before the next run, and the same pending step costs 10. A dead marker at the head, removed for 1, becomes a delivery when a firing into its slot revives it. Nothing else changes the price: a message at the head stays there until its owner takes it, the registration of a pending marker keeps its bytes, and only the owner cancels. Design section 11 has the rule for this: a cost holds for the state it was asked in, the engine uses a cost only from the worker's answer in the call just before, and otherwise it asks. A turn that was saved with credit for the wait, and whose pending step has become a delivery above that credit, ends by the ordinary rule for a pending unit that does not fit. What asking reads is the first word of the head record and, for a marker, the length in its slot.

**A step that writes is priced by its type.** A price by the value needs the sizing walk before the step can be charged. Each time the engine asked for the cost of a pending `send` it would then walk the value, up to 265 entries, without charge, and it would do so again for every rejected send. With the price of the descriptor the walk runs once, inside the step that paid for it, and a `send` costs the same whatever the value and whatever the outcome.

**What that costs.** A `send` of a short message pays for the longest of its type. For a type without a `bytes` field, M is the type's own largest encoding and r is 3 for anything up to 32 bytes, which is what a price by the value would be, or one more. For a type with a `bytes` field, M is the app's limit: r is 4 under a limit of 64 and 10 under a limit of 256, also for a message of two bytes. `max_message_bytes` is the key that lowers it, as it lowers the room. Fuel limits work and does not measure it, and the cost floor of section 11 asks that a step costs at least its worst case, which for the sizing walk is the largest message.

### Decisions and reasons

**The bound follows the choices of constructors.** *Rejected:* taking the most object words, the most `bytes` fields and the smallest encoding each over all values, and combining the three. The result is safe, but the three need not belong to one value. For `Wide | Blob` above it gives 65 + ⌊(256 − 2 + 3)/4⌋ = 129 words and refuses a type whose largest value has 70 (M2). The pass over the type costs three additions and a comparison per part in place of one.

**Every choice counts, whether or not a message can carry it.** *Rejected:* leaving out a choice whose f is above L, as a definition by values would. The pass would have to carry the encoded size of every choice to know which ones fit, and there are as many sizes as choices. *Rejected:* leaving out only a constructor whose own smallest encoding is above L. It gives 0 and a sendable type for the two examples of the table, but it is a third definition and a second pass, and it is still above the need for parts that are too large only together. The figure is above the need only for a type that declares a constructor which its app can never send. The remedy is in the program, to drop the constructor or raise the limit, and the diagnostic names the constructor.

**A step that writes is priced by its type, and a step that takes by its record.** *Rejected:* a `send` priced by its value. The walk that finds the size would be made without charge whenever the engine asks, and a higher charge afterward does not shorten a walk that has already been made. *Rejected:* a receive priced by its type as well, so that no price ever changes. It is one rule in place of two, but design section 11 has the rule for a cost that changes, the length of a record is in its first word, and a wait and the removal of a dead marker would cost as much as the largest delivery. *Rejected:* a receive in two kinds of step, a look that costs 1 and claims the head, and a delivery priced by the claimed head. It adds a bit of mailbox state, the invariant that a claimed head stays the head, and one fuel to every receive, for a price that stays, which nothing needs.

## The codec

The engine encodes and decodes. No code of an app writes or reads the bytes of a mailbox.

```text
size(table, value) -> n                                // used first by send, spawn and registration
encode(table, value in slots and objects) -> bytes     // the same walk, writing
decode(table, bytes, room) -> value in slots and objects    // used by the receive step and the start step
```

All three are one loop over the codec table of the step's descriptor. The loop holds its position in the table, its position in the bytes, the cursor on the value, and a stack of at most eight cursors: one for each boxed constructor it is inside, to return to at the end mark of that constructor's run. It holds nothing for a flat datatype, because the end mark of a run says how many slots are left and where the table continues ([The schema](#the-schema)). A byte object is created or read in one action and never enters the stack.

**Sizing makes every check of the value.** `size` reads constructor tags and the lengths of byte fields and adds the fixed widths. It reads no payload byte. It follows every reference that `encode` will follow, and checks each as an instruction would (section 9): the reference denotes an object in the process's own block or in the image; for a boxed datatype the object's shape is one that the entry gives a constructor, which is how the constructor is found; a tag read from a slot is below the constructor count; a view is byte-aligned and lies inside the bytes of its owner, by the one function that maps an owner to its bytes, with a loan's generation and length tested first. It stops as soon as the sum passes the limit of the sender's app, and reports the value as oversized. `encode` then walks the same value, which nothing has changed in between, so it cannot fail.

**What decoding checks.** A tag is below the constructor count. A length stays inside the record. The record is used up exactly when the table is. Before an object is created, the words used so far plus its size do not exceed the room. Before a cursor is pushed, the stack is not full.

### Why a decoded object is well formed

For any table that the verifier admits and any bytes whatever:

1. The size of an object is known before a word of it is written: from its shape, which the verifier has checked to exist, or from the length byte of a `bytes` field, which was tested against the record. The decoder tests the size against the room first. So every word written lies in the room.
2. The payload of a boxed object is written by the entries of one run, in order from its first word. The verifier has checked that these entries make exactly the payload's words, and a flat datatype inside always writes its whole width, with zero in the slots that its end mark counts. So every word of the payload is written, once.
3. A word that the shape marks as a reference receives null, the reference of an object that this decode has created inside the room, or the reference of a singleton that the verifier has checked. A word that the shape marks as a scalar receives a scalar.
4. A byte object receives its header, its count and its bytes, padded with zeros, in the action that creates it.
5. The step advances the free offset, or the bump offset, past the objects only after the record has been used up exactly. Up to that moment the objects lie beyond the offset, where nothing that walks memory looks (section 6).

So when the objects become visible, each has a valid header and every reference word in it is null or valid. If the decoder stops at a failed check, nothing has been published: the offset has not moved and the record is still in the ring. Words in the room and in the destination slots may have been written, and nothing outside them.

6. Every entry reads at least one byte of the record or opens an object. An integer, a `bytes`, a `pid` and a `service` read bytes. A datatype with two or more constructors reads its tag. A datatype with one constructor has an entry only when it is boxed and has a run, and then it opens an object (`schema_representation_invalid`). So a decode that succeeds visits at most n + 8 entries for a record of n bytes, and at most as many end marks as datatype entries. A decode that stops at a failed check has visited at most one entry more: the one whose check failed before it read a byte.

The second review's counterexample to the bound is the reason for the rule on one-constructor datatypes (2H3). `datatype z = Z`, described as a boxed datatype whose one constructor is a singleton, would have an entry that reads no byte, opens no object and writes one slot; ten of them in a tuple would be ten entries for a record of no bytes. The layout of section 6 never gives that representation, since a one-constructor datatype without a payload occupies no slot, and the verifier refuses a table that states it.

### Work

| Walk | Entries visited | Bytes and words moved |
|---|---|---|
| `size` of a value of any size, under a limit L | At most L + 9, so at most 265: after L entries that add a byte and eight that open an object, the next one passes the limit or fails a check, and either ends the walk | None |
| `encode` of a message of n bytes | At most n + 8 | n bytes written |
| `decode` of a record of n bytes | At most n + 8, and one more when it fails | n bytes read; at most w + s words written, the zeros of unused flat slots included |

Each walk also visits at most one end mark for each datatype entry. This is the bound on the work of a message that N17 asked for. It does not depend on how deeply the type is nested in tuples, records and one-constructor datatypes that are flat, which have no entry. The work of a decode is bounded by words as well as by bytes, because a short encoding can select constructors with many slots: 31 one-byte tags can create 125 words. Whether a step of that size fits the service target of section 16 is a measurement ([Tracker items](#tracker-items)).

### Two kinds of failure

A failure that only a wrong image can cause is an **engine fault of the process** that executed the step. It ends that process as any fault of design section 4 does, is reported, and touches nothing else. These are: a step whose descriptor is not the one that [One descriptor for each step](#one-descriptor-for-each-step) requires, be it a `send`, a `spawn`, a receive or an operation that registers; a value that fails a check of the sizing walk; and a receive whose room is not there in the heap. Each is raised before the step writes a word or takes a slot, a timer, a request or a block.

A failure that no image can cause is a **failure of the engine's own invariants**: a record in a ring that does not decode, or that decodes to more than the room although its table is verified. Its handling belongs to gate G8b. This note requires two things of it. Such a decode publishes nothing. And the process does not run again and is not collected: its destination slots may hold references to objects that were never published, and a collection that took them for roots would walk unfinished memory. Ending the process, at the least, is therefore part of whatever G8b decides.

### Decisions and reasons

**One codec in the engine, driven by tables.** *Rejected:* encoders and decoders generated as bytecode for each type. A generated encoder cannot write into another process's ring over several steps, so it would encode into scratch memory of the sender and a second step would copy the result: two copies and a memory need in the sender, where the design promises one copy and no allocation. A generated decoder would parse whatever a peer's generated encoder wrote, so a compiler defect in one app could fault a process of another. The firmware's C endpoints (design section 14) need an encoder that is not bytecode in any case. With one codec the plan's "generated encoders and decoders" (M8.5) are generated tables.

**A stack of eight, tested at every push.** The stack holds what the walk needs to leave a boxed constructor: where its parent continues in the value. The sender's objects cannot hold that, since they may be constants of the image or bytes of a loan. Eight entries suffice because a constructor inside eight open ones would be a ninth object, and the verifier derives the count of objects itself. The test at the push is what protects the array if that derivation is ever wrong. *Rejected:* an array indexed by the count that the schema records. Nine nested constructors with a recorded count of eight pass every check of sizes and write a ninth entry (C1).

## The mailbox

### Records

The ring is `mailbox_bytes` long, a multiple of four. A record is a whole number of words. Words are little-endian.

| Record | Words | Content |
|---|---:|---|
| Message | 3 + ⌈n/4⌉ | Word 0: the kind, the encoded length n and the sender's identity. Words 1 and 2: the arrival time, the 64 bits of the engine's clock. Then the n encoded bytes, with zero bytes up to the next word. |
| Marker | 1 | The kind and the number of a registration slot |
| Argument | 3 + ⌈n/4⌉ | As a message, with the time of the `spawn` as its arrival time. It is the argument of `spawn` and only ever the first record of a new process ([Spawn](#spawn)). |

A message of n bytes occupies 12 + 4⌈n/4⌉ bytes. A message with no bytes, such as `unit`, occupies 12, the seven-byte summary 20, a 64-byte message 76, a 256-byte message 268. A record may wrap around the end of the ring at any word boundary; a word never does, because the ring is a whole number of words. Word 0 keeps the kind in its low two bits, with zero meaning no record. The layout of the rest of word 0 is the implementation's, since no other component reads the ring except through the engine's accessors.

**The sender's identity** is a number from 1 to 65,535, never zero. It is the identity that the firmware catalog gives the sending app or host endpoint, and a message from a process of the receiver's own app carries that app's. `Peer` reports it as a `u32`. The engine vouches for that much and no more. A protocol in which a receiver must know which process of its app sent a message has the sender put its `pid` in the message; that `pid` is the sender's statement, and any process of the app that holds the `pid` can make it. The numbering belongs to the admission gate (G8a).

### State and invariants

Beside the ring and the registration slots, a mailbox holds four numbers: `head`, the offset of the first record; `used`, the bytes of all records; `message_bytes`, the bytes of message and argument records; and `messages`, their count. R is the number of registration slots the class configures and B is `mailbox_bytes`.

The invariants below are those of the mailbox of a live slot. From the end of a process to the last step of its cleanup nothing reads its mailbox but the cleanup, and nothing is claimed of it in between. The cleanup leaves the state of an empty slot: an empty ring, the four numbers zero, and every registration slot as it was when the app was loaded ([Cleanup](#cleanup)).

| Invariant | Holds because |
|---|---|
| `message_bytes` ≤ B − 4R | `send` and `spawn` are the only steps that add to it, and they test it |
| `used` = `message_bytes` + 4 × (slots whose state has a marker in the ring) ≤ B | A firing appends a marker only when the slot's state has none, and there are R slots |
| The `used` bytes from `head` are a sequence of whole records, and every marker names a slot whose state has a marker, one marker per such slot | Records are appended whole and removed whole, at the two ends |
| Every message record is the wire form of a value of this mailbox's type, under the canonical form of its descriptor, and at most L bytes long | `send` is the only step that writes one. It encodes by a verified table whose canonical form is that one, which is the mailbox's own descriptor inside the app and the route's across a route, and it checks the limit. |
| A process that waits in a receive has `used` = 0 | The receive step waits only when it finds no record, and it removes every record it finds |

Admission adds three checks that make the first invariant useful. The smallest encoding m of the mailbox's type is at most L. B − 4R is at least 12 + 4⌈M/4⌉, the record of the largest message M that the type and the limit allow ([The price of a step](#the-price-of-a-step)); so a message that is not `TooLarge` always fits an empty mailbox. And `registrations` is at most 256, so a slot number fits the token ([Tokens](#tokens)). The figures m and e are those the verifier has derived.

### Operations and their cost

Costs are counted against the least that the operation could do. The fuel of a messaging step is its price ([The price of a step](#the-price-of-a-step)): r is the price of a step that writes, by its descriptor. The rows this note adds to cost profile 1 are listed under [Tracker items](#tracker-items).

| Operation | Passes, copies and allocations | Least needed, and the difference |
|---|---|---|
| `send`, any outcome | One sizing walk that reads tags and byte lengths and no payload. Fuel r, whatever the value and the outcome. | The sizing walk is what lets `TooLarge` and `Full` be found with nothing written. A short message pays the price of the longest. |
| `send`, success | One encoding walk. Every payload byte is read once and written once, into the receiver's ring. No allocation, no intermediate buffer. Three header words. | One copy. Isolation requires it, and this is where it happens. |
| Receive step, delivery | One decoding walk. Every payload byte is read once and every word of the result written once. Allocations: the message's objects, none for a type with w = 0. No measuring pass and no separate validation pass. Fuel 2 + ⌈n/32⌉ for an item of n bytes. | One copy. |
| Receive step, dead marker | One record removed and one slot state changed. Fuel 1. | Nothing, if dead markers did not exist. One is left by each cancellation of a pending registration, so the owner pays for what it canceled. |
| Receive step, empty ring | The process waits, or `receiveBy` takes its timeout branch. Fuel 1. | — |
| Register | The lowest free slot, found in a bitmap of the R slot states, which is at most eight words. One sizing walk and one encoding walk into the slot. One copy, no allocation. Fuel r. | One copy: the slot must own the bytes, because the value may be local. |
| Firing | A state change, a count, a time; a marker of four bytes when the slot has none in the ring. One transition for a timer that is any number of periods late. Service work. | The same. |
| Cancel | A state change and the removal of the link to the source, which is stopped. A fixed cost. | The same. |
| Delivery of a registration | As a delivery, decoding from the slot. A repeating registration keeps its bytes. | One copy. |
| `spawn` | As a `send` of the argument into the new process's ring, and the slot's control fields. The slot is taken from the head of the class's list of empty slots, with no search. Fuel r of the argument's descriptor. | One copy. |
| Start of a process, the clearing | Every word of the frame stack written once, in steps of at most 16 words, in the new process's turns. | The words that the previous process of the slot wrote. Clearing only those is a recorded idea. |
| Start step of a spawned process | As a delivery of the argument record: fuel 2 + ⌈n/32⌉ for its n bytes. | None: this is a second copy of the argument. A direct copy from parent to child would be a third routine beside encode and decode, used by `spawn` alone. |
| End of a process, the detachment | One state change, the generation, the time alive, and the restart decision, which reads at most 16 values. | The same. |
| End of a process, the marks | Each region and scope mark removed once, innermost first. Mandatory service work. | The same. |
| End of a process, the cleanup | In steps of at most 8 slots that are charged to its app. The monitors on it found among the app's registration slots; its registrations cleared and its requests released; `messages` and the pending slots counted as discarded. The ring's contents are not walked. | The monitor search could be avoided by a list of watchers in each process; see [Registrations](#registrations). |
| A halt of an app | One change of the app's state and generation. Its process slots are then visited by mandatory tranches of at most 8 slots, at 1 + the slots visited (design section 11). | The same: no step and no host call does work in proportion to the app's slots. |
| A start of an app | One change of the app's state. Each slot of its started classes then becomes live by a unit of its own, of 1 fuel, in the app's turns. | The same. |
| Health read | For each live process, a look at its R slots and at no more than R + 1 record headers from the head of its ring. Nothing is decoded or removed. | The same order. |

### Send

`send` is one step, and it costs r.

1. Find the encoded size n with `size`, by the table of the instruction's descriptor. The walk makes every check of the value. A value above the limit of the sender's app is oversized, and the walk stops there.
2. Resolve the destination. A `pid` that names no slot of the app, whose slot is not live or whose generation is not that of the slot; a service with no live process; an app that is not running; and a revoked route give `Closed`.
3. If the value is oversized, or n is above the limit of the destination's app, `TooLarge`.
4. If `message_bytes` + 12 + 4⌈n/4⌉ is above B − 4R, `Full`.
5. Encode into the ring at the tail, write the three header words, add to `used`, `message_bytes` and `messages`. If the receiver waits, make it ready.

A send whose descriptor is not the one that its destination requires ([One descriptor for each step](#one-descriptor-for-each-step)) is an engine fault of the sender, found in step 2. A typed program cannot produce it.

**The charge does not depend on the value or on the outcome.** A failed send costs what the same instruction costs when it succeeds, so a process cannot probe a full mailbox for less than it pays to fill it, and the cost profile has one row. *Rejected:* a cheaper `Closed`. It would need the destination before the price, and two rows.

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

A count saturates at 65,535. A firing names a token, and a firing whose token is not that of the slot's current registration changes nothing.

A marker is **dead** when its slot is in one of the two states "marker in the ring" that are not pending. A dead marker of an idle slot becomes live again if the slot fires before the marker reaches the head.

The slot also holds the registration's generation, its count, the time of the firing that made it pending, its source (a timer's deadline and period, a device, the identity of a request, or a watched `pid`) and the encoded message with its length. The initial state of a slot, which it has when the app is loaded and again after the cleanup of every process that used it, is free, without a marker, at generation zero.

### Registering

An operation that registers is one step, and like `send` it decides before it acts. It costs r, the price of the mailbox's descriptor.

1. The instruction's descriptor is the descriptor of the mailbox of the process that executes it. Otherwise the step is an engine fault of that process ([One descriptor for each step](#one-descriptor-for-each-step)). Admission has checked the s slots of the message, which the instruction reads, against the frame, with s from the same descriptor.
2. Find the encoded size of the message with `size`, which makes every check of the value. A message above L is a `Quota` fault (design section 4).
3. Find the lowest-numbered slot in either free state. With none it is a `Quota` fault.
4. Make the checks that the source needs. For a timer, a notification and a monitor there are none. For an asynchronous import they are the checks of its submission (design section 13), which can decline, with `Busy` for one, and then the operation returns that result.
5. Act: encode the message into the slot, which holds L bytes; take what the source needs and link it to the slot; make the slot idle, keeping its marker if it has one.

Steps 1 to 4 change nothing. A registering operation that faults or declines has therefore taken no registration slot, no timer, no request, no transfer record and no block, and one that acts cannot fail.

A mailbox of type `u32` and a hand-assembled `Timer.after` that names the descriptor of `unit` is the second review's case (2H4). Without step 1 the slot would hold no byte, and the delivery would read four from it. With it the step faults before anything is stored, so the bytes in a registration slot are the wire form of a value of the mailbox's type, as the bytes of a message record are, and the argument that a receive always completes covers both ([The room a receive needs](#the-room-a-receive-needs)).

**A timer fires in one transition, however late.** When the engine serves a repeating timer with deadline d and period p at clock reading t, with d ≤ t, it fires the registration once with k = 1 + ⌊(t − d)/p⌋ ticks and sets the deadline to d + k × p, which is the first one after t. A timer with a period of 10 ms that is first served at 35 ms fires with three ticks, is delivered with a count of 3, so `missed` is 2, and is next due at 40 ms. The work does not grow with the time the engine slept. A period is at least one tick of the engine's clock: `Timer.every` takes a period of zero as one tick, so the division is defined and a timer cannot be due again at the reading that served it. Deadlines are kept in the full width of the clock.

**Timers are served in one order.** The source of timers serves what is due by deadline, then by app slot, process slot and registration slot (design section 11), so two timers that are due at one observation fire in the same order in every run. A repeating timer stands in that order at its next deadline, the one that its last service set. The deadline of a `receiveBy` is a timer of the waiting process with the position 256, one above the last registration slot a class can have: a registration of the same process that is due at the same clock value fires first, and the process then finds its message and not a timeout. The time of a slot in backoff has the position 257, and the time of a halted app stands after every timer of that app with the same deadline ([Restart](#restart)).

**A timer whose process has gone is served once.** The timer structure orders registration slots by deadline, and a slot is in it or not. When the engine serves a timer and finds that the slot of its process is not live or has another generation, it takes the slot out of the structure and fires nothing. A repeating timer of a process that has ended therefore costs one tranche of service work, and not one in every period until the cleanup reaches it. The cleanup's removal of a slot that is already out does nothing.

### Tokens

A token is 32 bits: the slot number in the low 8 and the slot's generation in the other 24. The generation advances by one each time a registration in the slot ends, by cancellation or by the delivery of one that fires once. It is zero at the start of every incarnation, because the cleanup of the previous one returned the slot to its initial state.

**A token is a number that means something to one incarnation only.** It is not a capability and the engine does not treat it as one. A process can put a token in a message like any `u32`, and a restarted process is given the same numbers as its predecessor, since its generations start at zero again. Canceling by a number that names no current registration of the calling process changes nothing. Canceling by a number that names a current registration of the calling process cancels that one, wherever the number came from: the first token of a restarted process has the bits of the first token of its predecessor, and the engine has nothing to tell them apart by. What the engine does keep apart is its own references. A source's reference to a registration carries the generation of the process as well, and a firing of an earlier incarnation is ignored on that, before any token is looked at (section 13).

**The generation wraps after 2²⁴ registrations in one slot**, which is 4.7 hours at a thousand a second. Wrapping is safe for the engine because of one rule: nothing in the engine holds a token after the registration it names has ended. The slot owns the link to its source, and ending the registration removes the link before the generation advances (next subsection). So when a generation comes round again, the only copy of the old token is one that the process itself kept. Using it is that process's own error, and it can act on a later registration of the same process and on nothing else. This is the rule section 13 states for request handles.

The generation check on a firing stays, although under this rule no stale firing should arrive. It is one comparison, and it makes a source that fails to remove its link harmless except once in 2²⁴.

*Rejected:* retiring a slot when its generation is used up, as a process slot is retired. A process that sets one timer per request would lose its slots after some hours and fault with `Quota`. *Rejected:* skipping the values that something still names, as a request generation does. It needs a list of who can hold a token, and the rule above makes that list empty. *Rejected:* a split of 16 and 16 bits. It allows 65,536 slots, which no process needs, and wraps in about a minute at the same rate. *Rejected:* a token of 64 bits. It changes the `origin` datatype and every registration function for a hazard that is confined to the process that causes it.

### The end of a registration

A registration ends in one of three ways. One function performs all three, and nothing else frees a slot.

| Way | When | The slot | The source |
|---|---|---|---|
| Delivered | The message of a registration that fires once is delivered | Free. The generation advances. | The link is removed, and the source is left as it is. A timer that fired once is spent. A monitor's incarnation has ended. A request keeps its result until the program observes it through its handle. |
| Canceled | The program cancels by the token | Free, or free with its marker in the ring. The generation advances. A pending firing is discarded, and the function reports that it was. | The link is removed, and the source is stopped. |
| Cleared | The cleanup of the process, after its end | The initial state: free, without a marker, at generation zero. A pending firing is discarded, and the function reports that it was. | As canceled |

Stopping a source is: for a timer, taking the slot out of the timer structure; for a device subscription, clearing it; for a monitor, nothing, since the watched `pid` is in the slot; for a request, releasing the request by its identity (below).

Delivery detaches and cancellation stops. A notification that has been consumed therefore leaves its request to be observed: the normal path of an input request is completion, delivery of the completion message, a scoped call that reads the block, and release of the block and the request slot when that call closes. A cancellation never leaves a completed request behind with nobody to tell: the program that cancels the registration has said that it does not want the result.

Clearing is canceling for a slot whose process will never receive again. Cancellation keeps a marker because the owner will remove it at the head. After the end of the process nobody will, and the cleanup empties the ring; a slot left "free, marker in the ring" would then describe a marker that does not exist. The second review's trace is a slot S that is pending when its process ends: canceled, it is free with a marker; the ring is emptied; the next process registers in S, which becomes idle with a marker; S fires, the marker "in the ring" is taken to serve, and the firing is never delivered (2H5). Cleared, S is free without a marker, the next process's registration makes it idle, and its firing appends a marker.

### A registration owns a link, never a block

An asynchronous operation has a logical request, owned by a process, and a physical transfer, owned by a driver, with separate lifetimes (design section 13). A completion registration is linked to the request. **No step of this note returns a block to a pool or frees a transfer record.** The function that ends a registration calls one operation of section 13, the release of a request by its identity, and section 13 decides by the state of the transfer and of the open scopes what becomes of the record and the block.

| At the registration | The request, which is logical | The transfer record and the block, which are physical |
|---|---|---|
| Delivered | Stays completed, to be observed through its handle | The transfer is retired already, because the step that publishes a completion is the step that retires its transfer. The block of an input request stays with the request until the scope of the observation closes. |
| Canceled or cleared while the request is submitted | Canceled. No result will be published. Its slot is released and can be used again at once. | Untouched. The transfer is abandoned and keeps its record and its block, which stays charged to the app's quota. Both are reusable only when the engine has retired the transfer: when it processes the completion, or when the driver confirms that the hardware is quiet. |
| Canceled or cleared after the request completed and before it was observed | The result is discarded and the slot released | The transfer is retired already. The block returns to its pool, unless a scope holds it: then the removal of that scope's mark returns it. |
| Canceled or cleared when the link is stale | Nothing. The identity in the link is not the current one of the request slot. | Nothing |
| A completion or a confirmation arrives for a request that was canceled, or whose process has ended | Nothing is published | The engine retires the transfer all the same, exactly once |

The second row is the one that a rule "canceling releases the request slot and its block" gets wrong (2C2). A device owns block B and is filling it. The process cancels the completion registration. If that released B, another operation could take it, and the old transfer would then write into the new owner's data. Under the table the request slot is free at once and B is not: it belongs to the abandoned transfer until the hardware is known to be quiet.

**The link is an identity.** The slot holds the request's slot number and generation, not a bare slot number, and the release is by that identity. A request that was observed and released before its notification was delivered or canceled has a later generation, so ending the registration acts on nothing, and never on a later request that uses the same slot (2M3).

What this gate requires of the ownership gate (G7b), which owns the request and the transfer:

1. The release of a request by an identity that is not current does nothing.
2. A block returns to its pool in three ways and no other: by the removal of the mark of the scope that holds it; by the retirement of its transfer, when no request owns its result; and by the release of a completed request, when no scope holds the block. Never while its transfer is active or abandoned. A cancellation inside the scope of an observation therefore does not return the borrowed block.
3. An abandoned transfer is retired exactly once, by its completion or by the driver's confirmation, whichever the engine sees first, whether or not the process, the request or the registration still exists.
4. Whether a completed request can be observed before its completion message has been delivered, and what then becomes of the notification. This gate works under either answer, because of the identity in the link. Its recommendation is that the observation is allowed and leaves the registration alone: the message is then delivered as any message, about a request that the program has already dealt with.
5. The most transfer records that one app can hold, abandoned transfers included ([Who pays](#who-pays)).
6. The traces below, in `spec/ownership` and in the TLA+ model of that gate, each recording the moment at which the block becomes reusable.

| Trace | The block is reusable |
|---|---|
| A completion is delivered, and the result is then observed | When the scope of the observation closes |
| The registration is canceled while the request is submitted, and the completion arrives afterward | When the engine processes that completion, and not at the cancellation |
| The same, and the driver confirms quiet before any completion | At the confirmation |
| The same, with the confirmation and the completion in both orders | At the first of the two that the engine sees; the second is ignored |
| The request completes, and the registration is canceled before delivery | At the cancellation |
| The request completes and is observed before delivery, and the registration is then canceled | When the scope of the observation closes; the cancellation acts on nothing |
| The registration is canceled inside the scope of the observation | When the scope closes |
| The process ends at each transition of each trace above | As the table says for a cleared registration, after the marks of the process are removed |

### Decisions and reasons

**Five states in one enumeration.** A3 asks for a registration state and an independent marker bit. Two fields have six combinations, one of them illegal. One enumeration of five cannot hold the illegal one, and the table above is an exhaustive switch.

**A canceled marker stays until it reaches the head, and its slot can be used again at once.** *Rejected:* removing the marker from the middle of the ring at cancellation. It moves up to `mailbox_bytes` of records. *Rejected:* keeping the slot out of use until its marker has gone. A process that cancels pending timers without receiving in between would run out of slots, and the common pattern of a request with a timeout cancels a pending registration every time the two race.

**The cleanup clears; it does not cancel.** *Rejected:* canceling the registrations of an ended process and resetting the marker states when the ring is emptied. The reset is a second pass over the slots, and the state between the two passes is one that only this path can produce. Clearing writes the initial state in the pass that already visits every slot, and the same pass sets the generation to zero, which is what gives the next process the tokens the design promises.

**A firing carries its ticks.** *Rejected:* one firing for each tick that a late timer missed. After a long sleep the engine would replay every tick, and the time to serve one timer would have no bound (M5).

**A process keeps no list of its watchers.** `monitor` stores the watched `pid` in its own slot. When a process ends, its cleanup looks through the registration slots of its app for monitors of that incarnation and fires them. That search is bounded by the app's configured registrations, runs once per process end, and is paid for by the app ([The end of a process](#the-end-of-a-process)). *Rejected:* a list in the watched process. It needs a bound of its own, and cancellation and the end of the watcher would both have to edit another process's state. N18 asks whether canceling a monitor removes its entry there; with no list there is no entry.

**Exhaustion and an oversized message are `Quota` faults.** The registration functions return a token and have no error result. Both conditions are the process's own: its manifest sets the number of slots and the limit.

**The free slot is found in a bitmap.** The lowest free slot of 256 is found in at most eight words, so the step does not grow with the slots a class configures beyond that. *Rejected:* a list of free slots, as `spawn` has. It gives the slot that was freed last and not the lowest, which is what the design gives a registration, and it would make the slot numbers of a program depend on the order of its cancellations.

## Receive

A receive is one resumable instruction. Each time it runs it looks at the head of the ring and takes one step.

| The head is | The step | Fuel | The instruction |
|---|---|---:|---|
| A message, or the marker of a pending slot | Decodes the item into the room, writes the message's slots, its origin and its count, and removes the record | 2 + ⌈n/32⌉ | Completes |
| A dead marker | Removes it and changes its slot's state | 1 | Runs again |
| Nothing | The process waits; or, for `receiveBy` at or past its deadline, the instruction takes its timeout branch | 1 | Runs again when the process is made ready; or completes |

The progress of the instruction is the ring itself, so nothing is saved between its steps. The cost of a step is known from the first word of the head record, and for a marker from the length in its slot, before the step begins. While the process is paused that cost can rise, when a record is appended to an empty ring or a dead marker at the head is revived, and the engine then asks it again, as design section 11 has it for every pending unit ([The price of a step](#the-price-of-a-step)).

A process that waits has an empty ring, because the step removes every record it finds before it can find nothing. The first record appended therefore makes the process ready, and there is no other wake condition for a message.

No receive instruction names a mailbox. A process has one mailbox, a value of type `'m mailbox` occupies no slot, and every operation on a mailbox acts on the mailbox of the process that executes it. So no image, whatever its code, receives from the mailbox of another process or registers into it.

**The destination is an operand span that comes from the descriptor.** A receive instruction names its descriptor and the first slot of its destination. The span is the s slots that the descriptor records and, where the form returns them, the two of the origin and the one of the count. Its width is not an operand: admission takes it from the verified descriptor and refuses the instruction under `slot_out_of_frame` if any slot of the span lies outside the frame (design section 9). The step first tests that the descriptor is that of the mailbox of the process that runs it, and a receive with another is an engine fault of that process, raised before a slot is written. It then decodes by the table of that same descriptor. So the slots a step writes are the span that admission checked, for every image ([One descriptor for each step](#one-descriptor-for-each-step)).

The start step of a spawned process is the first row applied to the argument record, by the descriptor of the argument ([Spawn](#spawn)).

### The room a receive needs

**A receive needs room for w words, the bound of its mailbox's type** ([Bounds](#bounds)). It needs the same room whatever is in the mailbox.

| Form | Where the room is | If it is missing |
|---|---|---|
| `receive`, `receiveBy` | In the heap. The compiler emits `RESERVE w` before the receive instruction, or more when it builds a wrapper (below). No `RESERVE` when both are zero. | The reservation collects, and faults with `HeapLimit` if the live data plus w does not fit. |
| `receiveIn` | In the named region, between its bump offset and its ceiling | `RegionLimit` |
| The start step | In the empty heap of the new process | Cannot be: admission checks that a heap space of the class holds w for its argument type |

The reservation is made before the wait and stays open across it. Nothing writes to the memory of a waiting process, so the room is still there when a message arrives. A collection, if the process needs one, runs before it waits and not after an event has arrived for it.

**Proof sketch: no receive writes outside its room or its span.** Let D be the descriptor that the instruction names.

1. The step tests that D is the descriptor of the mailbox. From here on every figure and the table are D's.
2. Before it writes, the step checks that w words are free at the frontier of the destination: the free offset plus 4w does not pass the end of the active heap space, or the bump offset plus 4w does not pass the region's ceiling.
3. The decoder places the objects it creates one after another from that frontier and checks, before each, that the words used plus the object's size do not exceed w.
4. So every word of an object that the decoder writes lies in the w free words, for any bytes in the record and any table in the image.
5. The slots it writes are those that the table's entries make, which the verifier has compared with s, and the three of the origin and the count where the form returns them. Admission has checked exactly that span against the frame, with s from D.

That much is memory safety, and it rests on the identity test, two comparisons in the step and one check at admission, all on one descriptor: not on which item is at the head, not on the order of arrivals, not on the reservation having been emitted correctly, and not on any other description of the type. A step whose check 2 fails for the heap is an engine fault of the process. That what the decoder writes is well formed is shown under [The codec](#why-a-decoded-object-is-well-formed).

6. Every item the step can meet is the wire form of a value of the mailbox's type, written by the engine, and at most L bytes long. For a message record that is an invariant of the mailbox ([State and invariants](#state-and-invariants)). For the message of a registration it holds because registering tests the same descriptor and the same limit ([Registering](#registering)).
7. D's table puts on the wire what D's canonical form prescribes, and so did the table that encoded the item, whichever image it belongs to. So the item decodes by D's table. Decoding a value that encodes to at most L bytes creates at most w words ([Bounds](#bounds)), and w is the verifier's figure for D under this app's limit.
8. So check 3 never fails for a record that the engine wrote. The step always completes.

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

The health interface reports, for each process, the age of the oldest item waiting in its mailbox (design section 14). An item is a message, an argument record that its process has not yet taken, or a pending registration. Its time is kept with it:

- a message's arrival time is in words 1 and 2 of its record, and an argument record holds the time of its `spawn` there;
- a registration's time is in its slot, set by the firing that made it pending. Later firings that merge do not change it. A marker has no time: the firing that reuses a canceled marker sets the slot's time like any other.

A time is the clock value of the engine's last observation when the item was written (design section 11): the port's count of ticks, 64 bits, which never wraps (design section 14). No step reads the clock for it. An age is a difference of two such values and is exact for any wait.

The engine observes when a run is entered and after every turn, so inside a run a time is at most a turn old. Between two runs it can be much older. A host endpoint's `post` (design section 14) happens between runs, so this note requires that it makes an observation before it sends: a message that the host posts after the engine has been idle for an hour then carries the time of the post, not the time of the engine's last run. A message that the host hands to `enqueue` is stamped when the engine performs the send: the age is that of an item in a mailbox, not in the host's queue. Where a host call observes is the scheduling gate's to state.

The oldest item is the older of two candidates: the earliest time among the pending slots, and the first message in the ring. Messages are in arrival order among themselves, and the first one lies behind at most R markers, so finding both costs a look at R slots and at no more than R + 1 record headers. The read decodes nothing and removes nothing. An argument record counts as a message here. It is the first record of its ring, with the messages that the parent sent behind it, so the bound holds for a child that is still clearing its stack, and a spawned process that has not taken its argument within its `heartbeat_ms` is reported late (2L2). The read looks only into the mailbox of a live slot: a slot that is ending, in backoff or empty holds no process and no item.

In F2's trace the slot fires at 0, message A arrives at 1, the slot is canceled at 2 and fires again, registered anew, at 900. At 1,100 the pending slot has time 900 and the first message has time 1. The age is 1,099 ms, and with a heartbeat of 1,000 ms the process is late.

*Rejected:* the time of the record at the head. It is F2's defect. *Rejected:* a time in every marker. A reused marker would carry the time of a canceled firing. *Rejected:* 32 bits of time. An age then wraps, after 49.7 days at one tick per millisecond, and an item that was never taken looks new again: a class with a heartbeat of one second would be reported healthy 500 ms after the wrap (M7). The whole clock value fits the three framing words, because a sender's identity needs sixteen bits and not a word.

One simpler definition of lateness was considered and is not adopted here, because it changes what `heartbeat_ms` promises and the health policy belongs to G8b: reporting how long a process has gone without taking an item while one waited. It needs one time per mailbox and nothing in any record. It is listed under [Tracker items](#tracker-items).

## Spawn

`spawn` is one step, and it costs r, the price of the argument's descriptor.

1. Test that the instruction's descriptor is the descriptor of the argument of the class. A `spawn` with another is an engine fault of the caller, like a `send` to a mailbox of another type ([One descriptor for each step](#one-descriptor-for-each-step)).
2. Find the encoded size n of the argument with `size`, which makes every check of the value.
3. If the argument is above the app's limit, or the record of n bytes, 12 + 4⌈n/4⌉, is above B − 4R of the class, return `ArgTooLarge`.
4. If the class has no empty slot, return `NoSlot`.
5. Take an empty slot. Encode the argument into its ring as an argument record, with the clock value of the last observation as its time, and set its control fields to their initial values. Then make the slot live, which is one store, and return the `pid`: the slot and the generation it has.

Nothing is allocated, because the memory of every slot was reserved when the app was loaded. Steps 1 to 4 change nothing in the class, its slots or their rings, so a refused spawn leaves nothing to undo: the caller has its error result and its app has paid r. Step 5 cannot fail: the walk of step 2 has made every check that the encoding could fail, and the value has not changed. The slot becomes live last, so no `pid`, service or scheduler reaches a slot whose argument is half written. `ArgTooLarge` is tested first: it is a property of the value, and retrying it is useless, while `NoSlot` can pass.

**`NoSlot` lasts until a cleanup is done.** A slot is empty again only at the last step of its cleanup, so a class whose slots are all live or ending answers `NoSlot`, however long ago its processes ended, until the app has paid for one cleanup. The first instruction of the next process waits for more than that: the `spawn` succeeds as soon as a slot is empty, and the new process then clears its stack in its own turns before its start step.

The empty slots of a spawned class form a list, and `spawn` takes its first, so finding one costs the same for a class of two slots and of two thousand. A slot joins the list when its cleanup is done ([The end of a process](#the-end-of-a-process)); a slot that is ending, or whose generation is used up, is not on it. The generation of a slot advances when its process ends, not when the next one starts, so the new `pid` carries the generation as it stands.

The parent has the `pid` as soon as `spawn` returns and may send to it before the child has run. Those messages are records behind the argument, and the child receives them after its start step.

### The start of a process

A slot becomes live by `spawn`, by its own start unit when its app starts, or by the firing of its restart time ([Restart](#restart)), and each sets a constant number of control fields. What a new process does before its first instruction is its own work, in its own turns.

| Order | Work | Steps | Charged to |
|---|---|---|---|
| 1 | **Clearing.** Every word of the frame stack is made zero. | ⌈S/16⌉, of at most 16 words each, at 1 + ⌈words/2⌉ fuel | The new process |
| 2 | **The start step**, for a spawned process. It decodes the argument record into the heap and into the s slot words of the argument, which are words 0 to s − 1 of the stack, exactly as a receive step decodes a message, and removes the record. | 1, at 2 + ⌈n/32⌉ fuel for the n bytes of the record | The new process |
| 3 | The first instruction of the entry function | | |

**No instruction of a process runs on a stack that is not zero.** This is the requirement of design section 9, and the clearing is where it is met: once, in the same place, for a first start, a restart and a spawn. A process that is clearing spends its turns on it, as a process that is collecting spends its turns on the collector (design section 11). The fuel is its app's. For the 384 words of the envelope in design section 16 it is 24 steps and 216 fuel.

**The start step writes exactly s words.** s is the count of slots that the verifier derives from the descriptor of the class's argument, and it is the same number that the admission of the class compares with the frame of the entry function and with the stack (`entry_arguments_exceed_frame`, `entry_frame_exceeds_stack`, section 9). The step writes words 0 to s − 1 and no other word of the stack. A value of type `'m mailbox` occupies no slot ([Receive](#receive)), so the argument words of an entry function are those of its argument. A process started with its app or restarted has a `unit` argument, no record and no start step: after the clearing its stack is zero in every word.

**The argument words are the parameter words of the entry function, all of them and no other.** That is what this gate needs of the calling convention, and it is the call gate's rule: the entry function of a class has no closure parameter (G3 note, "The start of a process"). Under the closure convention a function that a closure names finds its closure in slot 0, so if the entry function of a class with a `u32` argument were also such a function, it would look for the argument in slot 1, and the start step would have written it to word 0 (2M7). The compiler emits two functions for a binding that is used both ways, and the entry is the one without a closure.

No flag says that a spawned process has not started. Its pending step is the start step exactly when its stack is clear and the record at the head of its ring is an argument record. The argument record was written before the slot became live and nothing removes it but the start step, so that step and its cost are fixed from the moment the process exists.

Admission checks four things for every spawned class, with the figures the verifier has derived for the argument type: its smallest encoding is at most L; B − 4R holds the record of its largest argument, 12 + 4⌈M/4⌉; one heap space holds its bound w; and its s slot words fit the entry frame, by the two rules of section 9. In an admitted app, therefore, step 3 of `spawn` refuses only an argument above the limit, and the start step always has its room. The test of the record against the ring in step 3 is kept all the same. It is one comparison, and it is what stands between a wrong figure and a write past the ring: give a class a 16-byte mailbox with no registrations and a `u8` message type, an argument of type `u64` and a limit of 8 bytes. The argument's record is 20 bytes. Admission refuses the class. An image whose descriptor states a largest argument of 4 bytes is refused by the verifier, and a `spawn` that met such a class would return `ArgTooLarge` and write nothing.

### Decisions and reasons

**The argument travels as a record.** *Rejected:* decoding the argument in the `spawn` step. That step would encode and decode, twice the work of the longest message step. *Rejected:* a direct copy from the parent's representation to the child's. It is a third walk beside encode and decode, with its own tests, for an operation that is rare. *Rejected:* a place of its own for the encoded argument. The ring is empty, has the right capacity rule and is already written by `send`.

**The stack is cleared at the start, by the process that will use it.** This is the recommendation of the G3 note. The work is paid from the fuel of the app that started the process, so the app's share bounds how often it happens, with no rule added: a class with one slot can spawn a child that returns at once, again and again, and each round pays for its own clearing before the child runs a step. *Rejected:* clearing in the teardown of the process that dirtied the stack. The loader would have to clear as well, for the first start, so the requirement would rest on two places; and a slot that is never used again would be cleared for nothing. Stopping at the highest word that the previous process could have written is an idea recorded at the call and scheduling gates.

## The end of a process

A process ends when it returns from its entry function, when it faults, when it holds a scope that is due and the expiry tranche ends it (design sections 11 and 13), and when its app has halted and the tranche that visits its slot ends it ([Restart](#restart)). The end has three parts, and they have different payers.

### Detachment

Detachment is one transition of one slot on the engine thread, the same whatever ended the process. It happens in the unit that ends the process: the step that returns or faults, the expiry tranche, or, for a process whose app has halted, the tranche that visits its slot (design section 11). It costs nothing of its own, because each of those units was paid for before it ran. An observation detaches nothing: it makes a scope due, and the expiry tranche that follows ends the holder. A scope lasts at least one tick (design section 13), so none is due in the step that opens it, and a step that leaves its process running never meets a detachment in its own hand-out of fuel.

1. The slot leaves the state live and becomes **ending**. Its generation advances, and if that was the last value the slot is retired.
2. The time that the incarnation was alive is added to the slot's total ([The restart rule](#the-restart-rule)).
3. What follows the cleanup is decided and recorded: nothing, a restart of the process at a time, or a halt of the app ([Restart](#restart)). A fault also records its report.

All of this is a constant amount of work. The decision reads at most 16 values of the restart history, a halt of the app is one change of its state and generation, and nothing in a detachment visits what the process owned or any other slot of its app.

From this transition on, the incarnation is out of every path that could reach or run it. Each path into a process tests two things, that the slot is live and that its app is running, and there is no path that tests one of them only:

| Path | Outcome |
|---|---|
| `send` to a `pid` of the incarnation | `Closed`: the slot is not live. After a later spawn into the slot, `Closed` because the generation differs. |
| `Service.send`, `Service.whereis`, a route into the app, a host endpoint's `post`, between two runs included | The service has no live process: `Closed`, or no `pid` |
| The scheduler | A slot that is ending runs no step of bytecode. It is a ready worker, and its pending unit is a cleanup step. |
| A firing addressed to the incarnation | It names a process generation that the slot does not have, and is ignored (design section 13). A timer that is served so leaves the timer structure ([Registering](#registering)). |
| A completion or a confirmation for a transfer that the incarnation submitted | Nothing is published to the process. The engine retires the transfer all the same, exactly once (design section 13; [A registration owns a link, never a block](#a-registration-owns-a-link-never-a-block)). |
| `monitor` on a `pid` of the incarnation | Fires at once: the incarnation has ended |

When an app halts, the second test fails for all its processes at once, in the one change that halts it. Their slots are detached by the mandatory tranches that follow, which go ahead of every step and every firing, and until its tranche comes a slot is a live slot that nothing reaches and nothing runs.

Nothing can append to the mailbox of a process that is out of these paths, fire into its registration slots or publish into its requests, and its owner does not run. So the mailbox, the slots and the requests stay as the end left them until the cleanup takes them.

### Marks

The first work after the detachment is to remove the region and scope marks of the process, from the innermost outward. Removing the mark of a scope resolves the scope by abandoning it: a loan goes back to its driver and a writer's block to its pool (design section 13). This is mandatory work of design section 11: nothing else runs while it is pending. It is bounded by the marks a process has, which are engine configuration, sixteen in the envelope, and at most `loans` of them are scopes. Every mark was made by an instruction that the process paid for.

The marks go first so that what a driver or a pool is waiting for is given back at once, whatever the app's fuel, and so that the cleanup of requests and blocks meets nothing that an open scope still holds.

Removing a region mark restores the bump offset that the mark recorded and visits nothing (design section 6), so its tranche costs 1 fuel. The cost of removing a scope mark, which covers the port call that moves the alarm, is the ownership gate's.

A process of a halted app is detached by mandatory work, and its marks are removed by mandatory work after that, in the order of the mandatory queue: expiries, then the visits of halted apps, then marks (design section 11). What its open scopes hold is therefore given back whatever fuel its app has, and a driver waits for the host's grant and for nothing else.

### Cleanup

The cleanup is a fixed sequence of parts. Each is resumable, and its progress is a cursor in the slot.

| Part | What it does | Steps |
|---|---|---|
| Monitors | Looks through the registration slots of the app and fires each monitor that names the ended incarnation | ⌈A/8⌉, of at most 8 slots each |
| Registrations | Clears each registration slot of the process ([The end of a registration](#the-end-of-a-registration)): the source is stopped, the slot is in its initial state, and one is added to the discarded count for each pending firing that the function reports | ⌈R/8⌉ |
| Requests | Looks through the request slots of the app and releases those of the process: a submitted request is canceled and its transfer left to quarantine, and a result that was never observed is discarded (design section 13) | ⌈P/8⌉ |
| Mailbox | Adds `messages` to the discarded count and empties the ring | 1 |
| Rest | Resets the heap, the scratch and the control fields. The slot takes its next state. | 1 |

A is the number of registration slots of the app, R of the class and P the app's `pending_io`. A step that visits slots costs 1 + the slots it visits, as a collection step that visits roots does in cost profile 1. The **cleanup cost** of a class is the sum, at most A + ⌈A/8⌉ + R + ⌈R/8⌉ + P + ⌈P/8⌉ + 2 fuel. For a process of the envelope in design section 16, with A = 8, R = 4 and P = 2, it is 9 + 5 + 3 + 1 + 1 = 19 fuel. The planning report states it for every class, beside the fuel of clearing its stack. Every one of these steps has a cost that its cursor and the three counts determine, and nothing but the step itself moves the cursor.

**The slot is as new when the cleanup is done.** Its ring is empty and the four numbers of its mailbox are zero. Every registration slot is free, without a marker, at generation zero, so the first registration of the next process appends its own marker and is given the token that the first registration of every process is given. No request and no mark of the process remains. Between the detachment and the last step the invariants of a mailbox are not claimed for the slot: after the registrations part a marker can lie in the ring whose slot says it has none, and nothing reads the ring in that state. The health read reports a slot that is not live by its state and does not look into its mailbox.

**The count is exact.** Nothing changes the mailbox of a process that has ended, so what the cleanup finds is the state at the end, whenever it gets there. Each registration slot is ended once, by the one function that ends a registration, which reports a pending firing from the state it finds before it changes it. The ring is counted once, by its `messages`. A process that ends with one repeating timer pending at a count of three, and so with that slot's marker in its ring and nothing else, is counted as one discarded item. An argument record that its process never decoded is a record like a message and is counted as one.

**A monitor on an incarnation that has ended fires at most once.** A monitor registered before the end is idle when the search finds it, and fires. One registered on the stale `pid` afterward fires at once, as design section 12 says of every monitor on an ended incarnation, and it is pending or already delivered when the search passes; a second firing of a registration that fires once is ignored. One that its watcher cancels first, or whose watcher ends first, does not fire, as with any registration.

### Who pays

A slot that is ending is a ready worker from its detachment, with the first step of its cleanup pending (design section 11). That step never runs before the marks of the process are gone, because mandatory work goes ahead of every step. So an end takes no turn from its worker and no ready process from its app: the slot keeps its place in its app's rotation and spends its turns on cleanup steps, as a process that is collecting spends its turns on the collector. The fuel is the app's own: it comes from the app's deficit and period allowance like the fuel of its bytecode.

| What an end costs | Amount | Who pays |
|---|---|---|
| Detachment | A constant | Nobody separately. It is the outcome of a unit that was paid for: the step that returned or faulted, the expiry tranche, or the tranche of a halt. |
| Marks | At most the marks of one process, of which at most `loans` resolve a scope | Mandatory service work, from the host's grant, on the app's mandatory account. Each mark was made by an instruction the app paid for. |
| Ending the processes of an app that halts | One visit of each of its S process slots, in tranches of at most 8 slots at 1 + the slots visited: S + ⌈S/8⌉ fuel. Then the marks of each process, as above. | Mandatory service work, on the app's mandatory account. The restart rule and the host bound the halts ([The restart rule](#the-restart-rule)). |
| Cleanup | The cleanup cost of the class | The app, in its own turns |
| Clearing the stack for the next process | 1 + ⌈words/2⌉ for each 16 words | The app, in the turns of that process |

So the work that ending a process can take from another app, or from the engine's service accounts, is the removal of marks that the process paid to make. A halt adds one visit of each process slot of the app. Nothing grows with what a process owned. And the rate is bounded by what the app pays: a slot is empty again, and can be spawned into or restarted, only when its cleanup has been paid for, and the process that follows runs no step before it has paid for its stack.

Take a parent that spawns a worker with a `unit` argument whose entry function returns at once, in a loop. With the stack and the counts of the envelope, one round costs the app:

| Unit | Fuel |
|---|---:|
| `spawn`, at the price of a `unit` argument | 2 |
| Clearing 384 words of stack, in 24 steps | 216 |
| The start step, which takes the argument record | 2 |
| The return of the entry function, with no result word | 3 |
| The cleanup | 19 |
| **A round** | **242** |

beside the instructions of the parent's loop. It costs nobody else anything: the worker has no mark, and the detachment is the outcome of the step that returned. With one worker slot, every `spawn` that the parent makes before the cleanup is done returns `NoSlot`, costs the app 2 more, and changes nothing else.

Nothing outside the app waits for a cleanup. Senders have `Closed` from the detachment. Drivers and pools have what the open scopes held, from the marks. The watchers of a monitor are processes of the same app and need the same fuel to run. An app that has used its period allowance cleans up in its next period, and an app that has halted stays in the scheduler's rotation until its slots are empty.

**The tranche of a halt costs 1 plus the slots it visits**, at most 9, as design section 11 states it, and what a visit does bears that out. For a live slot it is the detachment, whose decision stops at its first row and reads no history, and an entry in the mandatory queue if the process has marks. For a slot in backoff it is one change of state: the time of the slot stays behind as a timer that is served once and does nothing. For any other slot it is nothing. Each is a constant number of stores, as the visit of a slot in a cleanup step is. The row "Mandatory tranche" of cost profile 1 carries the figure, and the measurement at B1 includes a tranche of eight live slots that all hold marks ([Tracker items](#tracker-items)).

**What a late cleanup holds, and from whom.** Until the requests part runs, the requests of the ended process keep their slots, their blocks and their transfer records. The slots are the app's `pending_io` and the blocks count against the app's quota, so those take from that app alone. A transfer record belongs to a driver that several apps may share. While the request exists, its record is one of those that admission counted for this app's request slots, so it takes nothing from another app either. That stops being true after the release, and not because of the cleanup: a request that is canceled while its transfer is active leaves an abandoned transfer, the app's slot is free to submit again, and one app can then hold more of a driver's records than it has request slots. With one request slot each for apps A and B and two records in their driver, A can submit, cancel and submit again, hold both records, and B is given `Busy` with its whole quota unused (2M4). Design section 13 states that an abandoned transfer can make a submission return `Busy`. The bound on what one app can hold of a shared driver, and whether admission reserves records per app or reports the interference, belongs to the ownership gate, under "fair use of shared transfer records" in design section 20. This note does not claim that isolation for it.

### Decisions and reasons

**One state says that a process has ended.** *Rejected:* advancing the generation first and leaving the slot live until the teardown is done. The generation makes old `pid`s stale, but a service resolves to the slot, not to a generation, and a host `post` between two engine calls would be admitted into a mailbox that is about to be discarded (H5).

**The app pays for what grows with its process.** *Rejected:* the whole end as mandatory service work that draws on the host's grant. A process that costs two fuel to spawn and three to end would then cause a search of every registration slot of its app, at any rate the app can spawn, at the expense of every other app's share of the host's window (H8). The quotas bound one such search; they do not bound how many an app can cause in a period. *Rejected:* a quota of ends per period beside it. It is a new manifest key, the work would still be unpaid, and the right value depends on the sizes that the cleanup cost already states. *Rejected:* charging the cleanup at `spawn`. It can be above the largest step, and a restarted process is not spawned.

**What is mandatory is what somebody outside the app waits for.** The marks are that part of an end, and the part whose size the process has already paid for, mark by mark. At a halt the ends of the processes are mandatory as well, because any of them may hold a loan that a driver waits for (design section 11).

**The count comes from the function that ends a registration.** *Rejected:* canceling the registrations and then counting the pending ones. The cancellation has made them free, and the count is zero (H6).

## Restart

### States

A process slot is in one of four states.

| State | Reported by the health interface as | Meaning |
|---|---|---|
| Empty | Stopped, in a started class; not reported, in a spawned class | Holds no process. Its ring is empty, every registration slot is in its initial state, and it has no request or mark. |
| Live | Running or waiting | Holds a process |
| Ending | Restarting, when a restart follows; otherwise as empty | Its process has ended and its cleanup is not done |
| Backoff | Restarting | As empty, and its process starts again at a set time |

The generation of a slot advances at every detachment. A slot whose generation has reached its last value is **retired**: it is never made live again until the app is admitted again (design section 13). Retirement is read from the generation and is not a state, so no transition can lose it, and no incarnation ever carries the last value.

An app, as far as this section goes, is in one of three states.

| State | Meaning |
|---|---|
| Running | Its processes run and can be reached |
| Halted | No process of it runs an instruction, and nothing reaches one. It has a time at which it starts again, or none: then it is **stopped**, and only the host starts it. |
| Starting | The slots of its started classes are being made live. No process of it runs an instruction yet, and nothing reaches one. |

**A halt is one change.** The state of the app becomes halted and its generation advances, so every identity that other apps and drivers hold for it is stale at once (design section 13). Every path that reaches or runs a process tests that its app is running ([Detachment](#detachment)), so from that change on no process of the app runs and none is reached. The halt does nothing for any slot, whether a step, an expiry tranche or the host's `smlm_stop` makes it. The ends of the app's processes are mandatory work (design section 11): tranches that visit the process slots of the app in slot order, at most 8 in each, detach the live ones and empty those in backoff, for 1 fuel and 1 more for each slot visited. The app keeps the position of that visit, and the halt sets it to the first slot. A stop of an app that is already halted removes its time and does nothing else. An app that has halted stays in the scheduler's rotation, for the cleanup of its slots, until all of them are empty.

**What a slot does next follows from its state and the state of its app.** A slot is one worker to the scheduler (design section 11), and this table gives its pending unit.

| Slot | App running | App halted | App starting |
|---|---|---|---|
| Empty, in a started class | Nothing | Nothing | Its **start unit**: the slot becomes live. 1 fuel. |
| Empty, in a spawned class | Nothing. `spawn` makes it live. | Nothing | Nothing |
| Live | The units of its process: clearing, the start step, instructions, collection | None that is selected. The tranche that visits the slot detaches it, and mandatory work goes ahead of every step. | Nothing. It waits for the app to run. |
| Ending | A cleanup step. The marks of the process are gone when it runs, because mandatory work goes first. | The same | Cannot be |
| Backoff | Nothing, until a firing at its time makes it live | Nothing. The tranche that visits the slot makes it empty. | Cannot be |

An app starts only when all its slots are empty, and nothing runs in a starting app that could end a process, so its slots are empty or live. A slot stops being ready only by a unit of its own: a step that waits, the last step of its cleanup, or its start unit, after which it waits for the app. What its pending unit is changes by a unit of its own, by a mandatory tranche, by the change that halts or starts its app, or by the firing of its time, and the engine asks its cost again after any of them (design section 11).

| Event | Slot before | Slot after |
|---|---|---|
| `spawn` succeeds, in a running app | Empty, in a spawned class, not retired | Live |
| Its start unit, in a starting app | Empty, in a started class | Live |
| The process returns or faults, or the expiry tranche ends it | Live | Ending, by detachment |
| The tranche of a halt visits it | Live | Ending, by detachment |
| The cleanup is done, a restart was decided and the app is running | Ending | Backoff |
| The cleanup is done, otherwise | Ending | Empty |
| Its time is reached, in a running app | Backoff | Live |
| The tranche of a halt visits it | Backoff | Empty |

A process that becomes live begins as [The start of a process](#the-start-of-a-process) says, with an empty mailbox and no inherited handle; one that is started or restarted has a `unit` argument.

| Event | App before | App after |
|---|---|---|
| A process faults under `restart-app` and the decision below allows it | Running | Halted until the time the restart rule gives |
| An escalation | Running | Stopped |
| A stop by the host | Any | Stopped. A time that a restart had set is gone. |
| Its time has been reached, all its slots are empty and it can start | Halted, with a time | Starting. This happens in the unit that makes the later of the first two true: the firing of the time, or the cleanup step that empties the last slot. |
| The host starts it, under the same two conditions | Stopped | Starting |
| The last slot of its started classes becomes live | Starting | Running |

The app keeps two counts so that neither condition needs a look at its slots: the slots that are not empty, which every transition of the first table keeps, and the started slots that are not yet live, which is the number of started slots when a start begins. An app **can start** when the visit of its last halt is complete, no slot of its started classes is retired and its own generation has not reached its last value. The first of these holds whenever a step or a firing runs, because mandatory work goes ahead of both; only a call of the host can find a visit unfinished. An app that cannot start when its time is reached becomes stopped, and the health interface reports why. What the host's start returns for an app that cannot start, or whose slots are not yet all empty, is the admission gate's.

**What follows an end is decided at the detachment**, by the first row that applies:

| | Condition | Decision |
|---:|---|---|
| 1 | The app is not running | Nothing follows, and the end counts as no restart |
| 2 | The policy for this end is `stop`: `on_exit` for a return, `on_fault` for a fault | Nothing follows |
| 3 | This detachment retired the slot | An escalation: the process cannot be started again. It is reported as an exhausted generation. |
| 4 | The restart rule finds the allowance used | An escalation |
| 5 | The policy is `restart` | A restart at the time the rule gives. The slot goes into backoff when its cleanup is done. |
| 6 | The policy is `restart-app` | The app halts until the time the rule gives |

A slot of a spawned class has `stop` for both policies, so row 2 is as far as it gets. If its detachment retired it, it does not return to the list of empty slots, and the class has one slot fewer until the app is admitted again.

**Precedence.** A stopped app stays stopped: an escalation or a stop by the host replaces a time that a restart had set, and no later event sets one. While an app is not running no policy is consulted, no restart is counted and no slot enters backoff. A retired slot is never made live, and an app with one in a started class cannot start. A halt that brings the generation of the app itself to its last value leaves the app stopped until the engine is initialized again, as section 13 requires of an app slot. Exhaustion of a process generation, exhaustion of the app's generation, an escalation and a host stop therefore all end in the same state, stopped, and only the host leaves it, and only for an app that can start.

A class whose processes are created by `spawn` cannot be restarted, because the runtime does not keep the argument: both `on_fault` and `on_exit` must be `stop` for it. Its slots are never in backoff, and they become live by `spawn` only.

### The restart rule

Each process of a class that can restart has an allowance: n restarts, its `restart_limit`, from 1 to 16, in any stretch W, its `restart_window_ms`, at least 1, **of the time it has been alive**.

**Time alive.** An incarnation is alive from the first instruction it runs to the unit that detaches it. Both moments are clock values of the engine's last observation (design section 11), on the engine's clock, which does not wrap (design section 14). An incarnation that ends before it has run an instruction was alive for no time. The slot keeps T, the sum of these times over all its incarnations. T grows at every detachment, whatever ended the incarnation and whether or not a restart follows.

Time alive therefore includes every wait of a process that has begun: for a message, for the fuel of its app, for the host to call the engine, and, in a halted app, for the tranche that visits its slot, which waits for nothing but the host's fuel. It excludes everything between an end and the first instruction of the next incarnation: the cleanup, the backoff, the wait of an app, the first turn and the clearing of the stack.

**The history** holds at most n values of T, one for each of the last n restarts that a policy asked for. T and the history are in an engine table outside the app's generation.

Row 4 of the decision is this, with T already including the incarnation that has just ended:

1. Count the values h in the history for which T − h < W. Call the count c.
2. If c = n, the process has used its allowance.
3. Otherwise record T in the history, in place of the oldest value when it holds n. The wait before the process, or the app, starts is W / 2^(n − c + 1), rounded down.

The count reads at most 16 values and the exponent is at most 17, so the rule is a constant amount of work in the unit that ends the process and has no special case. Comparing T − h with W, and counting only values that were recorded, needs no subtraction below zero.

**The halts of a period.** Any n + 1 restarts of one process in a row span at least W of its time alive, since the last of them would otherwise find n values inside the window. A stretch P of the engine's clock holds at most P of time alive, so it holds at most n × (⌊P/W⌋ + 1) restarts of one process. The halts that the restart rule allows an app in a period, the H of the mandatory figure in design section 11, are that sum over its processes whose policy is `restart-app`, and one more for an escalation. A stop by the host is the host's.

For n = 5 and a window of 60,000 ms the waits are 937, 1,875, 3,750, 7,500 and 15,000 ms on a clock of one tick per millisecond. Each is about twice the one before, and the last one allowed is a quarter of the window. Admission requires a window of at least one millisecond and a limit from 1 to 16. With a window of zero no value would ever be counted, and nothing would escalate.

A process that fails in its first instruction every time has the same T throughout. Its first n ends find fewer than n values in the history, and the next finds n and escalates: after exactly n restarts, however long each took to be scheduled.

The first review's case is an app with `fuel_per_10ms = 16`, a limit of 1 and a window of 10 ms, whose process faults in its first instruction. The first end finds an empty history, records 0 and waits 10 / 4 = 2 ms. The process reaches its first instruction some periods later and faults. T is still 0, the history holds 0, and 0 − 0 < 10, so c = 1 = n and the app is stopped. Measured on the wall clock the two ends are more than 10 ms apart, the earlier lies outside the window, and the loop would run for ever. The second review's two cases are worked under [Cases of the second review](#cases-of-the-second-review).

### Decisions and reasons

**The window is measured in time alive.** *Rejected:* the times of the engine's clock. Between an end and the first instruction of the next incarnation lie the wait, the cleanup, the clearing and however long the app goes without fuel or the host without calling the engine. None of that is the process's doing, and all of it widens the distance between two ends, so a loop whose every incarnation fails at once can stay under any limit (H3). On time alive, what the limit bounds is what the manifest says: restarts per stretch of running.

**A process that has begun is alive, whatever it waits for.** *Rejected:* leaving out the time that a process waits for its app's fuel after its first instruction. The engine would have to say, of every stretch in which a process did not run, whether fuel or a message was what it lacked, and a process that lacks both has no answer. With one clock from the first instruction to the end, two implementations get the same T from the same schedule (2H7).

**T grows at every end.** *Rejected:* adding the time alive only when the policy asks for a restart. A process that ran for an hour and was then ended by the halt of its app would carry none of that hour, and a failure from before it would still be inside the window at its next end (2H7).

**One allowance for each process.** Time alive belongs to a process, so its history does. A class with several started processes gives each the allowance that the class states. A restart is counted whatever caused it: a return under `on_exit`, a fault under `on_fault`, or a fault that restarts the app. A process cannot evade its limit by alternating between returning and faulting, and one that restarts its app is still counted after the app restarts, because the table is outside the app's generation (N22). *Rejected:* one history for the class, on a clock that stands still while any process of the class waits to start. It needs a counter and two more times for the class and counts the restarts of unrelated processes as simultaneous.

**The window slides, exactly, over at most 16 restarts.** The history is n values, so the rule is "more than n restarts in any W of time alive". This is the restart intensity of an Erlang/OTP supervisor, on another clock. *Rejected:* a limit of any size. The count is work in the unit that ends a process and must not grow with a manifest key (2H6), and a history of 65,535 times is half a megabyte for one process. Sixteen restarts in a window is more than a supervisor is usually given, and the smallest wait is still W / 2¹⁷. *Rejected:* a counter that is cleared when a window ends. A process could restart 2n times around a window boundary. *Rejected:* a count of incarnations in a row that each ended before W, cleared by one that stays alive for W. It is one number in place of n, but it makes the window a minimum lifetime: a process that fails every W/2 is inside an allowance of two in W and would still be stopped at its second end. That changes what the two manifest keys say.

**The waits are derived from the limit and the window.** No manifest key is added. A wait cannot hide a loop, because waiting is not time alive; the waits exist to slow a failing process down. *Rejected:* a constant wait of W / 2n. It does not back off.

**A restart cannot fail.** Activating a slot allocates nothing. A process that faults in its first instruction is the next end, and it goes through the same table. "Failure while restarting" (N22) is not a state.

**An app halts in one change, and mandatory tranches end its processes.** *Rejected:* detaching every live process in the unit that halts the app. A process that faults under `restart-app` would then cause, in its own step and at that step's price, work in proportion to the slots of its app, also when none of them holds a mark (2H6). *Rejected:* ending them in the app's own turns, a unit for each slot. A process of a halted app can hold a loan, and its driver would wait for the fuel of the app that holds it, until the deadline of the scope (design section 11). What the tranches take from the other apps is stated: S + ⌈S/8⌉ fuel for each halt of an app with S process slots, and the restart rule bounds the halts of a period.

**An app starts slot by slot, and runs when the last is live.** A start is the app's own work, and nobody outside the app waits for it, so its units are the slots' own, in the app's turns. *Rejected:* making every started slot live in the unit that starts the app, for the same reason as the halt. *Rejected:* letting each process run as soon as its own slot is live. The first process could then send to the service of a second whose slot is still empty and be told `Closed`, at a start, where a program has no reason to expect it. In the starting state the app becomes reachable and runnable in one change, as it stopped being so in one.

**The app's wait is the app's.** *Rejected:* putting every slot of an app that restarts into backoff. A slot that leaves backoff becomes live with a `unit` argument, and an app that starts makes the slots of its spawned classes empty: a worker slot of a spawned class would have two contradictory ways out of the same state, one of them with an argument of the wrong type (H4).

**Empty is one state.** A free slot of a spawned class and a stopped slot of a started class are the same condition, and the class says which operation fills it. *Rejected:* free, stopped and retired as three states. Stopping an app would have to remember, for each slot, which of the three it was in.

**Retirement is a row of the decision.** A slot that its last detachment retired cannot be restarted, and a policy that asks for it escalates there and then (2H8). *Rejected:* leaving it to the start. The slot would go into backoff, its time would come, and the rule that a retired slot is never live would meet the rule that a slot in backoff becomes live at its time, in an app that is running and has no reason to stop.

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

`Data of bytes | Stop` with 64 bytes encodes to 66 bytes, a record of 80. Decoding creates one byte object of 18 words: header, count, 16 words of data. Under a limit of 256 the receive reserves 66 words. The step is charged 2 + ⌈66/32⌉ = 5 fuel and creates the 18 words at once; an ordinary allocation of the same object is two steps and 20 fuel. The `send` of the same message costs 10, the price of its descriptor under that limit. These differences are a matter for the cost profile's calibration on the board, not for the construction rule.

### F2 · The age of the oldest item

Worked under [Arrival time](#arrival-time).

## Cases of the second review

### 2C1 · Two descriptions of one type

A hand-assembled image holds the descriptors A and B of [One descriptor for each step](#one-descriptor-for-each-step) for `M of u32 * u32`: A is flat, with two slots and no object, and B is boxed, with one slot and three words.

| The mailbox has | The receive names | Destination and heap | Outcome |
|---|---|---|---|
| A | B | The last slot of the frame, which admission accepts for B's one slot | An engine fault at the step's first test. No slot is written. A step that decoded by the mailbox's table would write the slot past the frame. |
| B | A | The last two slots; no word free in the heap, which is all that A's w of 0 asks for | An engine fault at the first test. A step that decoded by the mailbox's table would create three words that no reservation covers. |
| A | A | The last two slots | The message is received into them |
| B | B | The last slot; three words free | The message is received into one slot and one object |

Across a route the two descriptions meet without a fault: an app whose image has A sends, the eight bytes are the same under both, and an app whose image has B receives into its own slot and object.

### 2C2 · A cancellation while the hardware owns a block

| Step | The request slot | The transfer | Block B |
|---|---|---|---|
| The process submits an input request | Submitted | Active | With the device, which is filling it |
| The process cancels the completion registration | Released, and usable again | Abandoned | With the transfer, charged to the app |
| The process submits again | Submitted, with a later generation | A second record, active | A second block, or `Busy` if the app's quota is one |
| The first transfer completes | Unchanged | Retired. Nothing is published. | Back in its pool |

B is never in the pool while the device can write to it. If the cancellation released it, the third step could take B, and the fourth would write over the new owner's data.

### 2H2 · A message posted before a paused receive

The mailbox type is `Data of bytes | Stop` under a limit of 256.

| Event | The pending step of the process | Its cost |
|---|---|---:|
| The process is paused before its receive. The ring is empty. | The receive step, which will wait | 1 |
| The run returns for want of fuel and reports 1 as the fuel needed | The same | 1 |
| The host posts a message of 256 bytes before the next run | The receive step, which will deliver | 10 |
| The next run asks the cost again, because a host call came in between | The same | 10 |
| The step commits when the run and the turn have 10 | It delivers the message | 10 |

The engine never uses the 1 that it was told before the post: a cost is used only from the worker's answer in the call just before, with no unit committed in between (design section 11). A grant of 1, which the earlier result named, commits nothing and reports 10 as the fuel needed. A turn that was saved with less than 10 of credit ends, as for any pending unit that does not fit its turn. What the asking reads is one word, the length in the record at the head. The same holds when the ring holds the dead marker of an idle slot and a firing revives it while the process is paused: the removal for 1 becomes a delivery at the price of the registration's bytes, which the slot holds.

### 2H5 · A process that ends with a marker in its ring

| Step | Slot S | Ring |
|---|---|---|
| The process ends | Pending | The marker of S |
| The cleanup clears S and counts one discarded item | Free, at generation zero | The marker of S, which nothing reads |
| The cleanup empties the ring | Free | Empty |
| The next process registers in S | Idle | Empty |
| S fires | Pending, count 1 | The marker of S, appended |
| The process receives | Idle, or free if the registration fires once | Empty. The message is delivered. |

A slot that was canceled and not cleared would be "free, marker in the ring" in the third row and "idle, marker in the ring" in the fourth, and the firing of the fifth would append nothing. The same six steps hold for a process that ends with S in each of the other four states.

### 2H6 · A fault under restart-app in an app with fifty slots

An app has a supervisor in a started class with `on_fault = "restart-app"` and 49 live workers of a spawned class, none of which holds a mark. The supervisor faults, and the restart rule allows a restart.

| Unit | Work | Fuel, and who pays |
|---|---|---|
| The step that faults | The detachment of the supervisor, the decision over at most 16 values, and the change that halts the app | The cost of the step, which the app has paid |
| 7 tranches of the halt | They visit the 50 slots, 8 at a time, and detach the 49 workers. The supervisor's slot is ending already. | 50 + 7 = 57, mandatory, on the app's account |
| The cleanup of 50 slots | The cleanup cost of each class | The app, in its turns |
| The firing of the app's time, if the slots are empty by then; otherwise the cleanup step that empties the last one | One change: the app is starting | Service work, or the app |
| The start unit of the supervisor's slot | The slot is live. It is the last started slot, so the app is running. | 1, the app |

No step and no call does work in proportion to the fifty slots, and no unit visits more than eight of them. From the first row on, a send to any worker returns `Closed` and none of them runs an instruction. No worker holds a mark, so nothing else is mandatory.

### 2H7 · Two readings of the restart clock

*A wait for fuel after the first instruction.* The limit is 1 and the window 10 ms. An incarnation runs one instruction, its app uses up its allowance, 20 ms pass, and its next instruction faults; every incarnation does the same. Each is alive for 20 ms. At the first end T is 20, the history is empty, c is 0, 20 is recorded and the wait is 10 / 4 = 2 ms. At the second end T is 40, and 40 − 20 is not below 10, so c is 0 again. The process is restarted every time, and rightly by the manifest: one restart in every 20 ms of running is within one in 10. A clock that left the wait for fuel out would give T = 0 at every end and stop the app at the second.

*A lifetime that ends with the halt of the app.* Process A has one restart in its history, at T = h, and has since been alive for more than W. Process B faults under `restart-app`, and the tranche of the halt ends A. Its time alive is added to T, although row 1 of the decision counts no restart. After the app has started again, A faults in its first instruction: T − h is above W, so c is 0, and the old failure does not count. A rule that added time alive only at a restart would still have T = h, find c = 1, and with a limit of 1 stop the app.

### 2H8 · A slot at its last generation

A started process has `on_fault = "restart"`, an unused allowance, and a slot whose generation is one below the last value. It faults. The detachment advances the generation to the last value, so the slot is retired, and row 3 of the decision applies before the restart rule is asked: the app is stopped, and the health interface reports an exhausted generation. The slot never enters backoff. The other processes of the app are ended by the tranches of the halt. The app cannot start until it is admitted again.

A slot of a spawned class that is retired in the same way does not return to the list of empty slots, and its app goes on running with one slot fewer. An app whose own generation reaches its last value at a halt is stopped until the engine is initialized again.

## Ideas

**`destructive_skip`: confirmed, and nothing rests on it.** The claim is that if a dead marker at the head is removed physically, and its slot loses the marker, before the next item is selected, then no arrival changes a selected head. Proof: after the removals the selected item is the record at the head, and it is a message or the marker of a pending slot. An arrival is a send or a firing. A send appends. A firing into a slot with no marker in the ring appends. A firing into a slot whose marker is in the ring changes that slot's count or makes it pending, and adds no record; if that marker is the head, the slot was pending already and stays so. No arrival removes a record, and only the owner cancels. So the head is the same record, still deliverable, with the same message. The third review reports the same from an exploration of 1,292 states.

This note adopts the removal, as the only thing ever done to a dead marker. It does not use the conclusion: a receive holds no selection across a step, and its room does not depend on the item. `spec/mailbox` therefore carries no constraint for it, and A1 stays as a trace.

**`private_decode`: not adopted, and still open.** The claim is that a decoded result above twelve words is built privately in bounded steps while the head stays selected. The construction is sound. It is not adopted for 0.1 because of what it adds: a decoder cursor between steps, objects that exist half-built, and a publication step ([Decoding is one step](#decoding-is-one-step)). The measurement of the longest message step on the board decides, and it includes the decode that writes many words from few bytes.

**`object_limit_from_codec_only`: refuted as it is stated.** The claim is that the limit of eight objects serves only an array in the codec. The array is the stack of boxed constructors that a walk is inside, and a byte object never enters it; for the stack alone, a limit on nesting would do. But the count has a second consumer, the bound on the entries of a walk: at most eight entries of a walk open an object, which is what makes a decode n + 8 entries and the sizing of a rejected value at most 265 ([Work](#work)). A limit on nesting keeps the stack and weakens both bounds, to n + 64 and 321. What that costs is under [Questions for the owner](#questions-for-the-owner).

## Changes to spec/mailbox

One item rewrites `spec/mailbox` after this note is accepted. It stays a Strata specification that explores one mailbox exhaustively over small bounds. Relation, constraint and file names are proposals; the facts and the findings are the requirement.

### What is modeled

One mailbox, received from by one process at a time: after an `end` step the next process of the slot uses what the end left. The ring is a sequence of at most four records, measured in words. Two registration slots, which start free. Each `register` step chooses whether the registration repeats or fires once, and its message class, so a slot is used for one kind and later for the other. A registration is identified by a ghost number given in order of registering, not by its slot. The `register` steps on a path with no script are bounded, so the ghost numbers are, and the exploration ends however often a path registers and cancels without an arrival (2M6).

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
| `registers` | 4 `register` steps on a path with no script | Unbounded |
| `ends` | 1 `end` step on a path with no script | Unbounded |

A small message is a record of 4 words and a large one of 5. Messages may occupy 9 of the 11 words, so the ring holds two small messages or one of each size, beside two markers, and two large ones do not fit. Every capacity rule is reached.

| Step (`kind`) | What it does |
|---|---|
| `send_ok`, `send_full`, `send_too_large`, `send_closed` | The five steps of [Send](#send) with their order of refusals |
| `register` | A free slot, in either free state, becomes idle with a kind, a message class and a new token |
| `fire_append`, `fire_reuse`, `merge`, `fire_ignored` | The firing column of the registration table, with a number of ticks. `fire_ignored` covers a stale token, a free slot and a pending registration that fires once. |
| `cancel` | The cancel column |
| `reserve` | The receive takes its room: `room_words` |
| `remove_dead`, `deliver`, `wait`, `timeout` | The rows of the receive step. `deliver` records the item, its origin, its count and the words decoded. |
| `end` | The end of the process: every registration slot is cleared, the discarded items are counted and the ring is emptied |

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
| `end_leaves_state` | After an end the ring is empty and every slot is free, without a marker, at generation zero | `variant_end_cancels`: the end cancels the registrations and empties the ring, so a slot that was pending is "free, marker in the ring" over an empty ring, and the first firing of the next registration in it appends nothing and is never delivered (2H5) |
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
| `end_pending` | A repeating registration pending at a count of 3, with its marker as the only record in the ring: the end counts one |
| `end_in_each_state` | Five scripts, one for a slot in each of its states at the end; in each the next process registers in that slot, the registration fires, and its message is delivered with a token of generation zero |
| `refire`, `fire_once`, `monitor_twice`, `three_sends` | Kept, restated with markers |
| `generation_wraps` | After `generation_modulus` registrations in one slot a kept token names the current registration, and canceling by it cancels that registration. This is the stated behavior, asserted as a trace and not as a finding. |

`four_waiting` is deleted: it showed order across the wrap of the counter, and no counter exists.

### What stays outside

Bytes are not modeled. A message is a class with a size and a need, and a price is a constant, so no step has one. The wire encoding, the codec, the descriptors and the schema rules are checked by the byte corpus and the verifier samples of M8.5, and the schema section with its rules is stated in `spec/image` there, with the bounds on a canonical form as named facts. `spec/layout` gains the five figures of [Bounds](#bounds) as derived relations, with the three values that the pass carries, the rows of the two tables there, the nodes and levels of a form, the slots of `pid` and `service`, and the options of A5 and of a record that carries the origin. `spec/budget` gains the framing of 12 bytes with rounding, the limit of 256 registrations, the three admission checks of a mailbox against its type and the four of a spawned class against its argument, a restart window of at least one and a restart limit from 1 to 16, the restart history as a ledger line of at most 16 times for each process, the price of each descriptor, and the cleanup cost and the clearing cost of each class. All are in the tracker list.

## A specification of the lifecycle

The states of a process slot and of its app, the detachment, the cleanup and the restart rule are a protocol in which the generations, the cleanup that takes several steps, the clock and the history meet. They get a Strata specification of their own before M8.9, proposed as `spec/lifecycle`, explored exhaustively over small bounds. It is separate from `spec/mailbox` because it has other state, and it takes from the mailbox only two numbers: the messages and the pending registrations at an end.

| Bound | Value | In the design |
|---|---:|---|
| Apps | 1 | Any number |
| Started processes | 2: one with `restart`, limit 2, window 3 clock units, and one with `restart-app` | Any |
| Spawned class | 2 slots | Any |
| Cleanup | 2 steps | The cleanup cost of the class |
| Clearing | 2 steps | The words of the frame stack |
| Marks | At most 1, a scope with a deadline | Sixteen, of which `loans` are scopes |
| Slots that a tranche of a halt visits | At most 2 | At most 8 |
| Process generations | 5 values in the exploration, so that three incarnations of a slot end without retiring it; 3 values in the cases of exhaustion | 2³² |
| App generations | 4 values in the exploration; 3 in the cases of exhaustion | 2³² |
| Clock | Small integers, advanced by a step | Milliseconds |

Two started processes are needed for one to end the other by halting the app. A limit of 2 escalates at the third end, so a slot needs three incarnations and a generation left over; with fewer values every escalation would also be a retirement, and the two could not be told apart.

Its steps are the rows of the tables under [Restart](#restart): the end of a process by its own step and by an expiry, the halt and the start of the app, the tranche of a halt, the start unit, the removal of a mark, a cleanup step, a clearing step, a first instruction, a clock step, a host stop and start, and probes that record what a send, a service resolution and a monitor see.

| Constraint | Invariant | Variant on which it fires |
|---|---|---|
| `reached_after_end` | No send, service resolution or step of bytecode reaches a slot that is not live or whose app is not running | `variant_generation_only`: the end advances the generation and leaves the slot live until its cleanup is done (H5). `variant_halt_by_slot_state`: resolution tests the slot alone, so a process of a halted app is reached until the tranche of the halt visits its slot (2H6). |
| `dirty_slot_live` | A slot becomes live only from empty or from backoff | `variant_reuse_while_ending` |
| `step_before_clearing` | No step of a program runs before the clearing of its stack is done | `variant_clear_in_background`: the process runs while its stack is being cleared |
| `cleanup_before_marks` | No cleanup step and no step of any process runs while an ended process has a mark or a halted app has a slot left to visit | `variant_marks_last`. `variant_halt_in_turns`: a process of a halted app is ended in a turn of its app, and a step of another app runs while it still holds its scope. |
| `spawned_slot_started` | A slot of a spawned class becomes live by `spawn` only | `variant_backoff_in_every_slot`: a restart of the app puts every slot in backoff (H4) |
| `retired_slot_live` | A slot whose generation is the last value is never live, and never in backoff | `variant_stop_forgets_retirement`; `variant_restart_before_retirement`: the restart rule is asked before the slot's generation is looked at, and the slot enters backoff (2H8) |
| `end_miscounted` | The discarded count of an end is the messages and the pending registrations at its detachment | `variant_count_after_cancel` (H6) |
| `monitor_misfired` | A monitor on an incarnation that has ended fires at most once. It fires exactly once if it was registered after the end, or if it was registered before and both its watcher and its registration still exist when the cleanup's search passes its slot. | `variant_fire_at_cleanup_only`: `monitor` on an ended incarnation does not fire at once, and one registered after the search has passed its slot never fires |
| `time_alive_wrong` | T of a slot is the sum of the times from first instruction to detachment of all its incarnations, whatever ended them | `variant_time_added_at_restart`: the time is added only when a policy asks for a restart (2H7). `variant_wall_clock_window`: the history holds clock readings (H3). |
| `loop_not_stopped` | A process whose incarnations are alive for no time is restarted exactly as often as its limit, whatever the clock does between an end and a first instruction. The premises are that the engine goes on running the app's units and that no host stop and no halt by another process comes between. | `variant_wall_clock_window` (H3) |
| `stopped_app_started` | A stopped app starts only by the host, and an app whose generation is the last value or that has a retired started slot never starts | `variant_restart_time_survives_stop`; `variant_exhausted_app_starts` |
| `halted_end_counted` | An end in an app that is not running counts as no restart and sets no backoff | `variant_halt_counts` |
| `app_started_dirty` | An app starts only when every one of its slots is empty | `variant_start_at_time_only` |
| `ran_while_starting` | No process of an app runs an instruction, and none is reached, before every started slot of the app is live | `variant_run_when_live`: a process runs as soon as its own slot is live, and its send to the service of a later slot is `Closed` |
| `unit_not_constant` | The step that halts an app changes the state of no slot but that of the process that ended, and no step changes more slots than a tranche of a halt may visit | `variant_halt_sweeps`: the halt detaches every live slot in one step (2H6) |

Its cases are the traces of the reviews' examples: the loop that fails in its first instruction under a starved app; the supervisor that faults under `restart-app` beside an empty worker slot, and beside two live workers; a host `post` between the detachment and the cleanup; the two cases of [2H7](#2h7--two-readings-of-the-restart-clock); a slot at its last generation under `restart`, under `stop` and in a spawned class; an app at its last generation; and an escalation, a host stop and an exhausted generation that meet a pending restart of the app. The cases of exhaustion use the small generation bounds, and the escalation cases the large ones, so that neither is mistaken for the other.

### No TLA+ model

Every step in this note is atomic on the one engine thread. The properties are invariants of the state or exact counts along a path (the rank of an item, the count of a registration, the restarts of a process), and an exhaustive exploration in Strata checks both, as `spec/mailbox` does. Nothing here needs fairness. The questions of this area that are orderings in time across contexts belong to other models: an interrupt handler posting while the engine fires registrations, and a completion or a confirmation that arrives after a cancellation, are in the ownership model of G7b, with the traces of [A registration owns a link, never a block](#a-registration-owns-a-link-never-a-block); and work competing with turns for the grant, which includes firings, the removal of marks, cleanup turns and clearing turns, is in the scheduler model of G2. G2's model takes three cases from this note: a parent that spawns a child that returns at once, in a loop, beside an unrelated app that stays ready; a cleanup or a clearing that meets an exhausted period allowance; and a halt of an app with several live processes, whose ends are mandatory tranches.

### The READMEs

The relation, state and case tables of the `spec/mailbox` README follow the changes. Its seven open points move to a list of findings closed by this gate, each with the design sentence that closes it: a firing of an ended registration and a second firing of one that fires once are ignored (1); any registration can be canceled (2); no sequence numbers exist, so cancellation and registering again cannot spread them (3); the end counts one per pending registration (4); a receive reserves for its type before it waits (5); sender identities are never zero (6); a monitor of an incarnation that has ended fires at once (7). The rows for `spec/mailbox` and the lifecycle in the table of design section 18 are written in the same commits.

## Tests M8 derives

Each test has a passing case and a seeded failure that shows the check ran. A seed is an edited input, a hand-assembled image, or a deliberately wrong adapter that the test puts around the function. None needs an option in the runtime's sources. A harness that hands the codec a table past the verifier, or the engine an image past admission, exists for tests only: runnable tables are a type that only the verifier constructs.

Two kinds of negative test are kept apart (2L3). A test of a rule of the verifier uses a sample that is one edit away from an accepted image and breaks that rule alone. A test of a check that the engine makes behind the verifier goes through the harness, because the verifier would refuse the image first: a short `RESERVE`, a ninth nested constructor and a wrong figure cannot reach the engine in any other way.

### Encoding and schema (M8.5)

| Test | Passes when | Seeded failure |
|---|---|---|
| Byte corpus | Every row of the wire table, with datatypes of 256, 257 and 4,000 constructors, and every row of the two tables under [Bounds](#bounds), encodes to the committed bytes; the summary is `flags`, `peak`, `t` in seven bytes | The summary with its fields in source order gives other bytes |
| Independent decoder | Random values of random sendable types: the evaluator's encoding is decoded by the C codec to the same value, and the C encoding by the evaluator | An evaluator adapter that writes a two-byte tag for a three-constructor datatype disagrees |
| In range | A `u8` slot that holds 0x1FF is sent as 0xFF, and an `i8` byte 0xFF is received as −1 | An adapter that sends the four bytes of the slot makes a record that does not decode |
| One encoding | A record with a tag at the constructor count, a length past the end, or a trailing byte does not decode: the free offset, the bump offset and the ring are as before, and guard words around the room and around the destination slots are untouched | The same record with the defect removed decodes |
| Bound | For random values that encode within L, the words decoded are at most w; `Data of bytes \| Stop` and `Empty \| Pair of bytes * u32` reach w exactly; `Wide \| Blob` has w = 70 under 256; `Stop \| Pair of bytes * u32` has w = 7 under a limit of 5. For random types the pass and a listing of every choice give the same w. | A decoder that is given a room of w − 1 words through the harness stops before the object that does not fit, and a guard word after the room is untouched under ASan. A pass that raises a negative D to zero gives 18 for `u32 * bytes` under 64, where w is 17. |
| Sendable check | A function, a ref, an array, a mailbox, a writer, a recursive datatype, a tuple of eleven `u32`, a tuple of 256 `u8`, a one-constructor datatype of eight `bytes` fields, which is nine objects, nine nested boxed constructors, a type of 129 decoded words, a type whose smallest encoding is above the limit, `d10` with its 5,117 nodes and a record nested 33 deep are each refused with a diagnostic that names the part, and the count where a count is the reason. The compiler refuses `d30`, whose form would have five thousand million nodes, without building it. | A tuple of ten `u32`, seven `bytes` fields, eight nested constructors, 128 words, `d9` and 32 levels each compile. The tuple of 256 has no sendable neighbor one edit away and is paired with the tuple of ten. |
| Binding | Equal canonical forms bind, also when the two images represent the type differently: a value sent by an image that describes `M of u32 * u32` as flat is received equal by one that describes it as boxed. A renamed constructor, reordered constructors, a changed width, a `pid` in the type and a different wire version each refuse. | The unedited pair binds |
| Verifier | For each rule of [What the verifier establishes](#what-the-verifier-establishes), an accepted descriptor with one edit is refused with exactly that rule. The samples, by rule: a tuple node with one component; the form of `d10`, and a form of 33 levels; an end mark whose continuation is one entry early; the table of `A of u8 * u16 \| B` under the canonical form of `A of u8 \| B of u16`; an end mark that states one unused slot where its run leaves none, and `datatype z = Z` as a boxed entry with a singleton; `Pair of bytes * bytes` with a shape of six words under entries that make three, and a shape whose bitmap marks the length word of a view; a singleton that is no object of the constant segment; the objects of `Empty \| Pair of bytes * u32` recorded as 1, w recorded one word low, and the largest argument of a spawned class recorded as 4 where it is 8; nine nested constructors with their nine objects recorded. A descriptor that breaks two rules is refused with the earlier one in the order of the table. | The base descriptor is admitted |
| Well formed | For random admitted schemas and arbitrary record bytes: after every decode that succeeds, a walk of the destination from the old offset finds complete objects whose reference words are null or valid; after every decode that fails, the offset is where it was | A harness decoder that omits the zeros of a flat datatype leaves a stale word in a reference position, and the walk reports it |
| Stack | Eight nested boxed constructors are sized, encoded and decoded | Nine, given to the codec through the harness: the ninth push is refused in each of the three walks, and guard words beside the stack are untouched |
| Work | The codec counts the entries and the end marks it visits: at most n + 8 entries for encoding and decoding n bytes, on a type nested 30 deep in tuples and records; at most L + 9 for sizing a value of any size, also under a limit of 1 on a type with sixteen optional fields; one end mark for each datatype entry, on the type `msg` of [The schema](#the-schema) and on types with flat and nullable datatypes nested in each other; a decode that fails has visited at most n + 9 | Through the harness, a table with ten one-constructor boxed entries that are singletons: ten entries for a record of no bytes |
| Copies | `send` reads and writes each payload byte once and allocates nothing. A delivery writes each word of the result once and allocates the message's objects only. These are the counting tests for the cost table. | An adapter that encodes into a buffer and copies: the count doubles |
| Fuzz | Arbitrary schema sections to the verifier, with a corpus that holds deep runs of one-constructor wrappers, tuples and records without parts, and names and runs of constructors that end early; arbitrary record bytes to the decoder under an admitted schema; arbitrary slots and heaps to the sizing walk: no sanitizer report, and the verifier's stack never holds more than 32 entries | A corpus entry for each verifier rule is refused with it |

### Ring, send and receive (M8.6)

| Test | Passes when | Seeded failure |
|---|---|---|
| Capacity | A 32-byte mailbox with one registration and `u32` messages accepts one message, 16 of its 28 bytes, and the next send is `Full`; a registration made afterward fires and its marker is in the ring (A2) | The same mailbox with no registration takes the second message |
| Admission | A class whose mailbox, less its markers, cannot hold the largest message of its type is refused: 16 bytes with one registration and `u32` messages; 12 bytes with four registrations and `unit` messages. A class whose type has no value within the limit is refused. | 20 bytes with one registration and `u32` messages is admitted, and so is 16 bytes with one registration and `unit` messages |
| Wrap | A message that wraps at every word boundary of the ring is read back equal, header and payload | An adapter that reads a record without wrapping returns other bytes at every position but the first |
| Refusals | `Closed` for an ended process, for a slot that is ending, for a `pid` of an earlier incarnation, for a `pid` that names no slot, for a slot in backoff and for a process of a halted app before the tranche that ends it; `TooLarge` at L + 1; `Full`. The ring's bytes and the four numbers are identical before and after each. A send that breaks two rules reports the earlier. | A send of exactly L bytes into room succeeds |
| Prices | Every outcome of a `send`, of a `spawn` and of a registering operation costs the r of its descriptor, for values of 0, 1, L, L + 1 and 1,000 bytes, and no entry of a value is visited before the step is charged. A receive step costs 2 + ⌈n/32⌉ for a record or a pending registration of n bytes, and 1 for the removal of a dead marker, for a wait and for a timeout. The tables under [The price of a step](#the-price-of-a-step) hold. This is the counting test for the work of asking a cost: one word read for a receive, none for a `send`. | A harness that prices a `send` by its value: the sizing walk runs when the cost is asked, and its entries are counted |
| Price while paused | The traces of [2H2](#2h2--a-message-posted-before-a-paused-receive): a process paused before its receive on an empty ring, with a saved turn whose credit is 1; a host `post` of L bytes before the next run; a dead marker revived while the process is paused. The cost asked after the event is that of the delivery, a grant of the fuel reported earlier commits nothing and reports the new cost, the saved turn ends, and single-step mode commits the same units. | An engine harness that keeps the cost it was told before the post: the delivery commits with 1 fuel charged |
| Ill-formed value | A send of a value with null where a boxed datatype stands, with a reference outside the block, with an object of a shape that the entry does not give, with a tag at the constructor count, and with a view past its owner each ends the sender with an engine fault and a charge of r; the receiver's ring and numbers are as before | The well-formed value is sent |
| Room before the wait | A process with w − 1 words free collects before it waits, and receives the message that then arrives with no further collection, also when a collection is forced at every reservation | The same process with w free words does not collect |
| Step checks its room | Through the harness, an image with `RESERVE w − 1` before a receive and a heap with exactly w − 1 words free: engine fault, guard word untouched under ASan. Without the harness the same image is refused by the verifier's reservation balance, which is the allocation gate's rule. | `RESERVE w` receives |
| One descriptor | The four rows of [2C1](#2c1--two-descriptions-of-one-type) on a hand-assembled image with two descriptors of `M of u32 * u32`: a receive that names the other descriptor is an engine fault and writes no slot, with its destination at the last slot of the frame and with a heap that has no word free. A `send`, a `spawn` and a `Timer.after` that name another descriptor than the destination's, the class's and the mailbox's are engine faults that write nothing and take nothing. | A harness receive that leaves out the identity test and decodes by the mailbox's table writes the guard slot past the frame |
| Operand span | A receive whose destination span ends one slot past its frame is refused at admission with `slot_out_of_frame`, and so are a `send`, a `spawn` and a registering operation whose source span does | The span that ends at the last slot is admitted |
| Region | `receiveIn` into a region with less than w free is `RegionLimit`, and the message is still in the mailbox when the fault is taken | A region with w free receives |
| No allocation | A message type with w = 0 is received with the heap's free offset unchanged | The boxed option of A5, kept in a variable, moves it by 20 bytes |
| A5 | The two programs of the case: 0 words and 5 words; the timeout branch allocates nothing. If the forms that return the origin are adopted: a kept result reserves 5 words for a `u32` message and 8 for the four-slot message. | With a message of three slots the kept option is flat, and nothing is allocated |
| Decoding at every limit | Messages of 0, 1, 255 and 256 bytes, of 128 decoded words, and of 31 one-byte tags that decode to 125 words, with a pause after every step | A message of 257 bytes is `TooLarge` |

### Registrations (M8.7)

| Test | Passes when | Seeded failure |
|---|---|---|
| Specification traces | Every case of `spec/mailbox` is replayed on the C mailbox, and the state after every step equals the specification's row | A trace with one step changed disagrees |
| State table | Every cell of the registration table, driven directly, with one tick and with several: the state, the count and the ring after it | An adapter that appends a marker on every firing fails the cell "idle, marker in the ring" |
| A4 | 4 and 256 dead markers: one step each at 1 fuel, a pause after every one, then the delivery | The same markers left pending are delivered, not removed |
| Late timer | A timer of 10 ms that is first served at 35 ms fires in one transition with three ticks: one delivery, a count of 3, `missed` 2, next due at 40 ms. Served 10⁹ periods late it is still one transition, with a count of 65,535. A period of zero acts as one tick. | An adapter that fires once for each missed tick takes three transitions |
| Stale timer | A repeating timer of a process that has ended, whose cleanup waits for fuel through ten of the timer's periods, is served once and is then out of the timer structure | A harness that sets its next deadline: ten tranches |
| Tokens | 2²⁴ registrations in one slot give 2²⁴ different tokens and then the first again; a firing with the previous token is ignored at every point; canceling by the token of an ended registration and by a slot number at or above R changes nothing. A firing that a source still holds from an earlier incarnation is ignored, on the generation of the process. A number that equals a current token of the caller cancels that registration, also when it is the first token of the previous incarnation, which has the same bits (2L1). | A firing with the current token and the current process generation is taken |
| Registering decides first | A registration that names another descriptor, one with a message of L + 1 bytes, one with every slot in use, and an asynchronous import whose submission is declined each leave the registration slots, the timer structure, the request slots, the transfer records and the pool as they were. The slot taken is the lowest free one, found by reading at most eight words with 256 slots. | With one slot free and L bytes the registration is made |
| The end of a registration | Against a stand-in for the request table that records every call: a delivery makes none; a cancellation and a clearing make exactly one release, with the identity that the link holds; no path of the function calls a pool or touches a transfer record. With a link whose request was released earlier, the release acts on nothing. | An adapter that passes the bare slot number releases the later request in that slot |
| Ownership traces, with the reference driver of M9b | The eight traces of [A registration owns a link, never a block](#a-registration-owns-a-link-never-a-block): in each the block is reusable at the moment the table gives and not before | A harness that returns the block when a submitted request is canceled: the completion writes into a block that a second request holds |
| Deadline | The table under [The deadline](#the-deadline), including the trace 100, 101, 150; a loop of `receiveBy` with a passed deadline returns items for as long as they arrive | An empty ring before the deadline waits |
| Age | F2's trace reports 1,099 ms; merged firings keep the first time; a reused marker has the time of its new firing; an item that has waited 2³² + 500 ticks is reported with that age; a host `post` after an hour without a call of the engine is stamped with the time of the post; a child with an argument record and three messages behind it, still clearing its stack, is reported with the age of the argument, from one record header | An adapter that reads the time of the head record reports 200, and one that keeps 32 bits of time reports 500 |
| Quota | Registering with every slot in use, and registering a message of L + 1 bytes, are `Quota` faults | One slot free and L bytes register |
| Saturation | 65,535 firings deliver a count of 65,535, and so does one more | 65,534 deliver 65,534 |

### Spawn, end and restart (M8.8, M8.9)

| Test | Passes when | Seeded failure |
|---|---|---|
| Spawn decides first | `NoSlot` and `ArgTooLarge` each leave the class, its slots, their rings and the list of empty slots as they were; the caller has its result and its app is charged r, and nothing else of the engine differs. An argument that is too large for a class with no free slot is `ArgTooLarge`. An ill-formed argument ends the parent and leaves the slot empty. | With a free slot and a fitting argument the slot is live and a `pid` is returned |
| Spawn checks the ring | Through a harness that admits the class of the example under [Spawn](#spawn) unchecked, `spawn` of the `u64` returns `ArgTooLarge` and the 16-byte ring is untouched | The same class with a 20-byte mailbox takes the argument |
| Argument first | The child's entry function sees the argument; three messages that the parent sends before the child runs are received after it, in order | A harness that removes the argument record before the child's first step: the entry function runs with a zero argument |
| Exactly s words | After the start step of a class whose argument has s slots, words 0 to s − 1 of the stack hold the argument and every other word is zero, for s from 0 to 10; a class whose entry frame has fewer than s slots is refused at admission. A binding that is the entry of a class and is also passed as a value: the process reads its argument from slot 0, and the closure call of the same binding reads its own (2M7, with the call gate's test). | A harness start step that writes s + 1 words leaves a nonzero word at s |
| Zero stack | A process started in a slot whose previous process wrote every word of the stack reads zero in every slot it has not written; no instruction and no start step runs before the last clearing step, with a pause after every one; the clearing is ⌈S/16⌉ steps charged to the new process | A harness that makes the slot runnable after the first clearing step: the entry function reads a word of its predecessor |
| Admission for spawn | A spawned class whose heap space is below w of its argument type, whose mailbox cannot hold its largest argument, or whose argument type has no value within the limit is refused | One word more is admitted |
| Detachment | After the end and before any cleanup step: a kept `pid`, the service and a host `post` give `Closed`, `whereis` gives no `pid`, a firing of an old registration is ignored, a completion for a transfer of the process publishes nothing and retires the transfer, and the mailbox is byte for byte as the end left it | A harness that advances the generation and leaves the slot live admits the post |
| Marks first | A process that ends inside a writer's callback inside a loan's: the loan is back with its driver and the writer's block with its pool, innermost first, before any cleanup step and before any step of another process, also when the app has no fuel left in the period. A process of a halted app that holds a loan gives it back before any step of any app runs, also when its own app has no fuel left in the period. | A harness that runs the cleanup first: the cleanup of requests meets a block that an open scope still holds |
| Count | A process that ends with a repeating timer pending at a count of 3, whose marker is the only record in its ring, reports one discarded item; with two messages and one pending firing, three; a child that ends before its start step, one | A harness that cancels before it counts reports none |
| Clean slot | A process is ended with a registration slot in each of its five states in turn, and a process is then spawned into the same process slot: its ring is empty, every registration slot is free, without a marker, at generation zero; its first registration is given the token of slot 0 at generation 0, fires and is delivered; no request and no mark remains; the `spawn` writes a constant number of words outside the ring (2H5) | A harness cleanup that cancels where it should clear: after an end in the pending state the first firing is never delivered. A harness cleanup that skips the registrations: the next process has one slot fewer. |
| Monitors | A monitor registered before the end fires once when the search passes it; one registered between the detachment and the search fires at once and not again; one registered after the search fires at once; one that is canceled before the search, and one whose watcher has ended, do not fire | A harness `monitor` that does not fire at once on an ended incarnation: the one registered after the search never fires |
| An end is paid | A parent that spawns a worker that returns at once, for N rounds, beside another app that stays ready, in the configuration of the envelope: the first app is charged N times 242 fuel for the spawn, the clearing, the start step, the return and the cleanup, and 2 for every `spawn` that returns `NoSlot`; the service accounts are charged nothing; the other app receives its share of every round; and with one worker slot every `spawn` before the cleanup is done returns `NoSlot`. This is the counting test for the cost of an end and of a start. | A harness that runs the cleanup and the clearing as service work: the app's charge is short by N times their cost |
| A halt is one change | The trace of [2H6](#2h6--a-fault-under-restart-app-in-an-app-with-fifty-slots) with 2, 50 and 1,000 slots, with and without marks, by a fault and by the host's stop: the step that faults, and the call, change one slot and none; from that change on every worker is `Closed` to a send and to a host `post` and runs nothing; the tranches of the halt visit at most 8 slots each, cost 1 + the slots visited and S + ⌈S/8⌉ together, and are charged to the app's mandatory account; no step of any app runs before the last of them; the app is reached again only when its last started slot is live. This is the counting test for a halt and a start. | A harness halt that detaches every live slot in the step that faults: the slots it visits grow with the app |
| Restart rule | n = 5, W = 60,000: the waits are 937, 1,875, 3,750, 7,500 and 15,000 ms; a process that faults in its first instruction is restarted exactly five times, also when every first instruction comes 100 s late; the case with `fuel_per_10ms = 16`, a limit of 1 and a window of 10 ms escalates at its second end; with a limit of 16 a decision reads 16 values and no more | A process that stays alive for more than W between its ends is restarted every time |
| Time alive | The two cases of [2H7](#2h7--two-readings-of-the-restart-clock): the process that waits 20 ms for fuel after its first instruction is restarted every time under a window of 10 ms; the process that the halt of its app ends has that lifetime in its T, and its earlier failure is outside the window at its next end | A harness that adds time alive only at a restart escalates in the second case |
| One allowance | Returns and faults alternate and escalate at the same count. A process with `restart-app` escalates after n restarts of the app. | Two processes each below their limit do not escalate |
| States | Every row of the three transition tables and every cell of the table of pending units, with the state the health interface reports. A supervisor that faults under `restart-app` while a worker slot is empty: after the wait the supervisor is live and both worker slots are empty. A host stop during the app's wait, and during its start, leaves it stopped. | A spawned class with `on_fault = "restart"` is refused at admission, and so are a window of zero and a limit of 0 or of 17 |
| Retirement | The cases of [2H8](#2h8--a-slot-at-its-last-generation), on a harness whose generations have three values: a restart that would need the retired slot is an escalation, and the slot is never in backoff; a retired slot of a spawned class is not on the list, and `spawn` returns `NoSlot` when it was the last; an app with a retired started slot, and an app at its last generation, does not start, also after a host stop and a host start | With one generation left the process is restarted |

M8.10's reference ledger predicts every `Full`, `Closed`, `TooLarge`, `NoSlot` and `ArgTooLarge` of a trace, and the fuel of every messaging step, cleanup, clearing and tranche of a halt, from the arithmetic of this note: record sizes, B − 4R, the limits, the prices, the empty slots, the cleanup cost and the words of a stack.

## What other gates own

| Subject | Fixed here | Owner of the rest |
|---|---|---|
| A reservation across a wait | It stays open while a receive waits, the receive debits the w of its instruction's descriptor from it, and a wrapper built afterward is an ordinary allocation from it | G4: the reservation balance as the verifier checks it, which refuses an image whose `RESERVE` before a receive is short |
| The byte object that a decode creates | Header, count and bytes as design section 6 lays them out | G4: how an image names the shape of a byte string |
| The frame of an entry function | The start step writes exactly the s slot words of the argument, at words 0 to s − 1, with s from the verified descriptor. A mailbox value occupies no slot. The start step is charged to the new process, by the bytes of the argument record. This gate needs those words to be the parameter words of the entry function, all of them and no other. | G3: the admission of a class (`entry_arguments_exceed_frame`, `entry_frame_exceeds_stack`); that the entry function of a class has no closure parameter, with its test; what the other slots hold |
| A process that has returned | The entry function returns `unit`, which is no word. The step that returns is the unit that detaches the process. | G3: the return instruction |
| The zero frame stack | A process clears its stack in its own turns before its start step and its first instruction, charged to its app | G2: the clearing turn as a kind of turn. G3 and G2: the idea of clearing only up to the highest word the previous process could have written. |
| The operand spans of messaging instructions | The span of a receive, a `send`, a `spawn` and a registering operation is the s slots of the instruction's descriptor, with the origin and the count where a receive returns them. The step tests that descriptor against the one its mailbox, destination or class has. | G3: `slot_out_of_frame` for an operand span |
| The width of a sendable type | At most ten slots | G3: the 12 words of a call |
| The size of a message type | Its canonical form, which writes datatypes out, has at most 4,096 nodes and 32 levels, counted before the form is built | G5: the 256 leaves and 4,096 nodes of a type, counted without entering a declaration |
| Marks at the end of a process | They are removed first, innermost outward, as the mandatory part of the teardown. Removing a region mark is a tranche of 1 fuel. | G3, G7b: how removing a mark resolves its scope. G7b: the cost of removing a scope mark. |
| The result "the process waits" of the interpreter | The receive step ends the turn with the process waiting | G2: the engine loop and the wake |
| The cost of a pending unit | Every unit of this note has a cost that is known from one word: a step that writes a message from its descriptor, a receive step from the head of its ring, a cleanup or a clearing step from its cursor, and a start unit costs 1. Only the cost of a receive step can change while its process is paused, when a record arrives or a dead marker is revived. No cost is learned by a walk. | G2: the rule by which the engine asks a cost again, and the measurement of the uncharged stretch between two polls |
| Funding of the end of a process | The removal of marks is mandatory work of design section 11, and the detachment of the holder of a due scope is the outcome of the expiry tranche, never of an observation. A slot that is ending is a ready worker from its detachment, and its cleanup is work of the app, done in its turns. | G2: mandatory work and its queue, what happens at an exhausted allowance and in a stopped app, and the model cases |
| The halt and the start of an app | A halt is one change of the app's state and generation, by a step, by an expiry tranche or by `smlm_stop`, and every path into a process tests the state of its app with the state of its slot. What a visit of the halt's tranche does to a slot, and that 1 fuel for a slot is its cost. A start is one change, after which every started slot becomes live by a unit of its own in the app's turns. The halts that the restart rule allows in a period. | G2: the tranche that ends the processes of a halted app, its place in the mandatory queue and its account; the model case of a halt. G8a: what the host's stop and start return. |
| Firings | They are service work. A timer that is served late fires in one transition, and a timer whose process has gone is served once. The time of a slot in backoff and of a halted app are timers of the engine's own source. In the order of that source a `receiveBy` has the position after the registration slots of its process, a slot in backoff the one after that, and a repeating timer stands at its next deadline. | G2: the service classes, their budget, and the order of a source: deadline, app slot, process slot, registration slot |
| The clock | Arrival times and time alive are clock values of the last observation, 64 bits. A host `post` must observe before it sends. | G2: the clock contract and where a host call observes. G8b: the inbound queue of `enqueue`. |
| Sender identities | A number from 1 to 65,535 per sending app or host endpoint | G8a: the catalog's numbering |
| Admission checks of this note | Their arithmetic, on the figures the verifier derives. A restart limit from 1 to 16 and a window of at least 1. A class names the descriptors of its mailbox and of its argument, and a route names its own. | G8a: where they run; what a host start returns for an app that cannot start or whose slots are not all empty; `spec/budget` |
| Failures raised here | Engine faults of a process, and failures of the engine's own invariants ([Two kinds of failure](#two-kinds-of-failure)). After a decode that fails, the process does not run again and is not collected. | G8b: the classes of engine fault and recovery |
| The host's C endpoints | They use the engine's codec with a descriptor for a C structure, and agree with a mailbox by canonical form like any route | G8b |
| The health policy | The age of the oldest live item, an argument record included, and where its time is kept. Only the mailbox of a live slot is read. | G8b |
| Completion registrations and device subscriptions | A slot owns the link to its source, and the link to a request is the request's identity. Delivery detaches; cancellation and clearing stop. No step of this gate returns a block or frees a transfer record. | G7a, G7b: the six requirements and the eight traces of [A registration owns a link, never a block](#a-registration-owns-a-link-never-a-block) |
| Shared transfer records | Until its cleanup an ended process holds only records that the request slots of its app account for | G7b: the most records one app can hold with its abandoned transfers, and whether admission reserves them or the planning report shows the interference |
| A `bytes` value read through a loan | The sizing walk reads it as any instruction would, with the loan's generation and length tested first | G7b |

The G3 note leaves five things to this gate, and each has its answer above: the start step writes exactly the slot words of the argument, a number taken from the verified descriptor ([The start of a process](#the-start-of-a-process)); the destination of a receive is an operand span that admission derives from the descriptor ([Receive](#receive)); a sendable type has at most ten slots ([Bounds](#bounds)); the teardown of a process removes its marks first ([Marks](#marks)); and no instruction runs before the stack of its process is zero, with the clearing charged to the app that started the process and bounded by its share ([The start of a process](#the-start-of-a-process)).

The G2 note hands seven things to this one. The halt is one change, every path into a process tests the state of its app, and the cost of the tranche that ends the processes of a halted app is confirmed ([States](#states), [Who pays](#who-pays)). A slot that is ending is ready from its detachment ([Who pays](#who-pays)). What detaches the holder of a due scope is the expiry tranche and not an observation ([Detachment](#detachment)). The order of the timer source has a key for `receiveBy` and for a repeating timer ([Registering](#registering)). The cost of a receive step changes when a message arrives, and the engine asks it again ([The price of a step](#the-price-of-a-step)). `NoSlot` lasts until the cleanup of a slot is done, and the first instruction of the next process waits for the clearing of its stack as well ([Spawn](#spawn)). And the removal of a region mark costs 1 ([Marks](#marks)). The G5 note leaves the bound on a description that writes declarations out to this gate ([The schema](#the-schema)).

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
| H7. Releasing a completion registration and canceling a request have incompatible lifetimes | Right, and partly another gate's | A registration ends as delivered, canceled or cleared. Delivery removes the link and leaves the request to be observed. Cancellation and clearing release the request by its identity, and what becomes of its transfer and its block follows design section 13: this gate returns no block. The request and transfer side goes to G7b as requirements and traces. [The end of a registration](#the-end-of-a-registration), [A registration owns a link, never a block](#a-registration-owns-a-link-never-a-block) |
| H8. Mandatory teardown lets a cheap operation induce expensive engine work | Right | What stays mandatory is the removal of marks, each made by an instruction the process paid for, and at a halt one visit of each process slot of the app. The search for monitors and the ending of registrations and requests are cleanup, done in the app's own turns and charged to it, with a stated cost per class, and a slot is usable again only when that is paid. The stack is cleared by the next process in its own turns before it runs a step. Both bound the rate by the app's fuel. `spawn` takes a slot from a list, with no search. The schedule with a spawn and return loop beside a ready app is a test here and a model case handed to G2, which also confirms the cleanup and clearing turns. [Who pays](#who-pays), [The start of a process](#the-start-of-a-process) |
| M1. The decoded bound is undefined for some permitted configurations | Right, declined in one part | A type is sendable under L only if its smallest encoding is at most L, and admission tests that against the limit granted. w is the largest amount over all choices of constructors, whether or not a message can carry them. Declined: the largest encoding that a type can attain within L is not computed. It would need the set of sizes each type can take. Admission asks instead for a mailbox that holds min(L, e) bytes, which is never too little: for `Stop \| Pair of bytes * u32` under a limit of 5 it asks for 20 bytes where 16 would do. [Bounds](#bounds), [State and invariants](#state-and-invariants) |
| M2. The conservative bound rejects types far below the limit | Right | w follows the choices of constructors. It is above the need by the rounding of byte objects and by choices that no message can carry. The review's type has w = 70 and is sendable. [Bounds](#bounds) |
| M3. Two-byte tags do not cover every constructor count | Right | A canonical form has at most 4,096 nodes and every constructor is one, so a sendable datatype has fewer than 4,096 constructors, and tags of one and two bytes cover every count. [Wire encoding](#wire-encoding), [The schema](#the-schema) |
| M4. The codec work bound is false for rejected sends | Right | The bounds of sizing, encoding and decoding are stated apart. Sizing stops at the first sum above the limit of the sender's app, and a `send` costs the price of its descriptor whatever the value. [Work](#work), [The price of a step](#the-price-of-a-step) |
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
| Cut 5. Reconsider the separate object-count limit | Partly the owner's | The count is the rule of the design, and the verifier establishes it. Its consumers are the stack, which needs a bound on nesting, and the bound on the entries of a walk. Replacing the rule is a matter of language scope and is the second question to the owner. An array cannot go altogether: leaving a boxed constructor of the sender's value needs the place of its parent, and the sender's objects cannot hold it. |
| Cut 6. Keep one-step decoding provisionally | Kept, with the claim corrected | A decode can do more work than any send. The step is measured for the largest message in bytes and in words. [Decoding is one step](#decoding-is-one-step) |
| Cut 7. Remove `selected_head_changed` | Done | M8 above. |
| Cut 8. A small executable model of restart and teardown | Done | [A specification of the lifecycle](#a-specification-of-the-lifecycle) |

## Answers to the external review, round 2

The second review of this note is `records:reviews/2026-12-16-gpt-6.3-astra-g6-round2.md@2db4690`. Its verdict is another draft, keeping the physical marker queue, the permanent marker capacity, the reservation by message type, the sequential construction of decoded objects and the cleanup charged to the owning app. Each finding is taken as a claim and checked against the design and the other gate notes; the table says what the note states in answer, what is declined and why, and what goes to another gate.

| Finding | Verdict | Answer |
|---|---|---|
| 2C1. Wire equality does not establish the destination span of a receive | Right | Every instruction that encodes or decodes names one descriptor, and that descriptor alone gives the step its operand span, its room and its table. The step tests by index that it is the descriptor of the mailbox, before it writes. Wire agreement is the equality of canonical forms and is used at binding only; slots and decoded words are each image's own, and design section 12 says so of sizes: only the encoded ones follow from the form. The review's two descriptions are worked in both directions and are a test, with the destination at the last slot of the frame and with no word free in the heap. [One descriptor for each step](#one-descriptor-for-each-step), [2C1](#2c1--two-descriptions-of-one-type) |
| 2C2. Cancellation and teardown can release a block that the hardware still owns | Right. The hardware's side is G7b's. | No step of this gate returns a block or frees a transfer record. Ending a registration releases the request by its identity; a request that is canceled while submitted leaves an abandoned transfer, which keeps its record and its block until the engine retires it. A completion for a process that has ended publishes nothing and still retires its transfer. G7b receives six requirements and eight traces, each of which records when the block becomes reusable, and the test of this gate checks that its function makes one logical call and touches no pool. [A registration owns a link, never a block](#a-registration-owns-a-link-never-a-block), [2C2](#2c2--a-cancellation-while-the-hardware-owns-a-block) |
| 2H1. The calculation and the definition of w give different answers | Right | The definition is the calculation: w is the largest amount over all choices, whether or not a message can carry them, with the division rounded toward minus infinity. The pass is a table of signed values in which an absent value has a name and nothing is clamped. Both of the review's examples are rows of the bounds table, with their consequences: w = 7 where a value needs none, and a refusal. Declined: leaving out the choices that cannot be sent, in either of two forms, for the reasons under [Bounds](#decisions-and-reasons-2). What the rule refuses is listed for the owner. |
| 2H2. A receive's pending fuel cost can change before it commits | Right. The contract is G2's, and it has changed. | Design section 11 states that a cost holds for the state it was asked in and that the engine asks again after another worker's unit or a host call, with this receive as its example. This note states what that asks of it: the cost of a receive step is known from one word, the length at the head, it changes only upward and only by an arrival or a revival, and the review's trace is worked and is a test. A step that writes a message is priced by its descriptor, 2 + ⌈M/32⌉ for the largest message M of its type, so that asking the cost of a `send` walks no value. Declined: an inspection step with a claimed head, which adds mailbox state for a price that stays; and one price for every step of a receive, under which a wait would cost as much as the largest delivery. [The price of a step](#the-price-of-a-step), [2H2](#2h2--a-message-posted-before-a-paused-receive) |
| 2H3. The codec's entry-count proof admits a zero-progress entry | Right | A datatype entry has two or more constructors, or is boxed with a run. Any other one-constructor datatype has no entry. The verifier refuses the rest under `schema_representation_invalid`; the review's boxed singleton is its sample and the seed of the work test. The bound of a decode that fails is stated apart, as one entry more. [The schema](#the-schema), [Why a decoded object is well formed](#why-a-decoded-object-is-well-formed) |
| 2H4. Registration does not establish the mailbox schema invariant | Right | A registering operation decides first: it tests that its descriptor is the mailbox's, sizes the message, finds a slot and makes the checks of its source before it takes anything. Admission checks its source span from the same descriptor. Another descriptor is an engine fault of the process, as for a `send`. [Registering](#registering) |
| 2H5. Cleanup leaves a marker state that can lose the next incarnation's event | Right | The cleanup clears a registration slot: the source is stopped, a pending firing is counted, and the slot is in its initial state, free, without a marker, at generation zero. The invariants of a mailbox are claimed for live slots, and the last cleanup step establishes the state of an empty slot. The trace is a case, a constraint with a variant in `spec/mailbox`, and a test over all five states. [The end of a registration](#the-end-of-a-registration), [Cleanup](#cleanup), [2H5](#2h5--a-process-that-ends-with-a-marker-in-its-ring) |
| 2H6. Detachment is not constant work under the restart and halt rules | Right | The restart limit is at most 16, so the decision reads at most 16 values. An app halts in one change of its state and generation, which every path into a process tests. The ends of its processes are the mandatory tranches of design section 11, of at most 8 slots each, and this note states what a visit does and confirms its cost of 1 for each slot. An app starts in one change, after which each started slot becomes live by a unit of its own, and it runs when the last is live. The halts that the restart rule allows in a period are stated for the planning report. The measurement covers the longest history and a tranche of eight live slots. [Restart](#restart), [2H6](#2h6--a-fault-under-restart-app-in-an-app-with-fifty-slots) |
| 2H7. The restart clock has incompatible definitions and misses some lifetimes | Right | There is one clock: an incarnation is alive from its first instruction to its end, on the engine's clock, every wait included. T grows at every end. The count is of recorded values with T − h < W. Both examples are worked, are tests, and are cases of the lifecycle specification, which has two started processes. Design section 12 counts a wait for fuel as time alive. [The restart rule](#the-restart-rule), [2H7](#2h7--two-readings-of-the-restart-clock) |
| 2H8. Retirement and exhaustion still leave contradictory transitions | Right | Retirement is a row of the decision at the detachment, ahead of the restart rule: a restart that would need the slot is an escalation, and the slot never enters backoff. A retired slot of a spawned class leaves the list. An app with a retired started slot, or at the last value of its own generation, cannot start, and what the host's start returns is G8a's. The lifecycle model has five generation values where it shows escalation and three where it shows exhaustion, and the premises of the escalation property are stated. [States](#states), [2H8](#2h8--a-slot-at-its-last-generation) |
| 2M1. The codec needs a continuation for flat constructor alternatives | Right | A run ends in an end mark, which states the unused slots of a flat datatype and where the walk continues, and the verifier derives both. The codec keeps nothing for a flat datatype. The review's type is worked entry by entry, and flat and nullable datatypes nested in each other are in the work test for all three walks. [The schema](#the-schema) |
| 2M2. Canonical-form validation has no independent depth bound | Right | A canonical form has at most 4,096 nodes and 32 levels. The compiler counts both from the declarations before it builds a form or a table, and the verifier counts as it reads, in one loop with a stack of 32 and checked arithmetic. The counts of the grammar are stated. The corpus holds deep one-constructor wrappers, aggregates without parts and runs that end early. The review takes the bound of the locality gate to cover the form. It does not: that gate's counts stop at the name of a datatype, and a chain of declarations that each use the one before twice has a small type and a form that doubles at every step, with no wire bytes at all. The count of this note is of the form with its datatypes written out, and it is made before anything builds or walks the form. [The schema](#the-schema) |
| 2M3. Completion observation before notification delivery is unspecified | Right. The answer is G7b's. | The link to a request is its identity, so ending a registration whose request has been observed and released acts on nothing, and never on a later request in the slot. A cancellation inside the scope of an observation does not return the block. Whether a result can be observed before its message is delivered is put to G7b, with a recommendation, and both cases are among the eight traces. [A registration owns a link, never a block](#a-registration-owns-a-link-never-a-block) |
| 2M4. The resource-isolation claim overlooks shared transfer records | Right | The claim is narrowed to what holds: until its cleanup an ended process holds request slots and blocks of its own app, and records that the request slots of its app account for. That abandoned transfers let one app hold more records of a shared driver than it has request slots is stated, with the review's example, and the bound goes to G7b. [Who pays](#who-pays) |
| 2M5. The accounting tests omit the spawned process's start step | Right | A round is a table: 2 + 216 + 2 + 3 + 19 = 242 fuel, with the start step. A `spawn` that returns `NoSlot` is charged the price of its descriptor each time. The test asserts that a refused spawn leaves the class and its slots as they were and changes the caller's result and its app's accounts. [Who pays](#who-pays) |
| 2M6. The mailbox and lifecycle models need stronger exploration bounds | Right | `registers` and `ends` are bounds of the mailbox model. `end_pending` has its marker in the ring. The monitor property is "at most once", and "exactly once" under stated conditions, and its variant is one in which a monitor never fires. The lifecycle model has two started processes. Every variant has a trace that reaches its finding. [Changes to spec/mailbox](#changes-to-specmailbox), [A specification of the lifecycle](#a-specification-of-the-lifecycle) |
| 2M7. An entry function that is also used as a closure has two argument layouts | Right. It is G3's. | This gate needs the argument words to be the parameter words of the entry function, all of them and no other. The call gate states that the entry function of a class has no closure parameter and that a binding used both ways is compiled as two functions. The need and the test are stated here. [The start of a process](#the-start-of-a-process) |
| 2L1. The token test contradicts the documented token semantics | Right | The test separates the two guarantees: a firing that a source holds from an earlier incarnation is ignored on the generation of the process, and a number that equals a current token of the caller cancels that registration. [Tokens](#tokens) |
| 2L2. The health bound needs an explicit rule for the argument record | Right | An argument record is an item, with the time of its `spawn`. It is the first record of its ring, so the bound of R + 1 headers holds for a child that is still clearing its stack. [Arrival time](#arrival-time) |
| 2L3. Several negative tests cannot have the advertised result | Right | Tests of verifier rules and tests through the harness are kept apart. The rules have an order, each has a sample that is one edit from an accepted base, and the three samples the review names are replaced. [Tests M8 derives](#tests-m8-derives) |
| 2L4. The owner options overstate the effect of relaxing the object limit | Right, and it changes question 2 | A tuple of nine `bytes` has 27 slots. The example is a boxed constructor, the limits that stay are named, and the bounds under a limit on nesting are derived from the 128 words for a decode and for the sizing of any value. The recommendation is to keep eight objects for 0.1, until the largest step is measured. [Questions for the owner](#questions-for-the-owner) |
| Security pass: memory safety | Right | One descriptor serves admission and every write of a step, the origin and the count included. A registration's span and descriptor are checked before anything is stored. The stack and the progress of the codec are bounded. The offset moves last. The prerequisite for G8b is stated: after a decode that fails, the process does not run again and is not collected. [Two kinds of failure](#two-kinds-of-failure) |
| Security pass: isolation | Right | A process slot is as new after its cleanup, registration states and generations included. A `pid` in a message is its sender's statement. |
| Security pass: untrusted images and wire bytes | Right | 2M2, 2H3 and 2H4 above |
| Security pass: device data and asynchronous ownership | Right | 2C2 above. The sizing walk tests a loan's generation and length before it reads through it. |
| Security pass: resource exhaustion | Right | The price of a `send`, a `spawn` and a registration is a constant of the descriptor, the price of a receive step is read from one word, and no walk is made to learn either. The free registration slot is found in a bitmap of at most eight words. The restart decision is bounded. A halt and a start are one change each, with tranches of at most 8 slots and one unit for each started slot. A timer whose process has gone is served once. Shared transfer records go to G7b. The measurement list has the rest. |
| Cuts 1, 2, 6, 9, 10. Keep the queue and the marker reservation, the reservation by type, one function that ends a registration, the separate lifecycle model, and one-step decoding | Kept | The function that ends a registration has a third way and reports what it discarded. The lifecycle model has the bounds the review asks for. |
| Cut 3. One verified local descriptor throughout an operation | Done | 2C1 above |
| Cut 4. Choose origin option A | The owner's | The question stands as it was. |
| Cut 5. Prefer a limit on nesting in principle; keep eight objects until the bounds are shown | Agreed | Question 2 carries that recommendation. |
| Cut 7. Keep app-level backoff; complete retirement; reconsider the history | Done | 2H8 and 2H6 above. The window stays exact, over at most 16 values. |
| Cut 8. Give cleanup the initialization of registration slots | Done | 2H5 above |

## Questions for the owner

Two decisions here change the language surface.

**1. The receive that returns its origin.** The engine delivers the origin and the count with every message, in slots. The question is what the `PROCESS` signature offers.

| Option | Signature | Consequence |
|---|---|---|
| A | Add `receiveFrom`, `receiveFromIn` and `receiveFromBy`, which return `{message, origin, missed}` where the plain forms return the message, and a `serveFrom` whose handler is given the same record. Remove `origin` and `missed`. | No state "of the message received last". The rules that a timeout leaves it unchanged and that it is `Peer 0` before the first message go, and with them the hazard N19 describes, a library that receives on its caller's mailbox and changes what `origin` reports. Eight functions instead of six. A program that keeps the result of `receiveFromBy`, and does not match on it at once, allocates an object of s + 4 words for every message that has a slot: 5 words for `u32`, where a kept `receiveBy` allocates none, and 8 for the four-slot message of A5, where it allocates 5. A message used with these forms has at most nine slots, since the result of a function has twelve words. |
| B | Add the four forms and keep `origin` and `missed`. | Both ways exist. Three words of state per mailbox and the rules above stay. Ten functions. |
| C | Keep `origin` and `missed` only. | Nothing is added and nothing more is allocated. N19's hazard stays, documented. |

Recommendation: A. The external review prefers it as well, with the reservation computed from the result type, which this note does. The allocation is paid only by a program that stores the option; the usual `case` on the result builds nothing. The names follow `recvVecFrom` of the SML Basis sockets. Until this is answered the design keeps `origin` and `missed` as they are. The parked slice is small: the spelling of the forms, the two accessors and their three words of state. Everything else in M8.7 is independent of the answer.
**2. The limit on the objects of a message.** The design allows a message type at most eight objects. The number has two consumers in this note. The codec's stack needs only that boxed constructors nest at most eight deep. The bounds on the entries of a walk use the count itself: at most eight entries of a walk open an object, which is what makes a decode n + 8 entries and the sizing of any value at most 265 ([Work](#work)).

What the count refuses, and a limit on nesting would allow, is a value with more than eight objects side by side. A record does not show it: a record of nine `bytes` fields has 27 slots and is refused for its width whatever the answer here (2L4). The example is one slot wide: a boxed constructor that carries nine `bytes` fields is ten objects nested one deep, and so are nine boxed fields beside one another in a tuple.

| Option | Rule | Consequence |
|---|---|---|
| A | A type is sendable if boxed constructors nest at most eight deep | The types of the example become sendable. The stack stays at eight entries. The other limits stay as they are: ten slots, w of at most 128 words, a smallest encoding within the limit, and the nodes and levels of the canonical form. The bounds of a walk follow from the 128 words, which count every choice of constructors and hold at most 64 objects of a boxed constructor: n + 64 entries for a decode, and L + 65, so at most 321, for the sizing of any value. A step priced by its bytes then visits up to 56 more entries for the same fuel. |
| B | Keep "at most eight objects" | Nothing changes. The verifier derives the count, and the bounds stand at n + 8 and 265. |
| C | No rule beside the 128 words | The stack has 64 entries, half a kilobyte of native stack in every walk. The bounds are those of A. |

Recommendation: B for 0.1. A is the better rule in the end, because it states what the stack needs and nothing more. It also raises the work that the largest message step does for its price, and whether that step meets the service target is not measured yet (`message_step_fits`). No program of the plan needs a type that B refuses. So the count stays until the measurement exists, and relaxing it then is a change of one figure and one comparison of the sendable check. The second review recommends the same (cut 5).

Fifteen decisions are not forks, but they change what a programmer or an integrator sees, and the owner may want to look at them first.

- A receive needs room for the largest message of its type, so `HeapLimit` and `RegionLimit` at a receive do not depend on the message that arrived ([The room a receive needs](#the-room-a-receive-needs)).
- That room counts every constructor of the type, also one that no message within the app's limit can carry. `Stop | Big of bytes * (123 fields of u8)` under a limit of 124 is refused, and `Stop | Pair of bytes * u32` under a limit of 5 reserves 7 words for a value that needs none. The second review accepts the rule subject to the owner's agreement ([Bounds](#bounds)).
- A `send`, a `spawn` and an operation that registers cost the price of the largest message of their type, whatever the value: 10 fuel under a limit of 256 for a type with a `bytes` field, also for a message of two bytes. `max_message_bytes` lowers it. A receive is charged by the bytes it takes ([The price of a step](#the-price-of-a-step)).
- A message type, with its datatypes written out, has at most 4,096 nodes and 32 levels, so a datatype in a message has fewer than 4,096 constructors and a tag is one or two bytes ([The schema](#the-schema)).
- A message's framing is 12 bytes, not 8, and records are padded to four bytes: a 512-byte mailbox with four registrations holds 24 summaries, not 33 ([Records](#records)).
- A class has at most 256 registrations, and registering with none free or with a message above the limit is a `Quota` fault ([Registrations](#registrations)).
- The waits between restarts are derived from `restart_limit` and `restart_window_ms`. The limit is from 1 to 16. The window is measured in the time a process has been alive, which runs from its first instruction to its end and includes every wait in between, and each process of a class has the allowance ([Restart](#restart)).
- The cleanup of a process that has ended is paid from its app's fuel, in its app's turns, and so is the clearing of the stack of a process that starts. A `spawn` into a class whose slots are all in use returns `NoSlot` until one cleanup is paid ([Who pays](#who-pays), [The start of a process](#the-start-of-a-process)).
- An app that starts makes the slots of its started classes live one at a time, in its own turns, and none of its processes runs or can be reached before the last is live ([States](#states)).
- A sendable type has at most ten slots. A wider group of values is declared as a datatype ([Bounds](#bounds)).
- A sender's identity is at most 65,535 ([Records](#records)).
- Admission refuses a class whose mailbox type or argument type has no value within the app's message limit, a restart window of zero, and a restart limit of zero or above 16 ([Bounds](#bounds), [The restart rule](#the-restart-rule)).
- A repeating timer with a period of zero has a period of one tick ([Registrations](#registrations)).
- A value of type `'m mailbox` occupies no slot, and no instruction names a mailbox ([Receive](#receive)).
- An argument that a new process has not yet taken counts as an item of its mailbox for the health policy, with the time of its `spawn` ([Arrival time](#arrival-time)).

## Tracker items

Found while writing this note and not settled by it. Tracker files are outside this change, so none is filed or edited here; updates to items that exist are listed with them.

1. **`g6_messaging`** (`gates`, critical). Its question becomes the two under [Questions for the owner](#questions-for-the-owner), the second with the recommendation to keep eight objects for 0.1, and the fifteen decisions. Verdicts: `destructive_skip` confirmed, with the evidence under [Ideas](#ideas); `private_decode` stays untested and waits for `message_step_fits`. The body names both reviews of the note and what the gate also settles: one descriptor for each step, the prices, the bounds on a canonical form, the three ways a registration ends, the halt and the start of an app, and the clock of the restart window.
2. **`mailbox_spec_lags_g6`** (`spec`, high). The rewrite of [Changes to spec/mailbox](#changes-to-specmailbox): 19 constraints, each with a broken variant, `end_leaves_state` among them; the bounds `registers` and `ends`; `end_pending` with its marker in the ring and `end_in_each_state`; no `selected_head_changed`; a `reserve` step; a registration with its own identity and kind; ticks. `spec/layout` gains the five figures with the three values of the pass, the nodes and levels of a form, the slots of `pid` and `service`, and the two options. `spec/image` states the schema section, its nine rules in their order and the bounds of a form as named facts.
3. **`lifecycle_spec`** (`spec`, high; needs `g6_messaging`). `spec/lifecycle` as under [A specification of the lifecycle](#a-specification-of-the-lifecycle), before M8.9: two started processes, the generation bounds of the two kinds of case, the tranche of a halt, and fifteen constraints.
4. **`budget_spec_lags_g6`** (`spec`, medium). Beside what it lists: a restart limit from 1 to 16, where the relation `restart_bound` allows 65,535, and a window of at least one; the smallest encoding against the limit; the mailbox against min(L, e); a restart history of at most 16 times for each process; the cleanup cost and the clearing cost of each class in the ledger and the planning report; the halts of a period and the fuel of a halt, S + ⌈S/8⌉, for the mandatory figure; the price r of each descriptor; a registration of 96 bytes in the illustration; sender identities up to 65,535. Closes the second and third configurations of `budget_accepts_inconsistent_limits`.
5. **`design_text_after_g6`** (`project`, medium). What stays outside the sections this gate edits: section 10's list of what the verifier checks, which gains the nine schema rules; section 9, where `slot_out_of_frame` covers the operand span of a messaging instruction; section 18's table, which gains the lifecycle specification; section 4's fault table, which has no row for an engine fault; Appendix B, where the restart intensity of an Erlang/OTP supervisor is measured in time alive; plan M8.9, which gains the cleanup and the lifecycle specification. And one thing no section states: whether an abstract type such as `Time.instant` can be a field of a message, and how the canonical form names it. That needs a decision before the Basis uses one in a message.
6. **`message_schema_node_bound`** (`project`, medium). Settled by [The schema](#the-schema) and design section 12: a canonical form has at most 4,096 nodes and 32 levels, counted from the declarations before a form or a table is built, by the compiler and by the verifier. Closes as done when `spec/image` carries the two bounds, which is part of `mailbox_spec_lags_g6`.
7. **`codec_object_limit`** (`project`, low; tag `simplify`). The idea `object_limit_from_codec_only` is refuted as it is stated: the count has a second consumer, the bounds on the entries of a walk. The item waits for the owner's answer to question 2 and for `message_step_fits`.
8. **`capability_not_sendable_in_messaging`** (`project`, high). Closed by the sentence in design section 12, "Sendable types".
9. **`stop_interval_fits_target`, idea `message_step_fits`** (`performance`). The measurement covers a `send` of 256 bytes; a delivery of 256 bytes into 66 words; a delivery of 31 one-byte tags into 125 words; a walk through eight nested constructors with their end marks; the sizing of a value far above the limit, which stops within 265 entries; a cleanup with the most monitors; a restart decision over 16 values; a tranche of a halt over eight live slots that all hold marks; and the asking of the cost of a receive. If the decode with many words fails the target, the remedies in order are a charge that counts w, lower limits, and `private_decode`. Verdict untested.
10. **New: `send_price_by_type`** (`performance`, low). Idea, untested. Claim: a `send` priced by its descriptor makes a short message of a type with a `bytes` field pay for the longest, up to 10 fuel for two bytes, and a price by the value with the size kept from one charged walk would lower it at the cost of one saved number for each paused process. The share of such sends in the fuel of the M8 examples, measured in the simulator, settles whether it matters.
11. **`g2_engine_ports_scheduling`** (`gates`). Its seven hand-offs are answered here: the halt as one change and the test of the app's state on every path; the cost of the tranche of a halt, confirmed at 1 plus the slots visited; an ending slot ready from its detachment; the expiry tranche and not the observation as what detaches; the positions of `receiveBy`, of a slot in backoff and of a repeating timer in the order of the timer source; the cost of a receive step that changes; `NoSlot`; the cost of removing a region mark. From this note to G2: an app starts in one change, each started slot then has a start unit of 1 fuel in the app's turns, and a live slot of a starting app is not ready until the unit that makes the last slot live, which the worker contract and the scheduler model need as a case; the halts of a period, the H of the mandatory figure; an app can start only when the visit of its last halt is complete.
12. **`g7b_asynchronous_ownership`** (`gates`). The six requirements and the eight traces of [A registration owns a link, never a block](#a-registration-owns-a-link-never-a-block), each trace recording when the block becomes reusable; whether a result can be observed before its message is delivered, with the recommendation; the most transfer records one app can hold with its abandoned transfers; the cost of removing a scope mark; the marks of an ended process are removed before its cleanup, as mandatory work.
13. **`g8a_admission_activation`** (`gates`). The catalog numbers sender identities from 1 to at most 65,535; admission runs the checks of this note on the verifier's figures, a restart limit from 1 to 16 and a window of at least 1 among them; a class names the descriptors of its mailbox and of its argument, and a route its own; the loader need not clear a frame stack; what the host's start returns for an app whose slots are not all empty, whose last halt is not yet visited, that has a retired slot in a started class, or whose generation is at its last value.
14. **`g8b_firmware_integration`** (`gates`). The two kinds of failure and which fault a process ends with; after a decode that fails, the process does not run again and is not collected; C endpoints that use the engine's codec with a descriptor of their own; `enqueue` stamps a message when the engine sends it; the health read counts an argument record as an item and looks only into the mailbox of a live slot. The line on an age that wraps at 2³² ms goes: a time is the whole clock value. The idea `lateness_without_receive` stays untested.
15. **`g4_memory_abi_allocation`** (`gates`). A reservation stays open across a receive's wait, the verifier debits the w of the instruction's descriptor at a receive and refuses an image whose `RESERVE` is short, and wrappers are allocations from the same reservation; how an image names the shape of a byte string.
16. **`g3_memory_abi_calls`** (`gates`). What its note leaves to this gate is answered: the start step writes exactly s words; the span of a messaging instruction comes from its descriptor, and the step tests the descriptor; a sendable type has at most ten slots; marks go first; the stack is cleared at the start in the process's own turns. This gate needs the argument words of a class to be the parameter words of its entry function, which G3's rule that an entry function has no closure parameter gives, with G3's test.
17. **`monitor_search_when_watched`** (`performance`, low). Unchanged: the idea stays untested, and the cleanup cost of a class with the most registrations, measured with and without the bit, settles it.
