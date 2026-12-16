# G2 · Engine, ports and scheduling

This note settles gate G2 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M2. It fixes what one call of `smlm_run` does, how fuel is shared between apps and the engine's own work, and what the engine asks of a port and of its clock, so that M2 can be built and the scheduler model written from [design](../design.md) sections 3, 11, 14 and 17, `spec/sched` and this note.

The rules, the listings of the engine loop and the C declarations are in the design and are not repeated here. This note gives the transition system they form, the argument for each property with the model property that checks it, the counterexamples that the rules are built against, the alternatives that were rejected, and what the TLA+ models, `spec/sched` and the M2 tests take from them.

It builds on [gate G1](g1-execution-contract.md). The interpreter's four results, its exact fuel needed and its rule that no fuel is kept between calls are used as given. [What other gates own](#what-other-gates-own) lists the two sentences this note needs from the next revision of G1.

The note has an external review, `records:reviews/2026-12-16-gpt-6.3-astra-g2.md@47a49e9`, called "the review" below. [Answers to the external review](#answers-to-the-external-review) maps each of its findings to the section that answers it. Two points are the owner's and are put at the end. The gate stays open until the owner has answered them and the models and `spec/sched` are aligned.

## Questions and evidence

Design section 20 and the tracker item `g2_engine_ports_scheduling` list the questions. The findings behind them are cited by path and commit in the records repository: R2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, R3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`, G1R is the external review of the G1 note, `records:reviews/2026-12-15-gpt-6.3-astra-g1.md@e8da783`, FS is the study of fuel accounting in other runtimes, `records:studies/2026-12-16-fuel-accounting.md@e6a4038`, and RV is the review of this note.

| Question | Source | Answered in |
|---|---|---|
| What a run returns, and which results end a turn or suspend it | G1R H1; RV H3, H7 | [The transition system](#the-transition-system) |
| A stop check on every path, a yield loop included | G1R H2; R2 N11 | [Stop](#stop) |
| A turn that ends at `YIELD` with credit left; quanta when every step is paused | G1 note | [Transitions](#transitions), [Single-step mode](#single-step-mode) |
| Grants too small for a step; usable fragments; what the host owes | R3 D4; R2 N14; RV H2 to H4, H6 | [Progress](#progress), [Common prefix](#common-prefix), [No promise of capacity](#no-promise-of-capacity) |
| What is mandatory work and how it is funded when a grant is exhausted | R3 D3; R2 N13; RV H7, H9, H15; the G3 and G6 notes | [Mandatory work](#mandatory-work) |
| The service classes, their guarantees and rotation | R2 N13; R3 D4; RV H8, M1 | [Service turns](#service-turns), [State](#state) |
| The books of an app: sleep, retirement and forfeiture | RV H5 | [The books](#the-books) |
| Where an observation happens, an idle engine, a host call and an import included | R3 D2; R2 N14; RV M5; the G6 note | [Observation](#observation) |
| The three replay properties; whether a cutoff is an observation point | R3 D1; R2 N14; RV H1, H2, H14 | [Replay](#replay), [Common prefix](#common-prefix) |
| Publication and acknowledgment of a stop | R2 N11; RV H11 | [Stop](#stop) |
| One alarm for several deadlines | R3 D6; RV H9, H10 | [The alarm](#the-alarm) |
| The clock contract | R3 P4, 6.1; R2 section 4; RV M3 | [The clock](#the-clock) |
| The poll interval against the 10 µs target | R3 D5; FS sections 6 to 9; RV H12 | [POLL and the cost floor](#poll-and-the-cost-floor) |
| Arena placement and ownership; the queues; quiescence | R2 N32, N35; R3 P4, 3.1; RV C1, H13, M4 | [Memory and the port](#memory-and-the-port) |
| The format of the replay trace | R2 N15; RV H16 | [The trace](#the-trace) |
| What part of a VM trace the evaluator is compared on | R3 G5; RV M6 | [What the evaluator is compared on](#what-the-evaluator-is-compared-on) |
| A model that proves progress as well as accounting, and can hand its traces to the engine | R2 F07; RV H17, H18 | [The models](#the-models) |

## What exists

No engine, scheduler or port exists. `runtime/include/smlmicro.h` declares the interface of design section 14 and leaves four types incomplete for this gate. `spec/sched` explores turn, round and period accounting for two apps, with no host grant that limits steps, no service work, no clock and no turn that ends at `YIELD`, and it makes the verdict on an app when the ring cursor reaches it. `spec/tla` holds the runner and two smoke models.

## The construction

**The engine is a deterministic transition system that is settled at every poll.** Four statements carry it, and every answer below follows from them.

1. **One agenda.** The engine's work is a sequence of *units*. A unit costs between 1 and `MAXSTEP` fuel, its cost is known before it runs, and it runs only when its whole cost fits what the run has left. The next unit is selected from the saved state, priced, and then paid or refused. A grant decides how many units a run commits, and enters no other decision.

2. **One intake.** The engine takes in the outside world at an *intake* and nowhere else: the arguments of a host call, the clock and the queue marks at an observation, the stop flag at a poll, and the result of an import at its crossing. Between two intakes the engine is a function of its state. An observation reads and does nothing else: whatever its reading makes due or ready is the work of a unit.

3. **One hint.** The stop flag means "return to the host". A poll that finds it set returns, and the return of `smlm_run`, whatever its reason, consumes the request.

4. **Settled state.** Between two passes of the loop three things hold. A turn in flight holds a ready worker whose pending unit fits the turn's credit. An app with no ready worker, or with an allowance below `MAXSTEP`, has no deficit. Being ready, being due and what an app is called (eligible, asleep, retired) are predicates on the state, not records of something that happened.

What disappears under this construction:

- **A fund for mandatory work, and "deferred" as one of its states.** A fault is the outcome of a step that was paid for. What follows it is units at the head of the agenda.
- **Rules of their own for service work, and a third class of it.** A source is a worker with the interpreter's contract, ordinary service work takes turns as an app does, and nothing needs a class below ordinary.
- **The fuel needed as a lower bound.** The next unit is always priced before a run returns for want of fuel, so the fuel needed is its exact cost, with nothing left as with fifteen.
- **A run that says "runnable" and then runs nothing.** A turn in flight can always run a unit, so a sufficient grant always commits one.
- **A verdict that waits for the cursor.** An app's books are settled when they change, so no state exists in which an app is neither runnable nor asleep.
- **An order of becoming ready.** A rotation is a cursor over a fixed order of identities. Nothing joins a queue, so simultaneous wakeups have no order to be given.
- **Work at an observation in proportion to what is due.** A scope is due when its deadline is at or before the engine's clock value. Nothing is enqueued, so nothing can be enqueued twice, and the uncharged work of an observation does not grow with the number of deadlines.
- **A deadline that stops the work that answers it.** A due scope is not in the set the alarm arms.
- **The replay of a stop as a shorter grant.** A stop is the answer to a poll, addressed by the number of the poll, and a replay gives every run its recorded grant.
- **An acknowledgment call, and a stop request left over from a run that returned for another reason.**
- **Mandatory work in proportion to what a process owned.** The removal of a mark answers to the instruction that made it. The cleanup of an ended process and the clearing of a stack are units of the slot, in its app's turns.
- **A promise of capacity that the engine cannot keep.**

## The transition system

Design section 11 gives the listings: `smlm_run`, `settle`, the end of a turn, `dispatch`, `observe`. This section names the state they act on and the transitions they make, in the vocabulary the scheduler model uses.

### State

| Variable | Initial value | Changed by |
|---|---|---|
| `now`, and the period it lies in | 0 | `Observe` |
| The stop flag | Clear | A requester sets it. A return of `smlm_run` clears it. |
| `left`, the fuel the run has | The grant, at `Enter` | `Unit` |
| The turn in flight: owner, worker, credit, the period of its dispatch | None | `Dispatch`, `Unit`, `Pass`, `TurnEnd` |
| For each app: deficit, allowance | 0, the cap | `Round`, `Dispatch`, `TurnEnd`, `Settle`, `Observe` in a later period |
| The service allowance | The service cap | `Dispatch`, `TurnEnd`, `Observe` in a later period |
| The ring cursor and the first position of the round | The first app slot | `TurnEnd`, `Round` |
| For each app, its cursor over its process slots; the source cursor | The first slot, the first source | `TurnEnd` |
| The kind of the last turn dispatched | An app's, so that a service turn goes first | `Dispatch` |
| For each worker: whether it has a pending unit, and its cost | Set by `smlm_start` | The worker's own units, another worker's units, a host call |
| For each queue: the mark read at the last observation, the released index, the loss count read | 0 | `Observe`, a tranche of the queue's source |
| The set of scope deadlines | Empty | The unit that opens or closes a scope, `Expire`, `RemoveMark` |
| The mandatory queue: processes that have ended and still have marks | Empty | `End`, `RemoveMark` |
| The value the alarm is armed for | None | `Arm`, a return |
| The accounts: for each app steps, ordinary service and mandatory service; for the engine ordinary and mandatory service | 0 | `Unit` |

Every collection has a total order that no event chooses: apps by admission slot, the process slots of an app by number, sources by number (the port queues in the order of the queues, then the engine's own), scope deadlines by deadline and then by the identity of the scope. The mandatory queue is in the order in which processes ended, and each end is a unit or a host call, so that order is fixed too.

Three predicates are derived and never stored. An app is *eligible* when it has a ready worker and the smallest of Q, its deficit and its allowance is at least `MAXSTEP`. Something is *runnable* when the mandatory queue has work, a turn is in flight, or a turn can be dispatched. A scope is *due* when its deadline is at or before `now`.

### Transitions

| Transition | When | Effect | Fuel |
|---|---|---|---|
| `Enter(fuel, deadline)` | A host call | `left` is the grant. An `Observe` follows. | 0 |
| `Observe` | After `Enter`, after every `TurnEnd`, and in a host endpoint's `post` | Reads the clock once, restores the allowances in a later period, reads each queue's published index and loss count | 0 |
| `Settle` | At the top of every pass | A turn whose worker is not ready passes to the owner's next ready worker, if there is one. A turn with no ready worker, or whose worker's pending unit costs more than its credit, ends. | 0 |
| `Poll` | In every pass, after `Settle` | Reads the stop flag. Set: `Return(STOP)`. | 0 |
| `Dispatch(owner, worker, credit)` | No mandatory work, no turn in flight, a turn can be dispatched | Lends at least `MAXSTEP`. Starts a round first when no app is eligible. | 0 |
| `Ask(worker)` | The cost of the selected worker's pending unit is not known | A call with a quantum of zero. Changes nothing. | 0 |
| `Arm(at)` | Before a hand-out, and in the unit that opens or closes a scope, when the earliest deadline is not what is armed | One call of `port.alarm` | 0 |
| `Unit(worker, cost, outcome)` | The cost fits `left` and, in a turn, the credit | Commits one unit and adds its cost to its account. `left` and the credit fall by it. The outcome is more, yield, wait or end, and what the unit did to other workers. | The cost, 1 to `MAXSTEP` |
| `Expire(scope)`, `RemoveMark(process)` | The units of the mandatory queue | `Expire` takes a due scope out of the set of deadlines and ends its holder. `RemoveMark` removes the innermost mark of the first process in the queue. | The cost of the tranche |
| `End(process, why)` | In the unit that returns or faults, in `Expire`, in `smlm_stop` | The process is detached. With marks it joins the mandatory queue, once. | 0 of its own |
| `Pass(worker)`, `TurnEnd(cause, returned)` | In `Settle`; `TurnEnd` also after a yield | See [The books](#the-books). An `Observe` follows a `TurnEnd`. | 0 |
| `Return(reason, needed)` | STOP at a poll; DEADLINE when `now` has reached the deadline; IDLE when nothing is runnable; GRANT when the priced unit costs more than `left` | Disarms the alarm, clears the stop flag, reports the fuel spent and the wake time | 0 |

One pass of the loop is `Settle`, `Poll`, the deadline test, the selection of a worker (the mandatory queue, else the turn's worker, else `Dispatch`), the price, and one call of the worker, which commits the priced unit and further units while each fits a quantum of at most `POLL`. **Every pass returns or commits a unit.** No pass only asks, only dispatches or only ends a turn.

### The books

An app's books are its deficit and its allowance. RV H5 shows what goes wrong when the verdict on an app is made at the cursor's next visit: with a cap of 17 and steps of 16, the app is left with a deficit of 112 and an allowance of 1, nothing is runnable, the run returns before the only code that would put the app to sleep, and a period boundary then finds it in the old round with its old deficit.

The books are therefore settled when they change: after the observation that follows an app's turn, and when an app loses its last ready worker. An app with no ready worker, or with an allowance below `MAXSTEP`, gives up its deficit. Nothing else is recorded. An app with a ready worker and a short allowance is asleep, and its wake time is the next period. An app with a ready worker, an allowance and a deficit below `MAXSTEP` has retired and carries that deficit. A round starts exactly when a turn is wanted and no app is eligible, and adds Q × weight to the deficit of every app that has a ready worker and an allowance. The H5 case then reads: the turn ends, 1 returns, the observation finds the same period, the app gives up 112 and is asleep, the run returns IDLE with the next period as its wake time, and after the boundary the app has an allowance of 17, no deficit, and enters the next round.

The books are settled after the observation and not before it, so that a turn that straddles a period boundary is settled against the new allowance whether the host cut it or not.

*Rejected:* a stored status per app (in the round, retired, asleep, out) with the verdict at the cursor. It is the state that H5 breaks: four values that can disagree with the balances they summarize. *Rejected:* keeping the lazy verdict and making the run walk the ring before it returns IDLE. The walk would be uncharged work in proportion to the apps at every idle return, and a boundary between the end of a turn and the walk would still decide the verdict.

**The rotations.** A rotation is a cursor over a fixed order: the next holder is the first that qualifies at or after the cursor, and the cursor moves past a holder that committed a unit. A worker that becomes ready takes no place. Every worker that stays ready is reached within one trip of the cursor, so none is passed over twice. *Rejected:* a queue that a worker joins when it becomes ready. It needs an order for workers that become ready together (RV H8), a list through the process records, and a rule for a worker that leaves and returns.

**A remainder.** When the worker of a turn waits or ends, the owner's next ready worker continues with the remainder if its pending unit fits it, and otherwise the turn ends at once. RV H3: an app with a cap of 17, a process P whose step costs 16 and then waits, and a process Q whose step costs 2. With the remainder handed to Q whatever its size, a grant of 16 returns with Q holding a turn of 1, the engine reports work pending, and the next run, with 32, ends that turn and returns IDLE with nothing spent. Under `Settle` the turn ends in the pass after P's step, the books put the app to sleep, and the first run already returns IDLE with the period as its wake time. The same rule serves a worker that is ended from outside its turn.

### Mandatory work

R3 D3: a host grants 16, the last step costs 16 and faults, and the process must be torn down. Charging the teardown to that grant breaks conservation, and doing it free breaks the accounts. The fault itself needs nothing: the step was paid for before it could fault, and its outcome is that the process is detached and runs no instruction again. What follows is units, and design section 11 gives the rule in four parts.

1. **What is mandatory.** Ending the holder of a due scope, and removing the region and scope marks of a process that has ended, which gives back what its open scopes held. Nothing else. The cleanup of what the process held of its own app's, and the clearing of a frame stack before the next process runs, are units of the slot in its app's turns ([design](../design.md) section 12; the [G6 note](g6-messaging.md), "Who pays"; the [G3 note](g3-memory-abi-calls.md), "What a new frame holds").
2. **Nothing overtakes it.** While the mandatory queue has work, no step and no ordinary tranche runs, in this run or a later one.
3. **Paid like any unit, from the grant alone.** The mandatory queue holds no turn and has no credit. If the grant cannot pay the next tranche, the run returns GRANT with its cost and a wake time of zero.
4. **It answers to what the app paid for.** A mark is made by an instruction that the app paid for. Each mark is removed once and each scope expires at most once, so the mandatory tranches charged to an app are at most twice the marks its instructions made.

**The mandatory queue is not a turn** (RV H7). It is called with a quantum taken from the grant, it adds the cost of each tranche to the mandatory account of the app the tranche serves, at the moment the tranche commits, and the loop subtracts what the call spent from `left` and from nothing else. When it has no work the loop goes on to the turn in flight, which `Settle` has looked at again, because a tranche may have ended its worker.

**Expiry happens once** (RV H9). A scope is due by comparison with `now`. The `Expire` tranche takes it out of the set of deadlines and ends its holder unless the holder has already ended, in which case it only takes the scope out. A process joins the mandatory queue once, whatever ended it and however many of its scopes are due, and its marks are removed from the innermost outward, so nested scopes need no rule.

**Who pays for the end of a process, and why** (RV H15; the review of the G3 note, M6; the review of the G6 note, H8). Take an app that spawns a child that returns at once, in a loop, beside another app that stays ready. If the whole end of the child is mandatory work, each round costs the first app a spawn and a return, a few fuel, and costs the engine, ahead of the other app and outside any allowance, a search of the app's registration slots, the cleanup of the child and the zeroing of its stack. The slots of the app bound one such end. They do not bound how many ends fit in a period. With the rule above the child has no mark, so its end costs nobody else anything: its cleanup, 19 fuel for a process of the envelope, and the clearing of the stack for its successor, 216 fuel for 384 words, are lent from the first app's own deficit and allowance, and the parent's next `spawn` returns `NoSlot` until they are paid. The scheduler needs no rule for this: a process slot is one worker whatever it is doing, and a slot that is clearing or cleaning up has a pending unit like one that is collecting.

**The clearing of a frame stack** is settled as the G3 note recommends: at the start of a process, in its own turns, before its first instruction. The amount cleared, and whether a high-water mark shortens it, is G6's and G3's.

What is guaranteed before `smlm_run` returns: no process that has ended runs an instruction again. What can remain pending: the removal of its marks, and with it the return of a loan. How the host learns it: the reason GRANT, the exact fuel needed, and a wake time of zero.

*Rejected:* an emergency allowance, a reserve that mandatory work may spend beyond the grant. Sized for the worst case it removes the host's bound on a call, and smaller it has its own exhaustion case, which needs the rule above anyway. *Rejected:* recognizing an expiry at the observation, at no charge. The observation would do work in proportion to the scopes that are due at once, which after a long absence of the host is every open scope, and that work would sit in the uncharged stretch that the stop bound counts (RV H12). *Rejected:* a quota of process ends per period. It is a new manifest key, the work would still be unpaid by the app that causes it, and its right value depends on sizes that the cleanup cost already states.

### Service turns

Ordinary service work, the processing of completions and timers, takes turns outside the ring, and its sources rotate under a cursor as the processes of an app do. When both a service turn and an app turn can be dispatched, the one dispatched is of the kind that was not dispatched last, and before the first turn the last one counts as an app's.

What that promises is what RV M1 leaves of it. Neither kind shuts the other out, whatever the sizes of the grants. No share of fuel follows: an app with a cap of 16 beside sources that use turns of 128 gets a ninth of the fuel, and the service cap is what limits the sources. A source that stays ready is the first source of a service turn at least once in as many service turns as there are sources, so a record waits for at most that many service turns and the app turns between them, and for the next period when the service cap is used.

*Rejected:* ordinary service work when the engine is entered and between turns, ahead of everything, within a budget. With grants of 16 and one fuel of service work per entry, an app whose next step costs 16 never runs (R3 D4). *Rejected:* the service work as one more app in the ring. A newly ready ring member joins at the next round, so a completion would wait up to a round to be processed. *Rejected:* a deferrable class below ordinary, for diagnostics. No source of that class exists, and it adds a priority and a case to every liveness argument. A diagnostic source, when one exists, is a source like the others, and the gate that brings it can add a class if it shows the need.

### Single-step mode

Pausing at every step boundary is a choice of quanta (G1). In the engine it is one option of the configuration, present in every build: the quantum of a hand-out is the cost of the pending unit, which the pass has just priced. So every call commits exactly one unit and a poll precedes each. No pass exists that only asks, so the progress argument is the same in both modes (RV M2), and the cost is asked afresh whenever the engine does not hold it from an out-of-fuel result for the same pending unit: after a dispatch, a pass and a yield.

*Rejected:* a build option. The engine under test would not be the engine that ships.

## The properties

Each property has an argument and a property of the scheduler model, named in [The models](#the-models). The cases are the review's, restated under the rules.

### Progress

**A call of `smlm_run` is an opportunity when its grant is at least `MAXSTEP`, its deadline is later than the clock value its entry observation reads, and its first poll finds no stop request. An opportunity commits at least one unit when anything is runnable after its entry observation.**

Argument. After the entry observation and `Settle`, one of three holds. The mandatory queue has work: its next tranche costs at most `MAXSTEP`, which the grant covers. A turn is in flight: by `Settle` its worker's unit fits its credit, and it costs at most `MAXSTEP`. A turn can be dispatched: it holds at least `MAXSTEP`. In each case the pass prices a unit that fits `left`, arms the alarm and calls the worker with a quantum that covers the unit, with no poll in between. What was runnable when a run returned is runnable after the next entry observation, because an observation only adds work.

What the host owes is therefore stated in opportunities: while the wake time is zero or has passed, it keeps calling, and opportunities keep coming among its calls. RV H4 gives three hosts that meet weaker wording and starve the engine: one that grants 1 and then requests a stop before a run of 16, forever; one whose deadline is always the present; and one that never supplies the fuel needed. None of them makes an opportunity, and the engine promises them nothing.

`needed` is the exact cost of the unit that would run next. A next run with exactly that grant commits the unit unless mandatory work has come up ahead of it, and then reports the new cost. A host that grants `MAXSTEP` never looks at it.

Model: `OpportunityCommits`, `Settled`, `NeedExact`, and the liveness properties `AppProgress`, `SourceProgress`, `MarksRemoved` and `ExpiryReclaimed` under `EnvOpportunity`.

### Common prefix

**With inputs that take nothing new, the engine has one sequence of units and decisions, and every division of fuel into grants commits a prefix of it. At a return for want of fuel, the engine's state is a function of the fuel spent.**

RV H2 shows why the property cannot be stated of the fuel granted. One process whose steps cost 10: a grant of 32 commits three units and returns 2, and two grants of 16 commit two units and return 12. The two schedules were given the same fuel and have spent different amounts. They are on the same sequence, one behind the other, and the host that wants the third unit supplies more fuel.

Argument. The engine's next action is a function of its state (statement 2). `left` enters that function in one comparison, the refusal of a priced unit, and a refusal changes nothing that a larger grant would not also have done: the dispatch, the end of the turn and the observation before it happen in the same order whatever is left. An entry observation that takes nothing new leaves the state as it was, and `Settle` is idempotent. So the run after a GRANT return prices the same unit, and by induction on the units the sequence is the same. At a GRANT return every transition that costs nothing has been made up to the pricing of the next unit, so the state depends only on how many units have been committed, which the fuel spent determines.

Single-step mode is a different statement: for the same host calls, clock readings and records, and no stop inside a run, the two modes commit the same units, make the same decisions and return the same results.

Model: `GrantOnlyFences`, `ObserveIdempotent`. `spec/sched` keeps its twin for a turn that is cut and resumed.

### Replay

**The same build, images, configuration and policies, given the same sequence of intakes, produce the same sequence of results, decisions and fuel counts on every host.**

Argument. The engine is a function of its state and of the answer to each intake, and everything a decision uses that the engine thread did not write is read at an intake: the clock, each queue's published index and loss count, the stop flag, the result of an import. A published record does not change until its source has released it, so reading its bytes later reads what the observation admitted. Three build checks keep the list closed ([Tests M2 derives](#tests-m2-derives), "Chokepoints").

**A fuel count does not address a stop** (RV H1). With the app, P and Q of the case above, a cap of 17 and a stop requested inside the observation that follows the turn: under a grant of 32 the stop is taken at the poll after that observation, and a replay that hands the run only the 16 it spent returns before the observation is made. A dispatch, a pass, the end of a turn and an observation all happen at one fuel count. A stop is therefore recorded with the number of the poll that found it, counting the polls that found nothing, and the simulator's port requests it from `port.poll`, a function the engine calls before each poll in trace builds. The run keeps its recorded grant, the `stop` record is compared like any other, and no rule of the replay is special to a stop.

**What a replay needs from outside** (RV H14). The `load` record names the image by its digest and carries the policy the app was loaded under, and the result of every host call is an output that the replay compares. A value that an interrupt handler writes and a decision uses has an intake that reads it once and records it: the loss count of a ring at the observation, here; the done flag, the status and the overflow flag of the transfer records, and the bytes a device delivered, at the intake that the ownership gate defines for them. A scan that reads a completion flag after the observation that admitted its doorbell is a second intake and is recorded as one.

Model: the engine's side is one operator, `Decide`, so it is a function by construction. The engine tests are the replay of every trace of the suite and the injection of a stop at every poll.

### Conservation

`left` falls by exactly the cost of each unit committed and never below zero, on every path, a fault included. The worker that commits a unit adds the same cost to exactly one account at the same moment. Nothing else changes `left` or an account. So the fuel a run spent is the sum of the costs of the units it committed, and the grants equal what was returned unspent plus the accounts. A run that returns for want of fuel has less than the cost of the next unit left, which is less than `MAXSTEP`. A run that is stopped, meets its deadline or goes idle can return any part of its grant.

These are statements about totals. The counters that report them are 64 bits wide and saturate (RV M5).

Model: `Conservation`, `EveryUnitPaid`, `NoOverdraw`, `FragmentBound`, `PeriodCap`.

### No promise of capacity

RV H6: two apps with caps of 128, weights 2 and 1, and one grant of 271 in each period. A is alone in the old round, and a stop after 32 of its turn leaves 96 of credit. In the new period the saved turn takes 96, A's next turn takes 128, and B gets 47 of its 128 although the host supplied a window that a sum of caps and one fragment accepts. Credit lent in one period is spent in the next, a run that is stopped returns more than a fragment, uncapped service has no sum at all, and the fragments of successive grants are not independent.

The check is therefore a planning test and promises nothing (design section 11, "What the host owes"). It adds Q for the one turn that can be in flight at a boundary and the mandatory fuel of one halt of each app, it applies only when every app and the service work are capped, and the planning report says so when it does not apply. What the engine guarantees is the order of the agenda, the caps as upper limits and the shares within a round. This is a decision listed for the owner under [Questions for the owner](#questions-for-the-owner).

*Rejected:* a capacity promise with the missing terms added. It would hold only for hosts that never stop a run and never set a deadline inside one, which is not the host the stop flag exists for.

## Observation, clock, alarm and stop

### Observation

An observation happens when `smlm_run` is entered, after every turn, and in a host endpoint's `post` before it sends. It reads the clock once, restores the allowances when the reading is in a later period, and reads each queue's published index and loss count. Its work is bounded by the numbers of apps and queues.

The `post` is there because the message it sends carries the engine's clock value as its arrival time ([G6 note](g6-messaging.md), "Arrival time"), and the engine may have been idle for an hour. It is the only host call besides `smlm_run` that needs the clock. The other host calls use the value of the last observation, and `smlm_health` reads a `const` engine, so the ages it reports are against that value; what the health policy makes of an engine that has not run is G8b's.

**Intakes and their coordinates** (R3 D2, RV M5). An intake is identified by its position in the sequence of intakes. Three more coordinates are recomputed on replay and compared: the number of the run; for a stop, the number of the poll within the run; and the engine's fuel count. A trace stores the sequence number of each record and the fuel count, and a reader counts the rest.

| Example of R3 D2 | Under this rule |
|---|---|
| An import's result is needed by the next instruction | The result is an intake taken at the crossing, inside the step |
| An idle engine sees two clock readings and a post without spending fuel | Two entries are two observations with equal fuel counts and different positions. The post is admitted by the second observation and needs no third entry. |
| A stop, a period boundary, a completion and a host entry at one fuel count | One order, fixed by the listings: the call, then the entry observation (the clock, then the period, then the queues by index), then the poll |

**A cutoff is an observation point.** The engine cannot know how long it was away, a loan may have expired meanwhile, and an entry that did not look would run the borrower for up to `POLL` more fuel when it could have known.

### The clock

The contract is in design section 14. Its decisions:

- A 64-bit count that never decreases, never wraps and stays below 2⁶³, at a constant `tick_hz`. *Rejected:* a 32-bit count with wrap-safe comparison. Every comparison of two times would carry a window assumption.
- A duration becomes ticks once, at load, rounded up, and one of 2⁶² ticks or more is refused. A deadline is a clock value plus a duration, so no addition wraps or reaches `SMLM_NEVER`, and the host's own `port_now() + SLICE_TICKS` is as safe.
- Ticks are never converted back. An arrival time and an age are clock values, reports give ticks, and the host has `tick_hz`.
- **A duration starts at the engine's clock value**, the reading of the last observation (RV M3). An operation that begins at tick 950 of a run whose last observation read 900, with a duration of 100, has its deadline at 1,000. Rounding never makes a timeout early. The age of the reading can, by at most the time of one turn and of the mandatory work that follows it, which the board measures and the planning report states. *Rejected:* reading the clock at the operation. It would be a second place where the clock is read, an intake inside every step that starts a timeout, and a record in the trace for each.

### The alarm

The port has one alarm. One function, `arm`, computes the earliest of the run's deadline and the scope deadlines later than `now`, and calls the port when that differs from what is armed. Nothing else arms.

- **A due scope is not armed** (RV H9). With a loan that is due at entry and the alarm armed for it, the port requests a stop at once, the next poll returns before a tranche runs, and the next entry repeats it. The set that `arm` reads holds only deadlines later than `now`, so the run arms the host's deadline, and the `Expire` tranche for the due scope is the first unit it commits.
- **The step that changes the set arms** (RV H10). A process that opens a loan early in a hand-out of 32 fuel, with a deadline that passes before the hand-out ends, would otherwise run to the next poll, have the alarm armed after it, and run another hand-out: almost 64 fuel past the deadline with no interrupt latency at all. `arm` is part of the step that opens or closes a scope, and the port call is inside that step's cost. It is also called before every hand-out, which covers a new run deadline and a `now` that an observation has moved.
- **A firing carries no information.** It sets the stop flag, the run returns, and the next entry's observation reads the clock. `DEADLINE` is decided from the clock, not from the alarm: in scripted logical time no alarm fires, and a deadline is honored at the observation after a turn.

### Stop

`smlm_request_stop` is one atomic store. A poll loads the flag, and a set flag returns the run. **Every return of `smlm_run` clears the flag**, in one exchange on the return path, so the return consumes the request.

RV H11 gives the case this answers. A stop arrives during the last instruction of a grant, and the run returns GRANT without having polled. If only a STOP return cleared the flag, the request would stay set, the next run would return at once with nothing done, and a property that a request leads to a STOP return would need the host to call again. With the flag cleared by every return, a request made during a run is followed by the return of that run within `POLL` fuel, which is all a request asks for. A request made between runs makes the next run return at its first poll.

The host's side has three steps, and the order matters. A requester makes its condition visible, requests a stop, and rings the port's doorbell. The stop cuts a run short. The doorbell wakes an idle host, which a stop request does not do: a thread that publishes a condition and only requests a stop, after the loop has checked its conditions and before it sleeps on a wake time of `SMLM_NEVER`, leaves the loop asleep. The loop looks at its conditions after every return, and does not sleep on a wake time after it has called the engine again: `smlm_stop`, a `post` and a `take` each make the last wake time stale.

| Not a stop source | Why |
|---|---|
| A post from an interrupt handler | The record is admitted at the next observation and served in a service turn. Cutting the turn in flight would not serve it sooner. An idle host is woken by the doorbell. |
| A cancellation of the running process | None is produced while a process runs. `smlm_stop` is called between runs, and one process ends another only through a unit. |
| An expired loan | The alarm is its stop source. The expiry itself is a comparison with the clock. |

*Rejected:* a flag that the host clears before it calls `smlm_run`. It needs a call the interface does not have, and a host that omits it gets a run that returns at once, forever. *Rejected:* a flag that only a STOP return clears. It leaves the case above. *Rejected:* a second word for "look at the clock". Two words are two things to keep in step.

### POLL and the cost floor

The bound on a stop is in time. The engine spends at most `POLL` fuel between two polls, a unit of fuel is worth at most R cycles by the floor, and the engine does a bounded amount of uncharged work besides. Design section 16 gives the inequality, `POLL` × R + B + E within the target, with B the uncharged stretch between two polls and E the return path.

RV H12 asks what bounds B. The answer is the construction: nothing in B or E grows with what is due or with what a process owns, because that work is units. What is left is a constant plus a figure for each app and each queue: an observation reads every queue, and a period boundary, the start of a round and a wake time look at every app. The planning report evaluates B and E for the board's configuration and reports one for which the bound exceeds the target. The port's `now` and `alarm` are inside B and E, with a worst duration that the board measures.

The bound is a measured one. It holds for every mix of units by construction, and it rests on the measured worst case of each instruction path and tranche, not on a proof of worst-case execution time.

`POLL` = 32 and R = 56 are hypotheses. At R = 56 a path of 900 cycles costs 17 and is split. FS section 7, option C, says that at about 55 cycles per fuel such a step costs 16; it does not: 900 / 55 is above 16.

## Memory and the port

### Who owns the arenas

From the return of `smlm_init` the arenas are the engine's. The host neither reads nor writes them, uses their storage for nothing else, and keeps the descriptors, the configuration, the port structure and `*out` outside them. `smlm_init` refuses an overlap with any of the four (RV M4: an `out` that points into the `normal` arena would be overwritten by the engine it names). The bytes of an image lie outside the arenas and do not change while the engine lives, because admitted code runs without the checks that admission made; the refusal of an image that overlaps an arena is the admission gate's. `smlm_required` returns a multiple of the arena alignment, so two classes placed in one arena add without padding, and the sum is checked.

Placement is as design section 14 states: the engine structure at the base of `normal`, then the tables and the queues, then reservations in the order of the loads. *Rejected:* named banks with properties (R2 N32). No consumer exists before drivers with different DMA reach do.

### Quiet

RV C1: a contract that has the port disable its sources, wait for its handlers and disarm the alarm before it gives the arenas up says nothing of a transfer that the hardware is still making. A receive in progress writes into memory after its handler has returned, and a transmit reads it, and by then the memory belongs to someone else.

One contract covers initialization, a second initialization, handing the memory to other code and losing it to a sleep mode. The arenas are *quiet* when no transfer by hardware is outstanding in either direction, no publisher is running or can start on any core, the alarm is disarmed, and no copy of the engine pointer is left with a handler or a thread. A host that cannot make them quiet keeps the memory and recovers by a reset. The engine cannot check any of this: it is what the port owes, and the ring model states it.

### The queues

Each producer has its own ring. RV H13 asks for the protocol in both directions, and design section 14 gives it as three words: the published index, which the producer stores after the bytes are written and the engine loads at an observation; the released index, which the engine stores when a tranche has finished with a record and the producer loads before it writes; and the loss count. A ring has one producer at a time, across cores as well as across interrupt priorities, so no handler does a read-modify-write on a shared word. A queue number outside the configuration returns false and counts nothing: no ring owns such a count, and a counter shared by every handler would need the read-modify-write the rest avoids.

*Rejected:* the type `smlm_port_queue_t` and a pointer to it as the argument of `smlm_post_isr`. A port would need a way to obtain the pointer and a static to keep it. *Rejected:* queue storage that the host allocates. The layout and its atomics would be in the public header.

### The port's functions

`now`, `alarm`, `trace` and `poll`. The last two are called in trace builds and may be null. `poll` is called before each poll of the stop flag with the number of the poll within the run. It is what lets a single thread answer the one intake that otherwise only another context can answer: a replay requests a recorded stop from it, a test requests a stop at a chosen poll, and the model's `Poll` action is observed through it. *Rejected:* a countdown in the engine that stops a run at a given poll. It is a second way to request a stop, with state of its own. *Rejected:* a record for every poll in the trace. A board would write one every 32 fuel.

No enumeration type crosses the interface, the arena descriptor is as built, and `smlm_port_queue_t` is deleted; design section 14 has the declarations.

## Trace and evaluator

### The trace

Design section 17 gives the format. Its decisions, against RV H16 and M5:

- **Fixed layouts.** Every field is an unsigned integer of fixed width, little-endian, written field by field and never as the memory of a C object, so no padding and no host order reaches a trace. The payload of each kind has one length.
- **Nothing in a record grows with the configuration.** An observation is its clock reading. A queue with something new has an `admit` record of its own, so no record needs a count for every queue.
- **One sequence number, and the rest counted.** The header holds the position of the record and the fuel count. The number of a run and the position of an intake are counts that a reader makes.
- **Host calls are inputs and their results are outputs.** `load` carries the policy. `result` carries what a call returned and is compared.
- **A bounded reader.** One record at a time, each checked before use, with a refusal that names the position for every way a trace can be wrong. The fuel a replay can spend is the sum of its grants. The binary reader and the text reader are fuzzed, and an independent decoder checks the writer.
- **A trace is a decision of the deployment.** It holds every byte the apps received. A port supplies a sink only where that is acceptable.

The kinds are one enumeration in the runtime until a second language reads traces, when they become a specification (tracker item `trace_spec_for_evaluator`).

### What the evaluator is compared on

The evaluator has no fuel, so no fuel count of the VM is a position in it (R3 G5). The two are compared on the projection of a trace to its process events, as design section 17 states. The evaluator is given what the outside supplied and is compared on what the process produced, every argument of every operation included.

RV M6: suppose an empty mailbox wrongly answers `Full`. The evaluator is handed `Full` and takes the same branch, and replaying the same engine repeats the answer. The projection therefore checks the program's computation and nothing else. Each outcome that is supplied has an oracle of its own, named by the gate that defines it: the scheduler model and `spec/sched` for scheduling, `spec/mailbox` for the mailbox, `spec/ownership` and the ownership model for requests and loans. Replaying a trace checks that the engine is deterministic.

## The review cases

All use the design's constants: Q = 128, `MAXSTEP` = 16, `POLL` = 32.

### A period allowance of 32 in two grants of 16

One app with a cap of 16 whose step costs 16. One source, with one record posted before each entry and a tranche of 1. No service cap. The host makes two calls of 16 fuel in each period.

| Run | What happens | Spent | Returns |
|---|---|---:|---|
| 1 | Observation: the source is ready. A service turn runs the tranche and ends. A round starts, and an app turn of 16 is dispatched; its step costs 16 and 15 is left. | 1 | GRANT, 16 needed; the app's turn in flight |
| 2 | Observation: the source is ready again. The turn in flight comes first: the step runs. The turn has no credit left and ends, and the app is asleep. A service turn is dispatched; its tranche costs 1 and nothing is left. | 16 | GRANT, 1 needed; the service turn in flight |
| 3, next period | Observation: allowances are restored, and a second record is admitted. The service turn runs two tranches and ends. A round starts, and an app turn is dispatched; 14 is left. | 2 | GRANT, 16 needed |
| 4 | The step runs. A service turn is dispatched. | 16 | GRANT, 1 needed |

The app runs its step in every period and the source is served in every period. With a service cap of 16 the second run ends differently: 15 of the cap is left, a service turn cannot be dispatched, nothing is runnable and the run returns IDLE with the next period as its wake time. Under service work at every entry, each run would begin with one fuel of service, leave 15, and the app would never run.

Fourteen or fifteen of each 32 fuel go back to the host unspent. By the planning test's count the usable fuel of 32 in two grants is 2, far below the app's cap. The count is a worst case over every sequence of unit costs: a configuration that it reports can still make progress, as this one does, and none can be starved.

### A deadline observed at the end of an exhausted grant

A process holds a loan with a deadline T. Its turn ends exactly as the grant is used up, and the observation after the turn reads a clock value past T.

| Step | What happens |
|---|---|
| The observation | `now` passes T. The scope is due. Nothing is charged and nothing is done. |
| The next pass | The mandatory queue has work. Its `Expire` tranche is priced and nothing is left: GRANT with that cost, wake time zero. |
| While the host has control | Nothing runs. The holder is ready and cannot run: mandatory work is ahead of it. A physical alarm may have made the reason STOP instead; the state is the same. |
| The next run, with 16 | `Expire` ends the holder with `LoanExpired`. The `RemoveMark` tranches that follow return the block. Each is added to the app's mandatory account. If 16 does not cover them, the run returns GRANT with the cost of the next. |

The same holds for R3 D3's grant of 16 whose last step faults: the step is paid, 16 is spent, the run returns GRANT with the cost of the first `RemoveMark` and a wake time of zero, and the next run begins with it.

### One alarm, a host cutoff and a later scope expiry

`smlm_run` is called at clock 900 with a deadline of 1,000. In the turn, a process opens a loan with a duration of 500, so with a deadline of 1,400.

| Clock | What happens |
|---|---|
| 900 | The entry observation. The alarm is armed for 1,000 before the first hand-out. |
| 950 | The loan opens. Its step calls `arm`: the earliest is still 1,000, so the port is not called. |
| 1,000 | The alarm fires and sets the stop flag. The next poll returns STOP. The return disarms the alarm and clears the flag. |
| 1,300 | The host calls again with a deadline of 1,500. The entry observation finds nothing due. The alarm is armed for 1,400. |
| 1,400 | If the process has closed the scope, the closing step moved the alarm to 1,500 and nothing happens. If not, the alarm fires, the run returns STOP, the next entry's observation makes the scope due, and `Expire` is the first unit. |

With a duration of 50 instead, the opening step moves the alarm to 950. When that fires the run returns STOP. At the next entry, say at 960 with the same deadline, the scope is due, so `arm` sees only the run's deadline and arms 1,000, and `Expire` runs first. If the host's deadline has passed by then, the run returns DEADLINE before anything, and the scope stays due for the run after it.

## Charging granularity

FS finds that the design's structure is the one Chez Scheme and BEAM use: one counter that merges the fuel left with the distance to the next poll, and a flag read only when it runs out. It proposes, for later, charging a basic block at once where the whole block fits. A different way of charging changes a decision of this note only if it breaks one of four things, and each is part of G1's contract.

| What must hold | What depends on it here |
|---|---|
| A call returns in the state, with the fuel left and the fuel needed, that per-step charging gives | Common prefix; replay; single-step mode |
| A call never spends more than its quantum | Conservation; the fragment bound; `POLL` as a bound on fuel between polls |
| The largest amount a call can report as needed is `MAXSTEP` | `POLL` ≥ `MAXSTEP`; the smallest dispatch; the carry of at most `MAXSTEP` − 1; the smallest cap; the opportunity |
| The cost floor holds for whatever is charged at once | The time between polls |

## Concurrency and failure

One thread changes an engine. Four kinds of word are written from elsewhere: the stop flag, by any context; and for each ring the published index with the records below it, and the loss count, by that ring's producer. The engine reads the first at a poll and the others at an observation. The ownership gate adds the words of a transfer record under the same rule.

| Failure | Result | What is left behind |
|---|---|---|
| The grant cannot pay the next unit | GRANT with its exact cost | The agenda as it was. Nothing is spent on the unit. |
| A stop request during a run | The run returns within `POLL` fuel, with the reason STOP or with the reason it was about to return for | The turn in flight is saved. The request is consumed. |
| A stop request between runs | The next run returns STOP at its first poll | Nothing spent |
| A stale alarm | At most one run that returns STOP with nothing spent | Nothing |
| The port's clock goes back, or reads 2⁶³ or more | The engine keeps its previous time, or 2⁶³ − 1 | Nothing |
| A ring is full | `smlm_post_isr` returns false and the ring counts a loss | The ring as it was |
| A queue number outside the configuration | `smlm_post_isr` returns false | Nothing, and no count |
| The trace sink is full | One `overflow` record, then no more records | The engine runs on |
| `smlm_init` refuses | An error code | The arenas untouched, `*out` unchanged |
| `smlm_run` before `smlm_start` | The loop's own result: STOP if one is pending, DEADLINE if it has passed, else IDLE | Nothing |
| An engine whose apps have all stopped | Runs what is left for them, then IDLE with the wake time of what is outstanding | |
| The arenas cannot be made quiet | The host keeps the memory and resets | |
| The host makes no opportunity | Nothing runs, mandatory work included. Each result says so: a wake time of zero and the fuel needed. | The state as saved. This is outside any guarantee. |

## Ideas and their verdicts

| Idea | Verdict | Evidence, or what settles it |
|---|---|---|
| `emergency_allowance` | Refuted | The argument under [Mandatory work](#mandatory-work). The broken configuration `overdraw` shows the unaccounted form failing `NoOverdraw`. |
| `detach_then_meter` | Adopted in the design; untested until the model runs | A process is detached by the unit or the call that ends it, and the removal of its marks is tranches ahead of everything. `Conservation`, `MandatoryFirst` and `MarksRemoved` on the configuration `deadline`. |
| `keep_poll_remainder` | Refuted | A cutoff is an observation point, and a stop is addressed by its poll. The broken configuration `hidden_cutoff` shows what an entry that does not observe allows. |
| `one_attention_word` | Adopted in the design; untested until the model runs | `StopWithinPoll` and `StopHonored`, the second with no assumption about the host. `bench/fuel_overhead` measures the poll. |
| `cost_floor_from_cycles` | Adopted as a rule of the cost profile; untested | B1.3's table of worst cycles per instruction and its measurement of B and E, compared with the profile |
| `clear_stack_in_own_turns` | Adopted in the design; untested until the model runs | The configuration `churn`: `AppProgress` of the other app and `MandatoryPaidFor` |
| `zero_to_high_water` | Untested; the amount cleared is G6's and G3's | B1's measurement of clearing time with and without it |
| `drop_deferrable_class` (on `g8b_firmware_integration`) | Implemented | The class is deleted from design section 11. No source of it exists. |

## The models

Two items follow this note. Neither is part of it.

### The scheduler model

`spec/tla/Sched.tla`, hand-written TLA+, checked by `spec/tla/run.sh`. It models the transition system of this note: the [state](#state) is its variables, with ghosts for the properties, and the [transitions](#transitions) are its actions.

**The engine's side is one operator.** `Decide` maps the engine's variables to the one engine action that is next, and `Next` is that action or an action of the environment. The engine is then a function by construction, and two of the properties below are statements about `Decide`. A ready worker has its pending unit, with its cost and outcome, from the moment it becomes ready: the environment chooses it in the same action, so no later action of the environment is needed for the engine to go on (RV H4).

**Constants.** A configuration that is explored exhaustively may use any constants that keep the rules' conditions: `POLL` ≥ `MAXSTEP`, Q a multiple of `MAXSTEP` and at least twice it, caps of at least `MAXSTEP`. A configuration whose trace is handed to the engine uses `MAXSTEP` = 2, `POLL` = 4 and Q = 16, which are the engine's constants divided by 8, and its trace is exported with every amount of fuel multiplied by 8. Every rule of the engine is a comparison or a sum of fuel amounts, so the image of a model state is an engine state, and the engine must take the image of every step (RV H17). Costs that are not multiples of 8 are covered by `spec/sched` and by the engine tests, with the design's own constants.

**Time is finite.** The model holds no absolute clock. It holds, for each deadline, the ticks that remain until it, for the engine the ticks since its last observation, and the phase within the period. `Tick` moves all of them, an observation sets the engine's age to zero, and the host's absence is bounded by a constant of the configuration, which the configuration states. The clock can then advance for ever in a finite state space (RV H18).

**Actions and how the engine shows each.** Every transition is one named action with its parameters, and the last action is a variable, so a trace is a list of actions. A test observes each action of a trace on the engine as follows.

| Action | Side | Seen on the engine as |
|---|---|---|
| `Enter(fuel, deadline)`, `StopApp(a)` | Environment | The host call the test makes: a `run` or `stop_app` record |
| `Tick`, `Publish(q)` | Environment | The answers of the test port's `now`, which posts the records: `observe`, `admit` and `record` |
| `RequestStop`, `AlarmFire` | Environment | A stop that the test port requests from `poll`, at the poll the trace gives: a `stop` record |
| `Observe`, `Period`, `Round`, `Verdict`, `Dispatch`, `Pass`, `TurnEnd`, `Return` | Engine | The record of the same name |
| `Poll` | Engine | A call of `port.poll` |
| `Arm(at)`, `Disarm` | Engine | A call of `port.alarm` |
| `Unit(w, cost, outcome)` of a process | Engine | The entry that the test's scripted worker logs when it commits a unit |
| `Unit` of a source, `Expire(s)`, `RemoveMark(p)` | Engine | A `tranche` record |
| `End(p, why)` | Engine | In M2 the scripted worker's log; from the messaging milestone on, a `process` record |

`Expire`, `End` and `RemoveMark` are the vocabulary shared with the ownership model of gate G7b, which must accept the scheduler model's expiry traces.

**Environment assumptions**, each a named formula apart from the properties.

| Name | Assumption | Needed by |
|---|---|---|
| `EnvOpportunity` | Again and again, either nothing is runnable or the host enters with an opportunity: at least `MAXSTEP`, a deadline later than the clock, and no stop pending at the first poll | Every liveness property but `StopHonored` |
| `EnvTime` | The clock keeps advancing | `ExpiryReclaimed`; progress of a capped app or of capped service |
| `EnvAlarm` | An armed alarm whose time has come fires | `ExpiryReclaimed` for a running holder |
| `EnvBusy` | A worker named busy never waits and never ends | `AppProgress` |

Not assumed: that the scheduler selects apps fairly, that a worker yields, that a source ever runs out of records, that stops are finitely many, or that the host calls again after a stop. The engine's own action is weakly fair.

**Properties.**

| Property | Kind | States |
|---|---|---|
| `Conservation` | Invariant | Grants = returned unspent + the accounts + what the run in progress has left |
| `EveryUnitPaid` | Invariant | The accounts sum to the costs of the units committed |
| `NoOverdraw` | Invariant | `left`, every credit, deficit and allowance are never negative, and no allowance exceeds its cap |
| `FragmentBound` | Invariant | At a GRANT return, `left` is below the fuel needed, which is at most `MAXSTEP` |
| `NeedExact` | Invariant | At a GRANT return, the fuel needed is the cost of the unit that `Decide` selects in the returned state |
| `Settled` | Invariant | At every poll and return: a turn in flight holds a ready worker whose unit fits its credit; an app with no ready worker or with an allowance below `MAXSTEP` has no deficit; a carried deficit is below `MAXSTEP` when a round starts |
| `OpportunityCommits` | Invariant | A run that was an opportunity, with something runnable after its entry observation, has committed a unit when it returns |
| `GrantOnlyFences` | Invariant | `Decide` with the run's `left` is `Decide` with unbounded fuel, unless it is `Return(GRANT, n)`, and then the other is the unit of cost n |
| `ObserveIdempotent` | Invariant, on a ghost copy | After an `Observe` with the same clock and nothing newly published, the engine's variables equal the copy taken before it |
| `PollDistance` | Invariant | Fuel since the last poll is at most `POLL` |
| `StopWithinPoll` | Invariant | Fuel spent since a stop request that no return has consumed is at most `POLL` |
| `MandatoryFirst` | Invariant | No step and no ordinary tranche commits while the mandatory queue has work |
| `ExpiredHolderNeverRuns` | Invariant | The holder of a scope commits no unit after an entry, or the end of a turn, at which the clock itself, not the engine's value, was at or past the scope's deadline |
| `MandatoryPaidFor` | Invariant | For each app, the mandatory tranches charged to it are at most twice the marks its units have made |
| `AlarmEarliest` | Invariant | Inside a run, after every unit and before every hand-out, the armed value is the earliest of the run's deadline and the scope deadlines later than `now` |
| `AlarmNeverPast` | Invariant | The engine arms no value at or before `now` |
| `TurnEndCause` | Invariant | A turn ends only by a yield, by a unit above its credit, or with no ready worker |
| `PeriodCap` | Invariant | Turns dispatched in a period spend at most the cap, and over all owners at most Q more than the caps is spent in a period |
| `StopHonored` | Liveness, under engine fairness alone | A stop request made during a run leads to the return of that run |
| `MarksRemoved` | Liveness, under `EnvOpportunity` | A process that ended with marks eventually has none |
| `ExpiryReclaimed` | Liveness, under `EnvOpportunity`, `EnvTime`, `EnvAlarm` | A scope open at its deadline eventually leaves the set, and its mark is removed |
| `AppProgress` | Liveness, under `EnvOpportunity`, `EnvBusy`, `EnvTime` | A busy app commits units again and again, whatever the other apps and the sources do |
| `SourceProgress` | Liveness, under `EnvOpportunity`, `EnvTime` | An admitted record is eventually released, whatever the apps do |

Each eventuality has a measure that the argument and the model's comments state, so that the property is not carried by fairness alone. `StopHonored`: the fuel left in the current hand-out, which every unit lowers by at least 1. `MarksRemoved` and `ExpiryReclaimed`: the open scopes, then the processes ahead in the queue, then the marks left; no scope opens while mandatory work is pending, because no step runs. `AppProgress`: the mandatory work pending, then the turns ahead of the app in the round and of the other kind. `SourceProgress`: the records ahead in the ring, then the tranches left on the first, which a source's contract bounds.

**The assumptions are satisfiable, and each property has something to show.** For every liveness property the table of checks has a witness row beside it: a configuration whose only property is the negation of "the assumptions hold and the progress in question happens again and again", expected to fail. Its counterexample is a behavior in which the assumptions hold and the progress happens, so a property cannot pass because its assumptions exclude every behavior or because its premise never occurs. The runner turns deadlock checking off, so nothing is left to a state with no successor: whatever must keep going is one of the temporal properties above.

**Configurations that pass.**

| Configuration | Contains | Shows |
|---|---|---|
| `Sched.cfg` | Three apps (one busy, one that yields, one that waits and ends), one source, cutoffs and stops anywhere | Every invariant |
| `Sched_step.cfg` | The same in single-step mode | Every invariant |
| `Sched_progress.cfg` | The same, smaller | The liveness properties |
| `Sched_books.cfg` | RV H5 and H3: a cap one above a step; a process that waits beside one whose step does not fit the remainder; a period boundary at every point | `Settled`, `OpportunityCommits`, `PeriodCap` |
| `Sched_grants.cfg` | The first review case, scaled, with every division of the window | `AppProgress`, `SourceProgress`, `FragmentBound`, `GrantOnlyFences` |
| `Sched_deadline.cfg` | The second review case and R3 D3 | `Conservation`, `MandatoryFirst`, `ExpiredHolderNeverRuns`, `MarksRemoved`, `ExpiryReclaimed` |
| `Sched_alarm.cfg` | The third review case and its mirror; RV H9, a scope due at entry in single-step mode; RV H10, a scope opened inside a hand-out, with the clock advancing between units | `AlarmEarliest`, `AlarmNeverPast`, `StopWithinPoll`, `StopHonored` |
| `Sched_yield.cfg` | The yield loop of G1R H2 with a stop requested inside it; a turn that ends at a yield with `MAXSTEP` or more of credit | `PollDistance`, `StopWithinPoll`, `TurnEndCause` |
| `Sched_churn.cfg` | A parent that spawns a child that returns at once, in a loop, beside an app that stays ready; the same with a child that makes one mark | `AppProgress` of the other app, `MandatoryPaidFor` |
| `Sched_cleanup.cfg` | A cleanup and a clearing that meet an exhausted period allowance; the same in an app that was stopped | `Settled`, `PeriodCap`, and that the slot runs no instruction before its clearing is paid |

**Broken configurations.** Each selects one fault and fails with the one property named, and every property above has at least one.

| Configuration | Fault | Fails |
|---|---|---|
| `Sched_broken_keep_fragment.cfg` | The engine adds the unspent part of a grant to the next run | `Conservation` |
| `Sched_broken_free_mandatory.cfg` | A mandatory tranche runs without a charge when nothing is left | `EveryUnitPaid` |
| `Sched_broken_overdraw.cfg` | A mandatory tranche is charged to a grant that cannot pay it | `NoOverdraw` |
| `Sched_broken_grant_fits.cfg` | A run returns GRANT for a unit that costs exactly what is left | `FragmentBound` |
| `Sched_broken_grant_early.cfg` | With nothing left, a run returns GRANT with 1 before it selects a unit | `NeedExact` |
| `Sched_broken_late_books.cfg` | The books are settled when the cursor reaches the app | `Settled` |
| `Sched_broken_stale_remainder.cfg` | A remainder passes to a worker whose unit does not fit it, and the turn stays in flight | `OpportunityCommits` |
| `Sched_broken_left_decides.cfg` | With nothing left, a run returns before the end of a turn that is due | `GrantOnlyFences` |
| `Sched_broken_observe_acts.cfg` | Every observation moves the source cursor | `ObserveIdempotent` |
| `Sched_broken_yield_no_poll.cfg` | No poll between a yield and the next turn | `PollDistance` |
| `Sched_broken_ack_at_entry.cfg` | The entry clears the stop flag and goes on | `StopWithinPoll` |
| `Sched_broken_turn_first.cfg` | The turn in flight resumes ahead of mandatory work | `MandatoryFirst` |
| `Sched_broken_hidden_cutoff.cfg` | An entry with a turn in flight does not observe | `ExpiredHolderNeverRuns` |
| `Sched_broken_cleanup_mandatory.cfg` | The cleanup of an ended process runs as mandatory tranches | `MandatoryPaidFor` |
| `Sched_broken_alarm_latest.cfg` | Opening a scope arms the alarm for that scope | `AlarmEarliest` |
| `Sched_broken_alarm_at_handout.cfg` | The alarm is armed before a hand-out only | `AlarmEarliest` |
| `Sched_broken_alarm_due.cfg` | A due scope stays in the set the alarm arms | `AlarmNeverPast` |
| `Sched_broken_credit_only.cfg` | A call that leaves nothing of its quantum ends the turn, whatever its result | `TurnEndCause` |
| `Sched_broken_period_return.cfg` | The unspent credit of a turn of an earlier period returns to the new allowance | `PeriodCap` |
| `Sched_broken_free_unit.cfg` | A unit that costs nothing | `StopHonored` |
| `Sched_broken_ordinary_first.cfg` | An ordinary tranche may run ahead of mandatory work, with a source that always has work | `ExpiryReclaimed` |
| `Sched_broken_service_first.cfg` | Ordinary service runs at every entry, ahead of the turn in flight | `AppProgress` |
| `Sched_broken_no_alternation.cfg` | An app turn is always preferred to a service turn | `SourceProgress` |
| `Sched_broken_host_absent.cfg` | `EnvOpportunity` is dropped: the host never calls again | `MarksRemoved` |
| `Sched_broken_stop_every_run.cfg` | `EnvOpportunity` is dropped: the host requests a stop before every run that has enough fuel | `AppProgress` |
| `Sched_broken_deadline_now.cfg` | `EnvOpportunity` is dropped: every deadline is the present | `AppProgress` |

**Exported traces.** A witness configuration states the negation of a scenario, as an invariant or as a temporal property, so that the checker's counterexample is a trace of it. The item adds `Sched_witness_<name>.cfg` rows, a line about them in the directory's README, and a Ruby tool that turns a counterexample into a file of actions, one a line. The traces are build outputs. Whether the installed checker writes a counterexample in a machine-readable form, or the tool parses its log, is checked by the item; this note has not verified it. There are four kinds of trace, and an M2 test treats each differently (RV H17).

| Kind | From | What the test requires of the engine |
|---|---|---|
| A scenario | A witness configuration of the correct model | Driven by the environment's actions of the trace, the engine takes the engine's actions of the trace, all of them and in order |
| A faulty engine, finite | The counterexample of a broken configuration that fails an invariant | Driven by the environment's actions, the engine departs from the trace at the faulty action, and the test names the action it took instead |
| A faulty engine, repeating | The counterexample of a broken configuration that fails a liveness property with the assumptions kept | Driven round the loop of the trace, the engine commits the unit that the trace never commits, within a number of rounds that the test states |
| A host that owes | The counterexample of a configuration that drops `EnvOpportunity` | The engine reproduces the trace: it commits nothing, and each result says so |

The scenarios, by name:

| Trace | Scenario |
|---|---|
| `grants`, `fault_at_grant_end`, `deadline_at_grant_end` | The first two review cases and R3 D3 |
| `cutoff_then_expiry`, `expiry_then_cutoff` | The third review case and its mirror |
| `yield_stop`, `yield_credit_left`, `stale_alarm`, `saved_turn_crosses_period` | A stop inside the yield loop; a turn that ends at a yield with credit left; an alarm that fires after the last poll; a saved turn whose credit returns to the deficit alone |
| `stop_at_zero_spend` | RV H1: a stop at the poll after an observation that follows a turn, with no fuel spent since the poll before; and a stop in single-step mode after a dispatch and before the first unit |
| `prefix_10` | RV H2: steps of 10 under a grant of 32 and under two of 16 |
| `remainder_too_small`, `sleep_at_turn_end` | RV H3 and H5 |
| `stop_at_grant_end` | RV H11: a request during the last unit of a grant; the next run is not stopped |
| `expiry_due_at_entry`, `scope_opened_in_handout` | RV H9 and H10 |
| `window_spill` | RV H6: an app below its cap in a period in which the host supplied the tested window |
| `churn`, `cleanup_at_cap` | The two cases of the G6 note |
| `expiry_paused`, `expiry_running`, `expiry_exhausted` | A scope that expires while its holder is paused, while it runs, and at a grant that is used up. Shared with the ownership model. |

### The ring model

`spec/tla/Ring.tla`: one ring, its producer, the engine's observation and tranche, the stop flag, and the life of the arenas. It is a small model of its own, because none of its state is the scheduler's.

| Part | Content |
|---|---|
| Variables | For each slot, whether its bytes are absent, partly written or complete; the published and released indices; the mark of the last observation; the loss count and the posts attempted; whether the sources are enabled, a handler is in progress, a transfer by hardware is outstanding, a copy of the engine pointer is held; who owns the arenas |
| Environment actions | `Write`, `Publish`, `Full`, `RequestStop`, `HandlerEnter`, `HandlerExit`, `TransferStart`, `TransferEnd` |
| Engine and port actions | `Observe`, `Read`, `Release`, `Disable`, `Abort`, `Confirm`, `ClearPointer`, `Init`, `HandOff` |
| Properties | `NoTornRead`: the engine reads only complete bytes. `NoReuse`: the producer writes no slot between the released and the published index. `LossExact`: posts attempted = records published + losses. `QuietAtHandOff`: after `Init` requires quiet, and after `HandOff`, no `Write`, `Publish`, `RequestStop` or transfer touches the arenas. |
| Broken configurations | `publish_first` fails `NoTornRead`. `release_early` fails `NoReuse`. `two_producers` fails `LossExact`. `handlers_only`, which waits for handlers and not for the hardware's transfer, and `stale_pointer` each fail `QuietAtHandOff`. |

It models orders of operations. The memory orders of the C atomics are checked by the queue test under ThreadSanitizer, and the index arithmetic by CBMC.

### spec/sched

One item aligns `spec/sched` with this note. Relation names are proposals.

1. **The books.** The stored status of an app goes. Forfeiture, sleep and retirement are settled after the observation that follows a turn and when an app loses its last ready process, and `verdict` reads the balances. A case with a period boundary between the end of a turn and the next dispatch, and a variant with the verdict at the cursor, which fires on `review_cap17`.
2. **A remainder passes only if the next step fits it**, for a process that waits, ends or is ended from outside. The `:kill` event takes the same path. `idle_resume` then has no instance: a resumed turn always runs a step.
3. **Rotation by cursor.** The tables `rot`, `leave` and `wake` state a cursor over the slots. With two processes the decisions are the ones the tables give.
4. **A turn that ends at a yield.** A worked case with the design's constants, and a variant in which a yield does not return the credit, firing `round_conservation`.
5. **A period overshoot of exactly Q.** `period_overspend` forbids more than Q. A case in which a boundary passes after a turn is dispatched and before its first step (tracker item `sched_forbids_overshoot_of_exactly_q`).
6. **The column `given` of `resume_credit` and of `expect_resume` is deleted.** No transition reads it.
7. **Single-step quanta.** A mode fact under which each quantum is the cost of the next step. The twin of the cut-invariance constraints must hold under it.
8. **The constraints that never fire** each get a case or a variant, or are deleted (tracker item `sched_constraints_never_fire`).
9. **The README and the table of design section 18** follow, with open findings 1 to 3 closed by the design sentences that close them.

## Tests M2 derives

Each test has a passing case and a seeded failure that shows the check ran. A seed is an edited input or a deliberately wrong worker or port that the test puts around the engine. None needs an option in the runtime's sources. M2's scripted workers can make and remove marks and open and close scopes with deadlines, so the mandatory queue, the set of deadlines and `arm` are exercised before the ownership milestone brings real scopes.

| Test | Passes when | Seeded failure |
|---|---|---|
| Conservation | Over random scripts of workers, mandatory work, grants from 0 to 64 and stop requests: after every run `spent` is at most the grant, and the sum of `spent` equals the sum of the accounts and the sum of the script's unit costs. This is the counting test for the funding rules. | A worker that reports one more fuel left than it had: the accounts differ from the script's costs |
| Exact need | Every GRANT return has `left` below `needed`, with nothing left as well. A next run with exactly `needed`, and no mandatory work arriving, commits one unit. | A next run with `needed` − 1 commits nothing and reports the same need |
| Opportunity | Over random scripts, every opportunity that follows a result with a wake time of zero commits a unit. The script of RV H3 returns IDLE from its first run, with the period as its wake time. | The three hosts of RV H4: no unit commits, and every result reports a wake time of zero and the reason |
| Turn results | The three cases of G1R H1: the turn ended with 112 returned; in flight with 112; in flight with 113 and 2 needed | The first program with its `YIELD` replaced by `NOP`: the turn stays in flight |
| The books | A cap of 17 and steps of 16: after the first step the verdict is asleep, the deficit is given up, the run returns IDLE, and after the boundary the app enters a new round. The same with the boundary at the observation after the turn: the deficit is kept. | A cap of 32: the second step runs in the same period |
| Poll on every path | `YIELD`, `JMP −3` with a stop requested at each poll in turn: no unit commits after the request. Over random scripts with the request made inside a step: at most `POLL` fuel is spent after it. | A script built to spend exactly `POLL` after the request, checked against `POLL` − 1 |
| Stop consumed | A stop requested after the last poll of a run that returns GRANT: the next run is not stopped. One requested between runs: the next run returns STOP at its first poll with nothing spent, and the run after it proceeds. | A request made inside the first poll of the next run: that run returns STOP |
| Mandatory first | A grant of 16 whose last step costs 16 and ends a process with marks owing tranches of 6, 6 and 4: GRANT with 16 spent, 6 needed and a wake time of zero; the next run of 16 runs the three tranches before any step, and they are added to the app's mandatory account | The same process with no mark: the next run begins with a step |
| The first review case | The table of [the review cases](#a-period-allowance-of-32-in-two-grants-of-16), run for 64 periods: one step and at least one tranche in every period. With a service cap of 16: run 2 returns IDLE. | Grants of 15: no step ever, and every return needs 16 |
| Mandatory work at a used-up grant | A scope that an observation after a turn makes due, with nothing left: GRANT with the cost of `Expire`, a wake time of zero, and no unit before it in the next run | The same with fuel left for the tranche: it runs in the same run |
| Common prefix | Steps of 10 and random scripts, a constant clock, no posts: under one grant, every grant size from 16 to 64 and single-step mode, the units and decisions are prefixes of those of an unbounded grant, and two schedules that have spent the same fuel at a GRANT return have equal snapshots | A clock that crosses a period boundary at one cut: the sequences part, and each replays identically |
| Replay | One schedule run twice writes two identical traces, on the simulator and, in M2.7, on QEMU. A stop requested at every poll of a run in turn, in both modes, the script of RV H1 included: the replay of each trace writes the same bytes. | One clock answer changed: the traces differ from that record on. A stop injected one poll later: they differ at the `stop` record. |
| Trace reader | Each refusal of design section 17 is given by a valid trace with one edit, with the position of the record. The independent decoder reads every trace of the suite to the same fields. The binary and text readers have fuzz targets, replayed in the gate. | The unedited trace is accepted |
| Alarm | The alarm is armed once before the first hand-out and disarmed once before the return, and is not called in a run that hands out nothing, counted. A scope due at entry, in single-step mode: `Expire` commits in that run and the port is never given a time at or before the engine's clock value. A scope opened in the middle of a hand-out: the port is called inside that unit. | A port that never fires: the run goes on to the end of its grant |
| Clock | A port whose clock steps back, or reads above 2⁶³: the clock values in the engine's decisions never decrease and stay below it. A reading several periods later restores the allowances once. | The port's raw readings, checked the same way, do decrease |
| Service turns | A source that always has work and a busy app alternate turns; three such sources each lead one service turn in three; service fuel in a period stays within the cap plus one turn | With no cap configured, the same run spends more service fuel than that |
| Own work, own fuel | A parent that spawns a child that returns at once, beside a busy app: the busy app's fuel in every round is what it gets alone, to within 15; the mandatory account of the parent's app stays at zero; the cleanup and the clearing are in its steps account. A cleanup that meets a used-up allowance resumes in the next period, and the slot takes no process before. | A child that makes one mark in each life: the mandatory account grows by one tranche a life |
| Queue | A producer stepped against observations and tranches at every interleaving point: an observation admits exactly the records published before it; a slot is written again only after its release; a full ring refuses and counts one loss; indices started near 2³² wrap. The same under ThreadSanitizer with a producer thread. | One post more than the capacity returns false |
| Refusals of `smlm_init` | For each rule, a valid setup with one edit is refused with that code and the arenas are untouched, an `out`, a configuration, a port structure and a descriptor array inside an arena included. Two edits report the earlier rule. | The valid setup is accepted |
| Opaque engine | Code that reads a member of `smlm_engine_t` does not compile ([negative compile test](../style.md#negative-compile-tests)) | The same code using the interface compiles |
| Chokepoints | Build checks: only the observation calls `port.now` and loads a published index or a loss count; only the poll and the return path touch the stop flag; only `arm` and the return path call `port.alarm` | A source file that loads the stop flag elsewhere fails the check |
| Model traces | The four kinds of exported trace, each as its row under [Exported traces](#the-scheduler-model) requires | For a scenario: one engine action of the trace edited, and the test reports the first difference |
| Counting | Per run: one `now` call per observation; one atomic exchange per return and none per poll; no call of a worker with a quantum of zero when what is left and the credit are both at least `MAXSTEP`; outside trace builds no copy of a record before its tranche | A test port whose `now` the harness calls once more itself: the count is one too many |

The suites run in single-step mode as well as in their own, and under ASan and UBSan.

**A port test, with M2.5 and M2.6.** The host loop with a requester that makes a condition visible, requests a stop and rings the doorbell, placed at each point of the loop in turn: the loop never sleeps with the condition unseen. Seed: a requester that leaves out the doorbell, placed after the loop's check of its conditions: the loop sleeps.

**Costs.** A hand-out costs one load of the stop flag and the arithmetic on three counters. A turn costs one clock reading, one read of each queue's two words, one dispatch and at most two askings. A run costs one observation, at most two alarm calls beyond those its scopes cause, and one atomic exchange. Nothing is allocated. A record is copied once, by the handler that posts it, and the tranche that consumes it reads it in the ring; a trace build copies it once more, into the trace.

## Where the design records this

| Section | What it holds |
|---|---|
| 3 | The runtime keeps the last clock reading, not a clock. Arenas by memory class at startup. All engine state is in the arenas. |
| 11 | Four kinds of point. The engine loop: workers, the price before the payment, `settle`, the results, polls and single-step mode. `POLL` from R and the cost floor. Observation, intakes and the three properties. The rotations, the books and `dispatch`. The two classes of service work, mandatory work and what an app pays in its own turns, service turns and alternation, the funding rules, what the host owes and the planning test. The cost rows for zero fill, clearing, cleanup and mandatory tranches. The guarantees table. |
| 13 | A scope is due by comparison with the clock; the step that opens or closes a scope moves the alarm; ending the holder of a due scope is the first work after the observation |
| 14 | The types, with `poll` in the port; the refusals of `smlm_init`; who owns the memory; the results of a run in their order; the port's calls; the clock; the alarm; the three words of a ring; the host loop; quiet; a host `post` observes |
| 16 | The stop bound `POLL` × R + B + E, with B and E from the configuration |
| 17 | Single-step mode in every profile. The trace format with its field rules, the reader's refusals, replay with the stop at its poll, and what the evaluator's projection checks. |
| 20 | The G2 row names what the gate settles and the review of this note |
| Appendix B | The stop flag follows Chez Scheme's one pending flag, with the revision that was read |

Sections 13 and 16 and Appendix B are other gates' subjects. Each edit there is the smallest that keeps the document from contradicting section 11.

## What other gates own

| Gate | Fixed here | What this note asks of it |
|---|---|---|
| G1, next revision | The engine uses the interpreter's four results and its zero quantum | Two sentences. For every instruction family, the cost of a ready process's pending step does not change until the step commits. And "the engine loop" where the note says `run_turn`. The sentence of design section 9, "A slot machine", on the cost as a constant of the step is FS section 9's and goes with them. |
| G3 | A process clears its frame stack in its own turns before its first instruction; the scheduler needs no rule for it | Nothing. With G6: whether a high-water mark shortens the clearing. |
| G6 | A slot is one worker whatever it does; a process becomes ready only by a unit or a host call; `post` observes; the two model cases are in the scheduler model | The G6 note, "Detachment" and the first row of "Who pays", names the observation as what detaches the holder of an expired scope. Under design section 11 it is the `Expire` tranche, a unit of mandatory work. The unit that wakes a process whose wait timed out is a firing, as that note has it. The cost of removing a region mark. |
| G7a | An import's result is an intake taken at the crossing, with a record of its own | The cost floor for imports: the declared longest duration, in cycles, over R is at most the declared step. |
| G7b | The alarm arms the earliest scope deadline later than `now`; a scope is due by comparison; `Expire` and `RemoveMark` are mandatory units; the ring and its three words; quiet | The intake for every word an interrupt handler writes that a decision uses: the done flag, the status and the overflow flag of the transfer records and the bytes delivered, each read once and recorded, with the scan after an overflow as an intake of its own. The set of deadlines ordered by deadline and then by scope identity. `arm` in the steps that open and close a scope, inside their cost, and the costs of `Expire` and of removing a scope mark. For each driver, how quiet is confirmed in both directions. The ownership model accepts the three expiry traces. Cache-line alignment of the `dma` arena. |
| G8a | The inequality of the planning test; `load` carries the policy in a trace | `smlm_load` refuses an image that shares a byte with an arena, and a duration of 2⁶² ticks or more. The window and the number of grants as facts of the board description. The mandatory fuel of a halt of each app, and B and E for the configuration, in the planning report. |
| G8b | The ring carries fixed-size records; `wake` is the earliest wake source; a requester rings the doorbell | `smlm_event_t` with members of fixed width and no padding. The records of a host's posts and takes. What `smlm_health` reports of an engine that has not run since its last observation. Classes of engine fault. |

## Questions for the owner

Two decisions here touch what the working agreement keeps for the owner. Each has a recommendation. Neither is the gate's to decide.

1. **What is mandatory work, and what "never deferred" promises.** The design promised that loan expiry, stop handling and process teardown are never deferred, never wait for an app's fuel, and are paid from the host's grant. Two findings show that the promise cannot stand as written, and restating a commitment about retirement is the owner's.

   The first is R3 D3: when a grant is used up, mandatory work cannot both be done and be paid for. The second is RV H15, with the same case in the reviews of the G3 and G6 notes: work that is mandatory is paid ahead of every other app and outside the allowance of the app that causes it, and the number of process slots does not bound how often a slot's process ends in a period. Take an app that spawns a child that returns at once and spends 5 fuel a round on it, an illustrative figure. If the whole end is mandatory, each round makes the engine spend the child's cleanup and the clearing of its stack, 19 and 216 fuel for a process of the envelope (G6 note, "Who pays"), so an app with a cap of 4,096 can cause some 190,000 fuel of mandatory work in a period, ahead of everyone.

   - *Option A, recommended, and what design sections 11 and 12 and the G3 and G6 notes carry.* Mandatory work is what somebody outside the app waits for and what the app has already paid to set up: ending the holder of a due scope, and removing the marks of an ended process, which returns its loans. It is recognized at once, nothing overtakes it, it is paid from grants, and it stays pending across a return when the grant is used up, with the host told. The cleanup of an ended process and the clearing of a stack are the app's own work, in its own turns. The promise becomes: what another party waits for never waits for an app's fuel; what an ended process held of its own app's is released at that app's pace, a period later for an app that has used its cap, and `smlm_stop` completes at that pace. What one app can make the others wait for is then at most twice the marks its instructions made.
   - *Option B.* The whole end of a process stays mandatory, as the promise was written. It keeps the release of everything an ended process held independent of its app's fuel. Its interference bound is the figure above, so it needs a limit on process ends per period, a new manifest key, or the acceptance of that figure. It reverses the rule of section 12 and of the G6 note.
   - *Option C, with either.* A declared overdraw: a run may spend a configured amount beyond its grant on mandatory work. The host's bound on a call becomes the grant plus the amount, a second account and its exhaustion rule are added, and beyond the amount the rule of option A applies anyway. The review recommends against it, as this note does.

   The engine loop and the scheduler model are the same under A and B: the difference is which work the mandatory queue holds. The answer is needed before G6's cleanup is built, not before M2.

2. **Replay traces start at initialization only, in 0.1.** The design says a replay trace starts at boot or at a complete checkpoint. A checkpoint needs a snapshot of the whole engine that can be loaded on another host, and none is defined: the arenas hold native addresses. RV H1 and H14 show how much such a snapshot must hold beyond the arenas. A fuel count does not identify the scheduler's state, so the snapshot must be taken at an intake and hold the saved turn, the books and the cursors as they are there. And it must hold what the engine has not yet read: records published and not admitted, the loss counts, the stop flag, the state of every transfer the hardware has in progress and the bytes it will deliver.
   - *Option A, recommended, as the review does.* 0.1 records from `smlm_init`. The release's replay gate uses such a trace. A checkpoint start is later work.
   - *Option B.* Define an address-free snapshot at the firmware integration gate and let a trace start from it. It is needed only if a board run that must be replayed is too long to record from its start, which a measurement of the trace's volume on the board would show (tracker item `trace_volume_on_board`).

   The design keeps its sentence that a trace starts at boot or at a complete checkpoint, and section 17 says that no checkpoint is defined.

These decisions change text or interfaces without touching scope, and are listed so that the owner sees them:

- The return of `smlm_run` consumes a stop request, whatever its reason, and the engine clears the flag; the host has no call for it.
- The check of a configuration against the host's window is a planning test and promises no capacity.
- A duration starts at the engine's clock value, so a timeout can be early by the age of that reading, at most a turn and the mandatory work after it. The sentence that a timeout is never early holds of the rounding only.
- Service work has two classes. The deferrable class is deleted.
- A rotation is a cursor over slots. A process that becomes ready does not join the back of a queue.
- An app's books are settled when its turn ends, not when the ring cursor next reaches it, and a remainder passes to a process only if its step fits.
- The holder of an expired scope is ended by the first unit after the observation, a mandatory tranche, not by the observation itself.
- `port.poll` exists in trace builds. `smlm_post_isr` takes an engine and a queue number, counts no loss for an unknown queue, and `smlm_port_queue_t` is deleted.
- A host endpoint's `post` makes an observation.

## Plan wording

Edits to the implementation plan that follow from this note. The plan is not changed here.

- **G2** is size L and is four items: this note, the scheduler model, the ring model, the alignment of `spec/sched`.
- **M2.1** returns the result of this note and validates arenas by the six refusals. `smlm_post_isr` takes the engine and a queue number. The port structure has `poll`.
- **M2.2** is size L and is split before work starts. Its synthetic processes are workers: scripts of unit costs, yields, waits and ends, of marks and of scopes with deadlines. It includes the books, the cursors and `settle`.
- **M2.3**: "the three classes" becomes two; "the ordinary budget, rotation between sources" becomes service turns that alternate with app turns, a service cap per period, and sources under a cursor. The mandatory queue is fed by the scripted marks and scopes.
- **M2.5** adds the reader of traces with its refusals, the independent decoder, the two fuzz targets, and the replay of a stop through `port.poll`.
- **M2.6**: the stop flag is set by the alarm's handler and cleared by the return of `smlm_run`. The alarm is armed by the engine. The ring has its three words. The port makes the arenas quiet at reset.
- **M2.9**: "fuel and debt arithmetic" becomes fuel arithmetic. No debt exists.
- **B1.3** adds the worst cycles of each instruction of the slice, B and E with their figures per app and per queue, the port's `now` and `alarm`, and the longest time between two observations.

## Answers to the external review

The review is `records:reviews/2026-12-16-gpt-6.3-astra-g2.md@47a49e9`. Its verdict is another draft, keeping grants, turn credit, worker quanta, charging before execution, the saved turn and the priority of mandatory work. Each finding is taken as a claim and checked against the rules it read. Every counterexample holds against those rules. Where a suggested change is declined in part, the row says why.

| Finding | Answer |
|---|---|
| **C1.** Arena abandonment permits access by an old DMA transfer | Right. One contract, quiet, for initialization, reuse, hand-off and loss to sleep, with hardware transfers in both directions, publishers on every core, the alarm and stale pointers; a host that cannot reach it keeps the memory. [Quiet](#quiet), design section 14, `QuietAtHandOff` in the ring model. How each driver confirms quiet goes to G7b. |
| **H1.** Replaying a STOP as a shorter grant changes state | Right. The special case is deleted. A stop is recorded with the number of its poll and requested from `port.poll`; every run keeps its grant and every record is compared. [Replay](#replay), design section 17. |
| **H2.** The partition property is false with a constant clock | Right. The property is stated of the fuel spent, as a common prefix, and the single-step statement is separate. [Common prefix](#common-prefix); `GrantOnlyFences`, `ObserveIdempotent`. |
| **H3.** A sufficient grant can commit nothing | Right. A remainder passes only to a worker whose unit fits it, so a turn in flight can always run, and the fuel needed is always the cost of a unit that was priced. [The books](#the-books), [Progress](#progress); `Settled`, `OpportunityCommits`, `NeedExact`. The exact need is conditional on no mandatory work arriving, as the review asks. |
| **H4.** The host obligations admit starvation | Right. The obligation is stated in opportunities, in the design and as `EnvOpportunity`, with a witness that it is satisfiable; a ready worker has its unit by construction. The three starving hosts are traces the engine must reproduce. |
| **H5.** Sleep and forfeiture happen too late | Right. The books are settled when they change, no status is stored, and the wake time follows from the balances. [The books](#the-books). An app that loses its last ready worker outside its turn settles there. |
| **H6.** The window check does not guarantee capacity | Right. The check is a planning test and the guarantee is removed. It adds Q for the turn in flight at a boundary, applies only to capped configurations, and says when it does not apply. [No promise of capacity](#no-promise-of-capacity). The removal is listed for the owner. |
| **H7.** The mandatory queue does not obey the worker interface | Right. It debits the grant alone, holds no turn, and its tranches are added to their accounts as they commit; every worker adds its units to their accounts, and the loop reconciles only `left` and a credit. [Mandatory work](#mandatory-work). |
| **H8.** Equal inputs can give different decisions | Right. Every collection has an order by identity and an initial state, and rotations are cursors, so no order of becoming ready exists. The review suggests a tie-break for simultaneous wakeups; none is needed, because an observation wakes no process. [State](#state), [The books](#the-books). |
| **H9.** An expired alarm can prevent its own cleanup | Right. A due scope is not in the set the alarm arms, expiry is a tranche that takes the scope out once, and a process joins the queue once, so nested and repeated expiries need no rule. [The alarm](#the-alarm), [Mandatory work](#mandatory-work); `AlarmNeverPast`. |
| **H10.** The alarm update can miss a deadline by two poll intervals | Right. `arm` is part of the step that opens or closes a scope, inside its cost, and the model advances the clock between units. [The alarm](#the-alarm); `AlarmEarliest`. |
| **H11.** Stop acknowledgment and sleeping are not a complete protocol | Right. Every return consumes the request, so `StopHonored` needs no host. A requester rings the doorbell, and a wake time is stale once the host has called the engine. [Stop](#stop), design section 14. |
| **H12.** The cycle inequality omits work | Right. The interval is defined with its entry and return paths, B and E are functions of the configuration that the planning report evaluates, work in proportion to what is due is moved into units, and the bound is called measured. [POLL and the cost floor](#poll-and-the-cost-floor), design section 16. |
| **H13.** The ring's publication and reuse protocol is incomplete | Right. Three words with their writer, reader and orders; one producer at a time across cores; the point of release. [The queues](#the-queues), design section 14, the ring model. |
| **H14.** Replay omits externally determined state | Right for what G2 owns: the loss count is read at the observation, `load` carries the policy, results of host calls are compared outputs. The rule for everything else an interrupt writes is stated in design sections 11 and 14, and the intakes for transfer records and device bytes are handed to G7b with it. |
| **H15.** Mandatory work has no interference bound | Right. Only the removal of marks and the expiry of a scope are mandatory, each answering to an instruction the app paid for; cleanup and clearing are the app's own turns; a slot is unusable until its cleanup is paid and a process runs nothing before its stack is clear. [Mandatory work](#mandatory-work); `MandatoryPaidFor`. A teardown hands a transfer to quarantine without waiting, in section 12. The narrowing of the promise is question 1. |
| **H16.** The trace format is insufficient for a bounded reader | Right. Fixed-width little-endian fields written one by one, one length per kind, no per-queue array, refusals, a bound on replay work, an independent decoder and fuzz targets, and the sink as a deployment decision. [The trace](#the-trace), design section 17. |
| **H17.** The model cannot supply implementation traces | Right. Exported traces use the engine's constants divided by 8, every action has a stated observation on the engine, with `port.poll` for polls, and four kinds of trace are told apart. [The scheduler model](#the-scheduler-model). The review offers constrained runs with the engine's constants as an alternative; the scale is exact and keeps one model. |
| **H18.** Temporal checks have gaps and can pass vacuously | Right. Finite time, a measure for each eventuality, a witness row for each liveness property, the true clock as the reference of `ExpiredHolderNeverRuns`, a broken configuration for every property, and the review's traces as scenarios. |
| **M1.** Alternation does not give half the fuel or service within a turn | Right. The two claims are deleted. The promise is alternation, rotation and a bound in turns. [Service turns](#service-turns). |
| **M2.** Single-step mode is not completely specified | Right. The quantum is the price the pass has just made, asked afresh after a dispatch, a pass and a yield; no pass only asks. [Single-step mode](#single-step-mode). |
| **M3.** Rounding up does not give a minimum elapsed timeout | Right. A duration starts at the last observation and the promise says so; durations and the clock have ranges that make every addition safe. The health report needs no conversion to milliseconds: its times are clock values (section 12). [The clock](#the-clock). |
| **M4.** Memory ownership at initialization is incomplete | Right. Overlap with the borrowed inputs and `*out` is refused, the arena's storage and the image bytes have stated rules, and required sizes add without padding. [Who owns the arenas](#who-owns-the-arenas). The refusal of an overlapping image goes to G8a. |
| **M5.** Intake coordinates disagree with the trace | Right. One scheme: the position identifies, and run, poll and fuel are compared; the header stores a sequence number and the fuel count; the idle example is corrected; conservation is stated of totals. [Observation](#observation). |
| **M6.** Replaying the VM is not an independent check | Right. The projection checks the computation, each supplied outcome has a named oracle, and every argument a process produces is compared. [What the evaluator is compared on](#what-the-evaluator-is-compared-on). |
| **M7.** Lifecycle and result precedence disagree | Right. No state of the engine has a result of its own: the loop's order decides before `smlm_start`, and an engine whose apps have stopped is idle when nothing is left. Sources are not ready before start. Design section 14, "Running". |
| **L1.** Overstated statements | Right. The words written from outside are listed; a turn ends with `MAXSTEP` or more of credit and a ready process only at a yield; the count of polls in the yield example is gone; an unknown queue counts no loss in both documents. The note describes the rules as they are. |
| **L2.** The Chez reference points at two revisions | Right. Appendix B says which revision the links are and which one the pending flag was read in. |
| **Section 5.** The hand checks | The first case states its service cap and what a cap of 16 changes. The expiry case states that a physical alarm may give STOP. The mirrored loan states its next entry. 900 cycles at R = 56 is 17 and is split; the sentence of FS that says otherwise is wrong, and the study is a record that is not edited. |
| **Cuts 1 to 3, 6, 7.** | Taken: no replay of a stop as a grant; grants as the only supply; one stop word and one function for the earliest deadline; the common prefix throughout; replay from initialization is option A of question 2. |
| **Cut 4.** Remove the deferrable class | Taken. |
| **Cut 5.** One settlement operation | Taken as `settle` with the end of a turn, and the books. `dispatch` and `observe` stay separate because one lends and the other reads. |
| **Cut 8.** Do not repeat the loop, the declarations and the guarantees in two places | Taken. The listings and the C types are in the design only. |
| **Section 7.** Tracker items and readiness | The list below. The blockers named are answered in the design text; the models and `spec/sched` follow as their own items. |

## Tracker items

Found while writing this note and not settled by it. None is filed here.

1. `g2_engine_ports_scheduling`, update: the note is revised after the review and waits for the owner's answers to the two questions above. Verdicts: `clear_stack_in_own_turns` adopted in the design, untested until the model's `churn` configuration; `detach_then_meter` and `one_attention_word` adopted, untested; `zero_to_high_water` belongs with G6 and G3. New idea `stop_consumed_by_return`, untested: every return of `smlm_run` clears the stop flag, so a request needs no host call to be honored; `StopHonored` under engine fairness alone settles it.
2. `sched_tla_model`, update, high: the model as [The scheduler model](#the-scheduler-model) specifies it: `Decide` as one operator, finite time, the exact scale for exported traces, `EnvOpportunity`, 23 properties, a witness row for each liveness property, 26 broken configurations, four kinds of exported trace, the review's counterexamples and the two cases of the G6 note as scenarios.
3. New, `ring_tla_model`, area `spec`, medium: `spec/tla/Ring.tla` as [The ring model](#the-ring-model) specifies it, before M2.6.
4. `sched_spec_lags_g2`, update, high: the nine points of [spec/sched](#specsched), of which the books, the remainder rule and the rotation by cursor change rules and not only cases.
5. `stop_interval_fits_target`, update: the bound is `POLL` × R + B + E with B and E functions of the configuration; B1.3 measures their constants and the figures per app and per queue, and the port's functions. A path of 900 cycles costs 17 at R = 56, against the sentence of FS section 7.
6. New, `observation_gap_on_board`, area `performance`, medium, idea untested: the longest time between two observations on the E8 is short enough that a timeout started from the last observation is early by less than its tolerance; B1.3's measurement of that gap settles it, and the planning report states the figure.
7. New, `trace_volume_on_board`, area `performance`, low, idea untested: a replay trace of the four-app load is small enough per second to record a board run from initialization; a measurement at the first board checkpoint with a trace build settles it and bears on question 2.
8. `trace_spec_for_evaluator`, update: the format has fixed layouts and a reader with refusals from M2.5; the independent decoder and the two fuzz targets land with it.
9. `event_record_stopgap`, update: the stopgap record has members of fixed width and no padding, and a trace writes it field by field.
10. `padding_work_cost_rows`, update: the cost profile of design section 11 names zero fill and padding scan with bulk movement; the rows of `spec/isa` remain for M7.5.
11. `g8b_firmware_integration`, update: `drop_deferrable_class` is implemented; and the four points of [What other gates own](#what-other-gates-own).
12. `g7b_asynchronous_ownership`, update: the points of the same table, of which the intake for interrupt-written words and the confirmation of quiet in both directions are the review's H14 and C1.
13. `g7a_devices_handles`, update: the cost floor applies to imports.
14. `g8a_admission_activation`, update: the refusals of `smlm_load` for an overlapping image and an over-long duration; the facts and figures of the planning test.
15. `g6_messaging`, update: the sentence and the row of the G6 note that name the observation as what detaches an expired holder; the cost of removing a region mark.
16. `g1_execution_contract`, update: the two sentences for its next revision, and the sentence of section 9 from FS.
17. New, `design_rows_after_g2`, area `project`, low: design section 18, "Fuel-partition invariance", and its table rows for `spec/sched` and the scheduler model name the properties and the lag as they were before this note; Appendix A, rows N12 and N13, says that service work has three classes. Align them with the model item.
18. `scheduler_state_placement`, `poll_boundary_overhead`, `fuel_check_fast_path_cost`: unchanged. The one atomic exchange is on the return path, not at a poll, and the asking of a cost after a dispatch can be skipped; the bench of the second item counts both.
19. `runtime/include/smlmicro.h` lags this note: the four types, `poll` in the port, the two typedefs, the signature of `smlm_post_isr`, the constants. Belongs to M2.1. Closes `arena_descriptor_members` and `enum_width_at_c_boundary`.
20. Whether the installed TLC writes counterexamples in a machine-readable form is unverified. The model item checks it and records the version in the plan's toolchain table.
