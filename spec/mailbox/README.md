# Mailbox

An executable model of one process slot's mailbox: its ring of whole records, its registration slots, its reply targets, its reply serial across incarnations, and a monitor's end kind, from [design section 12](../../docs/design/12-applications-and-processes.md): "Decisions every reader needs", "Messages", "Arrival order", "Events are messages" (with "How a watched process ended"), "Replies", the invariants table, "Failure and supervision" and "Verification". The model explores every interleaving of sends, firings, replies, registrations, cancellations, reservations, receives, timeouts, the detachment, the cleanup and the restart inside small bounds, and checks nineteen constraints on what it reaches. The outcomes of an ordinary send are a table of their own, stated once over what a send can meet and read by the steps.

```sh
ruby -I tools/strata/lib spec/mailbox/test_mailbox.rb
```

## Files

| File | Content |
|---|---|
| `mailbox.dl` | The ring, its registration slots and reply targets, and the process slot's serial: bounds, the decisions a variant may replace, the steps the design states, the table of an ordinary send's outcomes, the accounting and seventeen constraints. |
| `monitor.dl` | A monitor and the watched slot: the end kind a monitor's delivery carries; two constraints. Loaded with `mailbox.dl`; its relations start with `m`. |
| `timer.dl` | The tables of a registration's time and tokens, loaded alone: the ticks of a duration, a timer served late, a receive with a deadline, the words that name a registration; thirteen constraints. |
| `walk.dl` | Two sends and a receive of two steps each, to a process that ends and restarts, loaded alone; seven constraints. |
| `walk_variant_*.dl` | The five variants of `walk.dl`. |
| `cleanup.dl` | The cleanup of an ended process in its units, beside the peers and the timers that still name it, and the process that begins in the slot after it, loaded alone; six constraints. |
| `cleanup_variant_*.dl` | The nine variants of `cleanup.dl`. |
| `timer_cases.dl`, `timer_variant_*.dl` | The cases and small runs of `timer.dl`, and its twelve variants. |
| `variant_*.dl` | Thirty variants, each with one broken rule. Each is loaded after both files and replaces or adds the rules it names. |
| `cases/bounds.dl` | The bounds. Every test loads it; alone it is the exhaustive exploration. |
| `cases/<scenario>.dl` | A script: which event each arrival is, and the serial width where the scenario needs two serials. Loaded with `bounds.dl`. |
| `test_mailbox.rb` | Asserts that the design has no finding on the bounds and on every scenario, walks each scenario through the steps the design takes, and asserts the complete findings of every variant on its scenarios. |

## What is modeled

One receiving process slot. Its ring is a queue of whole records, three characters each in the state's `ring` column: `P z g`, a peer message of `z` units that arrived as number `g`, and `M i g`, the marker of registration slot `i`, appended by the firing numbered `g`. Two registration slots: slot 1 holds a registration that fires again while pending (a repeating timer), slot 2 one that fires once, either an event registration (a request's completion) or a **reply target**, which a replier's `Reply.send` fires instead of an event. A slot is free, registered and not pending, or pending with a firing count; a reply target also keeps its reply serial. Whether a slot's marker is in the ring is read from the ring, so there is no separate presence bit to keep in step; a marker of a slot that is not pending is dead. The process slot keeps its last issued serial across its incarnations, and whether it is retired. Every step is atomic, as on the one engine thread of the design.

| Step (`kind`) | What it does | Design |
|---|---|---|
| `send_ok` | Appends a message at the tail. | Messages, "Send is atomic" |
| `send_closed` | A send after the detachment returns `Closed`, whatever the value, of which nothing is read; nothing changes. | Messages, "Send never waits, and its outcomes come in one order"; Failure and supervision |
| `send_fault` | The step's descriptor is not its own image's, or a check fails in the part of the value that the walk reads: a fault of the sender, and nothing changes. | The same; Failure handling |
| `send_too_large` | The value is above the smaller of the sender's and the receiver's limits: `TooLarge`, and nothing changes. | The same |
| `send_full` | The message area lacks room for a value within the limit: returns `Full`, and nothing changes. | The same |
| `register` | A free slot is registered; its message is encoded into the slot. A dead marker the slot left stays where it is. | Events are messages |
| `expect` | `Reply.expect` takes free slot 2, encoding nothing, and issues the process slot's next serial into the target and its address. | Replies |
| `expect_quota` | `Reply.expect` with the serial exhausted: a `Quota` fault before it takes a slot, which detaches the incarnation and retires the process slot. | Replies, "A reply identity is never reused"; Failure handling |
| `fire_append` | A registered event slot that is not pending fires and has no marker in the ring: it becomes pending with count 1 and appends its marker. | Arrival order, "appends one only when the slot has none" |
| `fire_reuse` | The same with a dead marker of the slot in the ring: the firing takes it over, in place. | Arrival order, the one departure |
| `merge` | A pending repeating slot fires: its count rises, saturating. | Events are messages |
| `reply_ok` | `Reply.send` to a waiting target: the reply is encoded into the slot, which fires by the rule of every firing (reuse a present marker, append only when absent). It needs no room in the message area. | Replies |
| `reply_too_large` | A reply above the message limit, whatever the target's state: `TooLarge`, nothing changes. | Replies, the refusal order |
| `reply_closed` | A reply within the limit to a target that is not waiting (canceled, timed out, answered, delivered, of an ended or restarted owner, a later target or a registration of another kind in the slot): `Closed`, nothing changes. | Replies, the refusal order |
| `cancel` | The process cancels a slot's registration (`Reply.cancel` for a target): a pending firing or reply is discarded, the slot is free, its marker stays, dead. | Events are messages; Replies |
| `reserve` | The process reserves the room for the next receive, before it waits. | Decisions; Messages, "Receive" |
| `reserve_by` | The same for a receive with a deadline, which names a reply target's token (the model names it by its serial). | Replies, "A timeout closes its target in the same step" |
| `drop_dead` | The receive removes a dead marker at the head, one step for each. | Arrival order, "removed when it reaches the head" |
| `receive` | Delivers the live record at the head: a message, or a pending slot's registration with its firing count, whose marker leaves the ring. A slot that fires once becomes free; a repeating one stays registered. | Messages, "Receive"; Events are messages |
| `timeout` | A receive with a deadline finds the ring empty: it closes the target it names, if that target is waiting, and returns `NONE`, as one step. The deadline may pass at any point, so the step is enabled whenever the ring is empty. | Replies, "A timeout closes its target in the same step" |
| `detach` | The incarnation ends in one transition; from then on only its cleanup changes the mailbox. | Failure and supervision |
| `cleanup` | Clears the registrations and reply targets, empties the ring and counts what it discards: each message and each pending slot once, a dead marker or a waiting target not at all. The serial and the retirement stay. | Failure and supervision; Replies |
| `restart` | A restart of the process or of its app begins a new incarnation on the cleaned slot, unless it is retired; the serial goes on. | Failure and supervision; Replies, "A reply identity is never reused" |

A receive with nothing live in the ring, after the dead markers at its head are gone, has no step: it waits, with its room reserved.

`monitor.dl` models one watcher's monitor slot and the watched process slot, whose first incarnation the watcher's `pid` names. Steps: `monitor` (registers: waits while the incarnation is live, fires at once with `AlreadyEnded` once it has detached, cleaned up or not), `end` (the detachment, keeping a return or a fault as the slot's end kind), `cleanup` (fires a monitor waiting on the incarnation with the kept end kind, and leaves a pending one as it was), `restart` (one, clearing the kept end kind) and `receive` (the delivery, carrying the end kind written at the firing).

The decisions a variant replaces are small relations of their own, each guarded by `not replaced(rule: ...)`: `held_to`, `walked`, `send_order`, `charged`, `fits`, `placed`, `room`, `takes`, `after_take`, `released`, `reported`, `discarded`, `issue` (the serial `Reply.expect` issues), `retires`, `accepts` (the target a reply reaches), `reply_refusal`, `on_timeout`, `restarted_serial`, and in `monitor.dl` `m_registers`, `m_fires` and `m_delivers`; three steps are guarded the same way, `send_full`, `drop_dead` and `cancel`. The mechanism negates no relation computed from the states, so the states are computed in one stratum: a target that is not waiting is stated positively (`not_waiting`).

## Time and tokens

`timer.dl` holds what design section 12 ("Events are messages", Timers; "Due times") and section 14 ("The clock") leave to a table, for the engine, the evaluator and a test to replay. It explores a repeating timer of one, two and three ticks served at any of its clock values, and every token of a class of one, three and four slots in a word of five bits.

| Table | What it states |
|---|---|
| `ticks`, `period`, `instant`, `first_due` | A duration is a count of microseconds, any 64 bits read unsigned. It becomes ticks rounded up and saturates at the end of the engine's time, 2^62 - 1; a timer's duration is at least one tick, so its first due time (`first_due`) is later than the clock; an instant is a clock value and a duration, saturated likewise. The seconds and the rest are converted apart, so no product leaves 64 bits. |
| `late` | A repeating timer due at `due`, served at a clock value at or past it: the firings it counts, one for each due time reached, and its next due time, the first one later. |
| `pending` | The firings that a registration holds for its next delivery, saturating so that what the delivery reports beyond the first is at most the greatest int. |
| `receive_by` | A receive with a deadline takes the first record, once canceled markers ahead of it are removed, whatever the clock; on an empty ring it waits before the deadline and times out at it. |
| `stride`, `next_token`, `word_reads` | A token is its slot and, above it, a generation in units of `stride`, the least power of two that holds the class's slots. The next token of a slot is the last one and the stride, past generation zero when the word comes round. A word of generation zero, or of a slot past the class's, names none. A word names a registration only where it is the token that the slot holds now. |

| Constraint | Rule | Broken variants |
|---|---|---|
| `duration_early`, `duration_late` | A duration in ticks is never shorter than stated, and longer by less than a tick. | `rounds_down`; `rounds_twice` |
| `period_of_no_tick`, `first_due_not_later` | A repeating timer moves on, and no timer is due when it is registered. | `period_zero` |
| `missed_past_int` | The count of firings never wraps. | `count_unbounded` |
| `firing_lost_or_doubled` | However it is served, a timer has fired once for each due time that the clock has reached. | `count_dropped`, `one_firing`, `from_service` |
| `due_off_phase` | A late service shifts no later due time. | `from_service` |
| `due_not_later` | A served timer is due later than the clock, so only an observation makes it due. | `one_firing` |
| `record_left_behind` | A message that came with the deadline is taken. | `deadline_first` |
| `timed_out_early`, `waits_at_deadline` | A receive times out at its deadline, not before, and never waits at one that has come. | `tick_early`; `waits_at_deadline` |
| `token_names_nothing` | No token has generation zero. | `generation_zero` |
| `token_of_other_slot` | No two slots of a process have one token. | `stride_of_slots` |

## Sends and receives of several steps

`mailbox.dl` makes a send and a receive one step each. The engine's take several for a long message (design section 12, "A message in steps"), and each stands in `mailbox.dl` as its last step: the send's earlier steps change nothing that another process sees, and the receive's leave its record at the head. `walk.dl` holds the facts this rests on. Two senders pack one value each in two steps, sender 1 for the first incarnation by its address, sender 2 for whichever is live by its service; the process takes a record in two steps, ends and restarts between any two steps. A bad value is one whose second half fails a check; a value above the limit ends its walk as a bad one does and is not modeled apart.

| Constraint | Rule | Broken variants |
|---|---|---|
| `record_before_whole` | A record in the ring is of a walk that has ended and found nothing bad. | `published_first`: the record enters with the first step. |
| `record_reached_another` | A record is in the ring only of the incarnation its sender named, while that is live. | `found_once`: the destination is looked up in the first step alone. |
| `absent_not_closed` | A step whose destination is gone answers `Closed`, whatever the value. | `found_once` |
| `area_overflows` | The ring never holds more records than its area. | `room_untested`: a commit does not test the room; `published_first`. |
| `sent_not_in_ring` | A send that succeeds has its record in the ring. | `published_first`: it was taken before the send ended. |
| `full_with_room` | `Full` means that the records in the ring leave no room. | `room_reserved`: a send under way holds room. |
| `record_given_up` | The record that a receive unpacks stays at the head until the receive's last step. | `removed_first`: the record leaves with the first step. |

## The cleanup of an ended process

`mailbox.dl` makes the cleanup one step. The engine's takes a unit for each registration slot, one for a bounded number of the ring's records and one for the heap (design section 12, "Failure and supervision"), and between any two of them another process sends, a holder of a reply address answers and a due time comes. `cleanup.dl` holds what that may not change.

| Constraint | Rule | Broken variants |
|---|---|---|
| `registration_survives` | A process begins with no timer, firing, reply target or answer of an earlier one in its slot. | `timer_stays`: the due time of a cleared timer stays armed; `target_stays`: a target still waits; `begins_early`: a process begins before the cleanup is done. |
| `heap_survives` | It begins with an empty heap. | `heap_kept`; `begins_early` |
| `message_reaches_the_next` | A message is in the ring of the incarnation it was sent to and of no other. | `generation_kept`: the address of the ended process names the next one; `begins_early`; `ending_takes_messages` |
| `reached_after_end` | From the end on no send, answer or firing reaches the slot, its cleanup under way or done. | `ending_takes_messages`, `ending_takes_answers`: a path that does not test whether the process lives. |
| `discard_miscounted` | An empty slot has counted exactly the messages, firings and answers that its process left. | `uncounted`; `ending_takes_messages`; `ending_takes_answers` |
| `cleanup_stuck` | The cleanup always has a next unit until the slot is empty: it waits for nobody. | `waits_for_the_timer`: a cleanup that leaves a timer to its due time; `ending_takes_messages` |

## The outcomes of an ordinary send

`outcome` gives each send one outcome from five facts: whether the receiver is live, the sender (its app's limit), the size of the value's encoding, the place of its first failed check, and whether the message area has room. It reads no state, so the engine, the evaluator and a test can replay it whole: 144 rows on the bounds. `send_order` is the order; the first outcome of it that `holds` decides.

| Rank | Outcome | Holds when |
|---|---|---|
| 1 | `send_closed` | The destination has no live incarnation, its route is revoked, or its app was not admitted: `live: 0` stands for all three. |
| 2 | `send_fault` | The step's descriptor is not the one its image gives the endpoint (place 0), or a check fails in the units that the walk reads (`walked`), which end at the limit. |
| 3 | `send_too_large` | The size is above `held_to`, the smaller of the sender's and the receiver's limits; inside an app the two are one. |
| 4 | `send_full` | The message area lacks room. |
| 5 | `send_ok` | Always. |

A check that fails beyond the limit is never made, so such a value is `TooLarge`. `reached` states how far the walk goes before the outcome is decided, and `charged` gives a send as many steps, a step here going through one unit, and one where it reached none. `Reply.send` has its own order (`reply_refusal`), `TooLarge` before `Closed`, so that a target's state is learned only by answering it.

`reply_outcome` does the same for a reply from three facts, whether its target is waiting, the size of the value and the place of its first failed check: a fault, then `TooLarge`, then `Closed`, so the target decides last. The states take from it only what a sound value meets (`reply_refusal`).

## What is abstracted away

- **Units, not bytes.** The ring is a queue of records sized in units: a message takes one or two, a marker one, and the message area is the ring's size less one marker for every configured slot. Record framing, padding and the message limit are `spec/budget`'s. Ring positions are not modeled: a send fits when the units it adds fit, wherever the head stands, which section 12 ("Arrival order") guarantees by continuing a record that reaches the ring's end at its start, so positions add nothing to check here (Findings 4). The codec is `spec/codec`'s and the figures `spec/layout`'s.
- **One message type with two encodings.** The larger, two units, is the message limit and the room a receive needs, and an empty message area holds it; a value of three units stands for one above it. Of the two apps that send on a route, one has a limit of one unit and one of three. Each slot's registration message is one of the encodings, named in `reg_slot`, so it is an encoding of the type by construction.
- **Sources.** Any registered event slot may fire at any arrival, as an environment would; a canceled or delivered registration's source is stopped, so it has no firing. A request's completion behaves as slot 2's event registration.
- **Repliers and addresses.** Every address the process slot has issued is held by some replier, who may send at any point; the address is its serial, since the model has one process slot and one slot that holds targets. A reply's arrival number stands for the replier's step that produces the firing.
- **Tokens and generations** are not in the ring's model but in `timer.dl`: a token never leaves its incarnation, and a stale one acts only on a later registration of that incarnation, which the model's registrations cover. A receive with a deadline names its target by serial, which no other target of the slot shares.
- **Restarts.** A process restart and an app restart are one step: the mailbox sees the same thing, a cleaned slot that begins again with its serial. Re-admission, which starts the serial afresh when no address survives, is not modeled. The restart rule, backoff and escalations are `spec/lifecycle`'s.
- **A heap receive only.** A region receive tests its ceiling in the step that takes the message; the model checks the heap form's reservation.
- **The cleanup's bounded steps** are one step, and the removal of a dead marker is one step with no price; who pays for a step is `spec/budget`'s and the runtime's counting tests'. A firing is produced by one step of the model (a reply by `reply_ok`, an immediate `AlreadyEnded` by `monitor`, a watched end by `cleanup`), which is where the design charges it.
- **Monitors** watch one incarnation; the fault table's rows are one `fault` kind, and a monitor of the restarted incarnation is not made.
- **Arrival times** and the health interface's oldest-item age are not modeled.

## Constraints

Each constraint states a rule of section 12, quoted in its comment. The accounting relations follow every path from the steps alone: `queued` (accepted messages not delivered), `owed` (firings taken in and not handed over), `passes` (takeovers that passed a waiting message), `spent` (a once registration delivered and its slot not registered since), `drains` (the owner's receive steps empty the ring), `used` (a reply target answered or ended), `exhausted` (the serial was exhausted), and in `monitor.dl` `m_ended`, `m_cleaned` and `m_owes` (the end kind the current monitor owes).

| Constraint | Rule | Design | Broken variants |
|---|---|---|---|
| `out_of_place` | A delivery takes the record that has stood longest in the ring among those it could deliver; a takeover is delivered at its marker's place. | Arrival order | `events_first`: a new marker goes to the head. |
| `overtaken_twice` | A message is passed at most once by each slot whose marker stood ahead of it and fired after it arrived. | Arrival order | `marker_kept`: a repeating slot's marker stays after its delivery. |
| `firing_miscounted` | A delivery hands over the firings taken in since the last, saturating. | Events are messages | `count_dropped`: a delivery hands over 1. |
| `once_refired` | A registration that fires once does not fire after its delivery until the slot is registered again. | Events are messages | `once_stays`: its delivery leaves it registered. |
| `ring_overflow` | The ring never holds more than the message area plus one marker per configured slot. | Arrival order | `always_append`: a firing or reply never reuses a dead marker; `space_at_registration` (A2): senders may use the marker space of a slot with no registration. |
| `refusal_changed_state` | `Full`, `Closed`, `TooLarge` and a fault of the sender change nothing. | Invariants; Messages; Replies | `full_sweeps`: a send that returns `Full` removes a dead marker at the head. |
| `send_decided_wrongly` | An absent receiver answers `Closed` and a live one never does; the sender faults exactly when a check fails in the part of the value within both limits; a value above either limit is `TooLarge`, never `Full` and never sent; `Full` means that the area lacks room. | Messages, "Send never waits, and its outcomes come in one order" | `send_space_first`: the ring's space is tested before the size; `send_size_first`: the value is sized before the destination is looked at; `send_receiver_limit`: the sender's own limit is not read; `send_walks_whole`: the walk reads past the limit. |
| `send_unpriced` | Every outcome of a send pays for the steps its walk took. | The same | `refusals_free`: only a send that succeeds is charged. |
| `record_removed_by_arrival` | No arrival takes a record out of the ring, so a firing that takes over a marker is delivered at its place. | Arrival order; How a watched process ended | `firing_moves_marker`: a firing moves its slot's marker to the tail. |
| `empty_area_refuses` | A send to a ring that holds no message is never `Full`. | Routes between apps | `fits_counts_markers`: markers are charged to senders. |
| `message_unaccounted` | Every accepted message not yet delivered or discarded is in the ring exactly once, and the ring holds no other. | Messages, "What a successful send means" | `wrong_record_removed`: a receive removes the message behind the one it delivers. |
| `discard_miscounted` | The cleanup counts the messages in the ring and the pending slots, each once. | Failure and supervision; Replies | `dead_marker_counted`: every record counts. |
| `room_short` | A receive delivers nothing larger than the room reserved before it. | Decisions; Invariants | `room_from_head` (A1): the room of the head record, or of the smallest message when the head holds nothing live. |
| `undrained` | From every live state the owner's receive steps alone empty the ring, dead markers included. | Messages, "Receive" | `logical_skip`: a receive skips dead markers without removing them. |
| `reply_not_waiting` | A reply is accepted only by a target that has been neither answered nor ended (canceled, delivered, timed out, owner detached), so a kept address never reaches a later target and no timeout is reported for a target whose reply was accepted. | Replies | `reply_merges`: a second reply merges into a pending one; `cancel_keeps_target`; `serial_wraps`; `serial_per_incarnation`; `any_kind_accepts`: a registration of another kind accepts a reply; `timeout_two_steps`: the timeout leaves its target waiting. |
| `reply_refused_wrongly` | A reply above the limit is `TooLarge` whatever the target's state; a reply within it to a waiting target is not refused. | Replies, the refusal order | `target_checked_first`; `reply_charged_to_area`: a reply to a full message area returns `Full`. |
| `retired_restarted` | No restart follows the exhaustion of the serial. | Replies, "A reply identity is never reused" | `exhaustion_not_retired`. |
| `end_kind_wrong` | A monitor's delivery carries how the incarnation it watched ended, or `AlreadyEnded` when it was made after the detachment. | How a watched process ended | `kind_read_at_delivery`: the end kind is read from the watched slot at delivery; `cleanup_refires`: the cleanup fires a monitor it finds pending. |
| `monitor_never_fires` | No monitor still waits once the incarnation it watches has been cleaned up. | How a watched process ended | `late_monitor_waits`: a monitor made after the cleanup waits. |

Each variant fires its constraint and no other on the scenarios paired with it below, and the test asserts the complete findings there (`test_each_variant_fires_its_constraint_alone_on_its_scenarios`): the exact list, or, where a variant fails in many states, its label, the number of findings and a property every finding has. Variants are run on their scenarios and not on the exhaustive bounds, which only the design is: that keeps the suite to minutes. The monitor's variants run beside the smallest ring script, `monitor_only`, and see the monitor's whole exploration.

## Bounds and results

`cases/bounds.dl`: a message area of two units and two slots, so a ring of four; messages of one and two units, a reply of three above the limit; at most three arrivals on a path; a count that saturates at 3; one serial (a scenario may set two). The design reaches 5,946 states and 48,022 steps of the ring and 34 states and 63 steps of the monitor with no finding, in about a minute on the Mac; the whole suite takes four minutes or more, by the load of the host. Every kind of step occurs, firings merge to the saturation, the ring is exactly full (two units of messages and both markers), a dead marker is taken over at the head and behind a message, by a firing and by a reply, a message is passed once by a takeover, a timeout closes a waiting target, the serial is exhausted and its slot retired, and a cleanup discards three items.

## Scenarios

| Scenario | What the design does | Variants it catches |
|---|---|---|
| `a1_takeover_larger` | Review round 3, A1: slot 2's dead marker at the head is taken over by a new registration with a two-unit message after the process reserved; it is delivered first, within the room for the largest message. | `room_from_head` |
| `a2_filled_before_register` | A2: peers fill the message area before the one registration; a further message is refused, and the registration's marker fits. | `space_at_registration` |
| `a4_dead_markers_ahead` | A4: two dead markers ahead of a message are removed one step each, then the message is delivered. | `logical_skip` |
| `stop_after_takeover` | Both slots' dead markers stand ahead of a Stop message; their new registrations are delivered ahead of it, one each, and slot 1's next firing waits behind it. | `marker_kept` |
| `merged_counts` | One firing hands over 1 (missed 0), two hand over 2, three hand over 3 (missed 2), four saturate at 3. | `count_dropped` |
| `end_discards` | The cleanup counts 3 with a message and both slots pending, 2 when slot 2 was canceled. | `dead_marker_counted` |
| `full_refused` | A send to a full message area returns `Full` and leaves a dead marker at the head as it was. | `full_sweeps` |
| `once_twice` | The once slot fires again only after it is registered again. | `once_stays` |
| `message_then_event` | A message and a later firing are delivered in arrival order. | `events_first` |
| `ring_exactly_full` | A takeover, a full message area and the other slot's marker fill the ring exactly. | `always_append` |
| `wait_then_larger` | The process reserves on an empty ring and slot 2 fires with its two-unit message. | `room_from_head` |
| `messages_in_order` | Two messages are delivered once each, in order. | `wrong_record_removed` |
| `largest_into_empty_area` | A marker in a ring with no message leaves room for the largest message. | `fits_counts_markers` |
| `reply_once` | A reply is delivered once and releases its slot; a second reply, while the first is pending and after its delivery, is `Closed`. | `reply_merges` |
| `reply_into_full_ring` | A reply to a target whose message area is full succeeds, into its slot's marker space. | `reply_charged_to_area` |
| `reply_refusals` | A reply to a target canceled, timed out, answered, delivered, of an ended owner, of a restarted owner, a later target in the same slot and a registration of another kind: each `Closed`; an oversized reply to each, and to a waiting target: `TooLarge`. | `cancel_keeps_target`, `any_kind_accepts`, `target_checked_first` |
| `second_target` | A cancellation discards a pending reply; a second target in the same slot is answered while the first's marker waits behind a message and the message area is full: one marker for the slot, delivered at its place; the cleanup counts the pending reply once and a dead marker or a waiting target not at all. | `always_append` |
| `send_refusals` | A send to a live receiver with an empty and with a full message area, and to one that ended with a full ring: above the limit to an absent receiver `Closed`, above it to a full ring `TooLarge`, within it to a full ring `Full`, and an absent receiver with a full ring left behind `Closed`; the same for senders on a route with a smaller and a larger limit. | `send_space_first`, `send_size_first`, `send_receiver_limit`, `send_walks_whole`, `refusals_free` |
| `monitor_overtakes_reply` | A server replies and ends. The monitor of it, whose registration slot had a canceled registration's marker in the ring, is delivered at that marker's place, ahead of the reply. The client's next receive names its target with a deadline already due and delivers the reply; no step returns `NONE` while a reply is accepted, and with none accepted the same receive closes the target. A client that cancels its target at the monitor discards the reply. Slot 1 stands for the monitor's slot: its script fires it once for each registration. | `firing_moves_marker` |
| `kept_address` | With two serials, an address kept while its owner exhausts the serial: the third `Reply.expect` faults, the slot stays retired, the kept address is `Closed`; an address kept across a restart is `Closed` when the next incarnation opens a target in the same registration slot. | `serial_wraps`, `serial_per_incarnation`, `exhaustion_not_retired` |
| `reply_or_timeout` | A receive with a deadline names the target; the reply, placed at every boundary of the client's steps, is either delivered or refused after a timeout that closed the target. | `timeout_two_steps` |
| `monitor_only` | The smallest ring script; the monitor's cases are walks in its exhaustive exploration: a return, a fault, `AlreadyEnded` after the cleanup, a monitor made between the detachment and the cleanup that the cleanup leaves as it was, and a restart between the firing and the delivery. | `kind_read_at_delivery`, `cleanup_refires`, `late_monitor_waits` |

## Verdicts on two G6 ideas

- **`destructive_skip`** (tracker `g6_messaging`): confirmed. With a dead marker removed when it reaches the head, no arrival, a reply included, changes a live head (`test_no_arrival_changes_a_live_head`, over every arrival step of the exhaustive bounds); the one arrival that changes which record is the first live one is a firing that takes over a dead marker ahead of it, the bounded exception (a merge changes a live head's count, not which record it is). The test is largely structural: an arrival appends at the tail or takes over in place, so the property follows from the steps. The property does not make a head-sized reservation safe: `room_from_head` fails on `wait_then_larger`, an empty ring whose first arrival is larger. The design therefore sizes the room by the type, rests no memory safety on the head, and the specification keeps the property as a test, not a constraint.
- **`private_decode`**: inconclusive; the specification gives no evidence either way. Section 12 decides for a decode in steps ("A message in steps"), as it does for the send, on the cycles of both boards; `walk.dl` holds that the record stays at the head until the last of them. The settling test the idea names was not run.

## Findings

Where section 12 was ambiguous or incomplete, and what the specification chose:

1. **Which step removes a dead marker** (review round 3, A4). "Arrival order" says a dead marker "is removed when it reaches the head" but names no step, and section 12's "Costs" table has no row for it; section 11 prices "a receive that ... removes a canceled marker" at the least a unit can cost. The model follows section 11: each removal is a receive step of its own, before the receive delivers or waits. Since a slot has at most one marker, the dead markers ahead of any record are at most the configured registration slots, so the work is bounded by the class's `registrations`, not by history; "hundreds of dead markers" needs hundreds of configured slots. Tracker item `dead_marker_wording`.
2. **"A waiting process has an empty ring"** (Messages, "Receive") and a timeout that "finds the ring empty" (Replies) read the ring after its dead markers are removed: a ring holding only dead markers is not empty, but nothing in it is deliverable. The model removes them first, so a waiting receive and a timeout see an empty ring. Same tracker item.
3. **A `Reply.expect` that finds no free slot and an exhausted serial.** Replies says one that "would exhaust the serial faults with `Quota` before it takes a slot, as one that finds no free slot does, ... and the process slot is then retired"; both faults are `Quota`, and the text does not say whether the retirement follows when both hold. The model fires the exhaustion only with a free slot, so it does not choose. Tracker item `reply_quota_retirement`.
4. **Where a record goes when it reaches the ring's end** (Routes between apps; Arrival order). "A message that is not `TooLarge` can always be delivered to an empty mailbox", and `spec/budget` sizes the message area for exactly the largest record, so a record must take its size in the ring wherever the head stands. Closed by a design decision: "A record takes exactly its size in the ring wherever the head stands: one that reaches the ring's end continues at its start" (section 12, "Arrival order"; section 20, Decisions recorded). The model therefore needs no ring positions; the mid-ring case with a marker present and the padding seeded fault are the C ring test's, stated in section 12, "Verification".
5. **Where a step's descriptor is compared, in the order of a send's outcomes** (Messages, "Send never waits"; Failure handling). Decided by the design: the fault `BadMessage` stands after `Closed`, for a wrong descriptor and then for the walk's checks. The model places the descriptor ahead of all of them: after `Closed`, since an absent receiver answers every send, and before any size, since a walk by another type's table sizes nothing of this one.
