# Lifecycle

An executable model of the process slots of one app, the app's state and the restart rule, from section 12 of the [design](../../docs/design/README.md) ("Failure and supervision", "The restart rule", "A stop overrides a restart") and section 11 ("Service work", "A halt is one bounded change"). The model explores every interleaving of process ends, scope expiries, cleanups, waits, halt tranches, host stops and the start change inside small bounds, and checks fifteen constraints on what it reaches. It is the specification design 12 names for slot and app states, the policy decision and its order, the start condition, a stop's precedence over a pending restart and the restart history, and the one design 11 names for the restart allowance from which H follows.

```sh
ruby -I tools/strata/lib spec/lifecycle/test_lifecycle.rb
```

## Files

| File | Content |
|---|---|
| `lifecycle.dl` | The specification: configuration, tables, the steps the design states, and the constraints. |
| `variant_*.dl` | Eighteen broken variants, at least one per constraint. Each is loaded after `lifecycle.dl` and replaces or adds the rules it names. |
| `cases/base.dl` | The configuration: the policies and limits of the started slots, and the bound on halts. Every test loads it; alone it is the exhaustive exploration. |
| `cases/<scenario>.dl` | A script: the step each step number is. Loaded with `base.dl`. |
| `test_lifecycle.rb` | Asserts the complete findings of the design and of every variant, and where each scenario ends. |

The model relies on one fact of `spec/budget` and does not restate it: a spawned class asks for no restart (`spawned_class_restarts`). Here the policy relation `on` takes only a started slot, so a spawned slot has no policy row and its decision is `stop`.

## What is modeled

One app with three process slots in slot order: `s1` and `s2` of started classes, the fewest in which one process can end another by halting the app, and `p` of a spawned class. In `base.dl`, `s1` restarts the app after a fault, `s2` restarts its process after a fault, and both stop after a return; each has a limit of one restart. Every step is atomic, as on the one engine thread.

Slot states: `empty` (prepared: ring empty, heap reset), `live`, `ending` (detached, its cleanup pending), `backoff` (waiting to restart) and `retired`, an empty slot whose identities are exhausted: its cleanup is done and it counts as empty for the start condition, but no start makes it live and no `spawn` takes it until the app is admitted again (design 12, "Failure and supervision"; "Empty is one state" among its alternatives). The model gives it a state of its own so that the constraints can tell it from an empty slot that may be used again. App states: `admitted` (loaded, not started), `running`, `restarting` (halted, an app restart pending) and `stopped` (halted, nothing pending).

| Step (`kind`) | What it does | Design |
|---|---|---|
| `admit` | The initial state: every slot empty. | 12, "Failure and supervision": admission leaves every slot prepared |
| `start` | The first start change: from `admitted`, when no slot is live, ending or waiting (a retired spawned slot is empty for it), every started slot becomes live together. | 12, "Failure and supervision": the start condition and the one change |
| `stop` | A host stop. A running app halts: `stopped`, the traversal begins. An app waiting to restart becomes `stopped`, its traversal continuing where it is. A stopped app has no step. | 11, "A halt is one bounded change"; 12, "A stop overrides a restart" |
| `app_wait` | The wait of a pending app restart passes and makes the start change, under the same condition as `start`. The wait starts at the cleanup that leaves every slot empty, so the step is enabled only then, once the traversal is done; the time it runs is abstracted. | 12, "The restart rule"; "Due times" |
| `end` | A live process of a running app returns or faults: the detachment, then the policy decision. | 12, "Failure and supervision"; "The restart rule" |
| `expire` | A scope held by a live process expires (a `LoanExpired` fault). In a running app as `end`; in a halted app a detachment with no decision. | 11, "Service work"; 12, "A stop overrides a restart" |
| `tranche` | One slot of a halted app's traversal, in slot order: a live process is detached with no decision, a waiting slot emptied, any other left as it is. | 11, "A halt is one bounded change" |
| `cleanup` | An ending slot's cleanup, in any app state: registrations cleared; the slot becomes retired, waiting to restart (in a running app), or empty, a pending process restart canceled by a halt included. | 12, "Failure and supervision"; "A stop overrides a restart" |
| `wake` | The wait of a process restart passes in a running app: the slot becomes live. | 12, "The restart rule" |
| `spawn` | A live started process fills the empty spawned slot. | 12, "Processes" |
| `reach` | A probe: a send, firing, host post or service resolution reaches the slot. It changes nothing. | 12, "Failure and supervision": every path tests slot and app |

Mandatory work goes first (11, "Mandatory work is never skipped, never overtaken"): while a traversal is under way only tranches, expiries and host stops are steps; cleanups, waits and the start change wait for it. This is an assumption the model takes from section 11, which `spec/sched` and the scheduler model check; no constraint here checks it.

The decision of a detachment in a running app, from the slot's policy for the end kind (`asks`) and its history `h`:

| Policy | Outcome |
|---|---|
| `stop` | The slot's cleanup leaves it empty. |
| `restart`, history below the limit, slot not retired by this detachment | The process restart is charged to the slot and pending: its cleanup leaves it waiting. |
| `restart_app`, history below the limit, no started slot retired | The app halts (`restarting`), and the restart is charged to this slot alone. |
| `restart` or `restart_app` otherwise | The escalation: the app halts and is `stopped`. |

The relations behind it: `allowed` and `spent` (the allowance), `needs_retired` and `escalates` (a restart that needs a retired started slot escalates), `settle` (a retirement of a started slot by any detachment while the app waits to restart stops it), `cleanup_ends` and `tranche_leaves` (what a cleanup and a tranche leave), `start_change` (the step that makes the start change from each app state), `may_start_now` (the start condition apart from the script, which `lifecycle_restart_liveness` reads) and `starts` (a step into a running app, whichever kind it is, which `stopped_app_starts` and `start_before_empty` read).

## State encoding

A state is one row of `st`, its `id` the other columns written out in declaration order, so a state can be read off its id. `step(from, kind, slot, how, retires, to)` relates ids; a tranche is labeled with the app, which chooses the slot by its cursor.

| Columns | Meaning |
|---|---|
| `n` | Steps of the script taken; 0 with no script. |
| `app cur w lost` | The app's state; the traversal's next slot (1 to 3; 0 before any halt, 4 after the last slot); 1 once the wait of a pending app restart has passed without the start change, its entry spent, which the design never reaches and the variant `wait_spent_in_cleanup` does; 1 once a started slot is retired, the record the retirement leaves on its app. |
| `hn hs` | Ghosts: halts so far; 1 after a host stop. |
| `k r p x h q v g` (suffix 1 to 3) | A slot's state; 1 while it holds a registration; while ending, 1 when a process restart is pending and 1 when the detachment exhausted the slot; its history; ghosts: restarts its own policy asked for, 1 once the current traversal visited it, 1 once a detachment exhausted it. |

The mechanism reads no ghost except `hn` against the halt bound and `g` to let one detachment per path exhaust its slot, both bounds of the exploration.

## Bounds and size

| Bound | Value | In the design |
|---|---:|---|
| Apps | 1 | Any number |
| Slots | 2 started, 1 spawned | Any |
| `restart_limit` | 1 for each started slot | Per class |
| Halts on a path (`halt_bound`) | 3 | Unbounded over a life; H per period |
| Retirements on a path | 1 | One per slot |
| Registrations per process | 1 | `registrations` per class |
| Cleanup, clearing | 1 step each | The class's costs |

The exploration reaches 2,391 states and 6,107 steps, every kind of step, every app state and every slot state, and takes a few seconds. The design reaches at most two halts on a path; the bound of three lets a variant that halts without end show it.

## Constraints

| Constraint | Invariant | Design | Variant on which it fires |
|---|---|---|---|
| `reached_after_end` | No path reaches a slot that is not live or a process of an app that is not running. | 12, Invariants; "Failure and supervision" | `reach_halted_app`: the path tests the slot alone; `reach_ended_slot`: the path tests the app alone, as ending by generation only would |
| `registration_outlives_cleanup` | An empty, waiting or retired slot holds no registration. | 12, "Failure and supervision" | `cleanup_keeps_registrations` |
| `stopped_app_starts` | After a host stop the app never starts again on its own, by any step. | 12, "A stop overrides a restart" | `stop_keeps_restart`: the stop leaves the restart armed |
| `halted_end_decides` | A detachment while halted charges no history and arms no restart. | 12, "A stop overrides a restart" | `halted_expiry_decides`: an expiry while halted decides by its policy |
| `slot_visited_twice` | A traversal visits no slot twice. | 11, "A halt is one bounded change" | `stop_restarts_traversal`: a stop begins the traversal again |
| `traversal_incomplete` | A halted app whose cursor is past the last slot has had every slot visited. | 11, "A halt is one bounded change" | `stop_ends_traversal`: a stop abandons the traversal, leaving a live process in a stopped app |
| `halted_slot_made_live` | No slot of a halted app becomes live. | 11, "A halt is one bounded change"; 12, "A stop overrides a restart" | `wake_while_halted`: a process restart's wait ignores the app's state |
| `start_before_empty` | A start, by any step, finds no slot live, ending or waiting. | 12, "Failure and supervision" | `start_when_started_prepared`: the condition looks at started slots alone |
| `restart_waits_on_retired` | No restart waits on a retired started slot: no app waits to restart while one is retired, and no process restart is pending on a slot its detachment exhausted; the rule applied after every detachment escalates instead. | 12, "Failure and supervision" | `restart_skips_retired`: the restart stays pending and the start change skips the retired slot |
| `lifecycle_restart_liveness` | A restarting app with every slot empty has a step that starts it: an app waiting to restart, its traversal done and no slot ending, has every slot empty and may make the start change. | 12, "Failure and supervision"; "The restart rule"; "A stop overrides a restart" | `halted_cleanup_waits`: a cleanup in a halted app leaves its slot waiting to restart; `retired_not_empty`: the start condition refuses a retired spawned slot; `wait_spent_in_cleanup`: the wait runs from the deciding halt, passes during a cleanup and is spent |
| `halts_over_allowance` | Halts on a path are at most the limits of the started slots whose policy restarts the app, plus one escalation, plus the host stop. | 12, "The restart rule"; 11, H | `app_restart_uncharged` |
| `charged_for_sibling` | A slot's history never exceeds the restarts its own policy asked for. | 12, "The restart rule" | `app_restart_charged_to_all`: the start change charges every started slot |
| `ready_lost` | A step that is not one of the app's own units never takes its last ready slot. | 12, "Failure and supervision"; 11, settling of the books | `start_slot_by_slot`: started slots wait for their own start units, which a halt empties |
| `retired_slot_used` | A slot that a detachment exhausted is never live or waiting again, nor encoded `empty`, the state a `spawn` or a start takes. | 12, "Failure and supervision"; "Security" | `retirement_forgotten`: the cleanup ignores the exhaustion |
| `halted_cleanup_withheld` | Once a halted app's traversal is done, each ending slot has its cleanup as a step. | 12, "Failure and supervision" | `cleanup_only_running` |

Each variant yields exactly its constraint, on the exploration and on each scenario that catches it (`CAUGHT` in the test).

## Scenarios

Each passes under the design; the test asserts the step it ends at and the app's state then. Where the script is longer, its next step is one the design refuses.

| Scenario | What happens | Ends | Catches |
|---|---|---|---|
| `stopped_sibling` | `s2` returns and stops; `s1` restarts the app, which starts `s2` again; only `s1` is charged. | 9, running | `app_restart_charged_to_all`, `cleanup_keeps_registrations` |
| `spawned_sibling` | A spawned process is live when `s1` restarts the app; the start waits for its cleanup. | 10, running | |
| `spawned_cleanup_pending` | The end of the app restart's wait is tried while the spawned slot is still in its cleanup: the wait has not started. Then the cleanup and the wait, which the variants take. | 8 of 11, restarting | `start_when_started_prepared`, `wait_spent_in_cleanup` |
| `retired_before_decision` | `s2` is retired; `s1`'s fault asks for an app restart: an escalation. | 8 of 9, stopped | `restart_skips_retired`, `retirement_forgotten` |
| `retired_during_halt` | The tranche that ends `s2` retires it while the restart waits: the app stops. | 7 of 8, stopped | `restart_skips_retired`, `retirement_forgotten` |
| `stop_during_cleanup` | A host stop after the traversal of an app restart, before the cleanups. | 8 of 9, stopped | `stop_keeps_restart` |
| `stop_during_wait` | A host stop after every cleanup of an app restart, while its wait runs. | 8 of 9, stopped | `stop_keeps_restart` |
| `stop_during_traversal` | A host stop in the middle of the traversal: it continues and visits each slot once, and the restart stays canceled. | 8 of 9, stopped | `stop_restarts_traversal`, `stop_ends_traversal`, `stop_keeps_restart` |
| `stop_after_start` | A host stop right after the start change: both started processes stay ready for their cleanups. | 7, stopped | `start_slot_by_slot`, `cleanup_only_running` |
| `sibling_expiry` | A scope held by `s2` expires during the traversal of `s1`'s app restart. | 9, running | `halted_expiry_decides` |
| `backoff_sibling` | `s2` waits to restart when `s1` restarts the app; its history survives, so its next fault escalates. | 10, stopped | `app_restart_charged_to_all` |
| `restart_loop` | `s1` fails at once twice: one app restart, then the escalation. | 14, stopped | |
| `pending_restart_canceled` | `s2`'s process restart is decided, then `s1` halts the app before `s2`'s cleanup; the cleanup leaves `s2` empty, still charged, and the app restart starts it. | 9, running | `halted_cleanup_waits` |
| `retired_spawned_slot` | The spawned slot is retired, then `s1` restarts the app; the start condition counts the retired slot as empty. | 11, running | `retired_not_empty` |
| `reach_ended` | A send to `s2` after it returned, before its cleanup. | 2 of 3, running | `reach_ended_slot` |
| `reach_halted` | A send to `s2` after `s1` halted the app, before the tranche ends `s2`. | 2 of 3, restarting | `reach_halted_app` |

## What is abstracted

- **Time alive.** Every life is shorter than `restart_window_ms`, so every restart charged stays in the window and the history is the count of restarts charged. That is the case the allowance and H are about: a process that fails at once. The sliding of the window over time alive, and the wait that doubles with each restart in the window, are arithmetic the model leaves out: a wait is one step (tracker `lifecycle_time_alive`).
- **Generations and the reply serial.** Exhaustion is a choice at any detachment: the detachment may retire its slot, at most once on a path.
- **The timer of a restart wait.** `wake` and `app_wait` are enabled by the slots' and the app's states alone, so a wait that a halt or a stop canceled has no timer left to fire. Design 12 ("Due times") obliges the implementation to keep it so: one entry per slot and position, replaced when armed again, a process restart's acting only on its slot waiting at its generation in a running app, an app restart's only on its app restarting at the generation of the halt that decided it (tracker `canceled_restart_wait`). Where a due time stands in the order of the source of timers is the scheduler's (tracker `sched_model_refinements`).
- **Registrations.** A live process holds one; what it is and how it fires is `spec/mailbox`'s.
- **Incarnation identity.** A probe reaches a slot, not an incarnation: that a held `pid` or address of an earlier incarnation is refused by the process generation is section 13's and `spec/mailbox`'s, not checked here.
- **Marks, cleanup and clearing costs, the scheduler.** The removal of marks, the prices of a cleanup, a clearing and a tranche, and the order in which ready work runs are `spec/sched`'s; here any step that is enabled may come next, mandatory work first.
- **A host start after a host stop.** Not modeled; a stopped app stays stopped (11: a second `smlm_start` does nothing, a premise gate G8a keeps or replaces).

## Findings

Where design 12 was ambiguous or incomplete, and the design text that closed each.

1. **A process restart pending when its app halts.** A slot whose process restart was decided before the halt is still in its cleanup when the tranche visits it, which leaves it as it is, and the design did not say what the end of that cleanup leaves; waiting to restart would hold the start condition back for good. Closed by design 12, "A stop overrides a restart": a halt cancels every pending process restart, the cleanup that finishes while the app is halted leaves the slot empty, and the canceled restart stays charged (`cleanup_ends`; the start is checked by `lifecycle_restart_liveness`, the charge by the test of case `pending_restart_canceled`).
2. **A retired spawned slot and the start condition.** "Every slot of the app is empty" read literally never held again once a spawned slot was retired. Closed by design 12, "Failure and supervision": a retired slot is an empty slot that nothing makes live until re-admission, so it meets the condition, and a restarted entry's first `spawn` finds free every spawned slot that is not retired (`start_finds`; checked by `lifecycle_restart_liveness`).
3. **A retirement by an expiry while the restart waits.** The design named the decision and the halt tranche as the retirements that turn a waiting app restart into an escalation, and left out the expiry of a scope, also a detachment while halted. Closed by design 12, "Failure and supervision": the rule on retired started slots is applied after every detachment, whatever ended the process (`settle`, `escalates`).
4. **When the wait of an app restart starts.** The model let the wait pass at any time after the traversal, cleanups pending or not, and the start change follow once every slot was empty. The design named no worker for the wait, and a timer that runs from the deciding halt can pass while a cleanup is pending: its unit finds a slot not empty and does nothing, and once its entry is spent nothing makes the change. Closed by design 12, "The restart rule" and "Due times": a wait starts at the cleanup that leaves nothing to clean, every slot of the app empty for an app restart, and its end is the one thing that makes the change (`app_wait` is the start change; checked by `lifecycle_restart_liveness`, with `wait_spent_in_cleanup` as its broken variant).

The first three closings follow the consultations recorded at `records:reviews/2026-12-18-opus-max-lifecycle-cases.md@e6207b6` and `records:reviews/2026-12-18-gpt-6.3-astra-lifecycle-cases.md@e6207b6`, the fourth those at `records:reviews/2026-12-20-messaging-due-times-consult-opus-max.md@cf23ca5` and `records:reviews/2026-12-20-messaging-due-times-consult-astra.md@cf23ca5`.
