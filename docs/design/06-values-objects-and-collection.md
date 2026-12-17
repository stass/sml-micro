# 6 Values, objects and collection

## Decisions every reader needs

- **Values are unboxed and typed.** Frames hold 32-bit slots, monomorphization gives every value one known type, and the compiler says which slots hold references, so the collector never guesses. One algorithm, normative in `spec/layout`, decides how each datatype is represented.
- **An object exists from the step in which the frontier of its space passes it.** Whatever creates an object, an allocation, a build, a decoded message or the collector's copy, writes every word of it beyond the free offset of the heap or the bump offset of the scratch, and the step that writes the last word moves the offset past it. Nothing reads beyond a frontier, so no step sees a half-made object and no process reads a word of its heap or scratch that it did not write.
- **One function resolves every reference word.** Loads, stores, closure calls, the freeze, the owner lookup of a view and the collector ask it. It gives an object only for a word that names an object start below a frontier, as the start map of that space records, of a kind the access accepts; for anything else the access faults with `Bounds` before it has an effect. A wrong word in an image that no compiler produced therefore harms only the process that holds it.
- **A reservation is a balance the verifier counts.** `RESERVE n` makes room for n words, collecting if it must, and admission tracks the reserved words still free on every path in one forward pass, so an allocation that takes from a reservation cannot fail. An allocation whose size is computed at run time is a collection point of its own.
- **The collector is a Cheney copying collector per process**, run in the process's own turns in steps of at most 16 words, and an evacuation is published, forwarded and recorded in the step that copies its last chunk.
- **A vector is a frozen array**, and a closure is an object whose shape names its function. A recursive group of functions has no object of its own.

## Context and requirements

The section serves the language (section 4), regions and locality (section 5), binary data (section 7), the compiler (section 8), the virtual machine (section 9), the image (section 10), the scheduler (section 11), processes (section 12) and host I/O (section 13).

Gate G4 settles the memory interface of allocation and collection before M5. The reviews behind it ask for the following, and each item names the part of this section that answers it.

| Requirement | Source | Answered by |
|---|---|---|
| Creating an object larger than one step can write must leave memory well formed at every stop | N07 (`records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`) | "Objects come into existence at the frontier" |
| Separate published limits for heap, scratch and image objects | N09 | "Object layout", limits by location |
| Reservation lifetime, the collector's intermediate state, an atomic publication of an evacuation | N10 | "Reservations", "Collection" |
| Recursive closures that can be built | B2 (`records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`) | "Closures and recursive groups" |
| A verifier that counts remaining capacity, refusing `RESERVE 8` before a loop of 4-word allocations | B3 | "The balance" |
| Cleanup state as the collector sees it | B4 | "Records of a scope" |
| Exact chunk counts for the largest object | B5 | "Collection", chunk counts |
| One checked function for every reference word; nothing for stack words, interior offsets, storage beyond a frontier or a target the access may not touch | G3 ([record](../gates/g3-memory-abi-calls.md), "What other gates own") | "One resolver" |
| A receive's room reserved across its wait and debited by the verifier | G6 (section 12) | "Reservations" |
| A build's destination unreadable until its write completes; the owner function for real objects | G9 (section 7) | "Objects come into existence at the frontier", "One resolver" |

**What exists.** The interpreter of the bring-up slice (M1) keeps a region state, a bump offset and a ceiling with region marks, with no memory behind the scratch, and `GET8` reads through one test byte object that a test gives a process (section 9, tracker `m1_test_byte_object_stopgap`). There is no heap, shape table, `RESERVE`, start map or collector. M5 builds them as this section describes.

## Overview

### Slots

Frames hold unboxed machine scalars in typed 32-bit slots. The compiler monomorphizes polymorphic functions and then merges functions that the image would hold the same in every respect, root maps included ("Collection points and root maps" below). Integers keep their full width, with no tag bits. The compiler knows which slots hold references, and the collector never guesses.

Several kinds of value occupy more than one slot: `u64`, `i64` and `real` (two slots), views (three slots), flat datatypes, and tuples and records. A tuple or record is an aggregate of its parts and not an object. In a frame it is spread over their slots, and inside an object its slots are stored in line. Tuple components are in position order and record fields in label order, numeric labels by value before the others by byte comparison, so one record type has one layout. The same component order numbers the parameter and result positions of section 5. `unit` occupies no slot and is no position. The only objects are boxed datatypes, refs, arrays, vectors, byte strings, bit strings, closures and the two records of a scope (below).

**Floats are never boxed.** An `f32` is one scalar slot that holds its bit pattern, and a `real` is two scalar slots that hold its pattern low word first, as a `u64` does: in a frame, in the arguments and results of a call, in a flat datatype and inside an object. Monomorphization gives every value one known type, so no place needs a uniform boxed representation, and a float enters the representation algorithm below exactly as an integer of its width does. A float holds no reference. Its words are scalar in every reference bitmap and every root map, the collector never looks at them, and an object of floats is pointer-free. No float operation allocates, so `@noalloc` code computes with floats freely. An array of `f32` or of `real` is packed, four or eight bytes to an element, and is described by its element as an integer array is. Copying an `f32` moves one word and copying a `real` two. Slots and objects are aligned to four bytes, so a `real` is too, and the runtime reads and writes it as two words, never through a load that needs eight-byte alignment.

### Representation of datatypes

The representation of every datatype follows from one algorithm, applied to the monomorphic datatype declarations in dependency order. A recursive datatype must be regular: a declaration such as `datatype 'a t = Stop | More of ('a * 'a) t`, whose instances never close, is rejected. Its normative form is the Strata specification `spec/layout`, which also holds the layout vectors.

1. A datatype that takes part in a recursive cycle is **boxed**. A cycle runs through constructor payloads, tuples and records. An occurrence under `ref`, an array, a vector or a function type is already a reference and makes no cycle. An instance of `option` is never boxed by this step, and every cycle contains some other datatype, because `option` cannot be recursive by itself. It is represented by the later steps, so in `datatype node = Node of u32 * node option` the type `node` is boxed and `node option` is a nullable reference.
2. Otherwise each constructor's payload is expanded into slots: a scalar is one slot, a reference one slot, a 64-bit integer or a `real` two, a view three, `unit` none, and a tuple, record or flat datatype contributes its own slots in order, a nested tag slot included. A constructor whose payload has no slots counts as nullary.
3. The datatype is **flat** when no payload needs more than three slots and every slot position holds the same kind, scalar or reference, under every constructor that uses it. No slot is reordered to make this true.
4. A flat datatype is a tag slot followed by as many payload slots as its widest constructor. The tag is slot 0 and the payload starts at slot 1. A flat datatype with one constructor has no tag slot: it is represented exactly as its payload, nullability included, and occupies no slot when that constructor is nullary. Constructing a value writes every slot: slots a constructor does not use are zero if scalar and null if reference. The collector treats reference slots of a flat datatype as nullable.
5. Two cases use one slot. A datatype with two or more constructors, all nullary, is a scalar. `option` of a type represented as one non-nullable reference is a nullable reference, with null for `NONE`. Only `option` is treated this way: a user datatype of the same form is a tag and a reference, and so is `option` of a nullable reference.
6. Every other datatype is boxed: an object in the heap or a region, with image singletons for its nullary constructors.
7. Constructors are numbered from zero in declaration order. That number is the tag of a flat datatype, the value of a scalar one and the tag in the shape of a boxed one.

Flatness is a property of the representation, not of the type. An abstract type is represented as its implementation is.

| Datatype | Representation |
|---|---|
| `u32 option` | Flat: tag, scalar |
| `real option` | Flat: tag, scalar, scalar |
| `(unit, sendError) result` | Flat: tag, scalar |
| `Left of u32` or `Right of u32 * u32` | Flat: tag, scalar, scalar |
| `Data of bytes` or `Retry of bytes` | Flat: tag, reference, scalar, scalar |
| `Empty` or `Pair of bytes * u32` | Boxed: four payload slots |
| `Value of bytes` or `Error of u32` | Boxed: position 1 is a reference under one constructor and a scalar under the other |
| `End` or `Next of c`, defining `c` | Boxed: recursive |
| `Node of u32 * node option`, defining `node` | `node` is boxed, `node option` is a nullable reference |
| `u32 option option` | Flat: tag, tag, scalar |
| `Span of u64 * u64` or `Point of u32` | Boxed: four payload slots, although every field is a scalar |

### References and views

A managed reference is a 32-bit byte offset, a multiple of four.

| Bit 31 | Base |
|---|---|
| 0 | The process's own memory block, which contains its heap pair, frame stack, scratch and saved state. A reference reaches only the active heap space and the scratch ("One resolver" below). |
| 1 | The image constant section. References inside it must stay inside it. |

Offset zero of the process block is reserved, and the all-zero word is null. An image reference has bit 31 set and is never null, so offset zero of the constant section is the start of its first object. Null appears only in slots declared nullable. Offsets keep the object layout identical on 32-bit devices and 64-bit hosts and make images position independent. Whatever its value, a reference cannot denote another process's memory. A process block is physically contiguous in 0.1 (section 14) and smaller than 2³¹ bytes, so every offset in it is a reference word.

A **view** is an owner reference, a bit offset and a bit length. The owner is always a managed reference to an object, and the object's shape says how its bytes are reached:

| Owner | Bytes are |
|---|---|
| Byte or bit string in the heap or a region | In the object |
| Byte or bit string constant | In the image |
| Loan descriptor, in the region the loan opened | In a pool block. The descriptor holds the block index, its generation and its length. Every instruction that reads through it checks the generation first. |

The owner lookup of section 7 is an access of the resolver below. It gives an extent of whole bytes or bits: all the bytes of a byte string, the logical length of a bit string, the bytes lent while a loan's generation is live, and nothing for a value still being built, which lies beyond its frontier, for null, and for any word that names no such object of this process. A view's logical value is given by its offset and length. The bits around it in the owner are not part of it, and every consumer masks them. Only an independently owned bit string has zero padding in its last byte. Host handles are a distinct non-reference slot type. The kind of a slot says how the collector treats it and nothing about lifetime: section 5 decides by type which values are confined to a scope, so a capability such as a writer is confined whether a scalar slot or a reference holds it, and so is a flat datatype that holds one. No raw C pointer into a movable object survives a point at which the process can be stopped.

### Object layout

A normal header has bit 31 clear, a 15-bit shape ID in bits 30…16 and the payload size in words in bits 15…0. A forwarded heap header, which exists only in the old space during a collection, has bit 31 set and the new offset in bits 30…0. Objects are four-byte aligned, and size arithmetic is checked. A list cell with one scalar and one link occupies 12 bytes.

A **shape** says how the collector and the instructions read an object's payload, in one of two ways. A shape with a *reference bitmap* has a fixed payload size and one bit per payload word: counting payload words from zero, word *i* has bit *i* mod 32 of bitmap word *i* div 32, set where it holds a reference, so a shape of *n* payload words has ⌈*n*/32⌉ bitmap words, eight for the largest. Boxed datatypes, refs and closures have such shapes. A shape with an *element description* has a payload of any size within its location's limit: arrays, vectors, byte strings and bit strings. The description is a packed width of one or two bytes, or a run of slots with the kinds of its words. A packed object carries one extra payload word with its logical element count, in bytes for a byte string and in bits for a bit string, and so does an array whose elements occupy no slot. Every shape also states its tag and whether it is mutable. A closure shape names its function, and a vector shape names the array shape that it freezes. The layouts and figures are `spec/layout`'s.

**Structural words.** The header and the count word of a packed object are structural: only the creation of the object writes them, and the freeze changes only the shape in the header. Creation derives the size from the count, so the payload of an element-described object holds exactly its count of elements, whole, and a bit string's count of bits fits its bytes; admission of the constant section checks the same of every constant (section 10). No instruction addresses a payload word directly: a field instruction names a field of a bitmap shape, an element instruction an element index checked against the count, so no store reaches a count word and every element, field and extent that an access derives lies inside its object.

The shape table of an image holds the shapes of its program. Four shapes are **built in**, the same in every image and in no image's table: the byte string, the bit string, the loan descriptor and the writer record. The codec, the owner lookup and the built-ins of `Bytes` and `Bits` recognize the first two without reading an image. The last two are the records of a scope ("Records of a scope" below). The byte and bit string shapes are immutable, and they are the shapes of every byte or bit value that the program, the codec (section 12) or a build creates, and of byte constants.

**Limits by location.** The cap of 256 payload words exists so that the work of evacuating one heap object is bounded: 17 steps (below).

| Object | Heap | Region | Image |
|---|---|---|---|
| With a reference bitmap: boxed datatype, ref, closure | 256 payload words | 256 payload words | 256 payload words |
| With an element description: array, vector, byte or bit string | 256 payload words, a count word included: a byte string of at most 1,020 bytes | 65,535 payload words, the 16-bit size field: a byte string of at most 262,136 bytes, a bit string of at most 2,097,088 bits | As a region |
| Loan descriptor | Never | A header and three words, 16 bytes | Never |
| Writer record | Never | Fixed by section 7 and its layout in `spec/layout` | Never |

A type whose boxed representation would exceed 256 payload words is rejected at compile time. A request for a larger object is rejected at compile time when its size is static and is otherwise an `ObjectTooLarge` fault, raised before any collection is attempted and, in a region, before `RegionLimit`. `tryCopyHeap` and the other checked variants return `option`. A heap space may be smaller than the largest heap object; an allocation that does not fit it is a `HeapLimit` fault. The constant section is smaller than 2³¹ bytes. An image holds at most 2¹⁵ shapes, the built-in ones included.

### Vectors

**A vector is a frozen array.** An `'a vector` (section 4) is laid out exactly as an `'a array` of the same element: the same element description in its shape, packed by monomorphization at a scalar element, a count word where the array has one, and the same limits by location. Its shape differs from the array's in one fact, its mutability: a vector's shape is immutable, and the store instructions refuse an immutable shape (section 9). The vector shape names the array shape it freezes, `spec/layout` derives one element description for both, and a vector adds no rule to the representation algorithm.

A vector comes into being in one of two ways, and neither writes into an immutable object.

- *At run time*, `Vector.tabulate`, `Vector.fromList` and their `…In` forms build an array that only their own code holds, fill it, and then change the shape in its header to the vector shape of the same element, in one step, the **freeze**. Nothing is copied, and the object neither moves nor changes size. The Basis returns the same reference as a vector and keeps none as an array. Every other function of `Vector` that makes a vector is Basis code over these. The freeze is the one instruction vectors add (section 9). It is not in `Vector`'s signature, so no app can name it. Admission checks that its operand names a vector shape, and the freeze resolves its object for an access that accepts only the array shape that the vector shape names, so it faults with `Bounds` before any effect on any other object, which only an image that no compiler produced can give it. Should the Basis keep an array reference by mistake, a store through it faults on the immutable shape instead of changing the vector.
- *At build time*, the evaluator computes the vector and the one constant path writes it into the constant section under the vector shape (section 8). The section's shapes are immutable (section 10), and a vector's is.

Everything else follows from the array:

- **Reading.** `sub` and `length` are the index and length instructions of arrays. An index is checked against the length, and one outside it faults with `Bounds`. Neither allocates, so both are usable under `@noalloc`.
- **Size.** On the heap a vector has at most 256 payload words, as every heap object, a count word included, so a heap `u8 vector` holds at most 1,020 elements, as a heap byte string does. In a region or in the image it may be as large as the 16-bit size field allows, so a table computed at build time is bounded by the image, not by a process's heap.
- **Collection.** A vector is traced as the array of its element: a vector whose element holds no reference is pointer-free and its payload is not traced, and any other is traced element by element. The freeze changes neither the element description nor the size, so the collector treats an object the same before and after it and never tells a vector from an array. A vector in the image is an image reference and is left alone.
- **Locality and messages.** A vector is a reference, so its type borrows (section 5); its elements are global wherever it lives, because they were written into an array. A vector type is sendable when its element is sendable and holds no object (section 12).

### Objects come into existence at the frontier

Each space that holds objects has a **frontier**: the free offset of the active heap space, the bump offset of the scratch. Below a frontier lies a sequence of complete objects. Beyond it lies storage that nothing reads.

**One way to create an object.** The step that creates an object writes it beyond the frontier of its space: its header, every payload word and its mark in the start map of that space ("One resolver" below). The step that writes its last word also moves the frontier past it, and that is the moment the object exists. Every creation takes this path, through one allocation function of the runtime that alone moves a frontier:

- **An allocation** of an object of *w* words, its header included, takes ⌈*w*/12⌉ steps of at most 12 words each, the header counted as the first word. An object of at most 12 words is created in one step. An array is initialized with its initial value, or with zero or null when it has none; an array of a non-nullable reference type always has one.
- **A build** of a byte or bit string (section 7) writes its destination beyond the frontier during its third phase, and its seal moves the frontier. Until then no owner word denotes the value, the building process's included. The write phase is several instructions of the builder family, from the one that takes the destination's room to the seal. Admission keeps them one straight run, with no other instruction between them and no edge into the run but at its first instruction, as it keeps the three instructions of a scoped call together (section 9). The run's position and the destination's size are in the construction record, every write is bounded by that size, and the seal publishes only when the position has reached it; any departure faults and publishes nothing.
- **A received message** is the one case in which a step creates more than 12 words. The step that takes a message from the mailbox decodes all of it. Its objects, at most eight and 512 bytes together (section 12), are written beyond the frontier, each whole, from its first word to its last, by a codec table that the verifier has checked against the object's shape, and the same step moves the frontier past all of them. The bound on this step is the message limit, and it is charged as a message step (section 11).
- **A copy that the collector makes** is written beyond the free offset of the new space, and the step that copies its last chunk publishes it ("Collection" below).
- **The records of a scope** are written by the opening instruction of the scope in the step that opens it (section 13).

Between the steps of one creation no other instruction of the process runs, so nothing else allocates and the frontier does not move. A process that is ended between them leaves nothing behind, because its frontier never passed the unfinished object.

**Progress is saved state.** The instruction that is between the steps of a creation keeps its progress in the process's **construction record**: a few scalar words of saved state, zero when no creation is under way. Only the interpreter writes it, so no word that a program writes can make a step resume elsewhere than where the last one stopped. The record also keeps every figure the creation validated before it writes: the size, and the count it was derived from. Later steps take these from the record, never from slots again, so a collection at a collection point, which may change a slot that a hand-built map lists, cannot change what is written. A reference that the creation reads, such as the initial value of an array, is in a reference slot of its frame, which a collection updates, and is read from there after any collection. No collection can start once the first word is written, and no hidden continuation holds a managed reference.

**No word is read before it is written.** Since every word is written before its frontier passes it, and nothing reads beyond a frontier, a process never reads a word of its heap or scratch that it did not write. The spaces are therefore not cleared when a process starts, and the words of an earlier process in the same block are never seen. The frame stack is cleared, because a frame's slots are read with no frontier in front of them (section 9).

**What holds at every stop.** At every point where the engine can stop a process that is not collecting, for every admitted image (a collecting process is described under "Collection" below): below each frontier lies a sequence of complete objects, each with a header that the runtime wrote, and the start map of each space marks exactly their first words. In a compiled program also every reference field and every slot that a root map lists is null or resolves. In an image that no compiler produced a reference field can hold any word, and the resolver refuses it where it is followed.

### One resolver

Every access that follows a reference word resolves it by one function, which takes the process, the word and the kind of the access, and gives an object or nothing. It gives an object only when the word names the first word of an object below the frontier of a space the access may reach, as the start map of that space records, and the object's shape is of a kind the access accepts. Null, an offset that is not a multiple of four, an offset in the frame stack or the saved state, an offset inside an object, storage beyond a frontier, the inactive heap space, and an object of a kind the access does not accept give nothing. The access then faults with `Bounds` before it has any effect.

| Access | Spaces it may reach | Shapes it accepts, and what it also checks |
|---|---|---|
| Load of a field, an element or a length | Heap, scratch, image | Any but the records of a scope; the field or element lies inside the object |
| Store | Heap, scratch | A mutable shape; the field or element lies inside the object |
| Closure call | Heap, scratch, image | A closure shape |
| Freeze | Heap, scratch | The array shape that the instruction's vector shape names |
| Owner lookup of a view (section 7) | Heap, scratch, image | A byte or bit string, which gives its extent; a loan descriptor of a scope that this process holds open, while its generation is live, which gives the bytes lent |
| The collector | The old heap space, scratch, image | Any. An object in the old space is evacuated, or its forwarding header followed; one in the scratch or the image is left where it is, and null is skipped. Any other word ends the process with `Bounds`. |

A writer value is not a reference, and the resolver does not serve it ("Records of a scope" below).

A **start map** holds one bit per word of its space: one for each heap space, one for the scratch, and one for the constant section of each admitted image. The allocation function writes the bits of every word it publishes, set at a header and clear elsewhere, so the bits below a frontier are exact and stale bits beyond it are never read. A region's exit and a flip of the heap spaces therefore write no bit. The maps of a process lie in its block outside every space, so no reference reaches them. The constant section's map is derived when the image is loaded, by one walk of the section from object to object, and is kept beside the admitted code as the advances of section 9 are.

**Headers below a frontier are the runtime's.** Only the allocation function writes a header. The freeze changes an array's shape to the vector shape that names it, and the collector writes forwarding headers into the old space during a collection, which only the collector's own access reads. A store writes only payload words of an object that the resolver gave, inside its payload. So the resolver, the walk of the scratch and the scan of the new space read headers that the runtime wrote, and none of them checks a header again.

**What a wrong word can do.** Compiled code has the layout rule ("Collection points and root maps" below). In an image that no compiler produced, a slot that a map lists or a reference field can hold any word. At the first access that follows it, the collector included, it either gives nothing and the process faults with `Bounds`, or it names a real object of the process or of its image and the access treats that object as its shape allows. Either way only the process that holds the word is affected: its frame records, its saved state, its start maps and the records of its scopes are beyond every access of the program, the image is beyond every store, and every other process is beyond any access. A stale word can name a later object at the same offset of the scratch, the loan descriptor of a later loan included; it then reaches that object, which belongs to the same process, and the bytes of a loan that this process holds.

### Reservations

Allocation in the heap is two steps. `RESERVE n` makes sure that n words are free beyond the frontier of the active space and starts a collection if they are not. The allocations that follow take from the reservation and cannot fail. The compiler emits one reservation for each straight-line group of allocations whose sizes are static, counting each object's header.

An allocation whose size is computed at run time, such as an array of computed length, a heap copy of a view or a build of computed length into the heap, reserves for itself. It computes its need first with checked arithmetic, faults with `Bounds` for a negative length and with `ObjectTooLarge` above the cap, and then makes sure of its room as `RESERVE` does, collecting if it must, before it creates anything. It is therefore a **collection point**, as `RESERVE` is, and these are the only two kinds. A collection point's row in `spec/isa` says so.

A receive is not a collection point. A receive that decodes into the heap needs room for the largest decoded message of its mailbox's type, a number of words w that the receive's descriptor states (section 12), and that room is reserved like any other fixed amount, before the receive. A receive into a region takes nothing from the heap reservation and tests its room against the ceiling in the step that takes the message, as every region allocation does. A reservation stays open while a receive waits: nothing writes to the memory of a waiting process and a waiting process is not collected, so the room is still there when a message arrives, and the receive takes the objects of its message from it. A result object that the program keeps beyond the receive's slots, such as the `SOME` of `receiveBy`, is built under the same reservation.

A reservation belongs to the frame that made it. It ends at the next call of any kind, scoped call, `RESERVE` or allocation of computed size of that frame, and at a tail call or a return. A region allocation takes nothing from it: it tests its own room against the ceiling, `ObjectTooLarge` before `RegionLimit`. The opening and closing instructions of a scoped call take nothing from the heap; the opening instruction places the records of its scope in the region it opens (section 13).

Each allocation that takes from a reservation tests, before it writes a word, that its whole object fits between the free offset and the end of the space, in one checked addition, so memory safety does not rest on the balance below; every other creation tests its own room in the same way before its first write. The balance makes the test of a reserved allocation unable to fail in an admitted image; a failure, which only a defect of admission could cause, ends the process with `HeapLimit`.

**The balance.** Admission computes, for each instruction of a function, a lower bound of the reserved words still free on every path that reaches it, in one pass over the function in code order, after its edges have been checked:

- a function starts with a balance of zero;
- `RESERVE n` leaves n;
- an instruction that takes from the reservation needs at least its figure and leaves the balance less its figure: the words of the object, header included, for a heap allocation of static size, and w for a receive into the heap;
- a call of any kind, the opening and closing instructions of a scoped call, and an allocation of computed size leave zero;
- every other instruction passes its balance on, and where edges join, the balance is the least of those they carry;
- an instruction that an edge from itself or from a later instruction reaches has a balance of zero, whatever that edge carries. Zero is a lower bound on every path, so it is sound; it means that no reservation is counted around a loop, and the pass needs no repetition.

One rule refuses what the pass finds: `allocation_exceeds_reservation` refuses an instruction whose figure exceeds its balance, a receive after a short `RESERVE` included. The loop of B3, `RESERVE 8` followed by a loop that allocates 4 words, is refused at its first allocation, which the back edge reaches and which therefore has a balance of zero. The compiler, which puts a group's reservation in the loop body, never meets the rule. It is a code rule of admission, tried after a function's edges, with a forbidden sample (section 9).

### Collection points and root maps

So when a collection starts, the top frame of the process is at a collection point and every frame below it is suspended at a call. Root maps exist for exactly those two kinds of place, and they are separate tables. A map is keyed by PC and kind, where the kind is *reservation* or *suspended call*. A PC counts from the start of the code section and so names its function. The kind is not stored: the collector walks the frames from the top, takes the PC of the top frame from the process and the PC of each frame below from the frame record above it (section 9), and reads the reservation table for the first frame and the suspended-call table for all the others. A record is written once, by the call that suspends the frame, and the PC of a collecting process stays at its collection point, so a key always describes its frame.

One PC can need both kinds. When a `CALL` is followed directly by a `RESERVE`, the PC of the `RESERVE` is also the continuation of the call. As a reservation, its map includes the slots where the results of the call arrived, for the components of the result that are references and still live. As a continuation, its map lists only slots below the record slot of the call. The collector therefore never reads the record, the arguments, which belong to the callee, or the result slots, which are not yet written. A map lists the live reference slots, and dead slots are omitted so that they cannot keep objects alive.

**The tables.** Each table lists its maps in ascending order of key, so a key has at most one map; a map lists slot numbers. A key with no map lists no slot, and the compiler emits no empty map. The layout is `spec/image`'s. Five rules refuse a table, each with its refused sample, in this order: `map_keys_not_ascending`; `map_key_not_collection_point`, for a reservation map whose key is not the PC of a collection point; `map_key_not_after_call`, for a suspended-call map whose key is not the PC directly after a call instruction; `map_slot_outside_frame`, for a reservation map that lists a slot at or beyond the frame size of the function that holds its key; and `map_slot_not_below_record`, for a suspended-call map that lists a slot at or above the record slot of its call. They are tried after every function has been admitted, the reservation table before the suspended-call table, and before the process classes. With them the collector reads no word outside the frame it visits. The verifier checks them at build time, as it checks the shape table and the schemas, and on a device the catalog entry stands for them (section 10).

The function of a closure receives the closure as its first argument, in slot 0, on every call that reaches it (section 9). That slot is an ordinary reference slot: a map lists it while the function still needs a captured value, and the collector updates it like any other root. No register, hidden slot or cache holds an environment, so nothing is restored after a collection, a return or a tail call.

A map says which slots of its frame hold references. The rules above make the collector apply the right map to the right frame, and they hold for every admitted image. That a listed slot holds a reference is a different fact, about the values the code computes. Compiled code has it by the **layout rule**. Each function has one layout: the count of its parameter words and which of them are references, and the same for its result words. Every edge that enters the function supplies exactly those parameter words, each of them written: a call, direct, tail or through a closure, and the start of a process whose class names the function as its entry (section 9). Every return supplies exactly those result words, and the code and the maps after a call read the results under that layout. The rule follows from typing, because the slots of a value are a function of its type, and the compiler checks it again on the lowered program, the entries of the process classes included, and emits no image that breaks it. Two functions are merged ("Slots" above) only when the image would hold the same for both: the same code, the same last slot, the same layout and the same root maps at every PC. Equal code with equal parameter and result words is not enough, because two specializations can differ only in whether a local slot holds a reference, and then their maps differ. A merged function therefore has one set of maps, and merging changes nothing that the interpreter, the collector or a caller can observe. The structural verifier does not check the rule. What a wrong word in a listed slot can do, in an image that no compiler produced, is bounded by the resolver.

### Closures and recursive groups

A **closure** is an object whose shape names its function. The shape gives that function and the reference bitmap of the captured words, and the payload is the captured words in the order that closure conversion fixes. Closure shapes are immutable: immutable values are captured by value and mutable cells by reference (section 9). A closure that captures nothing and is written without `at` is an image constant, a header alone; one placed with `at r` occupies its header in `r` (section 5, "Costs"). A closure call resolves the word in its closure slot for a closure call, and takes the function from the shape; admission of the shape table checks that every closure shape names a function of the image. A closure call therefore either faults with `Bounds` before it writes a word or continues at the entry of a function of the image. It compares no layouts: the layout rule is the compiler's, and its check for images that no compiler produced belongs to the typed verifier (section 18).

**A recursive group has no object of its own.** Section 5 lifts every nested `fun` and passes the variables it uses as argument words, so the members of a recursive group call one another directly, with those variables, and build no closure to do it. A closure of a member is built only where the member is used as a value, and it captures those variables, never another member. A closure therefore captures only values that exist when it is built, is built like any other, and is complete before anything sees it. In the example of B2, `make k` returning `(even, odd)` builds two closures of two words each, a header and `k`, and nothing else.

### Records of a scope

A scoped call keeps its cleanup on its region mark (section 9), and a region mark holds offsets and the scope's record of its resource, never a managed reference. The objects of a scope are its **loan descriptor**, which a loan's opening instruction places in the region it opens, and its **writer record** (section 7). Both have built-in shapes, which no allocation instruction and no constant can have, both are immutable to every store, and both are pointer-free. The opening instruction writes them in the step that opens the scope, and the region's exit removes them. So the collector sees them as pointer-free objects in the walk of the scratch and nothing else, and a scope's records refer to nothing, in a younger region or elsewhere. A loan descriptor occupies 16 bytes, which fits the room that the outer limit of the walkthrough of section 19 leaves.

A loan descriptor that the resolver gives is genuine: it is an object start in the scratch, under a shape that only an opening instruction writes, and a store can never change it. The owner lookup accepts it only while its scope is open in this process and its generation is live (section 13).

**A writer value names its scope, not its record.** Section 7 requires a writer value whose scope has closed to resolve to nothing even when a later scope's record lies at the same offset, which no test of the record can tell. So a writer value is a scalar that holds the scope's **opening number**: each opening instruction of a process takes the next number of a count kept in its saved state, 64 bits wide so that no process exhausts it, and the scope's mark keeps it. A writer's instruction resolves its value by finding the open scope of this process whose mark holds that number and reaches the record through that mark, as the closing instruction and the teardown do; any other value faults with `Bounds` having read and written nothing. How a mark holds the number, and its RAM, are G7b's with the rest of the mark (section 20).

### Collection

The first collector is a Cheney copying collector [M3] per process. It compacts, needs no write barrier because the process does not run while it is collected, and costs a second semispace. Heaps are small because each belongs to one process. Every other process, including those of the same app, runs between collector steps. [M5] [M6]

1. **Start.** At a collection point whose room is short, the VM keeps the PC there and marks the process as collecting. The process spends its turns collecting until the collection ends. Messages for it stay in its mailbox. A request larger than the whole space faults with `HeapLimit` without collecting.
2. **Roots.** Enumerate the process's frames using the root maps, and every object below the frontier of the scratch, walked by header. Each reference visited is resolved by the collector's access. Region-to-region references need no action because the scratch does not move.
3. **Evacuate.** For each root or scanned field whose object is in the old space: if the object is already forwarded, store the new offset in the referring word. Otherwise copy it in chunks of at most 16 words to beyond the free offset of the new space, where it is not yet published. The step that copies the last chunk also moves the free offset past the copy, with its start bit, writes the forwarding header over the original, and stores the new offset in the referring word. A stop between two chunks leaves the original intact and the copy unpublished.
4. **Scan.** Scan the new space breadth-first, evacuating from each reference field, until the scan offset meets the free offset.
5. **Finish.** Flip the active space and retry the collection point once. If live data plus the request still exceeds the space, raise `HeapLimit`. Never collect twice with no progress in between. Ending a process mid-collection discards both spaces without visiting any object.

**During a collection** the old space holds, below its frontier, objects that are each intact or forwarded. The new space holds, below the scan offset, objects whose references name the new space, the scratch or the image; between the scan offset and the free offset, copied objects whose fields may still name the old space; and beyond the free offset at most one copy in progress. Every root or scratch field already visited that named a heap object names its published copy in the new space; one not yet visited may name an intact or forwarded object of the old space; null, scratch and image references keep their meaning. Nothing of a collection is visible to anyone but the collector, because the process does not run.

The collector is an explicit state machine, and its whole state is saved state of the process, kept between steps:

| State | Content |
|---|---|
| Phase | Roots, scan, or finish |
| Root cursor | Frame, map entry and slot, or scratch offset and field |
| Scan and free offsets | In the new space |
| Field index | Inside the object being scanned |
| Evacuation in progress | Source offset, destination offset, size, words copied, and the location of the referring word |

A step copies or scans at most 16 words, or visits at most 8 roots that need no copying. A root that needs an object copied starts an evacuation, and the copying is charged as copy steps of its own. Empty frames, pointer-free objects and root-list traversal are all charged. A pointer-free payload is not traced, but copying it costs fuel.

**Chunk counts.** An object of *w* words, its header included, is created in ⌈*w*/12⌉ steps and evacuated in ⌈*w*/16⌉. The largest heap object has 257 words: 22 creation steps, the last writing 5 words, and 17 evacuation steps, the last copying 1 word and publishing. `spec/sched` holds these step sizes with their costs.

The host holds no managed references in 0.1. Packet payloads and DMA buffers live outside the heap, and external resources belong to host tables keyed by handles. There is no root registration interface and there are no finalizers.

A closed region leaves the root set in constant time. An open region keeps heap objects alive through dead scratch objects until it exits (section 5). If the profiler shows this matters, the remedy is a separate pointer-free scratch range, which is also the cheapest storage for packet and numeric work and is the first collector extension to evaluate. A nonmoving allocator becomes a candidate when peak live data makes the second semispace too expensive (later).

### What a process holds

Allocation and collection add to the saved state of a process (section 9): the heap pair, with which space is active and its free offset; the start maps of both spaces and of the scratch; the construction record; and the collector's state. With the scratch, its bump offset, its ceiling and its marks, which the bring-up slice has, they lie in the process block, and only the frame stack, the active space and the scratch are reached by any instruction's operands or references.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| Below each frontier lies a sequence of complete objects, and nothing beyond it is read | One allocation function moves every frontier, after the object's last word; the resolver and the collector stop at the frontier | A creation that moves the frontier first; a decoder or collector copy that moves an offset itself | The frontier fields are private to the allocation module (a negative compile test); a debug walk after every step in the stress suite; stopping after every chunk |
| The start map below a frontier marks exactly the first word of each object | The allocation function writes the bits of every word it publishes | A path that publishes without writing the bits; a map inside a space that a store reaches | The debug walk compares headers with the map; the maps lie outside every space |
| Every header below a frontier was written by the runtime | Only the allocation function writes headers; stores write payload words of resolved objects | A store that reaches a header through an interior offset | Resolver tests with interior offsets; a seeded store that skips the start bit is caught |
| A resumed creation continues where it stopped | Its progress is saved state that only the interpreter writes | Progress in frame slots, which a program presets | A negative compile test that no step writes the construction record but the creating instructions |
| An allocation that takes from a reservation finds its room | The balance, a lower bound of the free reserved words on every path; no collection between a reservation and its allocations | A loop head or a join that keeps a balance above the least; a collection point that leaves a balance open | Admission's rule with its forbidden samples; the B3 loop |
| A collection starts only where maps describe every frame | Only collection points start one; reservations end at calls | An allocation that collects outside a collection point | `spec/isa` marks collection points; the collect-at-every-reservation stress mode |
| No closure refers to a closure not yet built | Lifting makes recursive members direct calls; a closure captures existing values | A closure converter that captures a member | The even and odd example under collection at every reservation |
| A process reads no word it did not write | The first invariant of this table; the cleared frame stack | Clearing skipped where a frame is read | The determinism of every process run against its fuel; a test that starts a process in a dirty block |

## Interfaces

- **Language (section 4).** The faults `Bounds`, `ObjectTooLarge`, `HeapLimit` and `RegionLimit`, and the limits by location.
- **Regions and locality (section 5).** A region's exit writes nothing; marks hold no reference; a closure captures only values that exist.
- **Binary data (section 7).** The owner lookup as an access of the resolver; a build's destination beyond the frontier until its write completes; the byte and bit string shapes and their limits; a build's write phase as one straight run of the builder family with its position in the construction record; the writer record as a built-in shape, and a writer value as the opening number of its scope.
- **Compiler (section 8).** One reservation per group of static allocations, headers counted; root maps; closure conversion over lifted functions; layouts that equal `spec/layout`.
- **Virtual machine (section 9).** The object family (30–3F) and its collection points; the balance rules; the construction record and the collector's state in saved state; closure calls through the resolver.
- **Image (section 10).** The shape table, the constant section and its start map, the two root-map tables.
- **Scheduler (section 11).** Creation steps and collector steps are steps of the process's slot, paid from its app.
- **Processes (section 12).** A receive debits w; the codec writes through the allocation function; the byte string shape.
- **Host I/O (section 13).** The loan descriptor, placed by the opening instruction in the region it opens.

Precise facts that several parties must agree on live in specifications:

| Fact | Specification |
|---|---|
| The representation of datatypes; shapes, bitmaps, element descriptions, closure and vector shapes, the built-in shapes and the limits by location | `spec/layout` |
| The rows of the object family, which instructions are collection points, the balance rules and their forbidden samples | `spec/isa` |
| The shape table, the constant section and the layout of the root-map tables with their rules | `spec/image` |
| The step sizes and costs of creation and collection | `spec/sched` |
| The RAM of the heap pair, the scratch, the start maps, the construction record and the collector's state | `spec/budget` |

## Failure handling

| Fault | When | What is left |
|---|---|---|
| `Bounds` | A negative length for a new array or vector; an index outside a payload; a reference word that the resolver refuses, at any access, the collector's included | Nothing changed by the faulting step |
| `ObjectTooLarge` | A request above the limit of its location, before any collection and before `RegionLimit` | Nothing |
| `HeapLimit` | Live data plus the request exceeds the space after one collection, or the request exceeds the whole space | The process ends; both spaces are discarded |
| `RegionLimit` | A region allocation beyond the ceiling or the scratch | The bump offset unchanged |

**Concurrency.** The memory of a process is written only by its own steps, the receive's decoding included, on the engine's one thread. No interrupt handler and no other core reads or writes it. A collection runs in the process's own turns, and other processes, those of its app included, run between its steps and cannot reach its memory; a message for a collecting process waits in its ring. So no step of allocation or collection needs a lock, an atomic operation or a barrier.

A process can be ended at any step boundary. Between the steps of a creation it leaves nothing, because the frontier did not move. During a collection both heap spaces are discarded without visiting an object; the scratch is released with its marks in the teardown (section 12). A waiting process keeps its reservation and is not collected.

## Security

Isolation rests on constructions, not checks at the sites that need it. A reference is an offset in the process's own block or in its image, so no value names another process's memory. The resolver reaches only the active heap space, the scratch and the image, at object starts, so a store never writes a header, a frame record, the saved state, a start map or the records of a scope. No word beyond a frontier is ever read, so a process never sees what an earlier process left in its block, and a build's destination, which may later be lent or sent, is never visible half written. A loan descriptor is genuine because only an opening instruction writes its shape, and the generation check of section 13 ends its use when the loan ends. The guarantee covers every admitted image, whoever produced it: a wrong word harms only the process that holds it.

## Verification

`spec/layout` is the oracle for the representation, the shapes and the limits, and the compiler's layouts must equal it. `spec/isa` and `spec/image` give each rule of admission a forbidden sample. The interpreter and collector suites run with a collection at every collection point and a pause at every step boundary, and every passing case has a seeded failure that it must catch.

| Test | Passes when | Seeded failure it must catch |
|---|---|---|
| Creation of a 257-word heap object, stopped after every step | 22 steps; the debug walk finds complete objects after each; no word beyond the frontier is read | The frontier moved at the first step: the walk finds an incomplete object |
| Evacuation of a 257-word object, stopped after every step | 17 steps; the original is intact until the last | The forwarding header written at the first chunk: the walk of the old space fails |
| The resolver refuses null, a stack offset, an interior offset, an offset beyond each frontier, the inactive space, an image object as a store target, and a closure call through a non-closure, each with `Bounds` and no effect | Each refused | The start-bit test removed: the interior store is accepted |
| The B3 loop and a short `RESERVE` before a receive | Each refused by `allocation_exceeds_reservation` | The balance at a loop head taken from its forward edges alone: the loop is admitted |
| A branch that allocates on one arm only, then a join | Admitted, with the least balance after the join | A join that takes the largest balance admits an over-allocation |
| Each root-map rule | Its refused sample is refused with its rule alone | The slot bound off by one: the sample at the frame size is admitted |
| A `CALL` followed directly by a `RESERVE`, collected | Both maps applied, the result slot updated | The reservation map read for the suspended frame: a stale reference |
| A collector that meets a listed slot holding an interior offset | The process ends with `Bounds` | The collector's access skips the start test: the old space is corrupted, caught by the walk |
| The even and odd closures of B2, collected at every reservation | Two closures of two words; results as the evaluator's | A closure that captures its sibling: the evaluator's comparison fails |
| A build into the heap stopped between chunks | The owner lookup of its destination gives nothing | The frontier moved before the write: the lookup reads unwritten bytes |
| The freeze | A mutable array of the named shape becomes the vector; any other object faults with `Bounds` | The shape test removed: an array of another element is frozen |
| A builder run with another instruction, or an edge, inside it | Refused at admission | The rule removed: an allocation between two emits overlaps the destination, caught by the debug walk |
| A computed allocation whose length slot a hand-built map lists, collected before creation | The object has the size and count validated before the collection | Size read from the slot after the collection: the walk finds a count that its payload does not hold |
| A writer value kept from a closed scope, used after a later scope's record takes the same offset | Faults with `Bounds`, nothing written | Resolution by the record's offset: the stale value appends to the later writer |
| A process started in a block that an earlier process filled | It reads only words it wrote | Creation that skips a word: the earlier word is read |

## Costs

| Operation | Work | Least needed |
|---|---|---|
| Allocating an object of *w* words | Each word written once, its start bits with it; ⌈*w*/12⌉ steps. A build follows section 7's steps and a decoded message section 12's single step, each word still written once | The same |
| A field load or store | One resolution: a range test, one start-map bit and the header; a store also reads its shape's mutability | A range test and the header; the start bit is the cost of the guarantee for images that no compiler produced |
| A closure call | One resolution and one shape read; no function word | The same |
| `RESERVE` with room | One comparison | The same |
| A collection | Each live heap object copied once, ⌈*w*/16⌉ steps; each reference field of the new space scanned once; each listed root and each scratch object visited once; dead objects not visited | The same for a copying collector |
| Entering or leaving a region; flipping the spaces | No object, word or start bit touched | The same |
| The start of a process | No pass that clears the heap or scratch; a decoded argument is written as any decoded message is | The same |
| The balance at admission | One visit of each instruction | The same |
| A recursive group used as values | One closure per use, of a header and the variables it captures | The same |
| Memory | One start-map bit per word of each heap space, of the scratch and of each loaded constant section | None, without the guarantee above |

Each figure has a counting test: the creation and evacuation of a 257-word object count 22 and 17 steps and one write of each word; a collection copies each live object once and visits no dead one; a region's exit and a flip write no word; the start of a process with a scalar argument writes no word of its heap or scratch; admission visits each instruction once for the balance; the even and odd example allocates two objects of two words. The cost of the start-map test on loads and stores is measured (tracker `resolver_start_check_cost`).

## Alternatives considered

Gate G4 makes the decisions below, before M5. Adjacent gates decide the edges: G3 the frame, the root-map keys and the closure parameter ([record](../gates/g3-memory-abi-calls.md)); G5 lifting and the capture of regions ([section 5](05-regions-and-locality.md)); G6 the receive's room and the codec ([section 12](12-applications-and-processes.md)); G9 the writer record's fields and the owner lookup's extent ([section 7](07-binary-data.md)); G7b the state of a lent block.

**Creation**

- *One frontier move publishes every object*, chosen. Rejected: an object published early under a header that marks it unfinished, which every reader and the collector would have to test and scan by a partial layout; atomic creation of any object, which makes a step as long as the largest object.
- *Progress in the construction record*, chosen. Rejected: progress in scalar frame slots, which a hand-built image can preset so that the first step skips words and publishes whatever the space held before.
- *A build's write phase as one straight run that admission keeps together*, its position in the construction record. Rejected: the position in a scalar slot, which an instruction placed inside the run could change, and an allocation inside the run, which would write over the destination; a single build instruction, which would carry every field of a pattern as operands.
- *Validated figures kept across a collection.* Rejected: reading sizes again from slots after collecting, which a hand-built map could have let the collector change.
- *No clearing of heap or scratch at a start*, which follows from the frontier. Rejected: clearing, which costs a pass over each space at every start and is needed by no reader.

**Resolution**

- *One resolver with a start map for every space*, chosen. Rejected: a range test alone, which lets an interior offset reach a header or the records of a scope; every header validated where it is read, which puts the obligation on the resolver, the walk of the scratch and the scan, and still leaves the records of a scope within reach of a store; a typed verifier that proves every reference slot holds a reference, which is the untrusted-image gate's (section 18).
- *The constant section's map derived at load and kept in RAM*, as the advances are. Rejected: the map carried in the image and compared at load, which grows the trust boundary while the device still walks the section; no start test for image references, which is a second resolution rule.
- *The collector faults on a word that it cannot resolve.* Rejected: leaving the word, which after a flip can name a new object of the process, so that a wrong image's behavior would depend on when it collects.
- *`Bounds` for every refused resolution.* Rejected: a new fault kind for a cause that only an image no compiler produced can have.

**Reservations**

- *A balance counted in one forward pass, the least at joins, zero at a loop head*, chosen. Rejected: a dominating reservation alone, which admits the B3 loop; equal balances required at joins, which refuses a branch that allocates on one arm; an iteration to a fixed point around loops, whose time grows with the size of a reservation; a second rule that refuses a back edge carrying a reservation, which refuses loops that allocate nothing and protects nothing that zero at the loop head does not.
- *An allocation of computed size is a collection point of its own.* Rejected: a symbolic balance tied to the slot that holds the size, a second kind of balance with a rule on writes to that slot.
- *The free offset is still tested at each allocation.* The balance makes it unable to fail; keeping it means memory safety does not rest on admission being free of defects, at one comparison that the bump needs anyway.

**Closures and collection**

- *A closure's shape names its function.* Rejected: a function word in the payload, a word per closure and a load per call, and a word whose integrity would need its own argument.
- *A recursive group has no object; lifting makes its members direct calls.* Rejected: one shared environment object for the group, an object and an indirection that lifting makes unnecessary (tracker idea `shared_environment`); an instruction that builds a group of closures that refer to one another and publishes them together, an instruction of variable length and a second publication rule.
- *The last chunk of an evacuation publishes, forwards and records in one step.* Rejected: three recorded sub-steps after the copy, three states to test with no bound gained.
- *A writer value is the opening number of its scope*, 64 bits wide. Rejected: a reference to the writer record, which a later scope's record at the same offset answers; a generation kept in the record, which cannot tell two equal words apart; a 32-bit number, which a process that opens a scope every millisecond exhausts in 50 days.
- *Built-in shapes for byte and bit strings and for the records of a scope.* Rejected: shapes of each image's table, which the codec and the owner lookup would read per image, and under which an image could declare a shape that poses as a loan descriptor.

**Representation**

- *Floats unboxed in slots, a `real` in two*, chosen ("Slots" above). A float operation costs its operand words and no allocation.
- *A boxed `real`*, the uniform representation of implementations that do not monomorphize. Rejected: every result would be an object of three words, a header and the two of the value, under a reservation, so every float expression would be a collection point; `@noheap` code could not compute with reals; and the collector would copy what the frame could hold.
- *Boxed by context*: unboxed in frames, boxed in objects and in polymorphic positions. Rejected: monomorphization leaves no polymorphic position, and inside an object two scalar words cost less than a reference word and a separate object. A datatype with a constructor payload of more than three slots is boxed by the representation algorithm, as one carrying a pair of `u64` is, with no rule of its own for floats; a tuple or record of floats stays spread over slots like any other.
- *A `real` aligned to eight bytes.* Rejected: slots and objects are four-byte aligned, and a rule for eight would add padding to the representation algorithm that differs between frames and objects, for a value the runtime moves as two words anyway.

**Vectors**

- *A vector is a frozen array*, chosen ("Vectors" above). It adds one immutable shape for each element type that has a vector and one instruction of one step, and no layout rule, no object kind and no case in the collector.
- *Immutability by type alone*: `'a vector` an abstract type of the Basis over `'a array`, with no freeze. Rejected: a constant in the image needs an immutable shape (section 10), so one type would have two shapes depending on where it lives; a Basis slip that kept the array would change a vector silently, where the freeze makes the store fault; and the sendable check, the locality rules and build-time evaluation would each see an array behind the abstract type and need a rule to look past it.
- *A copy at the end*: build an array, then copy it into a new vector object, as SML's `Array.vector` does. Rejected: twice the memory and a copy of every element at every construction, for a copying allocation that is no smaller a mechanism than the freeze.
- *One instruction that builds a vector from a list.* Rejected: every constructor but `fromList` would build a list first, and the instruction would be a resumable walk of a list, a larger mechanism than a one-step freeze.
- *Vectors in the image only*, with no run-time construction. Rejected: SML's `Vector` builds vectors at run time, and a ported program that calls `Vector.map` in a process would find a name that does not do what it promises.

## Risks and open questions

- **The start-map test on every access** costs a load and a bit test on the hottest instructions and 1/32 of the memory of each space. Its cost against a range test alone is measured on the interpreter benchmarks (`resolver_start_check_cost`); if it matters, the remedy is the typed verifier of section 18, under which compiled images need no such test.
- **Null in a constant (owner's question).** Section 10 has the constant section's admission refuse null in a reference field that is not nullable. Nothing relies on it: every access through null faults with `Bounds`, and the collector skips it. Checking it needs a second bitmap per shape that says which reference words are nullable. The recommended reading, taken here, accepts null in any reference field of a constant (tracker `g4_memory_abi_allocation`, `asks`).
- **The specifications lag this section**: `spec/layout` lacks arrays, closures, the built-in shapes and the limits by location; `spec/isa` lacks the object family, the collection points and the balance rules; `spec/image` lacks the constant section and the root-map tables; `spec/budget` lacks the start maps and the construction record (`layout_spec_lags_g4`, `vector_specs_lag_design`, `image_spec_constant_section`, `isa_spec_lags_g4`, `budget_spec_lags_g4`).
