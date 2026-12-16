# 12 Applications and processes

## Processes

A process is the only unit of concurrency. It has a private memory block, a mailbox and a message type. Processes share no memory: there is no mutable global state (section 4), and a reference in one process cannot denote the memory of another (section 6). A process can be preempted anywhere without disturbing anyone else's invariants. It is collected independently. It can fail and be restarted alone.

An app is one image plus the processes started from it. The app is the unit of admission, policy, fuel and restart limits. The process is the unit of memory, execution and failure.

```sml
signature PROCESS =
sig
  type 'm pid            (* one incarnation of a process *)
  type 'm service        (* a named endpoint, resolved to its current incarnation at each send *)
  type 'm mailbox        (* the receiving end, held only by the process itself *)
  type ('a, 'm) class    (* a process class declared in the manifest *)

  datatype sendError  = Full | Closed | TooLarge
  datatype spawnError = NoSlot | ArgTooLarge
  datatype origin     = Peer of u32 | Timer of u32 | Device of u32
                      | Request of u32 | Monitor of u32

  val self      : 'm mailbox -> 'm pid
  val send      : 'm pid * local 'm -> (unit, sendError) result
  val receive   : 'm mailbox -> 'm
  val receiveIn : region * 'm mailbox -> local 'm
  val receiveBy : 'm mailbox * Time.instant -> 'm option
  val origin    : 'm mailbox -> origin      (* of the message received last *)
  val missed    : 'm mailbox -> int         (* firings merged into that message *)
  val spawn     : ('a, 'm) class * local 'a -> ('m pid, spawnError) result
  val monitor   : 'm mailbox * 'n pid * 'm -> u32      (* its token *)
  val serve     : 'm mailbox * 's * local (region * local 'm * 's -> 's option) -> unit
  val progress  : unit -> unit                         (* advances the app's progress counter *)
end
```

The entry function of a process has type `'a * 'm mailbox -> unit`. The process ends when it returns. A mailbox value cannot be sent or stored in a message. It occupies no slot: a process has one mailbox, and every operation on a mailbox acts on the mailbox of the process that executes it, so no instruction names a mailbox and no process can receive from another's. The `receive` functions are the only operations in the language that wait. `receiveBy` returns an item if one is in the mailbox when the process runs, even when the deadline has passed by then. It returns `NONE` only when the process runs at or after the deadline with nothing to take, so a loop that handles other messages while it waits for a reply compares the clock with its deadline itself. The deadline is one of the engine's wake sources (section 14). Among timers that are due at one clock value it is served after the registrations of its own process (section 11), so a timer message that is due with the deadline is received and the timeout is not taken. `serve` is the standard loop of section 5: one message and one region per iteration, ending when the handler returns `NONE`.

A **process class** is declared in the manifest with its entry function, memory sizes and number of slots. Processes of a class are reserved when the app is loaded and started with a `unit` argument when it is started (section 14), or created by `spawn` while the class has an empty slot. The argument of `spawn` must be of a sendable type.

`spawn` is one step, and it decides before it changes anything. It finds the encoded size of the argument, with the walk that also makes every check of the value ("Messages" below), and returns `ArgTooLarge` if a message of that size could not be sent to a process of the class or its record does not fit the class's mailbox. Then it looks for an empty slot and returns `NoSlot` if the class has none; the empty slots of a class form a list, so nothing is searched. A slot is empty again only when the cleanup of its last process is done ("Failure and supervision"), so `NoSlot` lasts until the app has paid for a cleanup, and the first instruction of the next process waits for the clearing of its stack as well. Otherwise it writes the argument into the slot's empty mailbox as its first record, exactly as `send` writes a message, and only then makes the slot live, so nothing reaches a slot whose argument is half written. The `pid` carries the generation that the slot has, because a generation advances when a process ends. Nothing is allocated, because the memory of every slot was reserved when the app was loaded, so a refused `spawn` leaves nothing to undo. The step costs the price of its argument's type ("Messages" below), whatever it returns. Messages sent to the new process before it has run wait behind the argument.

**The start of a process.** A slot becomes live by `spawn`, by the start of its app or by a restart, and each sets a constant number of fields. Before its first instruction a process clears its frame stack, in its own turns and at the cost of a collection step for every 16 words, as a collecting process spends its turns on the collector (section 11). No instruction therefore runs on a stack that is not zero (section 9), and the clearing that an app can cause is paid from that app's fuel. A spawned process then takes its **start step**: it decodes the argument record into its heap and into the slot words of the argument, which are words 0 upward of the stack, as a receive decodes a message, and it is charged as one, by the bytes of the record. It writes exactly those words. Their number comes from the verified descriptor of the argument, and it is the number that the admission of the class compares with the entry frame (section 9).

## Messages

- **Sendable types.** A message type is built from scalars, enums, tuples, records, non-recursive datatypes, `bytes` and, inside one app, `pid` and `service`. Functions, refs, arrays, mailboxes, capabilities such as a writer (section 5) and other handles are not sendable, and neither is a type that holds one of them at any depth, whatever slot represents it. The check is static.
- **Small.** An encoded message is at most 256 bytes, and less if the manifest says so: `max_message_bytes` is the limit of every mailbox of the app. In the ring a message is one record. It has three words of framing, which hold its length, the sender's identity and its arrival time, and then the encoded bytes, padded to a whole word. A message of n bytes therefore occupies 12 + 4⌈n/4⌉ bytes. The limit does not count the framing. The sender's identity is a number from 1 to 65,535 that the firmware catalog gives the sending app or host endpoint. The engine vouches for that and for nothing more: a `pid` that a message carries is its sender's statement. The arrival time is the whole 64-bit clock value (section 14). Bulk data does not travel in messages (below).
- **Bounded when decoded.** For every message type the schema section of the image holds a **descriptor**: the canonical form of the type ("Routes between apps"), its codec table, and five figures under the app's limit L: the slots s of a value, the smallest encoding m, the largest encoding e of a type that has no `bytes` field, the most objects that decoding one message creates, and a bound w on the words those objects occupy. A value is built with one constructor of each datatype it passes through. For any such choice, whether or not a message within L can carry it, take o the words of its boxed objects, k its `bytes` fields and f its encoded size when those fields are empty. Its amount is o when k is 0 and o + 2k + ⌊(L − f + 3k)/4⌋ otherwise, with the division rounded toward minus infinity, and w is the largest amount over all choices, and at least 0. No value within L occupies more. A type is sendable only if a value has at most ten slots, which is what `send` can pass beside a `pid` in the 12 words of a call (section 9); if it fits one step, with at most eight objects and w at most 128 words, which is 512 bytes; if m is at most L, so that some value can be sent; and if its canonical form, in which every datatype is written out with its constructors, has at most 4,096 nodes and 32 levels. The compiler counts the nodes and the levels from the declarations before it builds a form or a table, and the verifier counts them as it reads, so neither builds or walks a form above the bound. A sendable datatype therefore has fewer than 4,096 constructors. A wider group of values is declared as a datatype and is then one slot and an object. The compiler computes the figures. The verifier derives each of them again from the codec table and refuses a descriptor that records another, so the engine relies on no number that an image chose.
- **Encoding.** The wire form of a value follows from its type alone, and one value has one encoding. The table below gives it.
- **One codec.** The engine encodes and decodes. No code of an app writes or reads the bytes of a mailbox. The codec table of a descriptor holds the parts of the wire form in wire order, which are integers with their widths, `bytes`, `pid`, `service` and datatypes with their constructors, and for each datatype the representation that the image gives it (section 6), with the shape of each boxed constructor or its singleton. The entries of each constructor end in an end mark, which states the slots that a flat datatype leaves unused after that constructor and where the walk continues. A datatype has an entry only if it has two or more constructors or one that is boxed, so every entry reads a tag or opens an object. The table holds no places. The engine's codec is one loop that reads the table forward only and fills the slots of a value in the order of the entries, which is the order of slots, moves into the payload of an object when a boxed constructor begins and returns when it ends. An object it creates is therefore written from its first word to its last. The verifier checks that the entries are those of the canonical form, compared as trees; that every stated representation adds up and every end mark is the one it derives; that the payload of each boxed constructor's shape is exactly the slots of its entries, reference for reference; and that each singleton is an object of the image. A decoded object is then complete, and every reference in it is null or valid (section 6), for any image the verifier admits and any bytes. The loop keeps a stack of the boxed constructors it is inside, at most eight, and tests it at every push. It visits at most one entry for each encoded byte and one for each object, with one end mark for each datatype entry, however deeply the type is nested. Every record in a mailbox was written by the engine from a descriptor whose canonical form is that of the mailbox's type, so a receiver never meets bytes that its decoder does not expect, whatever the sender's code does. An integer is sent as the low bytes of its slot and extended by its sign when it is received, so a receiver holds no integer outside its type. **Every instruction that encodes or decodes names one descriptor of its image, and that descriptor alone gives the step its operand span, its room and its table.** The step requires it to be the descriptor that the other side has, which inside one image is a comparison of two indices: that of the mailbox of the executing process for a receive and for an operation that registers, that of the destination's mailbox for a `send` to a `pid` or to a service of the app, that of the route for a `send` to a route, and that of the class's argument for a `spawn`. A step whose descriptor is another is an engine fault of the process that executes it: it ends that process, as any fault does, before it writes a word or takes a slot, and touches nothing else. Two images agree on a message type when their canonical forms are equal, and that is tested where a route is bound and nowhere else. The slots and the decoded words of a type are each image's own.
- **Send is atomic.** `send` is one step, and it decides before it writes. It finds the encoded size of the value with a walk that reads only constructor tags and the lengths of byte fields and that makes every check of the value: a reference it follows denotes an object of the sender or of the image, of a shape the table gives, and a view lies inside the bytes of its owner. A value that fails a check is an engine fault of the sender. The walk stops at the first sum above the limit of the sender's app. The step costs the **price** of its type: 2 + ⌈M/32⌉ fuel for the largest message M that the type has under the limit, which is the limit itself for a type with a `bytes` field, whatever the value and whatever the step then returns. The price is known from the descriptor, so the engine walks no value to learn what a `send` costs. `spawn` and every operation that registers are priced in the same way. It resolves the destination, checks the limit and the space, encodes the message directly into the receiver's ring, which after that walk cannot fail, and publishes it. Because a message is small this is a bounded step. There is no partly sent message, no reservation that another sender could be stuck behind, and nothing to cancel if the sender is stopped. The argument is `local`, so a view into a loaned frame or a region object can be sent directly: one copy, no heap allocation in the sender.
- **Send never waits.** A mailbox is a ring of fixed size owned by the receiver. `send` returns `Closed` when the destination has no live incarnation or its route is revoked, `TooLarge` when the encoded message exceeds the limit of the sender's app or of the receiver's, and `Full` when the ring lacks space for the record at this moment. The three are tested in that order, and a send that returns one of them has written nothing. `Full` is worth retrying. `TooLarge` is not.
- **Receive.** A receive is one resumable instruction, and each of its steps looks at the record at the head of the ring. The instruction names its descriptor and the first slot of its destination. The destination is the span of slots that the descriptor gives the type, with the origin and the count where the form returns them, and admission checks that span against the frame (section 9). The step tests that the descriptor is that of the process's own mailbox, and a receive with another is an engine fault. If the head is a message, or the marker of a pending registration (below), the step decodes the item, removes it and completes. It is charged by the bytes of the item, on the message row of the cost profile (section 11), and the cost is read from the length at the head before the step begins. `receive` and `receiveBy` decode into the receiver's heap and `receiveIn` into a region, and the message's slots go into the frame. If the head is a marker whose registration is not pending, the step removes it for 1 fuel and the instruction runs again. If the ring is empty the process waits, or `receiveBy` completes with `NONE` when its deadline has passed; that step costs 1 fuel as well. A process that waits therefore has an empty ring, and the first record appended makes it ready.
- **Room for the largest message.** A receive does not size its need from the item it takes. It needs room for w words, the bound of its mailbox's type, whatever is in the mailbox. For the heap the compiler reserves w before the receive instruction (section 6), so a collection, if the process needs one, runs before it waits and not after a message has arrived for it. For a region the step needs w words below the region's ceiling, and it is a `RegionLimit` fault otherwise. The step checks the room itself before it writes, and its decoder checks every object it creates against w, so no item, whatever its bytes and whenever it arrived, makes a receive write outside its room. For the heap a failed check is an engine fault, never an unchecked write. A message whose representation holds no reference (section 6) has w = 0, is received into slots and allocates nothing. That is a property of the representation: a datatype that is boxed because a payload is wider than three slots needs room even when every field is a scalar. A message that carries bytes always needs room, because the ring is reused.
- **Results are built by ordinary code.** The receive step produces the message, its origin and its count, all in slots. Whatever object the program's use of the result requires is built after the step by ordinary allocation, and the compiler adds its size to the reservation before the receive. The size follows from the type of the result as section 6 represents it, and from whether the program keeps the value or only matches on it. For a message of four slots the `SOME` of `receiveBy` is an object of five words: the compiler reserves w + 5 before the receive when the program keeps the option, and nothing more than w when it only matches on it. The option of a message of at most three slots is flat and needs nothing more.

| Type | Wire form |
|---|---|
| `u8`, `i8` | 1 byte |
| `u16`, `i16` | 2 bytes, little-endian |
| `u32`, `i32` | 4 bytes, little-endian |
| `u64`, `i64` | 8 bytes, little-endian |
| `unit` | Nothing |
| Tuple | The components in position order |
| Record | The fields in the label order of section 6 |
| Datatype with one constructor | The payload of the constructor |
| Datatype with 2 to 256 constructors | One byte holding the constructor's number, then its payload |
| Datatype with more constructors | The number in two bytes, little-endian, then the payload |
| `bytes` | One byte holding the length, 0 to 255, then the bytes |
| `pid` | 8 bytes: the process slot and its generation, each as a `u32` |
| `service` | 4 bytes: the number of the service in its app |

Signed integers are two's complement. `bool` is the datatype `false | true`, one byte. There is no padding, so the summary of section 19 is `flags`, `peak` and `t` in seven bytes. A record whose tag is not a constructor's number, whose length runs past its end or which has bytes left over is malformed, and no value is published from it: the offset of the destination does not move and the record stays in the ring. The engine writes no such record, so meeting one is a failure of the engine's own invariants and not a fault of a process; its handling is settled at gate G8b (section 20). Whatever that gate decides, the process whose receive met the record does not run again and is not collected, because its destination slots may hold references to objects that were never published.

**What a successful send means.** The message is in the receiver's mailbox, once. It does not mean the receiver has taken it or acted on it. Messages still in a mailbox when its process ends are discarded and counted. The runtime never retries a send or an external effect. A protocol that must survive a restart carries request identifiers and makes its operations idempotent.

## Arrival order

A process takes items in the order they arrived, whatever their source, and the ring itself holds that order. The ring is a queue of whole records, and only its head is ever decoded or removed. A message is appended to the ring when it is sent. A registration that becomes pending appends a **marker**, a record of four bytes that names its slot. The receive step takes the record at the head: a message is decoded, and a marker delivers the message of the registration it names. Neither messages nor events can starve the other, and a `Stop` message that is in the mailbox is reached in its turn.

Three rules keep this bounded.

- Ring space for one marker is set aside for every registration slot that the manifest configures, whether or not the slot is in use. With a ring of B bytes and R slots, messages occupy at most B − 4R bytes. A firing can therefore always record its place, also in a mailbox that peers filled before the registration was made.
- A slot has at most one marker in the ring. Later firings merge into the pending one and keep its place.
- A marker is removed only at the head, by a receive step of its owner. A marker whose registration has been canceled stays in the ring until then, and removing it is a step of its own. If its slot has been registered again and has fired by then, the new registration is delivered at that marker and adds no second one.

There are no sequence numbers, so nothing wraps. The one departure from arrival order is the last case, in which a registration made after a cancellation can be delivered at the place of the one it replaced, ahead of records that arrived before it fired. It happens at most once for each slot whose marker lies ahead of a given record. A record that had r records ahead of it when it arrived leaves the ring in the (r + 1)-th removing step of its owner, canceled markers included: an append puts nothing ahead of it, a marker that is used again was ahead already, and every such step removes one record. No arrival can delay it. This is a statement about records that are in the ring. It promises nothing to a sender that finds the ring full.

Draft 0.4 ordered items by a 32-bit sequence number. The second review showed that canceled firings could make the comparison wrong, and that a wrong order could make `receive` decode an item other than the one it had reserved space for.

## Events are messages

Timers and drivers deliver into the same mailbox. `Timer.after (mailbox, duration, m)` and `Timer.every (mailbox, period, m)` deliver `m` when they fire. A driver's `notify (device, mailbox, m)` delivers `m` when the device has something to take. An asynchronous import is started with the message to deliver on completion. `monitor (mailbox, pid, m)` delivers `m` when that incarnation ends. Each of these returns a token that identifies the registration: its slot in the low 8 bits and the slot's generation in the other 24.

Each of these is a **registration**. A process has the registration slots that its class configures, and registering takes the lowest-numbered free one. Its message is encoded when it is registered and kept in the slot, so delivery cannot fail for lack of mailbox space. Registering is one step that decides before it acts: it tests its descriptor, sizes the message, finds the free slot and makes the checks of its source, and only then takes a slot, a timer, a request or a block. Registering with no slot free, or with a message above the app's limit, is a `Quota` fault. A slot is in one of five states. They say whether it holds a registration, whether that registration has a firing that is not yet delivered, and whether a marker of the slot is in the ring. A pending registration always has its marker in the ring, and no state says otherwise. Every change of state happens on the engine thread.

| State of the slot | A firing of k ticks of its registration | Cancellation | Its marker reaches the head of the ring |
|---|---|---|---|
| Free | — | — | — |
| Free, marker in the ring | — | — | The marker is removed. Free. |
| Idle | Pending with count k. A marker is appended. | Free | — |
| Idle, marker in the ring | Pending with count k. The marker in the ring serves. | Free, marker in the ring | The marker is removed. Idle. |
| Pending | The count increases by k, saturating at 65,535, if the registration repeats. Ignored if it fires once. | Free, marker in the ring. The pending firing is discarded. | The message is delivered with the count, and the marker is removed. Idle if the registration repeats, free if it fires once. |

Registering makes a slot in either free state idle and leaves its marker, if it has one, where it is. A firing names a token, and a firing whose token is not that of the slot's registration changes nothing.

A firing after the delivery starts a new pending state with a new marker, so below saturation no firing is counted twice or lost. A firing carries a number of ticks, which is 1 for every source but a repeating timer that is served late. A timer with deadline d and period p that is served at clock value t fires once, with 1 + ⌊(t − d)/p⌋ ticks, and is next due at the first of its deadlines after t, so serving a timer costs the same however long the engine was away. A period is at least one tick of the clock. `missed` returns the count minus one, and 65,534 means that many or more. Two rules complete the protocol. A level-triggered source is checked when it is registered and again after each consuming operation, and it fires if work is waiting. An event that stands for a distinct resource, such as the completion of one request, has a registration of its own and is never merged with another.

A registration that fires once, that is `Timer.after`, the completion of a request or a monitor, is released when its message is delivered, and a second firing of it is ignored. A repeating one lasts until the process cancels it by its token. Any registration can be canceled, and a cancellation discards a pending firing. A registration thus ends in one of three ways, and one function performs them all: it is delivered, it is canceled, or it is cleared by the cleanup of a process that has ended. In each the slot's link to its source is removed. Delivery leaves the source as it is: a request whose completion message has been delivered keeps its result, and its block if it has one, until the program observes it through its handle (section 13). Cancellation and clearing stop the source: a timer leaves the timer structure, a device subscription is cleared, and a request is released by its identity, its slot and its generation, which cancels it if it is outstanding and discards its result if it has completed. No step of messaging returns a block to a pool or frees a transfer record: a request that is canceled while its transfer is active leaves an abandoned transfer, which keeps its record and its block until the engine retires it (section 13). Clearing also leaves the slot in its initial state, free, without a marker and at generation zero, and reports a pending firing to the cleanup that counts it. A monitor keeps the watched `pid` in its own slot. When a process ends, its cleanup finds the monitors of that incarnation by looking through the registration slots of its app, so a process keeps no list of its watchers and canceling a monitor is only canceling a registration. A slot can be registered again at once, and a firing addressed to the earlier registration is recognized by its generation and ignored. A timer that is served and finds its registration or its process gone leaves the timer structure in that service, so it is served once. When a process ends, its registrations are cleared and each pending one is counted as one discarded message ("Failure and supervision").

The generation of a slot advances when a registration in it ends, by cancellation or by the delivery of one that fires once. It wraps after 2²⁴ registrations in one slot, which is 4.7 hours at a thousand a second. That is safe because nothing in the engine holds a token after the registration it names has ended: the slot owns the link to its timer, device subscription, request or watched process, and ending the registration removes the link before the generation advances. The only copy of an old token is then one that the process itself kept. Using it 2²⁴ registrations later is that process's own error, and it can act on a later registration of the same process and on nothing else. Across incarnations no token is accepted, because a source names the process generation as well and that is checked first (section 13). A token is a number that means something to the incarnation that was given it and to no other. It is not a capability: a process may put one in a message like any `u32`, a restarted process is given the same numbers again, canceling by a number that equals a current token of the caller cancels that registration wherever the number came from, and canceling by one that names no current registration of the caller changes nothing.

`origin` and `missed` describe the message received most recently. A `receiveBy` that times out leaves them unchanged. A message from a peer has `missed` zero. Before the first message they are `Peer 0` and zero; sender identities start at 1, so 0 names nobody. `origin` tells where that message came from: a peer process and its host-assigned sender identity, or the token of the timer, device registration, request or monitor that produced it. Two requests registered with the same completion message are told apart this way. The status of a completed request is then read from its handle (section 13). A library that receives on its caller's mailbox changes what `origin` reports afterward. The receive step itself delivers the origin and the count together with the message, in slots, so a receive form that returns all three needs no state in the mailbox, and no object unless the program keeps its result under an `option`. How that form is spelled, and whether `origin` and `missed` remain beside it, is a question of the language surface that gate note G6 (`docs/gates/g6-messaging.md`) puts to the owner.

## Services and addresses

A `pid` names one incarnation of a process. Every send checks that the process slot is live and that its generation is the `pid`'s. From the transition in which the process ends, a send returns `Closed`, and the address never reaches a successor.

A `service` names an endpoint that outlives incarnations. `Service.send` resolves it to the current incarnation at each send. For a service of the app's own it returns `Closed` only while there is none. For a route's service it also returns `Closed` once the route is revoked. `Service.whereis` returns the current `pid` if there is one, for a service of the app's own. It is not available for a route: a route's service can only be sent to, so revoking the route ends the access. A process can monitor only processes of its own app. The build generates a `service` value for every class that has exactly one process started at admission and for every route. That is how the processes of an app find each other, and how they find each other again after a restart.

## Knowing that a peer has gone

A monitor on an incarnation that has already ended fires at once. `monitor` covers the case that a timeout cannot: a requester that has sent its request and is waiting for a reply learns that the server ended. It is the one piece of Erlang's failure signaling that 0.1 includes. Links and supervisors written in the language remain later work.

Because `send` never waits, two processes with full mailboxes that each insist on sending before receiving make no progress, however fairly they are scheduled. Nor does anything promise a sender that it will find room: a mailbox that other senders keep full returns `Full` to it every time, so a protocol that must get a control message through sets capacity aside for it. The Basis documents and supports the patterns that avoid this: keep receiving while a send is pending, give every request an identifier and a deadline (`receiveBy`), and use credits for streams so that a sender never has more outstanding than the receiver has room for.

## Routes between apps

A message between apps travels through a **route**. The sending app's manifest names the route and host policy binds it to a service of another app or to an endpoint of the host firmware (section 14). The sender sees a `service` value.

Binding checks a canonical, versioned schema, not just a hash of a shape. The **canonical form** of a message type is a byte string: the version of the wire encoding, the qualified type name, and the type as a tree in preorder, with every integer's width and sign, every record's labels in order, and every datatype's qualified name and its constructors in order with their names. It says nothing about an image's representation. Two schemas agree when their canonical forms are equal byte for byte, and binding succeeds only then. The encoded sizes are not compared, because they follow from the form. The slots and the decoded words of a type are each image's own (section 6) and need not agree: each side decodes by its own descriptor. For a type with no `bytes` field, binding also requires that its largest encoding fits the message limit of both sides. A type with a `bytes` field has no largest encoding of its own: a message of it that exceeds either limit is `TooLarge` when it is sent. Admission makes every mailbox large enough for the largest message that its type and limit allow (Manifest), so a message that is not `TooLarge` can always be delivered to an empty mailbox. The verifier checks that the codec table of a descriptor puts on the wire exactly what its canonical form prescribes, constructor by constructor, so an image cannot be bound by one form and send another. The build report lists every route with both schemas and both limits.

Each delivered message carries a host-assigned sender identity. A `pid` or `service` cannot be sent across a route, so the rights of an app are exactly its routes and imports.

## Bulk data

Release 0.1 has no way to pass a pool block from one process to another. A process that receives a frame borrows it, takes what it needs and sends a small message, as the walkthrough of section 19 does. Data that must reach another process whole is copied in messages of at most 256 bytes. A pipeline that needs the original frame at several stages belongs in one process or in native code.

Draft 0.4 let a message carry a sealed block. The second review showed what that needs before it is safe: a token that names one owner, a state that forbids sending or releasing a block while it is being read, a check of the receiver's quota before publication, and rules for a block that appears twice in a message or sits in a stored timer message. Block transfer returns after 0.1, with that protocol and a model of it.

## Manifest

```toml
[app]
id = "sensor"
abi = 1
weight = 2
fuel_per_10ms = 4096
max_message_bytes = 64
pool_blocks = { small = 2 }   # blocks its requests may hold, per pool class
pending_io = 2                # request slots, shared by the app's processes
required = true               # the engine does not start without this app
imports = ["sensor.rx", "clock.monotonic"]

[[process]]
name = "parser"
entry = "Parser.main"
start = 1                     # started when the app starts
memory = "fast"               # memory class, see section 14
heap_space_bytes = 4096       # one of two equal spaces
stack_bytes = 1536
scratch_bytes = 1024
mailbox_bytes = 512
registrations = 4             # timers, notifications, monitors
loans = 2                     # scoped calls that may be open at once
on_fault = "restart"          # or "restart-app", "stop"
on_exit = "stop"              # or "restart"
restart_limit = 5
restart_window_ms = 60000
heartbeat_ms = 1000           # health deadline, see section 14

[[process]]
name = "worker"
entry = "Worker.main"
start = 0
slots = 2                     # at most two alive, created by spawn
heap_space_bytes = 1024
stack_bytes = 512
scratch_bytes = 256
mailbox_bytes = 128
on_fault = "stop"             # required for a class that is spawned

[[route]]
name = "samples"              # bound by host policy to a service of another app
```

Sizes have no defaults. `memory` defaults to `normal`, `registrations` and `loans` to 0 and `on_exit` to `stop`. `slots` defaults to `start` for a started class and must be written, at least 1, for a spawned one. A class without `heartbeat_ms` has no health deadline. `on_fault` is always written, and the restart limit and window are written for any class that restarts. A class is either started at admission, with `start` processes and no further slots, or spawned, with `start = 0`. `mailbox_bytes` is a multiple of four, `registrations` is at most 256, `restart_limit` is from 1 to 16 and `restart_window_ms` is at least 1. Message types and their maximum encoded sizes are not in the manifest. They come from the schema section of the image.

Admission checks every class against its message type, with the figures that the verifier has derived. The smallest encoding of the type is at most the app's limit, so that something can be sent to the mailbox. The mailbox, less four bytes for each registration, holds the record of a message of as many bytes as the limit, or as the type's largest encoding when the type has no `bytes` field and that is less. For a spawned class both hold for the argument type as well, one heap space holds the bound w of the argument type, and the slot words of the argument fit the entry frame (section 9), so the start step of a spawned process always has its room.

A request is not a grant. Host policy decides what each app receives. An app whose requested import is not granted, or whose route is not bound, is not admitted, so neither is discovered at run time. For each authorized import and bound route the host issues an opaque, typed, generation-checked handle, and ownership and rights are validated on every host crossing. Every size above is an enforced ceiling. The manifests of a firmware build and the board description are facts for the Strata specification `spec/budget`, which checks the whole configuration (section 18).

## Failure and supervision

A process ends by returning from its entry function, by a fault, by the expiry of a scope it holds, or because its app has halted. Whatever ends it, it ends in one transition, the **detachment**: the process slot leaves the state live and becomes ending, its generation advances, the time it was alive is added to the slot's total, and what is to follow is decided and recorded. The transition is a constant amount of work in the unit that ends the process: its own step, the expiry tranche, or the tranche that ends the processes of a halted app (section 11). An observation detaches nothing. Every path that could reach or run an incarnation tests two things, that its slot is live and that its app is running. From the transition on, a send to its `pid` or to its service returns `Closed`, a post from a host endpoint included, the scheduler gives it no step, and a firing addressed to it names a generation that the slot does not have and is ignored. A completion for a transfer that it submitted publishes nothing to it, and the engine retires the transfer all the same (section 13). Nothing can change its mailbox, its registrations or its requests afterward, so they stay as the end left them. A fault also records the app and image IDs, the process, PC, reason, high-water marks and last operation.

What is left of the end has two parts with different payers. First the region and scope marks of the process are removed, from the innermost outward, which resolves every open scope by abandoning it (section 13). This is mandatory work of section 11: nothing else runs while it is pending, and it is bounded by the marks of one process, each of which an instruction of the process paid to make. Then comes the **cleanup**, in bounded steps. The monitors on the incarnation are found among the registration slots of the app and fired. The registrations of the process are cleared, each pending one is counted as one discarded message, and every registration slot is left in its initial state. Its requests are released: a submitted one is canceled and its transfer left to quarantine, and a result that was never observed is discarded. What then becomes of a transfer record and of a block is section 13's, and the cleanup returns no block that hardware may still write. The messages left in its mailbox are counted as discarded and the ring is emptied. Its heap and scratch are reset. The count is exact, because nothing changes a detached mailbox and each slot is ended once, by the function that reports what it discarded. A slot that is ending is a ready worker from its detachment and spends its app's turns on these steps, as a collecting process spends its turns on the collector, so the cleanup is charged to the app whose process ended. Each step visits at most eight slots at the cost of a collection step, and the planning report states the cleanup cost of every class. The slot takes its next state when the cleanup is done, and it is then as new. Until then it can be neither spawned into nor restarted. What ending a process can cost another app, or the engine's service accounts, is therefore the removal of marks and, when an app halts, one visit of each of its process slots (section 11), and how often an app can end processes is bounded by what it pays for them.

What happens next is the policy of the process class. `on_fault` is restart the process, restart the whole app, or stop. `on_exit` is stop or restart. A process slot is in one of four states.

| State | The health interface reports | Meaning |
|---|---|---|
| Empty | Stopped, in a started class; nothing, in a spawned class | The slot holds no process. Its ring is empty, every registration slot is in its initial state, and it has no request or mark. `spawn` makes an empty slot of a spawned class live, and the start of the app one of a started class. |
| Live | Running or waiting | The slot holds a process |
| Ending | Restarting, when a restart follows; otherwise as empty | Its process has ended, and its cleanup is not done |
| Backoff | Restarting | As empty, and its process starts again at a set time |

| A live process | Policy | Decided at the detachment |
|---|---|---|
| Returns | `on_exit = "stop"` | Nothing follows: the slot becomes empty |
| Returns | `on_exit = "restart"` | A restart at a time, if the restart rule allows: the slot goes into backoff |
| Faults | `on_fault = "stop"` | Nothing follows: the slot becomes empty |
| Faults | `on_fault = "restart"` | A restart at a time, if the restart rule allows: the slot goes into backoff |
| Faults | `on_fault = "restart-app"` | The app halts until a time, if the restart rule allows |
| Ends while its app is not running | Any | Nothing follows, and the end counts as no restart |

The decision takes the first of these that applies: an app that is not running decides nothing; a policy of stop decides nothing; a detachment that retired the slot is an escalation, because the process cannot be started again; a used allowance is an escalation; and otherwise the policy is followed.

A slot whose cleanup is done becomes empty, or goes into backoff if a restart was decided and its app is running, and a slot in backoff becomes live at its time. A restarted process begins at its entry function with a `unit` argument, an empty mailbox and no inherited handle, and it reacquires its devices through its imports. The generation of a slot advances at every detachment, and a slot whose generation has reached its last value is retired: it is never made live again until the app is admitted again (section 13). Retirement is read from the generation and is not a state, so no transition loses it. A retired slot never enters backoff, and one of a spawned class leaves the list of empty slots. A class whose processes are created by `spawn` cannot be restarted, because the runtime does not keep the argument: both `on_fault` and `on_exit` must be `stop` for it, its slots are never in backoff, and they become live by `spawn` only.

An app is running, halted or starting. It halts when a process faults under `restart-app` and the restart rule allows it, with the time at which it starts again; and when an escalation or the host stops it, with no time, which is stopped. **A halt is one change**, of the state of the app and of its generation, and it does nothing for any slot (section 11). From that change no path reaches or runs a process of the app, because each tests the state of the app, and the processes are ended by mandatory tranches, each of which visits at most eight process slots in slot order, detaches the live ones and makes those in backoff empty. A halted app keeps its turns for the cleanup of its slots. It starts when its time is reached, every one of its slots is empty and it can start, which it cannot with a retired slot in a started class or with its own generation at its last value. **A start is one change as well**: the app is starting. Each slot of its started classes then becomes live by a unit of its own, of 1 fuel, in the app's turns, and those of its spawned classes stay empty. No process of a starting app runs an instruction or can be reached, and the app is running when the last started slot is live, so the first process that runs finds every service of its app. A stopped app stays stopped until the host starts it, and an escalation or a stop by the host replaces a time that a restart had set. While an app is not running, the end of one of its processes consults no policy and counts as no restart. An app that cannot start when its time is reached is stopped and reported.

**The restart rule.** Each process of a class that can restart has an allowance: n restarts, its `restart_limit`, from 1 to 16, in any stretch W, its `restart_window_ms`, of the time it has been alive. An incarnation is alive from the first instruction it runs to the unit that detaches it, on the engine's clock at its last observation. Every wait in between counts, for a message, for fuel or for the host, and nothing before the first instruction does. The slot keeps T, the sum of these times over its incarnations, which grows at every detachment, and a history, the values of T at its last n restarts that a policy asked for. Both are kept in an engine table outside the app's generation, so restarting the app does not clear them. A restart is counted whatever caused it: a return, a fault, or a fault that restarts the app. When an incarnation ends and its policy asks for a restart, the engine counts the values h in the history for which T − h is less than W. If there are n, the process has used its allowance: the app is stopped, and the health interface reports the escalation. Otherwise, with c the count, T replaces the oldest value in the history, and the process, or the app, starts after a wait of W / 2^(n − c + 1), rounded down. The window slides, because the history holds times and not a count, and the decision reads at most 16 values. Any n + 1 restarts of one process in a row span at least W of its time alive, so a stretch P of the clock holds at most n × (⌊P/W⌋ + 1) of them. The halts that the rule allows an app in a period (section 11) are that number summed over its processes whose policy is `restart-app`, and one more for an escalation.

Each wait is about twice the one before, and the last one allowed is a quarter of the window. With a limit of 5 in 60 seconds the waits are 0.94, 1.9, 3.75, 7.5 and 15 seconds. The time between an end and the first instruction of the next incarnation, which is the cleanup, the backoff, the wait of an app, the first turn and the clearing of the stack, is not time alive, so no wait and no starved app can keep a process that fails at once under its limit: a process that fails in its first instruction every time is restarted exactly n times. Activating a reserved slot allocates nothing and cannot fail; a process that faults in its first step is simply the next end.

An app's generation advances when the app halts, so every identity that other apps and drivers hold for it becomes stale at once. A route into the app is a binding of host policy and not an identity of an incarnation. It survives the restart, returns `Closed` while the service has no process, and reaches the new one afterward. Monitors do not survive, because both ends of a monitor are processes of the app. In 0.1 the supervisor is the runtime, configured by the manifest.

The app lifecycle is admit → instantiate → run → quiesce → revoke → drain → release. Image update with rollback and versioned state transfer is later work.

## Differences from Erlang

| Erlang | SMLMicro 0.1 |
|---|---|
| Dynamically typed messages | Each mailbox has one static message type |
| Unbounded mailboxes | Fixed-size mailboxes; `send` can return `Full` |
| Heaps grow on demand | Fixed heap per process; `HeapLimit` is a fault |
| Selective receive | Arrival-order receive; `origin` identifies the source |
| References for request and reply | Request identifiers by convention; `origin` for completions |
| Cheap, unbounded spawn | Spawn from declared classes with a fixed number of slots |
| Registered names | Generated `service` values |
| Supervisors are processes; links and monitors | Restart policy in the manifest; monitors |
| Large binaries shared by reference | Nothing is shared. Borrow and summarize in 0.1; transfer of single-owner blocks later. |
| Distribution and hot code loading | Neither |

