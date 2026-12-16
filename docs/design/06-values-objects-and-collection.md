# 6 Values, objects and collection

## Slots

Frames hold unboxed machine scalars in typed 32-bit slots. The compiler monomorphizes polymorphic functions and then merges functions whose code and layouts are identical. Integers keep their full width, with no tag bits. The compiler knows which slots hold references, and the collector never guesses.

Several kinds of value occupy more than one slot: `u64`, `i64` and `real` (two slots), views (three slots), flat datatypes, and tuples and records. A tuple or record is an aggregate of its parts and not an object. In a frame it is spread over their slots, and inside an object its slots are stored in line. Tuple components are in position order and record fields in label order, numeric labels by value before the others by byte comparison, so one record type has one layout. The same component order numbers the parameter and result positions of section 5. `unit` occupies no slot and is no position. The only objects are boxed datatypes, refs, arrays, vectors, byte strings and closures.

**Floats are never boxed.** An `f32` is one scalar slot that holds its bit pattern, and a `real` is two scalar slots that hold its pattern low word first, as a `u64` does: in a frame, in the arguments and results of a call, in a flat datatype and inside an object. Monomorphization gives every value one known type, so no place needs a uniform boxed representation, and a float enters the representation algorithm below exactly as an integer of its width does. A float holds no reference. Its words are scalar in every reference bitmap and every root map, the collector never looks at them, and an object of floats is pointer-free. No float operation allocates, so `@noalloc` code computes with floats freely. An array of `f32` or of `real` is packed, four or eight bytes to an element, and is described by its element as an integer array is. Copying an `f32` moves one word and copying a `real` two. Slots and objects are aligned to four bytes, so a `real` is too, and the runtime reads and writes it as two words, never through a load that needs eight-byte alignment.

## Representation of datatypes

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

## References and views

A managed reference is a 32-bit byte offset, a multiple of four.

| Bit 31 | Base |
|---|---|
| 0 | The process's own memory block, which contains its heap pair, frame stack and scratch. The collector and debug checks tell heap from scratch by range. |
| 1 | The image constant segment. References inside it must stay inside it. |

Offset zero is reserved in both, and the all-zero word is null. Null appears only in slots declared nullable. Offsets keep the object layout identical on 32-bit devices and 64-bit hosts and make images position independent. Whatever its value, a reference cannot denote another process's memory. A process block is physically contiguous in 0.1 (section 14).

A **view** is an owner reference, a bit offset and a bit length. The owner is always a managed reference to an object, and the object's shape says how its bytes are reached:

| Owner | Bytes are |
|---|---|
| Byte object in the heap or a region | In the object |
| Byte constant | In the image |
| Loan descriptor, in the region the loan opened | In a pool block. The descriptor holds the block index, its generation and its length. Every instruction that reads through it checks the generation first. |

A view's logical value is given by its offset and length. The bits around it in the owner are not part of it, and every consumer masks them. Only an independently owned bit string has zero padding in its last byte. Host handles are a distinct non-reference slot type. The kind of a slot says how the collector treats it and nothing about lifetime: section 5 decides by type which values are confined to a scope, so a capability such as a writer is confined whether a scalar slot or a reference holds it, and so is a flat datatype that holds one. No raw C pointer into a movable object survives a point at which the process can be stopped.

## Object layout

A normal header has bit 31 clear, a 15-bit shape ID in bits 30…16 and the payload size in words in bits 15…0. A forwarded heap header has bit 31 set and the new offset in bits 30…0. A shape table entry gives the tag, mutability, payload layout and either a reference bitmap or an array element description. The bitmap has one bit per payload word. Counting payload words from zero, word *i* has bit *i* mod 32 of bitmap word *i* div 32, set where it holds a reference. A shape of *n* payload words has ⌈*n*/32⌉ bitmap words, eight for the largest object. A packed variable-length object carries one extra payload word with its logical element count, and so does an array whose elements occupy no slot. Objects are four-byte aligned. Size arithmetic is checked. A list cell with one scalar and one link occupies 12 bytes.

A heap object has at most 256 payload words, so that copying one is a bounded amount of work. The count word of a packed object is part of the payload, so a heap byte string holds at most 1,020 bytes. A request for a larger heap object is rejected at compile time when its size is static and is otherwise an `ObjectTooLarge` fault, raised before any collection is attempted. `tryCopyHeap` and the other checked variants return `option`. Larger data belongs in pool blocks or regions. The cap of 256 payload words applies to every object that has a reference bitmap, wherever it lives. An array, a vector or a byte string in a region or in the image is described by its element, not by a bitmap, and may be as large as the 16-bit size field allows. A heap space may be smaller than the largest heap object; an allocation that does not fit it is a `HeapLimit` fault.

## Vectors

**A vector is a frozen array.** An `'a vector` (section 4) is laid out exactly as an `'a array` of the same element: the same element description in its shape, packed by monomorphization at a scalar element, a count word where the array has one, and the same limits by location. Its shape differs from the array's in one fact, its mutability: a vector's shape is immutable, and the store instructions refuse an immutable shape (section 9). `spec/layout` therefore derives one element description for both, and a vector adds no rule to the representation algorithm.

A vector comes into being in one of two ways, and neither writes into an immutable object.

- *At run time*, `Vector.tabulate`, `Vector.fromList` and their `…In` forms build an array that only their own code holds, fill it, and then change the shape in its header to the vector shape of the same element, in one step, the **freeze**. Nothing is copied, and the object neither moves nor changes size. The Basis returns the same reference as a vector and keeps none as an array. Every other function of `Vector` that makes a vector is Basis code over these. The freeze is the one instruction vectors add (section 9). It is not in `Vector`'s signature, so no app can name it, and it faults before any effect unless its object is a mutable array of the element of the vector shape it names, which only an image that no compiler produced can fail. Should the Basis keep an array reference by mistake, a store through it faults on the immutable shape instead of changing the vector.
- *At build time*, the evaluator computes the vector and the one constant path writes it into the constant section under the vector shape (section 8). The section's shapes are immutable (section 10), and a vector's is.

Everything else follows from the array:

- **Reading.** `sub` and `length` are the index and length instructions of arrays. An index is checked against the length, and one outside it faults with `Bounds`. Neither allocates, so both are usable under `@noalloc`.
- **Size.** On the heap a vector has at most 256 payload words, as every heap object, a count word included, so a heap `u8 vector` holds at most 1,020 elements, as a heap byte string does. In a region or in the image it may be as large as the 16-bit size field allows, so a table computed at build time is bounded by the image, not by a process's heap.
- **Collection.** A vector is traced as the array of its element: a vector whose element holds no reference is pointer-free and its payload is not traced, and any other is traced element by element. The freeze changes neither the element description nor the size, so the collector treats an object the same before and after it and never tells a vector from an array. A vector in the image is an image reference and is left alone.
- **Locality and messages.** A vector is a reference, so its type borrows (section 5); its elements are global wherever it lives, because they were written into an array. A vector type is sendable when its element is sendable and holds no object (section 12).

**Costs.** An immutable value of n elements needs at least one object and n element writes; the freeze is the one step beyond that.

| Operation | Work | Allocation |
|---|---|---|
| `sub`, `length` | One bounds-checked load | None |
| `tabulate (n, f)` | n calls of `f`, n element stores, one freeze | One object, plus what `f` allocates |
| `fromList l` | Two walks of the list, one to count and one to store, and one freeze | One object |
| `map`, `mapi`, `update`, `concat` | One store for each element of the result, one freeze | One object, plus closures the Basis code builds |
| Reading a top-level vector | Loads only | None |
| Sending a vector | Section 12: one encoding of its elements, one decoding into one object | One object in the receiver |

Two counting tests hold these figures. `tabulate` of n elements allocates one object of the vector's size and copies no element; it fails when the Basis builds a vector by copying an array. A process that reads every element of a top-level vector allocates nothing and runs one load for each read; it fails when a read copies the vector.

## Memory is always well formed

At every point where the engine can stop a process, the heap up to its free offset and the scratch up to its bump offset are each a sequence of complete objects: every object has a valid header, and every reference field is null or valid. Five rules establish this.

- A small object, of at most 12 words, is created in one step. Its header and all its fields are written before the instruction ends.
- A larger object is **under construction** until it is complete. Its storage is taken from the reservation but lies beyond the free offset, or beyond the bump offset in a region, so nothing that walks memory sees it. The creating instruction initializes it in chunks of 12 words and keeps its progress in scalar frame slots. Its last chunk also advances the offset, and that is the moment the object exists. No other instruction of the process runs in between, and a process that ends first leaves nothing behind. An array is initialized with its initial value, or with zero or null when it has none. An array of a non-nullable reference type always has one.
- A builder reserves an object of its exact final size before it writes anything. The object is pointer-free, so it is complete from the start even though its bytes are not final.
- A resumable instruction keeps its progress in scalar frame slots and its references in typed reference slots of its frame. The root maps list those slots wherever a collection is possible (below). No hidden continuation holds a managed reference.
- A received message is the one case in which a step creates more than 12 words. The step that takes a message from the mailbox decodes all of it. Its objects, at most 512 bytes together (section 12), are written into free room beyond the free offset, or beyond the bump offset in a region, and the same step advances the offset past all of them. Each object is written whole, from its first word to its last, by a codec table that the verifier has checked against the object's shape, so when the offset passes an object its header is valid and every reference in it is null or valid (section 12). Nothing of a message is under construction between steps. The bound on this step is the message limit, not the 12 words of an allocation, and it is charged as a message step (section 11).

## Collection points and root maps

Allocation is two steps. `RESERVE n` makes sure that n words are available in the active space and starts a collection if they are not. It is the only instruction at which a collection can start. The allocations that follow take from the reservation and cannot fail. The compiler emits one reservation for each straight-line group of allocations. An instruction whose need depends on data computes the need first and reserves before it creates anything: an array of computed length from its length. A receive is not such an instruction. It needs room for the largest decoded message of its mailbox's type, a number of words that the schema states (section 12), and that is reserved like any other fixed amount, before the receive.

A reservation belongs to the frame that made it. It ends at the next call, scoped call or `RESERVE` of that frame. The compiler puts none of these inside a group, and the verifier checks that every allocation is covered by a reservation that is still open. A reservation stays open while a receive waits: nothing writes to the memory of a waiting process, so the room is still there when a message arrives, and the receive takes the objects of its message from it.

So when a collection starts, the top frame of the process is at a `RESERVE` and every frame below it is suspended at a call. Root maps exist for exactly those two kinds of place, and they are separate tables. A map is keyed by PC and kind, where the kind is *reservation* or *suspended call*. A PC counts from the start of the code section and so names its function. The kind is not stored: the collector walks the frames from the top, takes the PC of the top frame from the process and the PC of each frame below from the frame record above it (section 9), and reads the reservation table for the first frame and the suspended-call table for all the others. A record is written once, by the call that suspends the frame, and the PC of a collecting process stays at its `RESERVE`, so a key always describes its frame.

One PC can need both kinds. When a `CALL` is followed directly by a `RESERVE`, the PC of the `RESERVE` is also the continuation of the call. As a reservation, its map includes the slots where the results of the call arrived, for the components of the result that are references and still live. As a continuation, its map lists only slots below the record slot of the call. The collector therefore never reads the record, the arguments, which belong to the callee, or the result slots, which are not yet written. A map lists the live reference slots, and dead slots are omitted so that they cannot keep objects alive.

The verifier checks where every map is placed, so that the collector reads no word outside the frame it visits. A reservation map is keyed by the PC of a `RESERVE` and lists only slots of the frame of the function that holds that PC. A suspended-call map is keyed by the PC directly after a call instruction and lists only slots below the record slot of that call. A table holds at most one map for a key, and a key with no map lists no slot. How the two tables are laid out is settled at the allocation gate (section 20).

The function of a closure receives the closure as its first argument, in slot 0, on every call that reaches it (section 9). That slot is an ordinary reference slot: a map lists it while the function still needs a captured value, and the collector updates it like any other root. No register, hidden slot or cache holds an environment, so nothing is restored after a collection, a return or a tail call.

A map says which slots of its frame hold references. The rules above make the collector apply the right map to the right frame, and they hold for every admitted image. That a listed slot holds a reference is a different fact, about the values the code computes. Compiled code has it by the **layout rule**. Each function has one layout: the count of its parameter words and which of them are references, and the same for its result words. Every edge that enters the function supplies exactly those parameter words, each of them written: a call, direct, tail or through a closure, and the start of a process whose class names the function as its entry (section 9). Every return supplies exactly those result words, and the code and the maps after a call read the results under that layout. The rule follows from typing, because the slots of a value are a function of its type, and the compiler checks it again on the lowered program, the entries of the process classes included, and emits no image that breaks it. Two functions are merged ("Slots" above) only when the image would hold the same for both: the same code, the same last slot, the same layout and the same root maps at every PC. Equal code with equal parameter and result words is not enough, because two specializations can differ only in whether a local slot holds a reference, and then their maps differ. A merged function therefore has one set of maps, and merging changes nothing that the interpreter, the collector or a caller can observe. The structural verifier does not check it. What a wrong word in a listed slot can do, in an image that no compiler produced, is bounded where a reference is followed, by the collector, by every load and by every store, and how a reference word is resolved is settled at the allocation gate (section 20).

## Collection

The first collector is a Cheney copying collector [M3] per process. It compacts, needs no write barrier because the process does not run while it is collected, and costs a second semispace. Heaps are small because each belongs to one process. Every other process, including those of the same app, runs between collector slices. [M5] [M6]

1. **Start.** At a failing `RESERVE` the VM keeps the PC there and marks the process as collecting. The process spends its turns collecting until the collection ends. Messages for it stay in its mailbox.
2. **Roots.** Enumerate the process's frames using the root maps, and every object in its open regions. Scratch is walked linearly by header. Image references and references to loan descriptors are left alone. Region-to-region references need no action because scratch does not move.
3. **Evacuate.** For each root or scanned field that refers to an object in the old space: if the object is already forwarded, store the new offset in the referring slot. Otherwise copy the object in chunks to the free offset of the new space, where it is under construction in the sense defined above. Then advance the free offset, then install the forwarding header, and only then store the new offset in the referring slot. Each of these is a recorded sub-step. The old copy stays intact until the forwarding header is written, so stopping between chunks is safe.
4. **Scan.** Scan the new space breadth-first, evacuating from each reference field, until the scan offset meets the free offset.
5. **Finish.** Flip the active space and retry the reservation once. If live data plus the request still exceeds the space, raise `HeapLimit`. Never collect twice with no progress in between. Ending a process mid-collection discards both spaces without visiting any object.

The collector is an explicit state machine, and its whole state is kept between slices:

| State | Content |
|---|---|
| Phase | Roots, scan, or finish |
| Root cursor | Frame, map entry and slot, or scratch offset and field |
| Scan and free offsets | In the new space |
| Field index | Inside the object being scanned |
| Evacuation in progress | Source offset, destination offset, size, words copied, and the location of the referring slot |

A step copies or scans at most 16 words, or visits at most 8 roots that need no copying. A root that needs an object copied starts an evacuation, and the copying is charged as copy steps of its own. Empty frames, pointer-free objects and root-list traversal are all charged. A pointer-free payload is not traced, but copying it costs fuel. Tests stop the collector after every transition, including the last chunk before the forwarding header is written.

The host holds no managed references in 0.1. Packet payloads and DMA buffers live outside the heap, and external resources belong to host tables keyed by handles. There is no root registration interface and there are no finalizers.

A closed region leaves the root set in constant time. An open region keeps heap objects alive through dead scratch objects until it exits (section 5). If the profiler shows this matters, the remedy is a separate pointer-free scratch range, which is also the cheapest storage for packet and numeric work and is the first collector extension to evaluate. A nonmoving allocator becomes a candidate when peak live data makes the second semispace too expensive (later).

## Alternatives considered

- *Floats unboxed in slots, a `real` in two*, chosen ("Slots" above). A float operation costs its operand words and no allocation.
- *A boxed `real`*, the uniform representation of implementations that do not monomorphize. Rejected: every result would be an object of three words, a header and the two of the value, under a reservation, so every float expression would be a collection point; `@noheap` code could not compute with reals; and the collector would copy what the frame could hold.
- *Boxed by context*: unboxed in frames, boxed in objects and in polymorphic positions. Rejected: monomorphization leaves no polymorphic position, and inside an object two scalar words cost less than a reference word and a separate object. A datatype with a constructor payload of more than three slots is boxed by the representation algorithm, as one carrying a pair of `u64` is, with no rule of its own for floats; a tuple or record of floats stays spread over slots like any other.
- *A `real` aligned to eight bytes.* Rejected: slots and objects are four-byte aligned, and a rule for eight would add padding to the representation algorithm that differs between frames and objects, for a value the runtime moves as two words anyway.
- *A vector is a frozen array*, chosen ("Vectors" above). It adds one immutable shape for each element type that has a vector and one instruction of one step, and no layout rule, no object kind and no case in the collector.
- *Immutability by type alone*: `'a vector` an abstract type of the Basis over `'a array`, with no freeze. Rejected: a constant in the image needs an immutable shape (section 10), so one type would have two shapes depending on where it lives; a Basis slip that kept the array would change a vector silently, where the freeze makes the store fault; and the sendable check, the locality rules and build-time evaluation would each see an array behind the abstract type and need a rule to look past it.
- *A copy at the end*: build an array, then copy it into a new vector object, as SML's `Array.vector` does. Rejected: twice the memory and a copy of every element at every construction, for a copying allocation that is no smaller a mechanism than the freeze.
- *One instruction that builds a vector from a list.* Rejected: every constructor but `fromList` would build a list first, and the instruction would be a resumable walk of a list, a larger mechanism than a one-step freeze.
- *Vectors in the image only*, with no run-time construction. Rejected: SML's `Vector` builds vectors at run time, and a ported program that calls `Vector.map` in a process would find a name that does not do what it promises.

