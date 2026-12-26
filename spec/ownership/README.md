# spec/ownership

The states of a device between its holder and its unit: what it has of a long operation, the span its driver lends, and its reset as the one end of a holder (section 13 of the [design](../../docs/design/README.md)). The transaction unit and the engine's scopes and resets are written, and tested, from these tables: `tools/gen/bus_vectors.rb` makes every step and opening a vector for the unit's test.

The specification states what each event does to one device. [`spec/tla/Device.tla`](../tla/README.md#the-device-model) checks what several devices, native code, the timer's handler and a host that gives the engine up do to each other in time, with progress.

| File | Content |
|---|---|
| `ownership.dl` | The tables, the exploration of one device, the invariants |
| `variant_*.dl` | Broken variants, each with the constraints it fires |
| `test_ownership.rb` | The test, a few seconds |

```sh
ruby -I tools/strata/lib spec/ownership/test_ownership.rb
```

## What is modeled

**A client of the unit** (`client`, `step`, `stays`). A device's operation is in one of seven states, and native code's operation is in the same ones:

| State | Kept for the program | The hardware |
|---|---|---|
| `idle` | nothing | quiet |
| `waiting` | nothing | quiet: the operation waits for its turn |
| `running` | nothing | at work |
| `replied`, `failed` | a reply; an error, `Timeout` included | quiet |
| `timed_out` | `Timeout` | not quiet |
| `leaving` | nothing | not quiet |

`step` gives the next state for each event that changes one, and `stays` the reason for every other pair, so the two are total. What the unit asks of a bus driver (`asks`) and when the device signals (`signals`) are derived from the steps.

**The span** (`opens`, `closes`). A fill's opening lends room only in `idle`, a take's lends bytes only in `replied`; the closing instruction tells the unit of an acceptance or a take. An error is taken by the opening, with no callback.

**The holder** (`reach`). It ends in any state, with or without an open scope; its device's reset is then owed, started, and forgotten; the slot starts again whatever state the reset has left. The 20 states that a device reaches are all of them: no bound cuts the exploration.

| Rule | Design section |
|---|---|
| `step`, `stays`, `opens`, `closes` | 13, "A long operation: acceptance, answer, quiet"; "Scoped resources" |
| `step` on `reset`, `resets`, `after_reset`, `reach` | 13, "Ends" |
| `asks` | 13, "The driver's side" |
| `signals` | 13, "A watch" |

## Invariants

| Constraint | Statement | Fires in |
|---|---|---|
| `unstated`, `stated_twice` | Every event has one answer in every state, and every opening one | `event_unstated`, `opening_unstated`; `event_twice`, `opening_twice` |
| `passed_over` | An event leaves a state as it is only where it finds nothing to act on; a reset acts on every state | `reset_passed_over`, `timeout_not_taken`, `event_unstated` |
| `freed_at_work`, `at_work_unturned` | Only the hardware's report frees the turn, so old work never changes new storage or another device's operation; and only the turn puts work at the hardware | `freed_at_timeout`; `waits_for_no_report` |
| `work_not_accepted`, `turn_not_given`, `report_not_last` | A start leaves work and a take none, the turn starts it, and the report is the last of it | `start_forgotten`, `take_starts_again`; `turn_not_taken`; `report_not_enough` |
| `outcome_lost`, `second_outcome`, `outcome_not_taken` | Accepted work has exactly one outcome, kept until it is taken or its holder ends, and taken once | `failure_dropped`, `timeout_forgotten`; `late_reply_kept`; `take_leaves_outcome` |
| `not_a_reply` | Only an operation that finished in time makes a reply, so no failed transfer and no late one is lent | `failure_lent`, `late_reply_over_timeout`, `late_reply_kept` |
| `time_ignored` | An operation without an outcome is answered when its time has passed, the wait for its turn included | `bound_from_turn` |
| `inherited` | Once a reset is started, nothing is left to take and no operation can still have an outcome: nothing of a holder reaches the next | `outcome_over_reset`, `reset_with_scope_only`, `late_reply_kept` |
| `span_left_lent` | No span stays lent behind a reset | `span_over_reset` |
| `lent_not_private` | While a span is lent nothing else uses the device's storage, and bytes are lent only where a reply is | `lent_before_quiet`: the quiet test removed; `span_over_reset` |
| `not_closable` | An open scope can be closed | `take_not_closed`, `lent_before_quiet`, `span_over_reset` |

The test also leads each step to every other state in turn, and has it passed over: each of these wrong tables breaks a constraint. It compares every opening with its rule stated once more in Ruby.

## What it leaves out

- **The other clients of the unit.** The turn is free when no client is `running`, `timed_out` or `leaving`, and goes to the next waiting client in cyclic order after the one that had it last. That a client then waits for one operation of each other client is the model's `OneTurnEach`.
- **An expiry left from an earlier operation.** `expire` is what the unit makes of the timer's handler once it has compared the time with the deadline of the operation it finds; an expiry that finds an earlier deadline is no event here (`expiry_trusted` in the model). In the same way each start has one report (`reports_twice`).
- **Quiet of a unit**: every client `idle`, `replied` or `failed`, no expiry set or left to handle, and no context of the driver still in its storage. The last two are no state of a client (the model's `ReuseAfterQuiet`).
- **A native client keeps no outcome**: it is told in the call that would keep one, which takes it at once, so its operation goes from `replied` and `failed` to `idle`, and from `timed_out` to `leaving`.
- **A stream's driver**, whose storage and drain are its own: the model has them, and each kind's conformance cases.
- **A unit without a timer**, such as a host's system call, has no `expire`.

## Findings

1. **Does a reset signal?** The device "answers `Busy` until it is quiet, then signals" leaves open what a reset does that finds the device quiet already. *Choice:* it signals nothing, as in the model: its holder has ended, and the next one's watch owes an attempt when it is installed.
2. **Quiet behind a kept `Timeout` signals too**, although a start stays refused until the outcome is taken: the rule of a watch lists quiet, and the program may have been refused for either.
