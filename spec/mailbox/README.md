# Mailbox

An executable model of one process mailbox and its event registrations, from section 12 of the [design](../../docs/design.md): subsections "Messages", "Arrival order" and "Events are messages", and the first paragraph of "Failure and supervision". The model explores every interleaving of sends, firings, receives, timeouts, cancellations and the end of the process inside small bounds, and checks twelve constraints on what it reaches.

```sh
ruby -I tools/strata/lib spec/mailbox/test_mailbox.rb
```

## Files

| File | Content |
|---|---|
| `mailbox.dl` | The specification: bounds, the transitions the design states, the accounting and the constraints. |
| `variant_*.dl` | Eleven variants: ten with a broken rule and one with a behaviour the model leaves out. Each is loaded after `mailbox.dl` and replaces or adds one rule. |
| `cases/bounds.dl` | The bounds. Every test loads it. |
| `cases/<scenario>.dl` | A script: which event each arrival is. Loaded with `bounds.dl`. |
| `test_mailbox.rb` | Asserts the complete findings of the design and of every variant. |

## What is modelled

One receiving process with a ring of committed messages, two registrations (one that repeats, one that fires once), a per-mailbox sequence counter that wraps, and what `origin` and `missed` report. Every step is atomic, as on the one engine thread of the design.

| Step (`kind`) | What it does | Design |
|---|---|---|
| `send_ok` | Commits a message at the tail of the ring with the next sequence number. | Messages, "Send is atomic"; Arrival order |
| `send_full` | The ring is at capacity: returns `Full`. Nothing changes and no number is taken. | Messages, "Send never waits" |
| `fire` | An idle registration becomes pending with count 1 and the next sequence number. | Events are messages, table, row Idle |
| `merge` | A pending registration's count increases, saturating; its number stays. | Events are messages, table, row Pending; Arrival order, "A merged event keeps the place of its first firing" |
| `fire_ignored` | A firing of a registration that is released or cancelled, or whose process has ended. Nothing changes. | Events are messages, "a later firing is recognised by its generation and ignored"; open point 1 |
| `receive` | Delivers the item with the lowest number, by serial comparison, among the ring head and the pending registrations. A registration's count goes to the delivery; a repeating registration becomes idle and one that fires once is released. `origin` and `missed` become those of the delivered item. | Arrival order; Messages, "Receive"; Events are messages |
| `timeout` | A `receiveBy` finds nothing waiting and times out. Nothing changes, `origin` and `missed` included. | Events are messages, "A `receiveBy` that times out leaves them unchanged" |
| `cancel` | The process cancels a registration. A pending firing is discarded and the registration is gone. | Events are messages, "a cancellation discards a pending firing"; open points 2 and 3 |
| `end` | The process ends: ring messages and pending registrations are discarded and counted together, every registration is cancelled. | Messages, "What a successful send means"; Events are messages, "When a process ends"; Failure and supervision |
| `send_closed` | A send after the end returns `Closed`. Nothing changes. | Messages, "Send never waits" |

With nothing waiting, `receive` and `receiveIn` have no step: they wait.

The rules behind the steps:

| Relation | Rule | Design |
|---|---|---|
| `succ` | The next sequence number, modulo `modulus`. | Arrival order: "takes the next number from a per-mailbox sequence counter"; "The counter is 32 bits" |
| `before` | Serial comparison: b is later than a when b - a, modulo `modulus`, is above zero and below half of it. | Arrival order: "numbers are compared as serial numbers, modulo 2^32" |
| `pick` | Which source `receive` takes from, given the number of the ring head and of each registration. | Arrival order: "the item with the lowest number" |
| `after_delivery` | Whether a delivery releases the registration, from its source. | Events are messages: "A registration that fires once ... is released when its message is delivered" |
| `room` | Capacity + registrations: the bound on the span of the numbers outstanding, on the deliveries that precede an item (fewer than `room`), and on the receives that empty a mailbox. | Arrival order: "never span more than its capacity plus its registrations"; "Waiting is bounded" |

## State encoding

A state is one row of `st`. Strata has no compound values, so a state is a flat row, and its `id` is a string: the other columns written as hexadecimal digits in declaration order, in six groups. A state can be read off its id, and `step(from, kind, src, stamp, count, to)` relates ids.

| Group | Columns | Meaning |
|---|---|---|
| 1 | `e n seq` | `e`: 1 when the process has ended. `n`: arrivals so far (ghost). `seq`: the sequence counter, the number taken last. |
| 2 | `hg hs tg ts` | Ring head: ghost stamp and sequence number, `0 0` when empty. Second ring slot, the same. |
| 3 | `x1 c1 q1 a1` | Registration `r1`: 1 when it is released or cancelled, count (0 is idle), sequence number, ghost stamp of the firing that made it pending |
| 4 | `x2 c2 q2 a2` | Registration `r2`, the same |
| 5 | `lo lm` | What `origin` and `missed` report: 0 for a peer, 1 for `r1`, 2 for `r2`; and the count of that delivery minus one |
| 6 | `disc` | Items discarded at the end |

For example `053-1700-0135-1000-00-0` is a live process after 5 arrivals, counter at 3, ring `[item 1 with number 7]`, `r1` pending with count 1, number 3, item 5, `r2` cancelled or released, and `origin` a peer with `missed` 0, as before the first message.

Sequence numbers are written 1 to `modulus`, and 0 is "no number". After `modulus` comes 1.

A **ghost stamp** is the arrival number of an item: the n-th successful send or firing has stamp n. It is the item's identity and the true arrival order. The mechanism orders by sequence numbers and never reads a stamp except to carry it with its item; the constraints judge the mechanism by stamps. This is what lets a variant with no usable sequence numbers be judged by the same constraints, and what shows that the order survives the wrap of the counter.

The **accounting** relations are derived from the steps alone and are kept out of the state, so they do not multiply states:

| Relation | Meaning |
|---|---|
| `waits(id, stamp, k)` | On some path to the state, the item has been passed by k deliveries since it arrived. |
| `owed(id, reg, k)` | On some path, k firings of the registration are taken in and not yet handed over in a delivery's count. A cancellation settles what it discards. |
| `queued(id, src, stamp)` | On some path, the item arrived and no step has delivered or discarded it. |
| `closed(id, reg, by)` | On some path, the registration was released by its one delivery, or cancelled. |
| `last(id, src, missed)` | On some path, the source and merged firings of the delivery made most recently, or a peer and 0 before the first. |
| `takes(id, stamp)` | The item a `receive` in this state delivers. |
| `drains(id, k)` | k receives with no arrival between them empty the state. |

## Bounds and size

All bounds are facts in `cases/bounds.dl`.

| Fact | Value | Limit of the encoding |
|---|---|---|
| `capacity` | 2 messages | 2 (two ring slots) |
| `registration` | `r1` a `timer_every` (repeats), `r2` a `monitor` (fires once) | 2 (two groups of columns) |
| `arrivals` | 5 successful sends and firings on a path with no script. A scenario runs to the end of its script, 6 at most here. | 15 (one hexadecimal digit) |
| `saturation` | 3 (65,535 in the design) | 15 |
| `modulus` | 8 (2^32 in the design) | 15 |
| `counter_start` | 6: the numbers taken on a path are 7, 8, 1, 2, 3 | 1 to `modulus` |

Serial comparison is exact while two waiting items are less than half the modulus apart. At most capacity + registrations = 4 items wait, so their numbers are at most 3 apart, and 8 is the narrowest even modulus for which that is below half. The model therefore runs the comparison at its limit; the design's 2^32 is far inside it.

Starting the counter at 6 is starting from a reachable state: a mailbox that has taken and delivered six items is empty with its counter at 6. `counter_start` may hold several values. The test runs every scenario from all eight.

A refused send, an ignored firing, a timeout and a cancellation are not arrivals. The first three are steps from a state to itself.

On these bounds the model reaches **2,611 states** (2,591 live, 20 ended) and **12,928 transitions**. The check derives 73,481 rows in about 699,000 steps, against Strata's defaults of 2,097,152 rows and 100,000,000 steps, and takes about 3 seconds. The largest variant, `cancel_keeps`, derives 114,129 rows in about 1,120,000 steps. The test runs every check under limits of 250,000 rows and 2,500,000 steps, and takes about 50 seconds in all: one exhaustive check of the design and one of each variant.

The test asserts the two state counts, that every kind of step occurs, and that every bound is reached: `n` 5, both counts at saturation with 5 firings owed, an item passed by 3 deliveries, a drain of 4, a discard count of 4, both registrations gone in a live state, every value of `origin` and `missed`, and a state whose items span 4 numbers across the wrap.

With `arrivals` at 6 and the counter starting at 5 the design reached 6,980 states with no findings, in about 8 seconds a check. The test uses 5 so that twelve exhaustive checks fit in a minute.

## Constraints

| Constraint | Invariant | Fires on |
|---|---|---|
| `arrival_order` | A delivery never passes an item that arrived earlier. A pending registration is one item, placed at its first firing. | `pending_bits`, `events_first`, `seq_wraps`; `reregister` on a scenario |
| `span_exceeded` | From an earlier waiting item to a later one the numbers span at most capacity + registrations. | `pending_bits`, `events_first`, `seq_wraps`, `full_overwrites`, `reregister` |
| `starved` | The deliveries that pass an item are fewer than capacity + registrations, whatever arrives meanwhile. | `pending_bits`, `events_first`, `seq_wraps` |
| `undrained` | From every live state, at most capacity + registrations receives with no arrival leave the ring empty and no registration pending. | `full_overwrites`, `reregister` |
| `oldest_changed` | No step of a peer or of a source changes which item a `receive` delivers. | `pending_bits`, `events_first`, `seq_wraps`, `full_overwrites`; `reregister` on a scenario |
| `firing_miscounted` | In every live state a registration's count is the number of firings owed when that is below saturation, and the saturation bound when it is not. | `count_lost`, `cancel_keeps` |
| `closed_registration_active` | After its release or its cancellation a registration takes in no firing and delivers nothing. | `oneshot_refires`, `cancel_keeps` |
| `origin_or_missed_wrong` | In every live state `origin` and `missed` are those of the delivery made most recently, or a peer and zero before the first. | `timeout_clears` |
| `no_effect_changed_state` | A send that returns `Full` or `Closed`, an ignored firing and a timeout leave the state as it was. | `full_overwrites`, `timeout_clears` |
| `send_not_once` | The ring holds each undelivered message of a successful send exactly once, and a message enters the ring by a successful send only. | `full_overwrites` |
| `discard_miscounted` | The count taken at the end is the number of items, messages and pending registrations, that arrived and were neither delivered nor cancelled. | `end_forgets`, `end_uncounted`, `full_overwrites`, `cancel_keeps` |
| `waiting_after_end` | Nothing waits in the mailbox of an ended process, so nothing can be delivered after the end. | `end_forgets` |

"After the process ends nothing is delivered" has two parts. No `receive` step leaves an ended state, by the form of the rules. `waiting_after_end` is the part that can fail: an item left waiting would be handed to whoever owns the slot next.

## Variants

A variant file states `replaced(rule: ...)` for the rule it replaces. That relation is empty in the specification, and the seven replaceable rules (`pick`, `compare`, `send_full`, `release`, `timeout`, `cancel`, `end`) are guarded by it, so the broken rule stands in place of the design's rule and not beside it. The test asserts, for each variant, the exact violations on a scenario and the exact set of constraints that fire on the exhaustive bounds, and that every constraint fires on some variant.

| Variant | Change | Fires on the exhaustive bounds |
|---|---|---|
| `variant_pending_bits.dl` | Registrations are read as pending bits; `receive` drains the ring first. | `arrival_order`, `span_exceeded`, `starved`, `oldest_changed` |
| `variant_events_first.dl` | Pending bits; `receive` takes events first. | `arrival_order`, `span_exceeded`, `starved`, `oldest_changed` |
| `variant_seq_wraps.dl` | The counter wraps as in the design and numbers are compared as plain integers. | `arrival_order`, `span_exceeded`, `starved`, `oldest_changed` |
| `variant_count_lost.dl` | Delivery samples the count and clears it in a second step; a firing lands between. | `firing_miscounted` |
| `variant_full_overwrites.dl` | A send to a full ring overwrites the oldest message and returns `Full`. | `no_effect_changed_state`, `send_not_once`, `discard_miscounted`, `oldest_changed`, `span_exceeded`, `undrained` |
| `variant_end_forgets.dl` | The end frees the ring without counting it and leaves registrations as they are. | `discard_miscounted`, `waiting_after_end` |
| `variant_end_uncounted.dl` | The end counts the ring and drops pending registrations uncounted. The earlier model. | `discard_miscounted` |
| `variant_oneshot_refires.dl` | A registration that fires once becomes idle after its delivery and fires again. The earlier model. | `closed_registration_active` |
| `variant_cancel_keeps.dl` | A cancellation stops later firings and leaves the pending one to be delivered. | `closed_registration_active`, `firing_miscounted`, `discard_miscounted` |
| `variant_timeout_clears.dl` | A timeout resets `origin` and `missed`. | `origin_or_missed_wrong`, `no_effect_changed_state` |
| `variant_reregister.dl` | Not a broken rule: the process cancels a pending repeating registration and registers it again in one step (open point 3). | `span_exceeded`, `undrained` |

What the variants show:

- **Ring plus pending bits cannot give arrival order.** With messages A, B and registrations X, Y, the arrival orders `A X Y B`, `X A B Y`, `A Y B X` and `A B X Y` all lead to a ring `A B` with X and Y pending. The test checks that the four states agree on the ring length and the pending bits, and that the design delivers each in its own order from every start of the counter. A `receive` that sees the ring and the bits sees one state, so any fixed rule is right for at most one of the four: ring first is right for `A B X Y` only, events first for none.
- **Either fixed priority starves the other class.** With events first, a `Stop` message is passed by every firing of a registration that fires again after each delivery (`cases/stop_overtaken.dl`: 5 passes, against a bound of fewer than 4). With the ring first, a pending event is passed by every message of a steady stream (`cases/event_overtaken.dl`), the same numbers.
- **Plain comparison fails at the wrap, serial comparison does not.** In `cases/four_waiting.dl` the items take 7, 8, 1, 2, 3. The design delivers them in that order. `seq_wraps` delivers 1 ahead of 7 and 8, and 2 and 3 ahead of 8.
- **Delivery must be one step.** In `cases/refire.dl` `count_lost` leaves one firing owed and the registration idle.
- **The reservation of `receive` stays good only under arrival order.** Every variant that delivers out of turn also fires `oldest_changed`: a send or a firing replaced the item that a reserving `receive` had sized its need for.
- **The span bound depends on a cancelled registration staying cancelled.** See open point 3.

## Abstractions

- Capacity is counted in messages, not bytes. Message size, `TooLarge`, encoding and decoding are not modelled. A message is its identity only, so "the encoded size of a registration's message is fixed" has nothing to check.
- There is one receiver. Senders are anonymous and have no state, so a peer's sender identity is not modelled: `origin` is a peer, `r1` or `r2`, and `Peer 0` before the first message is the same value as a peer afterwards. Services, routes and a successor incarnation in the same slot are not modelled: after the end every send is `Closed`.
- A registration's source says only whether it repeats. Both registrations exist from the start, idle. Registering, the registration's stored message, and the re-check of a level-triggered source are not modelled; a re-check that fires is just another firing. The exhaustive bounds have one registration of each sort, not two of one sort.
- The sources are free: either may fire at any time and any number of times, also a source that fires once by its nature. The mechanism decides what a firing does.
- `receive`, `receiveIn` and `receiveBy` are one `receive` step, and `receiveBy` adds the `timeout` step. Reserving and dequeuing are one step: the design says that the reservation cannot go stale between them, and `oldest_changed` checks the part of its reason that the model can state, that no step but the owner's changes the oldest item. The destination of the decoded message is not modelled.
- A cancellation's discard is not counted anywhere; only the end counts.
- The ring is two slots and the registrations are two groups of columns, so the rules for `r2` repeat those for `r1`. The facts can lower these numbers but not raise them.
- The accounting relations hold "on some path". A constraint that reads one positively checks every path. `variant_count_lost.dl` and `variant_reregister.dl` each add their two actions as one step, because the state has no place for a delivery in progress or for a slot between two registrations.

## Findings

The specification was first written against an earlier text of the design and listed eight findings. Draft 0.4 decides them. What follows is each finding with the decision and the sentence of the design that states it, and then what is still open.

### Resolved in design draft 0.4

1. **The sequence counter had no width and no rule for wrapping.**
   *Decision:* 32 bits, serial comparison.
   *Design (Arrival order):* "The counter is 32 bits and numbers are compared as serial numbers, modulo 2^32. The comparison is exact because the items outstanding in one mailbox never span more than its capacity plus its registrations."
   *Model:* `modulus`, `succ`, `before`; `arrival_order` holds across the wrap, `span_exceeded` checks the reason given, and `variant_seq_wraps.dl` still breaks. The reason has a gap: open point 3.

2. **Saturation contradicted "no firing is counted twice or lost".**
   *Decision:* the count is exact below saturation only.
   *Design (Events are messages):* "A firing after the delivery starts a new pending state with a new number, so below saturation no firing is counted twice or lost. `missed` returns the count minus one, and 65,534 means that many or more."
   *Model:* `saturation`, `firing_miscounted`. A delivery at the bound settles everything owed.

3. **`missed` and `origin` were defined for an event delivery only.**
   *Decision:* they describe the last message received, whatever its source.
   *Design (Events are messages):* "`origin` and `missed` describe the message received most recently. A `receiveBy` that times out leaves them unchanged. A message from a peer has `missed` zero. Before the first message they are `Peer 0` and zero."
   *Model:* the columns `lo` and `lm`, the `timeout` step, `origin_or_missed_wrong`, `variant_timeout_clears.dl`.

4. **The end of the process said nothing about registrations, and no registration could be cancelled.**
   *Decision:* the end cancels registrations and counts the pending ones with the messages; a repeating registration can be cancelled.
   *Design (Events are messages):* "A repeating one lasts until the process cancels it, with `Timer.cancel` or the matching operation of its driver, and a cancellation discards a pending firing. When a process ends, its registrations are cancelled, pending ones are discarded and counted with the discarded messages, and a later firing is recognised by its generation and ignored." *(Failure and supervision):* "the engine advances the generation of the process slot, cancels the process's registrations and requests".
   *Model:* the `cancel` and `end` steps, `fire_ignored`, `discard_miscounted`, `variant_end_uncounted.dl`, `variant_cancel_keeps.dl`. The earlier model dropped pending registrations uncounted; that is now the variant. Open points 2 and 4 are what remains.

5. **Registrations that fire once had no final state.**
   *Decision:* released on delivery.
   *Design (Events are messages):* "A registration that fires once, that is `Timer.after`, the completion of a request or a monitor, is released when its message is delivered."
   *Model:* `source`, `after_delivery`, the `x` columns, `closed_registration_active`, `variant_oneshot_refires.dl`. The earlier model let any registration fire again; that is now the variant. Open point 1 is what remains.

6. **Merged firings take the place of the first one.**
   *Decision:* as the model had it.
   *Design (Arrival order):* "A merged event keeps the place of its first firing, so it can be delivered ahead of a message that arrived before its later firings."
   *Model:* unchanged. `arrival_order` places a pending registration at its first firing.

7. **Reserve first, dequeue after, with no argument that the reservation stays good.**
   *Decision:* the design gives the argument.
   *Design (Messages, "Receive"):* "Each reserves its need first (section 6) and then dequeues and decodes in one atomic step. The reservation cannot go stale in between: only the owner removes items, so the oldest item stays the oldest, and the encoded size of a registration's message is fixed."
   *Model:* still one atomic `receive` step. `oldest_changed` checks that no peer's or source's step changes the item a `receive` takes. Open point 5 is what remains.

8. **Freedom from starvation is a liveness property and the design stated no bound.**
   *Decision:* the design states the bound.
   *Design (Arrival order):* "Waiting is bounded: the number of deliveries that precede an item is less than the ring's capacity in messages plus the number of registrations."
   *Model:* `starved` forbids capacity + registrations passes or more, which is the bound the earlier model had (at most capacity + registrations - 1). It is reached, so it is tight.

### Open

Places where the text is still ambiguous or incomplete, or where the model found something new, with the choice the model makes.

1. **A firing of a released or cancelled registration, and a second firing of a pending one that fires once** (Events are messages). The design says that a later firing is ignored only for the end of the process, where it is "recognised by its generation". It does not say it for a registration released by its delivery or cancelled by the process, and the table has no exception for a second firing while a monitor or a `Timer.after` is pending. *Choice:* a firing of a released or cancelled registration changes nothing. A second firing of a pending one merges, as the table says, and its one message is delivered with `missed` 1. A source that fires once by its nature never does this, so the invariants hold for it.

2. **Cancelling a registration that fires once** (Events are messages). Cancellation is stated for "a repeating one". Nothing says whether `Timer.cancel` applies to a `Timer.after` that has not fired or is pending, or whether a monitor or a request can be cancelled. *Choice:* any registration not yet released can be cancelled, with the same effect. A design that allows it only for repeating ones has a subset of these behaviours.

3. **New: cancelling a pending registration and registering again makes the span claim false** (Arrival order). "The items outstanding in one mailbox never span more than its capacity plus its registrations" assumes that every number taken belongs to an item still outstanding, or to one delivered ahead of the oldest. A cancellation discards a pending firing together with its number. A process that holds one unreceived item and repeats "register, let it fire, cancel" moves the counter one number further each round, and the count of registrations never exceeds one. After 2^31 rounds without receiving that item, serial comparison puts the newest firing before it. `variant_reregister.dl` does this on the modulus of 8: at the fourth firing the two numbers are half the modulus apart, so `span_exceeded` fires and `receive` has no lowest item (`undrained`), and the fifth firing is delivered ahead of the old message (`arrival_order`, in `cases/stop_overtaken.dl`). The damage is confined to the process's own mailbox, and it needs 2^31 discarded firings while one item waits, so this is a hole in the argument and not a practical risk. The design could say so, or bound the claim ("unless 2^31 pending firings are cancelled while one item waits"). *Choice:* the model does not register again, so a cancelled registration takes no further number and the claim holds on the bounds.

4. **What the end counts for a pending registration, and where the count goes** (Events are messages; Messages). "Pending ones are discarded and counted with the discarded messages" does not say whether a pending registration with count 3 adds 1 or 3. The sections read do not say where the count is kept or who reads it. *Choice:* 1. A pending registration is one item, as it is one message when delivered.

5. **What `receive` reserves when the mailbox is empty at the call** (Messages, "Receive"). The argument for the reservation is about the oldest item. With nothing waiting there is no item to size the need for, and the item that arrives later decides it. *Choice:* not modelled; `receive` is one step.

6. **`Peer 0` before the first message** (Events are messages). If 0 is also a sender identity that the host can assign, "before the first message" and "a message from peer 0" read the same. *Choice:* not modelled; senders are anonymous.

7. **Carried over, not checked again: `monitor` of a `pid` that has already ended** ("Knowing that a peer has gone"). The earlier text did not say what it does. That subsection was not part of this pass and is no longer modelled apart from the monitor being a registration that fires once.
