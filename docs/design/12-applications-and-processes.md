# 12 Applications and processes

## Decisions every reader needs

- **A process shares nothing.** It has a private memory block and one mailbox with one static message type. Processes interact only by small messages that the engine copies, so the engine can stop a process at any instruction boundary, collect it alone, and end and restart it alone. An app is one image plus its processes, and the unit of admission, policy, fuel and restart limits.
- **One codec, one queue.** The engine, never app code, encodes a message straight into a fixed ring that the receiver owns and decodes it out in the receive step, by a per-type descriptor that admission has checked at load (section 6). Timers, device notifications, request completions and monitors are registrations whose firings put a marker into the same ring, so one physical queue holds every item in arrival order.
- **A receive needs room for the largest message of its type**, reserved before it waits, whatever arrives. **A step that writes a message is priced by its type**, a step that takes one by its record, so no value is walked to learn a price.
- **Everything is reserved at admission.** `spawn`, restart and registering allocate nothing and decide before they change anything, so a refusal has nothing to undo.
- **A process ends in one transition, an app halts in one change**, and the work that grows with what a process owned is paid by its own app. What an end can make anyone else pay is the removal of marks; what a halt can is one visit of each process slot.
- **The runtime is the supervisor.** Each process class declares what follows a fault or a return, and a restart rule over the time a process has been alive bounds how often.

## Context and requirements

Apps and processes are isolated by construction: private heaps, copied messages, per-app quotas and fuel, and whatever one app or process can make another spend is bounded and declared. Memory is fixed at admission, the engine is single-threaded and deterministic (section 11), and every image is checked by the verifier (section 10). The language gives no mutable global state (section 4), and a reference in one process cannot denote the memory of another (section 6).

The section serves the language (the process operations of the Basis, section 4; locality of a sent value, section 5), the virtual machine (section 9), the scheduler (section 11), host I/O (section 13) and firmware integration (section 14). Release 0.1 has typed bounded mailboxes, atomic copied messages, arrival-order receive with a timeout, services, monitors, spawn from declared classes and restart policies in the manifest. Block transfer between processes, selective receive, links and supervisors written in the language are later work.

Against Erlang, deliberately: one static type per mailbox; fixed mailboxes, where `send` can return `Full`; a fixed heap whose exhaustion is a fault; arrival-order receive, with the `receiveFrom` forms naming the source, instead of selective receive; request identifiers by convention instead of references; spawn only into declared slots; generated `service` values instead of registered names; restart policy in the manifest plus monitors instead of supervisor processes and links; nothing shared, so large data is borrowed and summarized; neither distribution nor hot code loading.

## Overview

### Processes

The Basis gives each process its mailbox and the operations `send`, `receive`, `receiveIn` (into a region), `receiveBy` (with a deadline), `receiveFrom`, `receiveFromIn` and `receiveFromBy` (the same, each also returning the origin of the message), `spawn`, `monitor`, `serve`, `serveFrom`, `self` and `progress` (for the health interface, section 14). Each operation's errors are a datatype of its own (section 4): `send` returns `Full`, `Closed` or `TooLarge`, and `spawn` returns `NoSlot` or `ArgTooLarge`. The entry function of a process takes its argument and its mailbox and returns `unit`; the process ends when it returns.

A mailbox cannot be sent or stored and occupies no slot. Every mailbox operation acts on the mailbox of the process that executes it, so no process can receive from another's, and receiving is the only way a process waits. `receiveBy` returns an item if one is there when the process runs, even past its deadline, and `NONE` only when it runs at or after the deadline with nothing to take; the deadline is a wake source (section 14). `serve` is the standard loop of section 5: one message and one region per iteration.

A **process class** is declared in the manifest with its entry, memory sizes and number of slots, and its processes are reserved when the app is loaded. A started class's processes start with a `unit` argument when the app starts; a spawned class's are created by `spawn`, whose argument must be sendable. `spawn` sizes and checks its argument as `send` does, refuses with `ArgTooLarge` or `NoSlot`, and otherwise writes the argument into the empty slot's ring as its first record and only then makes the slot live. A slot is empty again only when the cleanup of its last process is done, so `NoSlot` lasts until the app has paid for a cleanup. A process clears its frame stack before its first instruction, in its own turns and from its app's fuel, so no instruction runs on a stack that is not zero (section 9); a spawned process then decodes its argument record into its heap and its argument slots, as a receive decodes a message.

### Messages

- **Sendable types.** A message type is built from scalars, floats among them, enums, tuples, records, non-recursive datatypes, `bytes`, vectors whose element is sendable and holds no object, and, inside one app, `pid` and `service`. Functions, refs, arrays, mailboxes, capabilities such as a writer (section 5) and other handles are not sendable, and neither is a type that holds one of them at any depth, whatever slot represents it. The check is static. A sendable type is also bounded, in the slots a value takes, in the objects one decode creates, at most eight in 0.1, in the words it creates, and in the size of its canonical form.
- **Small and stamped.** An encoded message is bounded by its app's message limit. Each record carries the sender's identity, which the firmware catalog assigns, and its arrival time, a clock value (section 14).
- **One codec.** The engine encodes and decodes; no app code touches the bytes of a mailbox. A value's wire form follows from its type alone, and one value has one encoding. Each message type has a **descriptor** in the image's schema section: its canonical form, its codec table and its figures. Every step that encodes or decodes names one descriptor, which must be the other side's. A float's wire form is its bit pattern, little-endian, four bytes for `f32` and eight for `real`, so a value decodes to the pattern it was sent with, the sign of a zero and the payload of a NaN included; its canonical form names `f32` or `real`, never the integer of the same width, so a route whose two sides disagree on a float type does not bind. The work of sizing, encoding or decoding a value is bounded by its objects, the entries of its codec table and the bytes of its encoding: an element whose wire form has no bytes, as in a `unit vector`, is counted and never visited one by one, so a vector of them costs its count alone. A decode creates at most the w words of objects that the descriptor states, whatever their number, besides the result slots that the descriptor's span gives, and tests each object against the room before writing it.
- **Send is atomic.** `send` is one step that decides before it writes. It sizes the value with a walk that makes every check of the value: a reference it follows denotes an object of the sender or of the image, of a shape the table gives; a view lies inside the bytes of its owner; and every scalar that selects a constructor, the tag of a flat or boxed datatype or the value of an enum, `bool` included, names a constructor of its type. The walk stops at the first byte beyond the limit. So the engine writes only records that decode, whatever words a sender's slots hold. It then encodes directly into the receiver's ring and publishes. There is no partly sent message, no reservation another sender could be stuck behind, and nothing to cancel if the sender is stopped. The argument is `local`, so a view into a loaned frame or a region object is sent directly.
- **Send never waits.** `send` returns `Closed` when the destination has no live incarnation or its route is revoked, `TooLarge` when the message exceeds the sender's or the receiver's limit, and `Full` when the receiver's ring lacks space at that moment, and it has then written nothing. `Full` is worth retrying; `TooLarge` is not.
- **Receive.** A receive takes the item at the head of the ring, or waits on an empty ring, so a waiting process has an empty ring and the first arrival makes it ready. `receive` and `receiveBy` decode into the heap, `receiveIn` into a region. A result object the program keeps beyond the step's slots, such as the `SOME` of `receiveBy`, is built by ordinary code under a reservation made before the receive.

**What a successful send means.** The message is in the receiver's mailbox, once. It does not mean the receiver has taken it or acted on it. Messages still in a mailbox when its process ends are discarded and counted. The runtime never retries a send or an external effect. A protocol that must survive a restart carries request identifiers and makes its operations idempotent.

### Arrival order

A process takes items in the order they arrived, whatever their source. The ring is a queue of whole records, and only its head is decoded or removed. A message is appended when sent; a registration that becomes pending appends a **marker** naming its slot, and the receive that takes the marker delivers that registration's message. Ring space for one marker is set aside for every configured registration slot, so a firing can always record its place; a slot has at most one marker, and later firings merge into it. A marker whose registration was canceled is removed when it reaches the head. Neither messages nor events can starve the other, a `Stop` message is reached in its turn, and no arrival delays a record already in the ring. The one departure from arrival order is a registration made after a cancellation, which can be delivered at the place of the marker it replaced. Nothing is promised to a sender that finds the ring full.

### Events are messages

Timers, a driver's `notify`, the completion of an asynchronous import and `monitor` deliver a message into the same mailbox. Each is a **registration** in a slot of the process and returns a **token** naming the slot and its generation. Registering sizes and checks its message by the walk of `send`, faulting before it takes a slot, and then encodes it once, into the slot, so every record in a ring comes from that walk and delivery cannot fail for lack of mailbox space. Repeated firings of a pending registration merge into one delivery with a count, which the `receiveFrom` forms return; a repeating timer served late fires once with its count. An event that stands for a distinct resource, such as one request's completion, has a registration of its own and never merges.

A registration ends in one of three ways, delivered (for one that fires once), canceled by its token, or cleared by the cleanup of an ended process, all by one function that removes the slot's link to its source. Delivery leaves the source as it is; cancellation and clearing stop it and discard a pending firing. A monitor keeps the watched `pid` in its own slot, and the cleanup of an ended process finds the monitors on it among its app's registration slots, so a process keeps no list of watchers. The `receiveFrom` forms return `{message, origin, missed}` where the plain forms return the message, and `serveFrom` gives its handler the same record. The origin is `Peer` with the sender's identity, or `Timer`, `Device`, `Request` or `Monitor` with the token of the registration that produced the message, read before the delivery ends a registration that fires once; `missed` is the registration's count, and zero for a peer's message. The engine delivers both with the message, in slots, so a mailbox keeps no state about the last message received. A record is not an object, so these forms allocate no more than the plain ones unless a program keeps the result of `receiveFromBy`, which is then one object; a message used with them has at most nine slots, since a result has twelve words.

### Services and addresses

A `pid` names one incarnation; from the transition in which it ends, a send to it returns `Closed`, and the address never reaches a successor. A `service` names an endpoint that outlives incarnations and is resolved at each send; for a service of the app's own, `Service.whereis` gives the current `pid`. A route's service can only be sent to, so revoking the route ends the access. The build generates a `service` for every class with exactly one process started at admission and for every route, which is how the processes of an app find each other, also after a restart. A process can monitor only processes of its own app.

### Routes between apps

A message between apps travels through a **route**: the sender's manifest names it, host policy binds it to a service of another app or a host endpoint (section 14), and the sender sees a `service`. Binding succeeds only when both sides' **canonical forms** of the message type are equal; that is the only place two images are compared, and each side then decodes by its own descriptor. Admission sizes every mailbox for the largest message its type and limit allow, so a message that is not `TooLarge` can always be delivered to an empty mailbox. The build report lists every route with both schemas and both limits.

### Bulk data

Release 0.1 cannot pass a pool block between processes. A process that receives a frame borrows it, takes what it needs and sends a small message (section 19); data that must reach another process whole is copied in messages, and a pipeline that needs the original frame at several stages belongs in one process or in native code.

### Manifest

Each app's manifest declares its weight, fuel, message limit, pool and request quotas, imports, process classes and routes; message types come from the image, not the manifest. Every size is an enforced ceiling, and `spec/budget` checks a whole firmware build against the board (section 18). A request is not a grant: an app whose requested import is not granted, or whose route is not bound, is not admitted.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| No reference crosses processes | Messages are encoded by the engine and decoded into the receiver's own memory, and no sendable type holds a function, ref, array, mailbox, capability or handle | A sendable type that holds a capability or handle; a codec table that leaves a reference word unwritten | The static sendable check with negative tests; the verifier's schema rules, each with a forbidden sample; the byte corpus and fuzzing of the decoder |
| A decoded object is whole and every reference in it is null or valid (section 6), for any admitted image and any bytes | The codec fills a value's slots in wire order from a table that admission checked against the canonical form and the object shapes at load (section 6, "What admission binds"); the sizing walk lets only encodable values into a ring | A codec table with places per entry, which can overlap; a figure the engine takes from the image | Verifier forbidden samples; decoder fuzzing |
| A receive never writes outside its room | The room is the largest decoded message of the type, reserved before the receive; the step checks it and checks every object it creates against it | Sizing the room from the item at the head, which a collection or an arrival can change; a short reservation in a hand-built image | The verifier's reservation balance (section 6); the step's own check; `spec/layout`'s figures |
| Items leave the ring in arrival order, and no firing is counted twice or lost below saturation | A physical queue, one marker per slot, marker space reserved per configured slot | Sequence numbers across queues; marker space taken at registration | `spec/mailbox`, with a broken variant per constraint |
| Nothing reaches an ended process or a process of a halted app | One state says that a process has ended, and every path into a process tests its slot and its app | Ending by generation only, with a service still resolving to the slot | `spec/lifecycle` (`reached_after_end`) |
| A refused step changes nothing | Each step decides before it acts, from reserved memory | A step that takes a slot or a timer before its last check | Tests of every refusal; `spec/mailbox` |
| What an app can make another spend is bounded | The end of a process costs others only the removal of marks it paid for; a halt, one visit per slot; restarts are bounded by the restart rule | Engine work in proportion to an app's slots in one unit; cleanup as unpaid service work | `spec/lifecycle`; the mandatory figure of `spec/budget`; counting tests |
| The engine relies on no figure an image chose | The compiler computes every figure of a descriptor; admission derives each again at load and refuses a descriptor that records another | A recorded figure taken on trust | Verifier forbidden samples |

## Interfaces

- **Language (sections 4, 5).** The Basis operations and their error datatypes above; `send` takes a `local` message; a capability is not sendable.
- **Virtual machine (section 9).** A messaging instruction's operand span is the slots its descriptor gives, checked at admission; a mailbox adds no slot; the start step writes exactly the argument's slot words, which admission compares with the entry frame.
- **Values and collection (section 6).** The receive room is reserved like any fixed amount before the receive, and admission's balance debits w at the receive; a decoded message is the one step that creates more than twelve words, and its objects are published by one move of the frontier; a `bytes` value decodes into the built-in byte string shape.
- **Scheduling (section 11).** Prices of messaging steps; removing marks and ending a halted app's processes are mandatory work; clearing a stack and a cleanup are units of the slot in its app's turns; the halts that the restart rule allows in a period.
- **Host I/O (section 13).** Ending a registration releases a request by its identity; no step of messaging returns a block to a pool or frees a transfer record; tokens and requests are rejected across incarnations by the process generation.
- **Firmware (section 14).** Routes to host endpoints; host endpoints use the engine's codec and agree with a mailbox by canonical form; arrival times are clock values; the health interface reads slot states and the age of the oldest item of a live mailbox.

Precise facts that several parties must agree on live in specifications, never here:

| Fact | Specification |
|---|---|
| Wire form of every type, the canonical form and its bounds, the schema section and its verifier rules | `spec/image` |
| Figures of a descriptor and the limits of a sendable type (slots, objects, decoded words, smallest and largest encoding) | `spec/layout` |
| Record framing and padding, the message limit, ring sizing, the admission checks of a class against its message and argument types, the manifest format with its keys, defaults, ranges and example | `spec/budget` |
| Arrival-order rules, registration slot states, merging and counts, the token layout, timer ticks, the order of `send`'s refusals | `spec/mailbox` |
| Process slot states and app states, the policy decision and its order, the restart history and backoff | `spec/lifecycle` (planned) |

## Failure handling

A failure the program can act on is a value: `send`'s and `spawn`'s errors, and `NONE` from `receiveBy`. A failure only a wrong program or image can cause is an **engine fault of the process** that executed the step, raised before the step writes a word or takes a slot, a timer, a request or a block: a step whose descriptor is not the other side's, a value that fails a check of the sizing walk, a receive whose room is missing (`HeapLimit`, or `RegionLimit` for a region), and registering with no free slot or a message above the app's limit (`Quota`). A record in a ring that does not decode cannot be written by the engine, so meeting one is a failure of the engine's own invariants, handled as gate G8b decides; whatever it decides, the process that met it neither runs again nor is collected, because its slots may hold references to objects never published.

### Knowing that a peer has gone

A monitor on an incarnation that has already ended fires at once, so a requester waiting for a reply learns that the server ended; it is the one piece of Erlang's failure signaling in 0.1. Because `send` never waits and nothing promises a sender room, two processes that each insist on sending before receiving can make no progress, and a mailbox that others keep full returns `Full` every time. A protocol that must get a control message through sets capacity aside for it. The Basis supports the patterns that avoid this: keep receiving while a send is pending, give every request an identifier and a deadline, and use credits for streams.

### Failure and supervision

A process ends by returning, by a fault, by the expiry of a scope it holds, or because its app has halted, and whatever ends it, it ends in one constant transition, the **detachment**: the slot becomes ending, its generation advances, its time alive is recorded, and what follows is decided. Every path that could reach or run an incarnation tests that its slot is live and its app running, so from the detachment no send, firing, host post, completion or scheduling decision reaches it, and nothing changes its mailbox, registrations or requests. An observation detaches nothing. A fault also leaves a record for diagnostics (section 17).

The process's region and scope marks are removed first, abandoning every open scope (section 13); that is mandatory work, bounded by marks the process paid to make (section 11). The **cleanup** then runs in bounded steps in its own app's turns: it fires the monitors on the incarnation, clears its registrations, releases its requests without returning a block that hardware may still write (section 13), empties the ring and resets the heap. Messages and pending registrations it discards are counted exactly.

A class's `on_fault` restarts the process, restarts the app, or stops; its `on_exit` stops or restarts. A spawned class cannot restart, because the runtime does not keep its argument. A restarted process begins at its entry with a `unit` argument, an empty mailbox and no inherited handle; activating a reserved slot allocates nothing and cannot fail. A slot whose generation is exhausted is retired until the app is admitted again (section 13). An app halts in one change, of its state and generation, and its processes are ended by mandatory work (section 11); it starts in one change as well, and no process of it runs until every started slot is live, so the first process finds every service of its app. Routes into an app survive its restart; monitors do not.

**The restart rule.** Each restarting process has an allowance of `restart_limit` restarts in any stretch `restart_window_ms` of its time alive, which runs from its first instruction to its detachment and includes every wait in between. Every restart counts, whatever caused it; a restart past the allowance stops the app and is reported as an escalation, and otherwise the wait before it doubles with each restart already in the window. Because the time between an end and the next first instruction is not time alive, a process that fails at once is restarted exactly its limit of times whatever the scheduler does, and the halts an app can cause in a period are bounded (section 11).

## Security

Isolation rests on construction, not on checks at run time: no sendable type carries a reference or authority, only the engine writes mailbox bytes, and every codec table and figure is verified, so a hostile or wrong peer can make a receiver decode only well-formed values of its own type. The rights of an app are exactly its routes and imports: a `pid` or `service` cannot cross a route, and each import and route is an opaque, typed, generation-checked handle validated on every host crossing. The engine vouches only for a message's sender identity; a `pid` inside a message is its sender's statement. A token is not a capability: a stale token can act only on a later registration of the same process, and no token is accepted across incarnations. What one app can cost another (memory, fuel, engine work) is bounded and stated by the planning report.

## Verification

`spec/mailbox` and `spec/lifecycle` explore the mailbox and the slot and app lifecycles exhaustively over small bounds, each constraint with a broken variant that fires it. `spec/budget` checks every manifest and admission rule of a build; `spec/layout` derives the figures of every descriptor; `spec/image` states the schema rules, and each verifier rule has a forbidden sample. The codec is checked by a byte corpus decoded by an independent decoder and fuzzed, and every compiled messaging feature is compared with the evaluator. Each cost below has a counting test.

## Costs

Fuel is charged per the cost profile of section 11. A message is copied twice: the send encodes it into the receiver's ring, and the receive decodes it out.

| Operation | Copies and allocations | Fuel |
|---|---|---|
| `send` | One sizing walk, one encoding into the receiver's ring; no allocation in the sender | Priced by its type, never by the value or the result |
| Receive | One decoding into slots and heap or region; no allocation when the type's representation holds no reference | By the item's bytes |
| `spawn` | One walk and one encoding into the new slot's ring; nothing allocated | Priced by the argument type; clearing and start step in the new process's turns |
| Registering | One encoding, into the registration slot | Priced by the message type |
| A firing | One marker or a merge; nothing encoded, however late a timer | Service work |
| Binding a route | One comparison of canonical forms, at binding only | — |
| The end of a process | Constant detachment; each mark removed once; bounded cleanup steps | Marks: mandatory work; cleanup: the ending app |
| A halt | One change; process ends in bounded mandatory tranches | Mandatory work |

## Alternatives considered

Gate G6 makes the decisions below, before M8. Adjacent gates decide the edges: G2 who pays for clearing, marks and cleanup, and the halt's tranches ([section 11](11-fuel-and-scheduling.md), "Alternatives considered"); G3 the entry frame and clearing at every start ([record](../gates/g3-memory-abi-calls.md)); G5 the `local` message parameter and non-sendable capabilities ([section 5](05-regions-and-locality.md)); G9 the range test of a view in the sizing walk ([section 7](07-binary-data.md), "Two bounds"); G7b, G8a and G8b the parts under "Risks and open questions". The owner chose the receive forms that return the origin and the limit on a message's objects (section 20, Decisions recorded).

**Wire form and schema**

- *Little-endian, packed at declared widths*, so the encoded size is something the programmer controls with types. Rejected: sending the slots of the representation, which ties the wire form to the layout algorithm and lets two images talk only if built with one layout.
- *A float as its bit pattern.* Rejected: making a NaN canonical when it is encoded, one more place that would decide NaN patterns besides the step that produces a NaN (section 9); a NaN already has one encoding because it has one pattern.
- *Record fields in label order*, the order of the layout. Rejected: source order, which gives `{a, b}` and `{b, a}`, one SML type, two encodings.
- *Equality of canonical forms, names included.* A byte comparison cannot collide and is cheaper to get right than a digest; two apps that agree on a shape by accident do not agree on a protocol.
- *Agreement between images by form, inside an image by descriptor identity.* Rejected: a receive that compares forms, which lets two descriptions of one type disagree on slots.
- *The canonical form is written out and bounded.* Rejected: shared definitions referred to by number, which make the codec table either as large or not readable forward only.
- *Form and codec table are separate*, so binding is one comparison and the codec holds only what a walk uses. Rejected: one table compared field by field.
- *The verifier checks a representation and does not derive one*, so section 6's layout algorithm exists once. Rejected: computing the layout in the verifier and comparing.

**Codec, bounds and prices**

- *One table-driven codec in the engine.* Rejected: encoders and decoders generated as bytecode per type, which would encode into the sender's scratch and copy again, and let a compiler defect in one app fault a process of another. The firmware's C endpoints need a non-bytecode codec in any case.
- *The decoded bound counts every choice of constructors, whether or not a message within the limit can carry it.* Rejected: combining per-part maxima, which can refuse a type whose largest value fits; and excluding choices above the limit, which needs a size per choice. A constructor that can never be sent is the program's to drop, and the diagnostic names it.
- *At most eight objects in a value of a sendable type, for 0.1.* The count bounds the codec's stack and the entries a walk opens, so a decode visits at most n + 8 entries and the sizing of any value at most 265, besides the elements of a vector, which are bounded by the bytes of the encoding and the limit, since an element with no wire bytes is not visited. Rejected until the longest message step is measured (`message_step_fits`): boxed constructors nested at most eight deep, the rule the stack alone needs, which raises those bounds to n + 64 and 321 for the same price; no rule beside the decoded-word bound, a stack of 64 entries in every walk. No program of the plan needs a type the count refuses, and relaxing it changes one figure and one comparison of the sendable check.
- *A vector is sendable when its element is sendable and holds no object.* Such a vector is one object, as a byte string is: its wire form carries its length and its elements, each in the wire form of its type (`spec/image`), it is bounded by the message limit as the bytes of a `bytes` are, and a receive decodes it into one object of the receiver. A vector sent from the image is copied like any value (section 8). Rejected: a vector of any sendable element, whose objects grow in number with its length, so that no type-level count meets the bound of eight objects; the program sends a vector of flat elements, or a datatype of at most eight objects.
- *A step that writes is priced by its type; a step that takes, by its record.* Rejected: pricing `send` by its value, which makes an uncharged walk; pricing receive by type, which makes a wait cost as much as the largest delivery; a two-kind receive that claims the head, which adds state for nothing.

**Mailbox and registrations**

- *A physical queue.* Rejected: sequence numbers across queues, which canceled firings can misorder so that a receive decodes an item other than the one it reserved for.
- *A canceled marker stays until it reaches the head, and its slot can be reused at once.* Rejected: removing it from the middle, which moves up to a ring of records; holding the slot until the marker goes, which exhausts slots in the common request-with-timeout race.
- *A firing carries its ticks.* Rejected: one firing per missed tick, which makes serving one timer after a sleep unbounded.
- *A process keeps no list of watchers*; the cleanup searches its app's registration slots, paid by the app. Rejected: a list in the watched process, which needs a bound and edits of another process's state.
- *Exhaustion and an oversized registration message are `Quota` faults*, because both are set by the process's own manifest.
- *Registering takes the lowest free slot.* Rejected: a free list, which makes slot numbers depend on the order of cancellations.
- *The cleanup clears registrations rather than canceling them*, in the one pass that visits every slot, and counts from the function that ends each. Rejected: cancel then count, which counts zero.

**Receive**

- *Room for the largest message, not for the head.* Rejected: sizing from the head, which needs a pass over the item, an argument that it stays the head through a collection (broken twice by review), and makes `HeapLimit` depend on what a peer chose to send. The cost is earlier collection, nothing for a type without references.
- *The reservation precedes the wait*, so once the reservation has succeeded no collection runs before the delivery, the wait included. An event that arrives while its recipient is still collecting, or before it reserves, waits in the ring as any message does.
- *The step checks its own room* although the reservation establishes it, so a short reservation in a hand-built image is a fault, not a write past the heap.
- *One rule for result wrappers, read off the result type.* Rejected: a fixed amount per receive form, wrong at the first form added.
- *The origin comes with the message, from `receiveFrom`, `receiveFromIn`, `receiveFromBy` and `serveFrom`.* A mailbox keeps no state about its last message, so a library that receives on its caller's mailbox changes nothing the caller reads, and only a program that keeps the result of `receiveFromBy` allocates. Rejected: keeping the accessors `origin` and `missed` beside the forms or alone, which keeps three words of state per mailbox, the rules for a timeout and for the first message, and that hazard.
- *Decoding is one step.* Rejected for 0.1: decoding a large result privately in bounded steps, which adds a cursor between steps, half-built objects and a publication step; the measurement of the longest message step decides whether it returns.

**Spawn, end and restart**

- *The spawn argument travels as a record in the new slot's ring.* Rejected: decoding in the `spawn` step (double the longest message step), a direct copy between representations (a third walk), a separate place for the argument.
- *The stack is cleared at start by the process that will use it*, paid by its app. Rejected: clearing at teardown, which needs the loader to clear too and clears slots never reused.
- *One state says that a process has ended.* Rejected: ending by generation only, which leaves the slot reachable through its service.
- *The app pays for what grows with its process.* Rejected: the whole end as mandatory service work, which lets an app spend every other app's share by spawning; a quota of ends per period; charging the cleanup at `spawn`, which misses restarts. Mandatory is only what someone outside the app waits for: marks, and at a halt the processes' ends.
- *The restart window is measured in time alive, including every wait after the first instruction, and grows at every end.* Rejected: clock time, under which a process that fails at once stays under any limit; excluding waits for fuel, which two implementations would measure differently; adding time only at restarts.
- *One allowance per process, an exact sliding window over at most 16 restarts*, the restart intensity of an Erlang/OTP supervisor on another clock. Rejected: one history per class; limits of any size; a counter cleared per window, which allows 2n restarts around a boundary; a count of short incarnations, which turns the window into a minimum lifetime.
- *Waits are derived from the limit and window*; no key is added. Rejected: a constant wait, which does not back off.
- *A halt is one change, and mandatory tranches end its processes.* Rejected: detaching every process in the halting unit, which puts work proportional to the app's slots into one step; ending them in the app's own turns, which makes a driver wait for the fuel of the app holding its loan.
- *An app starts slot by slot and runs when the last started slot is live.* Rejected: all at once in one unit; letting each process run as soon as its slot is live, which can return `Closed` for a sibling's service at start.
- *Empty is one state, and retirement is a row of the restart decision.* Rejected: free, stopped and retired as three states; putting every slot of a restarting app into backoff, which gives a spawned slot a second way out with the wrong argument.

## Risks and open questions

- **The longest message step.** A decode can write many words from few bytes. Whether it meets the service target of section 16 is a board measurement (`message_step_fits`); if not, the remedies in order are a charge that counts decoded words, a lower limit, and decoding in steps. The same measurement decides whether the limit of eight objects becomes a limit on nesting.
- **Pricing by type overcharges short messages** of a type with `bytes` (`send_price_by_type`); the monitor search at every end costs what the app's registrations are (`monitor_search_when_watched`).
- **Parts other gates decide.** G7b: what a canceled or cleared registration leaves of a request, its transfer and its block, and the most transfer records one app's abandoned transfers can hold. G8a: the numbering of sender identities, where admission checks run, and what a host start returns for an app that cannot start. G8b: the classes of engine fault, the handling of a malformed record, host endpoints' use of the codec, and the health policy's reading of mailboxes.
