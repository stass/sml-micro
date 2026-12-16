# 12 Applications and processes

## Idea and approach

An app is one image plus the processes started from it: the unit of admission, policy, fuel and restart limits. A process is the unit of concurrency, memory and failure. It has a private memory block and one mailbox with one static message type, and it shares nothing: there is no mutable global state (section 4), and a reference in one process cannot denote the memory of another (section 6). Because nobody else can observe its memory, the engine can stop a process at any instruction boundary, collect it alone, and end and restart it alone.

Four constructions carry the section.

1. **One codec, one queue.** The engine, never app code, encodes a message straight into a fixed ring that the receiver owns and decodes it out in the receive step, by a per-type descriptor that the verifier has checked. Timers, device notifications, request completions and monitors are registrations whose firings put a marker into the same ring. One physical queue holds every item in arrival order, and a receive knows in advance the most room any item can need.
2. **Everything reserved at admission.** Process slots, rings, registration slots and request slots are reserved when the app is loaded. `spawn`, restart and registering allocate nothing and decide before they change anything, so a refusal has nothing to undo.
3. **One way to end.** Whatever ends a process ends it in one constant transition, after which nothing reaches it. The bounded cleanup that follows is paid by the app whose process ended.
4. **Supervision in the manifest.** The runtime is the supervisor: each process class declares what follows a fault or a return, and a restart rule over the time a process has been alive bounds how often.

The obvious alternatives fail on a microcontroller. Shared memory with locks lets a preempted process leave state that others see half changed. Erlang's unbounded mailboxes and growing heaps do not fit fixed memory; a bounded ring with a static type turns overflow into a value (`Full`) and lets admission size every buffer. Separate event queues ordered by sequence number misorder items when firings are canceled, and a receive can then decode an item other than the one it reserved room for; a physical queue keeps the order without numbers, so nothing wraps. Passing buffers by reference needs an ownership protocol ("Bulk data"), so 0.1 copies small messages.

### Differences from Erlang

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

## Contracts

### Processes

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

The entry function of a process has type `'a * 'm mailbox -> unit`, and the process ends when it returns. A mailbox cannot be sent or stored in a message and occupies no slot: every mailbox operation acts on the mailbox of the process that executes it, so no instruction names a mailbox and no process can receive from another's. The receive functions are the only operations in the language that wait. `receiveBy` returns an item if one is there when the process runs, even past its deadline, and `NONE` only when the process runs at or after the deadline with nothing to take; a loop that handles other messages while it waits for a reply compares the clock with its deadline itself. The deadline is a wake source (section 14), served after the timers of its own process due at the same clock value (section 11), so a timer message due with the deadline is received and the timeout is not taken. `serve` is the standard loop of section 5: one message and one region per iteration, ending when the handler returns `NONE`.

A **process class** is declared in the manifest with its entry function, memory sizes and number of slots, and its processes are reserved when the app is loaded. A started class's processes start with a `unit` argument when the app starts (section 14). A spawned class's are created by `spawn`, whose argument must be of a sendable type.

**Spawn** is one step that decides before it changes anything. It sizes and checks its argument with the walk of `send` ("Messages"). It returns `ArgTooLarge` if a message of that size could not be sent to a process of the class or its record does not fit the class's mailbox, and then `NoSlot` if the class has no empty slot. A slot is empty again only when the cleanup of its last process is done ("Failure and supervision"), so `NoSlot` lasts until the app has paid for a cleanup. Otherwise `spawn` writes the argument into the slot's empty mailbox as its first record, as `send` writes a message, and only then makes the slot live, so nothing reaches a half-written argument; messages sent before the new process runs wait behind it. The `pid` carries the slot's generation.

**The start of a process.** A slot becomes live by `spawn`, by the start of its app or by a restart. Before its first instruction the process clears its frame stack in its own turns, paid from its app's fuel (section 11), so no instruction runs on a stack that is not zero (section 9). A spawned process then takes its **start step**: it decodes the argument record, as a receive decodes a message, into its heap and into the argument's slot words, words 0 upward of the stack. It writes exactly those words, whose number the verified descriptor gives and admission compares with the entry frame (section 9).

### Messages

- **Sendable types.** A message type is built from scalars, enums, tuples, records, non-recursive datatypes, `bytes` and, inside one app, `pid` and `service`. Functions, refs, arrays, mailboxes, capabilities such as a writer (section 5) and other handles are not sendable, and neither is a type that holds one of them at any depth, whatever slot represents it. The check is static.
- **Small.** An encoded message is at most 256 bytes, or the app's `max_message_bytes`, the limit of every mailbox of the app. In the ring it is one record: three words of framing, holding its length, the sender's identity and its arrival time, then the encoded bytes padded to a whole word, 12 + 4⌈n/4⌉ bytes for n encoded bytes. The limit does not count the framing. The sender's identity, 1 to 65,535, is what the firmware catalog gives the sending app or host endpoint, and it is all the engine vouches for: a `pid` inside a message is its sender's statement. The arrival time is the whole 64-bit clock value (section 14).
- **Bounded when decoded.** The image's schema section holds a **descriptor** for each message type: its canonical form ("Routes between apps"), its codec table, and five figures under the app's limit: the slots of a value, the smallest encoding, the largest encoding of a type without `bytes`, the most objects one decode creates, and a bound w on the words they occupy. A type is sendable only if a value has at most ten slots (what `send` passes beside a `pid` in the 12 words of a call, section 9); one decode creates at most eight objects and at most 128 words (512 bytes); some value fits the limit; and its canonical form has at most 4,096 nodes and 32 levels, counted before anything builds or walks it. A wider group of values is declared as a datatype, which is one slot and an object. The compiler computes the figures; the verifier derives each again from the codec table and refuses a descriptor that records another, so the engine relies on no number that an image chose.
- **One codec.** The engine encodes and decodes; no app code touches the bytes of a mailbox. The verifier checks that the codec table puts on the wire exactly what the canonical form prescribes and builds objects of the shapes that section 6 gives the image's representation. For any admitted image and any bytes, a decoded object is therefore written whole, from its first word to its last, and every reference in it is null or valid (section 6). Every record in a mailbox was written by the engine from a descriptor of the mailbox's type, so a receiver never meets bytes its decoder does not expect, whatever the sender's code does. An integer travels as the low bytes of its slot and is sign-extended on receipt, so a receiver holds no integer outside its type.
- **One descriptor for each step.** Every instruction that encodes or decodes names one descriptor of its image, which alone gives the step its operand span, its room and its table. It must be the other side's descriptor: that of the executing process's mailbox for a receive or a registration, of the destination's mailbox for a `send` within the app, of the route for a `send` to a route, and of the class's argument for a `spawn`. Any other is an engine fault of the executing process, before the step writes a word or takes a slot. Two images agree on a type when their canonical forms are equal, tested where a route is bound and nowhere else; slots and decoded words are each image's own.
- **Send is atomic.** `send` is one step that decides before it writes. It sizes the value with a walk that reads only constructor tags and byte lengths and makes every check of the value: a reference it follows denotes an object of the sender or of the image, of a shape the table gives, and a view lies inside the bytes of its owner. A value that fails a check is an engine fault of the sender. The step then resolves the destination, checks the limits and the space, encodes directly into the receiver's ring, which cannot fail after the walk, and publishes. There is no partly sent message, no reservation another sender could be stuck behind, and nothing to cancel if the sender is stopped. The argument is `local`, so a view into a loaned frame or a region object is sent directly.
- **Send never waits.** `send` returns `Closed` when the destination has no live incarnation or its route is revoked, `TooLarge` when the encoded message exceeds the limit of the sender's app or of the receiver's, and `Full` when the receiver's ring lacks space for the record at this moment, tested in that order; a send that returns one of them has written nothing. `Full` is worth retrying. `TooLarge` is not.
- **Receive.** A receive is one resumable instruction whose steps each look at the head of the ring. Its destination is the span of slots that its descriptor gives, with the origin and the count where the form returns them, checked against the frame at admission (section 9). A message, or the marker of a pending registration ("Arrival order"), is decoded and removed, and the instruction completes: `receive` and `receiveBy` decode into the heap, `receiveIn` into a region, and the message's slots go into the frame. A marker whose registration is not pending is removed and the instruction runs again. On an empty ring the process waits, or `receiveBy` past its deadline completes with `NONE`. A waiting process therefore has an empty ring, and the first record appended makes it ready.
- **Room for the largest message.** A receive needs room for w words, the bound of its mailbox's type, whatever item it takes. For the heap the compiler reserves w before the receive (section 6), so a collection runs before the process waits, never after a message has arrived. For a region the step needs w words below the region's ceiling, and it is a `RegionLimit` fault otherwise. The step checks the room before it writes and checks every object it creates against w, so no item makes a receive write outside its room; for the heap a failed check is an engine fault, never an unchecked write. A message whose representation holds no reference (section 6) has w = 0, is received into slots and allocates nothing. That is a property of the representation: a datatype boxed because a payload is wider than three slots needs room even when every field is a scalar, and a message that carries bytes always needs room, because the ring is reused.
- **Results are built by ordinary code.** The receive step delivers the message, its origin and its count in slots. Any object the program's use of the result needs, such as the `SOME` of a `receiveBy` whose option the program keeps, is built after the step by ordinary allocation, which the compiler adds to the reservation before the receive.

The wire form of a value follows from its type alone, and one value has one encoding:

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

Signed integers are two's complement. `bool` is the datatype `false | true`, one byte. There is no padding, so the summary of section 19 is `flags`, `peak` and `t` in seven bytes. A record with an unknown tag, a length that runs past its end or bytes left over is malformed; no value is published from it, and it stays in the ring. The engine writes no such record, so meeting one is a failure of the engine's own invariants, handled as gate G8b decides; whatever it decides, the process whose receive met the record does not run again and is not collected, because its destination slots may hold references to objects never published.

**What a successful send means.** The message is in the receiver's mailbox, once. It does not mean the receiver has taken it or acted on it. Messages still in a mailbox when its process ends are discarded and counted. The runtime never retries a send or an external effect. A protocol that must survive a restart carries request identifiers and makes its operations idempotent.

### Arrival order

A process takes items in the order they arrived, whatever their source, and the ring itself holds that order: it is a queue of whole records, and only its head is ever decoded or removed. A message is appended when it is sent. A registration that becomes pending appends a **marker**, a four-byte record that names its slot, and the receive that takes the marker delivers that registration's message. Neither messages nor events can starve the other, and a `Stop` message in the mailbox is reached in its turn. Three rules keep this bounded:

- Ring space for one marker is set aside for every registration slot the manifest configures, in use or not. With a ring of B bytes and R slots, messages occupy at most B − 4R bytes, so a firing can always record its place, even in a mailbox that peers filled before the registration was made.
- A slot has at most one marker in the ring. Later firings merge into the pending one and keep its place.
- A marker is removed only at the head, by a receive step of its owner. A marker whose registration was canceled stays until then; if the slot has been registered again and has fired by then, the new registration is delivered at that marker and adds no second one.

The one departure from arrival order is that last case: a registration made after a cancellation can be delivered at the place of the one it replaced, ahead of records that arrived before it fired, at most once for each slot whose marker lies ahead of a given record. A record that had r records ahead of it on arrival leaves the ring in the (r + 1)-th removing step of its owner, canceled markers included, so no arrival can delay it. This promises nothing to a sender that finds the ring full.

### Events are messages

Timers and drivers deliver into the same mailbox. `Timer.after (mailbox, duration, m)` and `Timer.every (mailbox, period, m)` deliver `m` when they fire, a driver's `notify (device, mailbox, m)` when the device has something to take, an asynchronous import on completion, and `monitor (mailbox, pid, m)` when that incarnation ends. Each is a **registration** and returns a **token**: its slot in the low 8 bits and the slot's generation in the other 24.

Registering takes the lowest-numbered free registration slot of the process and is one step that decides before it acts: it checks its descriptor, sizes the message, finds the slot and checks its source, and only then takes a slot, a timer, a request or a block. The message is encoded once, into the slot, so delivery cannot fail for lack of mailbox space. Registering with no free slot, or with a message above the app's limit, is a `Quota` fault.

A slot is in one of five states. A pending registration always has its marker in the ring, and every change of state happens on the engine thread.

| State of the slot | A firing of k ticks of its registration | Cancellation | Its marker reaches the head of the ring |
|---|---|---|---|
| Free | — | — | — |
| Free, marker in the ring | — | — | The marker is removed. Free. |
| Idle | Pending with count k. A marker is appended. | Free | — |
| Idle, marker in the ring | Pending with count k. The marker in the ring serves. | Free, marker in the ring | The marker is removed. Idle. |
| Pending | The count increases by k, saturating at 65,535, if the registration repeats. Ignored if it fires once. | Free, marker in the ring. The pending firing is discarded. | The message is delivered with the count, and the marker is removed. Idle if the registration repeats, free if it fires once. |

Registering makes a slot in either free state idle and leaves its marker where it is. A firing whose token is not that of the slot's registration changes nothing. Below saturation no firing is counted twice or lost.

A firing carries 1 tick, except a repeating timer served late: one with deadline d and period p served at clock value t fires once with 1 + ⌊(t − d)/p⌋ ticks and is next due at its first deadline after t, so serving a timer costs the same however late it is. A period is at least one clock tick. `missed` returns the count minus one; 65,534 means that many or more. A level-triggered source is checked when registered and after each consuming operation, and fires if work is waiting. An event that stands for a distinct resource, such as the completion of one request, has a registration of its own and is never merged with another.

**How a registration ends.** One that fires once (`Timer.after`, a request completion, a monitor) is released when its message is delivered; a repeating one lasts until the process cancels it by its token. A registration ends in one of three ways, delivered, canceled, or cleared by the cleanup of an ended process, and one function performs all three, removing the slot's link to its source. Delivery leaves the source as it is: a completed request keeps its result until the program observes it through its handle (section 13). Cancellation and clearing stop the source and discard a pending firing; a request is released by its identity (section 13). No step of messaging returns a block to a pool or frees a transfer record. Clearing leaves the slot free, without a marker and at generation zero, and reports a pending firing as one discarded message. A monitor keeps the watched `pid` in its own slot, and the cleanup of an ended process finds the monitors on it among the registration slots of its app, so a process keeps no list of watchers. A slot can be registered again at once.

**Tokens.** A slot's generation advances when a registration in it is canceled or delivered for the last time, and it wraps. That is safe because nothing in the engine holds a token after its registration has ended: the slot owns the link to its source, and ending the registration removes the link before the generation advances. An old token survives only where the process kept it, and using it after a wrap can act only on a later registration of the same process. Across incarnations no token is accepted, because a source names the process generation as well (section 13). A token is not a capability: a process may send one like any `u32`, a restarted process gets the same numbers again, and canceling by a number that names no current registration of the caller changes nothing.

**Origin.** `origin` and `missed` describe the message received last; a `receiveBy` that times out leaves them unchanged, and before the first message they are `Peer 0` and zero (sender identities start at 1). A peer message has `missed` zero. `origin` gives the peer's sender identity, or the token of the timer, device registration, request or monitor that produced the message, so two requests with the same completion message are told apart; a completed request's status is read from its handle (section 13). A library that receives on its caller's mailbox changes what `origin` reports. Because the receive step delivers origin and count in slots, a receive form returning all three needs no state in the mailbox; its spelling, and whether `origin` and `missed` remain beside it, is an owner question of G6 ("Gates").

### Services and addresses

A `pid` names one incarnation. Every send checks that the process slot is live with the `pid`'s generation, so from the transition in which a process ends a send to it returns `Closed`, and the address never reaches a successor.

A `service` names an endpoint that outlives incarnations and is resolved at each send. For a service of the app's own, `Service.send` returns `Closed` only while there is no current incarnation, and `Service.whereis` returns the current `pid` if there is one. A route's service can only be sent to, so revoking the route ends the access, after which it returns `Closed`. A process can monitor only processes of its own app. The build generates a `service` value for every class that has exactly one process started at admission and for every route; that is how the processes of an app find each other, also after a restart.

### Knowing that a peer has gone

A monitor on an incarnation that has already ended fires at once. `monitor` covers what a timeout cannot: a requester waiting for a reply learns that the server ended. It is the one piece of Erlang's failure signaling in 0.1; links and supervisors written in the language are later work.

Because `send` never waits, two processes with full mailboxes that each insist on sending before receiving make no progress, however fair the scheduler. Nothing promises a sender room either: a mailbox that others keep full returns `Full` to it every time, so a protocol that must get a control message through sets capacity aside for it. The Basis documents and supports the patterns that avoid this: keep receiving while a send is pending, give every request an identifier and a deadline (`receiveBy`), and use credits for streams so that a sender never has more outstanding than the receiver has room for.

### Routes between apps

A message between apps travels through a **route**: the sending app's manifest names it, host policy binds it to a service of another app or to a host firmware endpoint (section 14), and the sender sees a `service` value.

Binding compares canonical schemas, not a hash of a shape. The **canonical form** of a message type is a byte string that says nothing about any image's representation: the wire encoding's version, the qualified type name, and the type as a tree in preorder with every integer's width and sign, every record's labels in order, and every datatype's qualified name and constructors in order with their names. Binding succeeds only when the two forms are equal byte for byte. Encoded sizes follow from the form and are not compared; slots and decoded words need not agree, because each side decodes by its own descriptor. A type with no `bytes` field must also have its largest encoding within both sides' limits; a message of a type with `bytes` that exceeds either limit is `TooLarge` when sent. Admission makes every mailbox large enough for the largest message its type and limit allow ("Manifest"), so a message that is not `TooLarge` can always be delivered to an empty mailbox. Because the verifier checks each codec table against its canonical form, an image cannot be bound by one form and send another. The build report lists every route with both schemas and both limits.

Each delivered message carries a host-assigned sender identity. A `pid` or `service` cannot be sent across a route, so the rights of an app are exactly its routes and imports.

### Bulk data

Release 0.1 cannot pass a pool block from one process to another. A process that receives a frame borrows it, takes what it needs and sends a small message, as the walkthrough of section 19 does. Data that must reach another process whole is copied in messages of at most 256 bytes, and a pipeline that needs the original frame at several stages belongs in one process or in native code. Block transfer is later work: it needs a token that names one owner, a state that forbids sending or releasing a block while it is read, a check of the receiver's quota before publication, rules for a block that appears twice in a message or sits in a stored timer message, and a model of that protocol.

### Manifest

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

### Failure and supervision

A process ends by returning from its entry function, by a fault, by the expiry of a scope it holds, or because its app has halted. Whatever ends it, it ends in one transition, the **detachment**: the process slot leaves the state live and becomes ending, its generation advances, the time it was alive is added to the slot's total, and what is to follow is decided and recorded. The detachment is a constant amount of work in the unit that ends the process: its own step, the expiry tranche, or the tranche that ends the processes of a halted app (section 11). An observation detaches nothing. Every path that could reach or run an incarnation tests that its slot is live and that its app is running, so from the detachment on a send to its `pid` or service returns `Closed`, a host post included; the scheduler gives it no step; a firing addressed to it is ignored for its stale generation; and a completion for a transfer it submitted publishes nothing to it, while the engine retires the transfer all the same (section 13). Nothing can change its mailbox, registrations or requests afterward. A fault also records the app and image IDs, the process, PC, reason, high-water marks and last operation.

The rest of the end has two parts with different payers. First the region and scope marks of the process are removed, innermost first, abandoning every open scope (section 13). That is mandatory work of section 11, bounded by the marks of one process, each of which an instruction of the process paid to make. Then the **cleanup** runs in bounded steps in the app's own turns (section 11): it fires the monitors on the incarnation; clears its registrations, counting each pending one as a discarded message; releases its requests, canceling a submitted one and leaving its transfer to quarantine and discarding a result never observed, and returns no block that hardware may still write (section 13); counts the messages left in the mailbox as discarded and empties the ring; and resets the heap and scratch. The count is exact, because nothing changes a detached mailbox and each registration slot is ended once, by the function that reports what it discarded. The planning report states the cleanup cost of every class. Until the cleanup is done the slot can be neither spawned into nor restarted; then it is as new. What ending a process can cost another app, or the engine's service accounts, is therefore the removal of marks and, when an app halts, one visit of each of its process slots (section 11), and how often an app can end processes is bounded by what it pays for them.

What follows is the policy of the process class. `on_fault` is restart the process, restart the whole app, or stop; `on_exit` is stop or restart. A process slot is in one of four states.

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

The decision takes the first that applies: an app that is not running decides nothing; a policy of stop decides nothing; a detachment that retired the slot is an escalation, because the process cannot start again; a used allowance is an escalation; otherwise the policy is followed.

A slot whose cleanup is done becomes empty, or enters backoff if a restart was decided and its app is running, and becomes live at its time. A restarted process begins at its entry function with a `unit` argument, an empty mailbox and no inherited handle, and reacquires its devices through its imports. Activating a reserved slot allocates nothing and cannot fail; a process that faults in its first step is simply the next end. A slot whose generation has reached its last value is retired until the app is admitted again (section 13). Retirement is read from the generation, not kept as a state, so no transition loses it; a retired slot never enters backoff and is never again an empty slot of its class. A spawned class cannot restart, because the runtime does not keep the argument: its `on_fault` and `on_exit` are both `stop`.

**Halt and start of an app.** An app is running, halted or starting. It halts when a process faults under `restart-app` and the restart rule allows it, with a time to start again, or when an escalation or the host stops it, with no time. **A halt is one change**, of the app's state and generation, and does nothing for any slot: from that change every path into a process of the app finds it not running, and its processes are ended by mandatory tranches (section 11). A halted app keeps its turns for the cleanup of its slots. It starts when its time is reached and every slot is empty, unless a started class has a retired slot or the app's own generation is at its last value, in which case it is stopped and reported. **A start is one change as well**: the app is starting, each slot of its started classes becomes live by a unit of its own, of 1 fuel, in the app's turns, and no process of the app runs or can be reached until the last started slot is live, so the first process that runs finds every service of its app. A stopped app stays stopped until the host starts it, and an escalation or a stop by the host replaces a time a restart had set.

The app's generation advances at a halt, so every identity other apps and drivers hold for it becomes stale at once. A route into the app is a binding of host policy, not an identity: it survives the restart, returns `Closed` while the service has no process, and reaches the new one afterward. Monitors do not survive, because both ends are processes of the app. In 0.1 the supervisor is the runtime, configured by the manifest; image update with rollback and versioned state transfer is later work.

**The restart rule.** Each process of a class that can restart has an allowance of n restarts, its `restart_limit`, in any stretch W, its `restart_window_ms`, of its time alive. An incarnation is alive from its first instruction to the unit that detaches it, on the engine's clock at its last observation; every wait in between counts, for a message, for fuel or for the host, and nothing before the first instruction does. The slot keeps T, its total time alive over incarnations, and the values of T at its last n restarts, in an engine table outside the app's generation, so restarting the app does not clear them. Every restart counts, whatever caused it. When an incarnation ends and its policy asks for a restart, if n of the remembered values lie within W of T, the allowance is used: the app is stopped and the health interface reports the escalation. Otherwise T replaces the oldest value and the process, or the app, starts after a wait that doubles with each restart already in the window, W / 2^(n − c + 1) for c of them, so the last wait allowed is a quarter of the window. Any n + 1 restarts in a row span at least W of time alive, so a stretch P of the clock holds at most n × (⌊P/W⌋ + 1) of them; the halts an app can have in a period (section 11) are that number summed over its `restart-app` processes, plus one for an escalation. Because the time between an end and the next first instruction is not time alive, no wait and no starved app keeps a process that fails at once under its limit: one that fails in its first instruction every time is restarted exactly n times.

### Cost of common operations

The fuel figures are section 11's cost profile; this table states the work each operation does. A message is copied twice: the send encodes it into the receiver's ring, and the receive decodes it out.

| Operation | Work | Fuel |
|---|---|---|
| `send` | One walk of the value, reading only tags and byte lengths; one encoding into the receiver's ring. No allocation in the sender. | The price of the type, set by its largest message under the limit, whatever the value and whatever `send` returns, so no value is walked to learn the cost |
| Receive of an item | One decoding of the head record into slots and heap or region, visiting at most one codec entry per encoded byte and per object. Its room is reserved before the receive like any fixed amount. | By the bytes of the item, read from the head before the step. Removing a dead marker, waiting or timing out costs 1. |
| `spawn` | One walk and one encoding into the new slot's ring; finding an empty slot and making it live are constant work. Nothing is allocated. | The price of the argument type. The stack clearing and the start step follow in the new process's own turns. |
| Registering | The message is sized and encoded once, into the registration slot. | The price of the message type |
| A firing | One marker appended, or a merge into the pending one; nothing encoded. A late repeating timer fires once. | — |
| Binding a route | One comparison of two canonical forms, at binding only; none at a send | — |
| The end of a process | A constant detachment; each mark removed once; a cleanup in bounded steps over the process's registration slots, requests and ring | Marks: mandatory work. Cleanup: the ending app's turns. |
| A halt | One change; the ends of the app's processes in mandatory tranches | Section 11 |
| A restart decision | Reads at most `restart_limit`, at most 16, remembered times | — |

### Specifications

These specifications take their facts from this section (section 18):

- `spec/mailbox`: arrival order, the registration slot states and the end of a process ("Messages", "Arrival order", "Events are messages", the first paragraph of "Failure and supervision").
- `spec/budget`: the manifests, ring sizing and the admission checks of a firmware build ("Messages", "Routes between apps", "Manifest", "Failure and supervision").
- `spec/ownership`: requests, transfers and blocks across the end and restart of a process ("Failure and supervision", with section 13).
- `spec/layout`: which message types are received into slots without allocation ("Messages").

## Gates

- **G6 Messaging**, before M8: the questions section 20 lists, from the wire encoding to the restart rule and the halt and start of an app, with `spec/mailbox` rewritten for the marker ring. Open. The third external review of the note asked for another draft; its findings stay tracker items until M8 needs them (`tools/track g6_messaging`). Owner questions: how a receive that returns its origin is spelled, beside or instead of `origin` and `missed`; and how the objects of one message are limited, by their number (eight, as above) or by how deep boxed constructors nest. Note: [g6-messaging.md](../gates/g6-messaging.md).
- **G2 Engine, ports and scheduling**, before M2: who pays for clearing a stack, removing marks and a cleanup; a halt as one change with mandatory tranches; the clock behind arrival times. Open. Note: [g2-engine-ports-scheduling.md](../gates/g2-engine-ports-scheduling.md).
- **G3 Memory ABI, calls**, before M4: the entry frame against the argument's slot words, and the whole stack cleared at every start. Accepted. Note: [g3-memory-abi-calls.md](../gates/g3-memory-abi-calls.md).
- **G5 Locality**, before closure conversion in M5: `send` with a `local` message parameter, no capability in a sendable type, `receiveIn` into a region. Open. Note: [g5-locality.md](../gates/g5-locality.md).
- **G9 Binary data and writers**, before M7: the range test that the walk of `send` and `spawn` makes of a view. Open. Note: [g9-binary-data-writers.md](../gates/g9-binary-data-writers.md).
- **G7b Asynchronous ownership**, before M9b: a request and its transfer when its registration is canceled or its process ends. Open, no note.
- **G8a Admission and activation**, before M8: reservation at load, activation at start and on restart. Open, no note.
- **G8b Firmware integration**, before M9c: a malformed mailbox record, the health policy with progress by process class, and when a service is resolved for an inbound post. Open, no note.
