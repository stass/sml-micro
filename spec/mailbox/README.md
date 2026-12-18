# Mailbox

An executable model of one process's mailbox: its ring of whole records and its registration slots, from [design section 12](../../docs/design/12-applications-and-processes.md): "Decisions every reader needs", "Messages", "Arrival order", "Events are messages", the invariants table and "Failure and supervision". The model explores every interleaving of sends, firings, registrations, cancellations, reservations, receives, the detachment and the cleanup inside small bounds, and checks nine constraints on what it reaches.

```sh
ruby -I tools/strata/lib spec/mailbox/test_mailbox.rb
```

The specification covers the ring and its markers. Reply targets, a receive with a deadline that closes its target, and monitors with their end kinds are not modeled yet: tracker item `mailbox_spec_lags_g6` holds that remainder.

## Files

| File | Content |
|---|---|
| `mailbox.dl` | The specification: bounds, the decisions a variant may replace, the steps the design states, the accounting and the constraints. |
| `variant_*.dl` | Ten variants, each with one broken rule. Each is loaded after `mailbox.dl` and replaces one decision. |
| `cases/bounds.dl` | The bounds. Every test loads it. |
| `cases/<scenario>.dl` | A script: which event each arrival is. Loaded with `bounds.dl`. |
| `test_mailbox.rb` | Asserts the complete findings of the design and of every variant, and walks each scenario through the steps the design takes. |

## What is modeled

One receiving process. Its ring is a queue of whole records, three characters each in the state's `ring` column: `P z g`, a peer message of `z` units that arrived as number `g`, and `M i g`, the marker of registration slot `i`, appended by the firing numbered `g`. Two registration slots: slot 1 holds a registration that fires again while pending (a repeating timer), slot 2 one that fires once (a monitor, a request's completion, a reply target). A slot is free, registered and not pending, or pending with a firing count. Whether a slot's marker is in the ring is read from the ring, so there is no separate presence bit to keep in step; a marker of a slot that is not pending is dead. Every step is atomic, as on the one engine thread of the design.

| Step (`kind`) | What it does | Design |
|---|---|---|
| `send_ok` | Appends a message at the tail. | Messages, "Send is atomic" |
| `send_full` | The message area lacks room: returns `Full`, and nothing changes. | Messages, "Send never waits" |
| `send_closed` | A send after the detachment returns `Closed`, and nothing changes. | Messages, "Send never waits"; Failure and supervision |
| `register` | A free slot is registered; its message is encoded into the slot. A dead marker the slot left stays where it is. | Events are messages |
| `fire_append` | A registered slot that is not pending fires and has no marker in the ring: it becomes pending with count 1 and appends its marker. | Arrival order, "appends one only when the slot has none" |
| `fire_reuse` | The same with a dead marker of the slot in the ring: the firing takes it over, in place. | Arrival order, the one departure |
| `merge` | A pending repeating slot fires: its count rises, saturating. | Events are messages |
| `cancel` | The process cancels a slot's registration: a pending firing is discarded, the slot is free, its marker stays, dead. | Events are messages |
| `reserve` | The process reserves the room for the next receive, before it waits. | Decisions; Messages, "Receive" |
| `drop_dead` | The receive removes a dead marker at the head, one step for each. | Arrival order, "removed when it reaches the head" |
| `receive` | Delivers the live record at the head: a message, or a pending slot's registration with its firing count, whose marker leaves the ring. A slot that fires once becomes free; a repeating one stays registered. | Messages, "Receive"; Events are messages |
| `detach` | The incarnation ends in one transition; from then on only its cleanup changes the mailbox. | Failure and supervision |
| `cleanup` | Clears the registrations, empties the ring and counts what it discards: each message and each pending slot once, a dead marker not at all. | Failure and supervision; Replies, last paragraph |

A receive with nothing live in the ring, after the dead markers at its head are gone, has no step: it waits, with its room reserved.

The decisions a variant replaces are small relations of their own, each guarded by `not replaced(rule: ...)`: `fits` (a send fits the message area), `placed` (the ring after a firing), `room` (the reservation), `takes` (the record a receive delivers), `after_take` (the ring after it), `released` (a slot after its delivery), `reported` (the count a delivery hands over) and `discarded` (the cleanup's count); two steps are guarded the same way, `send_full` and `drop_dead`.

## What is abstracted away

- **Units, not bytes.** The ring is a queue of records sized in units: a message takes one or two, a marker one, and the message area is the ring's size less one marker for every configured slot. Record framing, padding, wrapping at the ring's end and the message limit are `spec/budget`'s; the codec is `spec/image`'s and the figures `spec/layout`'s.
- **One message type with two encodings.** The room a receive needs is the larger, two units, and an empty message area holds it (Routes between apps: a message that is not `TooLarge` can always be delivered to an empty mailbox). Each slot's message has a fixed size, encoded at registration: slot 1 one unit, slot 2 two.
- **Sources.** Any registered slot may fire at any arrival, as an environment would; a canceled or delivered registration's source is stopped, so it has no firing. A request's completion, which never merges, behaves as the once slot.
- **Tokens and generations** are not modeled: a token never leaves its incarnation, and a stale one acts only on a later registration of that incarnation, which the model's registrations cover.
- **A heap receive only.** A region receive tests its ceiling in the step that takes the message; the model checks the heap form's reservation.
- **The cleanup's bounded steps** are one step, and the removal of a dead marker is one step with no price; slot and app lifecycles, the reuse of a process slot and who pays for a cleanup are `spec/lifecycle`'s.
- **Arrival times** and the health interface's oldest-item age are not modeled.

## Constraints

Each constraint states a rule of section 12 and names its subsection in its comment. The accounting relations follow every path from the steps alone: `queued` (accepted messages not delivered), `owed` (firings taken in and not handed over), `passes` (takeovers that passed a waiting message), `spent` (a once registration delivered and its slot not registered since) and `drains` (the owner's receive steps empty the ring).

| Constraint | Rule | Broken variant |
|---|---|---|
| `out_of_place` | A delivery takes the record that has stood longest in the ring among those it could deliver; a takeover is delivered at its marker's place. | `events_first`: a new marker goes to the head. |
| `overtaken_twice` | A message is passed at most once by each slot whose marker stood ahead of it and fired after it arrived. | `marker_kept`: a repeating slot's marker stays after its delivery. |
| `firing_miscounted` | A delivery hands over the firings taken in since the last, saturating. | `count_dropped`: a delivery hands over 1. |
| `once_refired` | A registration that fires once does not fire after its delivery until the slot is registered again. | `once_stays`: its delivery leaves it registered. |
| `ring_overflow` | The ring never holds more than the message area plus one marker per configured slot. | `always_append`: a firing never reuses a dead marker; `space_at_registration` (A2): senders may use the marker space of a slot with no registration. |
| `refusal_changed_state` | `Full` and `Closed` change nothing. | `full_sweeps`: a send that returns `Full` removes a dead marker at the head. |
| `discard_miscounted` | The cleanup counts the accepted messages not delivered and the pending slots, each once. | `dead_marker_counted`: every record counts. |
| `room_short` | A receive delivers nothing larger than the room reserved before it. | `room_from_head` (A1): the room of the head record, or of the smallest message when the head holds nothing live. |
| `undrained` | From every live state the owner's receive steps alone empty the ring, dead markers included. | `logical_skip`: a receive skips dead markers without removing them. |

Each variant fires its constraint and no other on the exhaustive bounds, and on the scenario paired with it below (`test_each_variant_fails_its_scenario`, complete findings).

## Bounds and results

`cases/bounds.dl`: a message area of two units and two slots, so a ring of four; messages of one and two units; at most four arrivals on a path; a count that saturates at 2. The design reaches 5,859 states and 26,431 steps with no finding. Every kind of step occurs, firings merge past saturation, the ring is exactly full (two units of messages and both markers), a dead marker is taken over at the head and behind a message, a message is passed once by a takeover, and a cleanup discards two messages and both pending slots.

## Scenarios

| Scenario | What the design does | Variant it catches |
|---|---|---|
| `a1_takeover_larger` | Review round 3, A1: slot 2's dead marker at the head is taken over by a new registration with a two-unit message after the process reserved; it is delivered first, within the room for the largest message. | `room_from_head` |
| `a2_filled_before_register` | A2: peers fill the message area before the one registration; a further message is refused, and the registration's marker fits. | `space_at_registration` |
| `a4_dead_markers_ahead` | A4: two dead markers ahead of a message are removed one step each, then the message is delivered. | `logical_skip` |
| `stop_after_takeover` | Both slots' dead markers stand ahead of a Stop message; their new registrations are delivered ahead of it, one each, and slot 1's next firing waits behind it. | `marker_kept` |
| `merged_counts` | One firing hands over 1 (missed 0), two hand over 2, three saturate at 2. | `count_dropped` |
| `end_discards` | The cleanup counts 3 with a message and both slots pending, 2 when slot 2 was canceled. | `dead_marker_counted` |
| `full_refused` | A send to a full message area returns `Full` and leaves a dead marker at the head as it was. | `full_sweeps` |
| `once_twice` | The once slot fires again only after it is registered again. | `once_stays` |
| `message_then_event` | A message and a later firing are delivered in arrival order. | `events_first` |
| `ring_exactly_full` | A takeover, a full message area and the other slot's marker fill the ring exactly. | `always_append` |
| `wait_then_larger` | The process reserves on an empty ring and slot 2 fires with its two-unit message. | `room_from_head` |

## Verdicts on two G6 ideas

- **`destructive_skip`** (tracker `g6_messaging`): confirmed. With a dead marker removed when it reaches the head, no arrival changes a live head (`test_no_arrival_changes_a_live_head`, over every arrival step of the exhaustive bounds); the one arrival that changes what the head delivers is a firing that takes over a dead marker at the head, the bounded exception. The property does not make a head-sized reservation safe: `room_from_head` fails on `wait_then_larger`, an empty ring whose first arrival is larger. The design therefore sizes the room by the type, rests no memory safety on the head, and the specification keeps the property as a test, not a constraint.
- **`private_decode`**: inconclusive; the specification gives no evidence either way. Section 12 decides against the mechanism: it decodes in the receive's one step ("a decoded message is the one step that creates more than twelve words, and its objects are published by one move of the frontier", Interfaces), and a codec walk's work is bounded per byte as the send's encoding of the same record is ("One codec"), so a split decode would shorten no step below the send that wrote the record. The settling test the idea names was not run.

## Findings

Where section 12 was ambiguous or incomplete, and what the specification chose:

1. **Which step removes a dead marker** (review round 3, A4). "Arrival order" says a dead marker "is removed when it reaches the head" but names no step, and section 12's "Costs" table has no row for it; section 11 prices "a receive that ... removes a canceled marker" at the least a unit can cost. The model follows section 11: each removal is a receive step of its own, before the receive delivers or waits. Since a slot has at most one marker, the dead markers ahead of any record are at most the configured registration slots, so the work is bounded by the class's `registrations`, not by history; "hundreds of dead markers" needs hundreds of configured slots. Tracker item `dead_marker_wording`.
2. **"A waiting process has an empty ring"** (Messages, "Receive") and a timeout that "finds the ring empty" (Replies) read the ring after its dead markers are removed: a ring holding only dead markers is not empty, but nothing in it is deliverable. The model removes them first, so a waiting receive does see an empty ring. Same tracker item.
