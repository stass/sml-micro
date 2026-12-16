# G2 · Engine, ports and scheduling

This note settles gate G2 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M2. It fixes what one call of `smlm_run` does, how fuel is shared between apps and the engine's own work, and what the engine asks of a port and of its clock, so that M2 can be built and the scheduler model written from [design](../design/README.md) sections 3, 11, 14 and 17, `spec/sched` and this note.

The rules, the listings of the engine loop and the C declarations are in the design and are not repeated here. This note gives the transition system they form, the argument for each property with the model property that checks it, the counterexamples that the rules are built against, the alternatives that were rejected, and what the TLA+ models, `spec/sched` and the M2 tests take from them.

It builds on [gate G1](g1-execution-contract.md). The interpreter's four results, its exact fuel needed and its rule that no fuel is kept between calls are used as given. [What other gates own](#what-other-gates-own) lists what this note needs from the other gates.

The note has two external reviews: `records:reviews/2026-12-16-gpt-6.3-astra-g2.md@47a49e9`, called RV below, and `records:reviews/2026-12-16-gpt-6.3-astra-g2-round2.md@4a0894a`, called RV2. [Answers to the external review](#answers-to-the-external-review) and [Answers to the external review, round 2](#answers-to-the-external-review-round-2) map each finding to the section that answers it. Two points are the owner's and are put at the end. The gate stays open until the owner has answered them and the models and `spec/sched` are aligned.

## Questions and evidence

Design section 20 and the tracker item `g2_engine_ports_scheduling` list the questions. The findings behind them are cited by path and commit in the records repository: R2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, R3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`, G1R is the external review of the G1 note, `records:reviews/2026-12-15-gpt-6.3-astra-g1.md@e8da783`, and FS is the study of fuel accounting in other runtimes, `records:studies/2026-12-16-fuel-accounting.md@e6a4038`.

| Question | Source | Answered in |
|---|---|---|
| What a run returns, and which results end a turn or suspend it | G1R H1; RV H3, H7 | [The transition system](#the-transition-system) |
| Decisions that do not depend on where a call of a worker begins or ends | RV2 H1, H8, cut 3 | [The rule](#the-rule), [Call boundaries](#call-boundaries) |
| A stop check on every path, a yield loop included | G1R H2; R2 N11 | [Stop](#stop) |
| A turn that ends at `YIELD` with credit left; quanta when every step is paused | G1 note | [Transitions](#transitions), [Single-step mode](#single-step-mode) |
| Grants too small for a step; usable fragments; what the host owes | R3 D4; R2 N14; RV H2 to H4, H6; RV2 H4 to H6 | [Progress](#progress), [Common prefix](#common-prefix), [Interference and capacity](#interference-and-capacity) |
| What is mandatory work, how it is funded when a grant is exhausted, and what a halt does at once | R3 D3; R2 N13; RV H7, H9, H15; RV2 H10, H13, M1; the G3 and G6 notes | [Mandatory work](#mandatory-work) |
| The service classes, their guarantees and rotation | R2 N13; R3 D4; RV H8, M1; RV2 H3, H7 | [Service turns](#service-turns), [The books](#the-books) |
| The books of an app: sleep, retirement and forfeiture | RV H5; RV2 H2 | [The books](#the-books) |
| Where an observation happens, an idle engine, a host call and an import included | R3 D2; R2 N14; RV M5; RV2 H5, L1; the G6 note | [Observation](#observation) |
| The three replay properties; whether a cutoff is an observation point | R3 D1; R2 N14; RV H1, H2, H14; RV2 H12 | [Replay](#replay), [Common prefix](#common-prefix) |
| Publication and consumption of a stop | R2 N11; RV H11; RV2 M4, M7 | [Stop](#stop) |
| One alarm for several deadlines | R3 D6; RV H9, H10; RV2 H8, H9 | [The alarm](#the-alarm) |
| The clock contract | R3 P4, 6.1; R2 section 4; RV M3; RV2 M5 | [The clock](#the-clock) |
| The poll interval against the 10 µs target | R3 D5; FS sections 6 to 9; RV H12; RV2 H9 | [POLL and the cost floor](#poll-and-the-cost-floor) |
| Arena placement and ownership; the queues; quiescence | R2 N32, N35; R3 P4, 3.1; RV C1, H13, M4; RV2 H11, M6 | [Memory and the port](#memory-and-the-port) |
| The format of the replay trace and the limits of its reader | R2 N15; RV H16; RV2 H14, H15 | [The trace](#the-trace) |
| What part of a VM trace the evaluator is compared on | R3 G5; RV M6 | [What the evaluator is compared on](#what-the-evaluator-is-compared-on) |
| A model that proves progress as well as accounting, and can hand its traces to the engine | R2 F07; RV H17, H18; RV2 H6, H16, H17, M7 | [The models](#the-models) |

## What exists

No engine, scheduler or port exists. `runtime/include/smlmicro.h` declares the interface of design section 14 and leaves four types incomplete for this gate. `spec/sched` explores turn, round and period accounting for two apps, with no host grant that limits steps, no service work, no clock and no turn that ends at `YIELD`, and it makes the verdict on an app when the ring cursor reaches it. `spec/tla` holds the runner and two smoke models.

## The construction

**The engine is a deterministic transition system. One rule selects its next unit after every unit, from the saved state alone, and a hand-out of fuel only runs that sequence faster.** Five statements carry it, and every answer below follows from them.

1. **One agenda.** The engine's work is a sequence of *units*. A unit costs between 1 and `MAXSTEP` fuel, its cost is known before it runs, and it runs only when its whole cost fits what the run has left. The next unit is selected from the saved state, priced, and then paid or refused. A grant decides how many units a run commits, and enters no other decision.

2. **One rule, applied after every unit.** The rule reads no grant, no quantum and no mode. A call of a worker goes on to a further unit only where the rule would select that unit next, so where the calls fall changes nothing: single-step mode, in which every call is one unit, is the definition, and a longer call is the same sequence.

3. **One intake.** The engine takes in the outside world at an *intake* and nowhere else: the arguments of a host call, the clock and the queue marks at an observation, the stop flag at a poll, and the result of an import at its crossing. Between two intakes the engine is a function of its state. An observation reads and does nothing else, and it follows units: the engine does not read the clock twice with nothing run in between.

4. **One hint.** The stop flag means "return to the host". A poll that finds it set returns, and the exchange on the return path of `smlm_run`, whatever the reason of the return, consumes the request.

5. **Derived state.** Being ready, being due, being eligible, asleep or retired, and being runnable are predicates on the state, not records of something that happened. What must be stored changes in one place: a cursor and the kind that ran last change when a unit commits, the worker of a turn when the turn is judged, the books of an app when its turn has ended.

What disappears under this construction:

- **A decision that depends on where a call ended.** A turn is judged when it is next, on the state it then finds. Whatever mandatory tranches did to its worker in between, in one call or in five, leaves no trace but that state.
- **A slot that stops being ready because something ended it.** An ended slot is a ready worker with its cleanup pending, so an end takes no turn from its worker and no ready process from its app, and an app's books need a verdict only when its own turn ends.
- **A cursor that moves for a holder that did not run, and the question of whether a worker "committed in this turn".** A cursor stands just past the last holder that committed a unit, because the unit puts it there.
- **A cost the engine keeps.** A cost is the worker's answer for the state it was asked in, used in the pass that follows the call and asked again after anything else.
- **A clock reading with no unit before it**, and with it a deadline that passes between an entry and its first poll.
- **Work in a paid instruction in proportion to the processes of its app.** A halt is one change of the app's state. The ends of its processes are tranches.
- **A numbering of polls.** No two polls of a run share the fuel the run had spent, so that fuel names the poll.
- **The loss count of a ring as an intake.** No decision reads it, so an observation does not, and a replay has nothing to reproduce.
- **A scale between the model and the engine.** Exhaustive configurations use small constants and export nothing. Witness configurations use the design's constants and a script.
- **A fund for mandatory work, and "deferred" as one of its states.** A fault is the outcome of a step that was paid for. What follows it is units at the head of the agenda.
- **Rules of their own for service work, and a third class of it.** A source is a worker with the interpreter's contract, ordinary service work takes turns as an app does, and nothing needs a class below ordinary.
- **The fuel needed as a lower bound.** The next unit is always priced before a run returns for want of fuel, so the fuel needed is its exact cost in the returned state.
- **A run that says "runnable" and then runs nothing.** A turn that is next can always run a unit, so a sufficient grant always commits one.
- **An order of becoming ready.** A rotation is a cursor over a fixed order of identities, and each source has one order for its pending work. Nothing joins a queue, so simultaneous wakeups and simultaneous timers have no order to be given.
- **Work at an observation in proportion to what is due.** A scope is due when its deadline is at or before the engine's clock value. Nothing is enqueued, so the uncharged work of an observation does not grow with the number of deadlines.
- **A deadline that stops the work that answers it.** A due scope is never armed.
- **The replay of a stop as a shorter grant, and an acknowledgment call.**
- **A promise of capacity that the engine cannot keep.**

## The transition system

Design section 11 gives the listings: `smlm_run`, `settle`, the end of a turn, `dispatch`, `observe`. This section names the state they act on and the transitions they make, in the vocabulary the scheduler model uses.

### State

| Variable | Initial value | Changed by |
|---|---|---|
| `now`, and the period it lies in | 0 | `Observe` |
| Whether a unit has committed since the last observation | No | `Unit`, `Observe` |
| The stop flag | Clear | A requester sets it. The exchange of a `Return` clears it. |
| `left`, the fuel the run has | The grant, at `Enter` | `Unit` |
| The turn in flight: owner, worker, credit, the period of its dispatch | None | `Dispatch`, `Unit`, `Settle`, `TurnEnd` |
| For each app: deficit, allowance | 0, the cap | `Round`, `Dispatch`, `TurnEnd`, `Observe` in a later period |
| The service allowance | The service cap | `Dispatch`, `TurnEnd`, `Observe` in a later period |
| The ring cursor; for each app, its cursor over its process slots; the source cursor | The first position | `Unit`; the ring cursor also `Round` |
| The first position of the round | The first app slot | `Round` |
| The kind that ran last | An app's, so that a service turn goes first | `Unit` |
| For each app: running or halted | Running | `Halt`, the start of the app |
| For each worker: whether it has a pending unit, and which | Set by `smlm_start` | The worker's own units, another worker's units, a host call |
| For each queue: the published index read at the last observation, and the released index | 0 | `Observe`, a tranche of the queue's source |
| The set of scope deadlines, in the order of deadline and then scope identity | Empty | The unit that opens or closes a scope, `Expire`, `RemoveMark` |
| The mandatory queue: processes that have ended and still have marks | Empty | `End`, `RemoveMark` |
| The value the alarm is armed for | None | `Arm`, a `Return` |
| The accounts: for each app steps, ordinary service and mandatory service; for the engine ordinary and mandatory service | 0 | `Unit` |

Every collection has a total order that no event chooses: apps by admission slot, the process slots of an app by number, sources by number (the port queues in the order of the queues, then the engine's own), scope deadlines by deadline and then by the identity of the scope, the pending work of a source by the order the source states. The mandatory queue is in the order in which processes ended, and each end is part of a unit, so that order is fixed too.

Four predicates are derived and never stored. An app is *eligible* when it has a ready worker and the smallest of Q, its deficit and its allowance is at least `MAXSTEP`. A scope is *due* when its deadline is at or before `now`. The mandatory queue *has work* when a scope is due, a halted app has a process slot that its halt has not visited, or an ended process has a mark. Something is *runnable* when the mandatory queue has work, a turn is in flight, or a turn can be dispatched.

### Transitions

| Transition | When | Effect | Fuel |
|---|---|---|---|
| `Enter(fuel, deadline)` | A host call | `left` is the grant. An `Observe` follows. | 0 |
| `Observe` | After `Enter`; in a `TurnEnd`, when a unit has committed since the last one; in a host endpoint's `post` | Reads the clock once, restores the allowances in a later period, reads each queue's published index | 0 |
| `Settle` | At the top of a pass in which the mandatory queue has no work | A turn whose worker is not ready takes the owner's first ready worker at or after the owner's cursor (`Pass`). A turn with no ready worker, or whose worker's pending unit costs more than its credit, ends (`TurnEnd`). | 0 |
| `Poll` | In every pass, after `Settle` | Reads the stop flag. Set: `Return(STOP)`. | 0 |
| `Dispatch(owner, worker, credit)` | No mandatory work, no turn in flight, a turn can be dispatched | Lends at least `MAXSTEP`. In its app branch, when no app is eligible, a `Round` first. | 0 |
| `Ask(worker)` | The engine does not hold the cost of the selected unit from the call just before | A call with a quantum of zero. Changes nothing. | 0 |
| `Arm(at)` | Before a hand-out, and in the unit that opens or closes a scope, when the earliest deadline is not what is armed | One call of `port.alarm` | 0 |
| `Unit(worker, cost, outcome)` | The cost fits `left` and, in a turn, the credit | Commits one unit and adds its cost to its account and to the fuel count. `left` and the credit fall by it. In a turn, the owner's cursor stands just past the worker, the ring cursor just past the app, and the turn's kind is the kind that ran last. The outcome is more, yield, wait or end, and what the unit did to other workers. | The cost, 1 to `MAXSTEP` |
| `Expire(scope)`, `EndHalted(app)`, `RemoveMark(process)` | The units of the mandatory queue, in this order of kinds | `Expire` takes a due scope out of the set of deadlines and ends its holder. `EndHalted` visits the next process slots of a halted app and ends the live ones. `RemoveMark` removes the innermost mark of the first process in the queue. | The cost of the tranche |
| `End(process, why)` | In the unit that returns or faults, in `Expire`, in `EndHalted` | The process is detached. Its slot is a ready worker with its cleanup pending. With marks it joins the mandatory queue, once. | 0 of its own |
| `Halt(app)` | In `smlm_stop`; in the unit or the `Expire` whose fault halts the app by its policy | The app is halted and its generation advances. Nothing else. | 0 of its own |
| `TurnEnd(cause, returned)` | In `Settle`; after a yield | An `Observe` first, when a unit has committed since the last one. The unspent credit returns. After an app's turn, [the books](#the-books). | 0 |
| `Return(reason, needed)` | STOP at a poll; DEADLINE when `now` has reached the deadline; IDLE when nothing is runnable; GRANT when the priced unit costs more than `left` | Disarms the alarm, exchanges the stop flag, reports the fuel spent and the wake time | 0 |

One pass of the loop is `Settle` when the mandatory queue is empty, `Poll`, the deadline test, the selection of a worker, the price, and one call of the worker, which commits the priced unit and further units while each fits a quantum of at most `POLL`. **Every pass returns or commits a unit.** No pass only asks, only dispatches or only ends a turn, so two polls of one run never fall at one fuel count.

### The rule

`Pending` is the rule of statement 2: a function from the saved state to the unit that runs next, with its cost, or to none.

1. If the mandatory queue has work, its first unit: the `Expire` of the due scope that is first in the order of deadlines; else the `EndHalted` of the first halted app with slots to visit; else the `RemoveMark` of the first process in the queue.
2. Else, if a turn is in flight, the pending unit of its worker. `Settle` has judged the turn in this pass, so the worker is ready and the unit fits the credit.
3. Else, if a turn can be dispatched, the first unit of the worker that `Dispatch` selects.
4. Else none.

`Pending` reads no `left` and no mode. The loop compares its cost with `left` and returns GRANT or hands out fuel. In single-step mode every hand-out is that one unit, and the loop applies `Pending` again. In the ordinary mode the call goes on, and what makes that the same sequence is [Call boundaries](#call-boundaries).

### The books

An app's books are its deficit and its allowance. RV H5 shows what goes wrong when the verdict on an app waits for the cursor's next visit: with a cap of 17 and steps of 16, the app is left with a deficit of 112 and an allowance of 1, nothing is runnable, the run returns before the only code that would put the app to sleep, and a period boundary then finds it in the old round with its old deficit.

The books are therefore settled when the app's turn has ended, after the observation that follows the turn's units. An app with no ready worker, or with an allowance below `MAXSTEP`, gives up its deficit. Nothing else is recorded. An app with a ready worker and a short allowance is asleep, and its wake time is the next period. An app with a ready worker, an allowance and a deficit below `MAXSTEP` has retired and carries that deficit. The H5 case then reads: the turn ends, 1 returns, the observation finds the same period, the app gives up 112 and is asleep, the run returns IDLE with the next period as its wake time, and after the boundary the app has an allowance of 17, no deficit, and enters the next round.

**While a turn is in flight its owner's books say nothing** (RV2 H2). Take the same app with steps of 2, 1 and 16 and a grant of 2. After the dispatch its deficit is 111, its allowance 0 and the turn's credit 17; after the first step the credit is 15, the next step costs 1, and the run returns GRANT with the turn in flight. An allowance of 0 beside a deficit of 111 is no violation and no verdict: the offer is out of both balances as the credit, and giving up the deficit here would be wrong, because the turn may end in a later period and is then settled against that period's allowance. The predicates asleep, retired and "has given up its deficit" are stated of an app that holds no turn. Of the owner of the turn the state says only that the credit is at most what was lent and that the balances are not negative.

**No verdict is needed outside a turn.** A process slot stops being ready only by a unit of its own, a step that waits or the last step of its cleanup, so an app loses its last ready worker only in its own turn, which then ends and is settled. An end imposed from outside, by an expiry or a halt, leaves the slot ready with its cleanup pending. *Rejected:* settling the books of an app at the moment something outside ends its last ready process. The process's slot is ready again as soon as its marks are removed, so the app would give up its deficit over a state that lasts for a few tranches, and it would do so or not depending on whether the process had a mark.

The books are settled after the observation and not before it, so that a turn that straddles a period boundary is settled against the new allowance whether the host cut it or not.

A round starts in the app branch of `dispatch` and nowhere else (RV2 H7): exactly when an app's turn is to be dispatched and no app is eligible. A service tranche that wakes an app while no app is eligible starts no round; the next dispatch that takes the app branch does.

*Rejected:* a stored status per app (in the round, retired, asleep, out) with the verdict at the cursor. It is the state that H5 breaks: four values that can disagree with the balances they summarize. *Rejected:* keeping the lazy verdict and making the run walk the ring before it returns IDLE. The walk would be uncharged work in proportion to the apps at every idle return, and a boundary between the end of a turn and the walk would still decide the verdict.

### The rotations

A rotation is a cursor over a fixed order. The next holder is the first that qualifies at or after the cursor, and **a cursor stands just past the last holder that committed a unit**: the unit puts it there, and nothing else moves it but the start of a round, which sets the ring cursor. The same sentence governs the ring of apps, the process slots of an app and the sources.

RV2 H3 gives the case the rule is built against. Two sources A and B, a service cap of 17, a record for A in every period whose tranche costs 16, and a record for B that costs 2 and is always pending. A's tranche leaves 1 of credit and A has no more work. The turn passes to B, whose tranche does not fit, and the turn ends. If the cursor moved only at the end of a turn and only past a worker that had run in it, it would still stand at A, A would have a record again in the next period, and B would never run. Under the rule A's tranche has put the cursor past A, B was chosen and did not run, so nothing moved the cursor past B, and the next service turn begins with B.

What follows from the rule, for a worker that stays ready: a cursor moves past it only by a unit of its own, so it commits a unit within as many of its owner's turns as the owner has workers, counting the turns that commit anything. A worker that becomes ready takes no place, and a turn in flight is never taken over, because the turn holds its worker until `Settle` finds that worker not ready.

**A remainder.** When the worker of a turn waits, or a slot has finished its cleanup, the owner's first ready worker at or after the cursor continues with the remainder if its pending unit fits it, and otherwise the turn ends at once. RV H3: an app with a cap of 17, a process P whose step costs 16 and then waits, and a process Q whose step costs 2. With the remainder handed to Q whatever its size, a grant of 16 returns with Q holding a turn of 1, the engine reports work pending, and the next run, with 32, ends that turn and returns IDLE with nothing spent. Under `Settle` the turn ends in the pass after P's step, the books put the app to sleep, and the first run already returns IDLE with the period as its wake time. A process that ends keeps the turn: its slot goes on with its cleanup if the cleanup step fits the credit.

*Rejected:* a queue that a worker joins when it becomes ready. It needs an order for workers that become ready together (RV H8), a list through the process records, and a rule for a worker that leaves and returns. *Rejected:* a flag in the turn for "the worker committed a unit in this turn", read when the turn ends. It is the state whose omission at a pass is RV2 H3, and the unit that would set it can move the cursor itself.

### Mandatory work

R3 D3: a host grants 16, the last step costs 16 and faults, and the process must be torn down. Charging the teardown to that grant breaks conservation, and doing it free breaks the accounts. The fault itself needs nothing: the step was paid for before it could fault, and its outcome is that the process is detached and runs no instruction again. What follows is units, and design section 11 gives the rule in four parts.

1. **What is mandatory.** Ending the holder of a due scope; ending the processes of an app that has halted; and removing the region and scope marks of a process that has ended, which gives back what its open scopes held. Nothing else. The cleanup of what the process held of its own app's, and the clearing of a frame stack before the next process runs, are units of the slot in its app's turns ([design](../design/README.md) section 12; the [design section 12](../design/12-applications-and-processes.md), "Failure and supervision"; the [G3 note](g3-memory-abi-calls.md), "What a new frame holds").
2. **Nothing overtakes it.** While the mandatory queue has work, no step and no ordinary tranche runs, in this run or a later one, and the turn in flight is not judged.
3. **Paid like any unit, from the grant alone.** The mandatory queue holds no turn and has no credit. If the grant cannot pay the next tranche, the run returns GRANT with its cost and a wake time of zero.
4. **It discharges what exists.** Every tranche removes one thing: a due scope from the set of deadlines, a process slot of a halted app from those its halt has to visit, a mark from an ended process. Each is removed once.

**The mandatory queue is not a turn** (RV H7). It is called with a quantum taken from the grant, it adds the cost of each tranche to the mandatory account of the app the tranche serves, at the moment the tranche commits, and the loop subtracts what the call spent from `left` and from nothing else.

**Expiry happens once** (RV H9). A scope is due by comparison with `now`. The `Expire` tranche takes it out of the set of deadlines and ends its holder unless the holder has already ended, in which case it only takes the scope out. A process joins the mandatory queue once, whatever ended it and however many of its scopes are due, and its marks are removed from the innermost outward, so nested scopes need no rule.

**A halt is one bounded change** (RV2 H10). An app with many live processes has one that faults under `restart-app`. If the faulting step detached every live process, a step that cost at most 16 would do work in proportion to the app's process slots: a generation, a policy decision and a state change for each, and an entry in the mandatory queue for each that has marks. That work would sit in the uncharged stretch that the stop bound counts, and an app with a small cap could make the engine do it ahead of everyone at the price of one fault. So `Halt` changes the state of the app and its generation and nothing else. From that change no process of the app is selected and nothing resolves to one, because every path into a process tests the state of its app; and the ends of its processes are `EndHalted` tranches, each of which visits at most 8 slots in slot order, ends the live ones, empties those that wait to restart, and costs 1 plus the slots it visits. They are mandatory because a loan held by one of those processes is something a driver waits for. `smlm_stop` halts in the same way, so the host call does no work in proportion to the app either, ends no turn and needs no clock. *Rejected:* an admitted maximum of process slots small enough for the whole halt to fit one charged step. With the cleanup rate that is 15 slots, and the limit would exist for this one step. *Rejected:* ending the processes of a halted app in the app's own turns. A loan would then wait for the fuel of the app that holds it.

**Who pays for the end of a process, and why** (RV H15; the review of the G3 note, M6; the review of the G6 note, H8). Take an app that spawns a child that returns at once, in a loop, beside another app that stays ready. If the whole end of the child is mandatory work, each round costs the first app a spawn and a return, a few fuel, and costs the engine, ahead of the other app and outside any allowance, a search of the app's registration slots, the cleanup of the child and the zeroing of its stack. The slots of the app bound one such end. They do not bound how many ends fit in a period. With the rule above the child has no mark, so its end costs nobody else anything: its cleanup, 19 fuel for a process of the envelope, and the clearing of the stack for its successor, 216 fuel for 384 words, are lent from the first app's own deficit and allowance. The scheduler needs no rule for this: a process slot is one worker whatever it is doing, and a slot that is clearing or cleaning up has a pending unit like one that is collecting.

**At the app's pace, and no faster** (RV2 M1). The cleanup and the clearing resume when the app next has an offer, and a small cap makes them slow: with a cap of 16 the cleanup's steps of 9 and 5 fit one turn and its step of 3 waits for the next period, and a clearing of 384 words is 24 steps of 9, one in each period. Two moments are distinct. A slot can be spawned into when its cleanup is done, so the parent's `spawn` returns `NoSlot` until then. The process spawned into it runs its first instruction when its stack is cleared, which is later.

**The clearing of a frame stack** is settled as the G3 note recommends: at the start of a process, in its own turns, before its first instruction. The amount cleared, and whether a high-water mark shortens it, is G6's and G3's.

What is guaranteed before `smlm_run` returns: no process that has ended, and no process of an app that has halted, runs an instruction again. What can remain pending: the ends of a halted app's processes and the removal of marks, and with it the return of a loan. How the host learns it: the reason GRANT, the exact fuel needed, and a wake time of zero.

*Rejected:* an emergency allowance, a reserve that mandatory work may spend beyond the grant. Sized for the worst case it removes the host's bound on a call, and smaller it has its own exhaustion case, which needs the rule above anyway. *Rejected:* recognizing an expiry at the observation, at no charge. The observation would do work in proportion to the scopes that are due at once, which after a long absence of the host is every open scope, and that work would sit in the uncharged stretch that the stop bound counts (RV H12). *Rejected:* a quota of process ends per period. It is a new manifest key, the work would still be unpaid by the app that causes it, and its right value depends on sizes that the cleanup cost already states.

### Service turns

Ordinary service work, the processing of completions and timers, takes turns outside the ring, and its sources rotate under a cursor as the processes of an app do. When both a service turn and an app turn can be dispatched, the one dispatched is of the other kind than the one that ran last, which is the kind of the last turn that committed a unit, and before the first unit an app's.

What that promises is what RV M1 and RV2 H3 leave of it. Neither kind shuts the other out, whatever the sizes of the grants. No share of fuel follows: an app with a cap of 16 beside sources that use turns of 128 gets a ninth of the fuel, and the service cap is what limits the sources. A source that stays ready commits a tranche within as many service turns as there are sources. It need not be the first source of any turn: with A taking one cheap record and B the rest of every turn, B is served in every turn and never leads one. And no number of turns bounds the wait of one record, since a record behind ten records of 16 fuel each is not served in one turn although its queue is the only source. That wait follows from the records ahead of it in its ring, the tranches each takes, the turns of the other sources and of the apps in between, and the service cap; the planning report derives a figure where each is bounded.

**Each source has one order for its pending work** (RV2 H7). Two timers registered for one mailbox with one deadline and different messages both become due at one observation, and the receiving process can tell which fired first. The order of the sources, of the apps and of the process slots is the same in both outcomes, so the source must have an order of its own: a queue serves its records in ring order, and the source of timers serves what is due by deadline and then by the identity of the registration, its app slot, its process slot and its registration slot. A gate that adds a source states its order. A record or a firing takes a bounded number of tranches, each of which lowers what is left of it, which is the measure that `SourceProgress` rests on.

*Rejected:* ordinary service work when the engine is entered and between turns, ahead of everything, within a budget. With grants of 16 and one fuel of service work per entry, an app whose next step costs 16 never runs (R3 D4). *Rejected:* the service work as one more app in the ring. A newly ready ring member joins at the next round, so a completion would wait up to a round to be processed. *Rejected:* a deferrable class below ordinary, for diagnostics. No source of that class exists, and it adds a priority and a case to every liveness argument.

### Single-step mode

Pausing at every step boundary is a choice of quanta (G1). In the engine it is one option of the configuration, present in every build: the quantum of a hand-out is the cost of the pending unit, which the pass has just priced. So every call commits exactly one unit and a poll precedes each. The cost is asked, with a quantum of zero, whenever the engine does not hold it from the call just before: after a dispatch, after a pass, after a yield, at the first pass of a run, and after a call of another worker. That is at most two askings in a pass, one by `Settle` and one after a dispatch.

*Rejected:* a build option. The engine under test would not be the engine that ships.

## The properties

Each property has an argument and a property of the scheduler model, named in [The models](#the-models). The cases are the reviews', restated under the rules.

### Call boundaries

**The units the engine commits and the decisions it makes do not depend on where the calls of its workers begin and end.**

RV2 H1 is the case. A saved turn belongs to process P and has 64 of credit. P holds one open scope and no other mark. Q is another ready process of the same app, with a pending step of 2. The entry observation makes P's scope due; the expiry and the removal of the mark cost 16 each, and the first step of P's cleanup costs 9. Suppose the turn were judged after every call of a worker, and a slot were not ready between its end and the removal of its last mark. Under a grant of 32 both tranches run in one call, the turn is judged after it, P's slot is ready again and keeps the turn, and the fuel needed is 9. Under two grants of 16, or in single-step mode, the turn is judged between the two tranches, P's slot is not ready, the turn passes to Q, and the fuel needed is 2. Both executions have spent 32.

Two rules remove the difference, and neither is a rule about calls. An ended slot stays a ready worker, so there is no moment at which P's slot could lose the turn. And the turn is judged only when it is next, in a pass in which the mandatory queue has no work, so it is judged once, on the state the tranches leave. In all three executions the fuel needed is 9 and P's slot holds the turn.

RV2 H8 is the second case: a scope opened with a duration of zero is due at once, so mandatory work exists in the middle of a hand-out, the interpreter runs on into the callback in the ordinary mode, and single-step mode returns to the loop first. A scope's duration is at least one tick (design section 13), so its deadline is later than the clock value at which it opens, and a scope becomes due only at an observation.

Argument. The engine's sequence is defined by `Pending` after every unit. A call may go on after a unit exactly when `Pending` of the new state is the same worker's next unit, and three facts show that the quantum is the only test a worker needs.

- *The mandatory queue.* While it has work, `Pending` is its first unit, whatever its tranches did to any other worker. When it has none, the call returns.
- *The worker of a turn that answers waiting, yielded or ended.* The call returns.
- *The worker of a turn that goes on.* It is still the turn's worker and still ready, and a unit that does not fit the credit does not fit the quantum. So `Pending` could differ only if the unit gave the mandatory queue work. Work enters that queue in three ways: a scope becomes due, which takes an observation, and none is made inside a call; a process ends with marks; an app halts. A process is ended and an app halted only by the unit that returns or faults, which is the last of its call, by the mandatory queue, or by a host call.

The third fact rests on a closed set of callers, so it is a build check: only the path of a worker's ended result, the mandatory queue and `smlm_stop` reach the functions that end a process and halt an app ([Tests M2 derives](#tests-m2-derives), "Chokepoints"). An instruction family that lets one process end another keeps the rule by making that step the last of its call.

*Rejected:* settling a turn inside the unit that invalidates it, as RV2 suggests. Ending a turn takes an observation, which would put a clock reading inside a tranche, and every unit that can end a process would have to know about turns. *Rejected:* returning from a mandatory call whenever a tranche changes the holder of the saved turn. It is a rule about calls, and it leaves the turn passing to Q and back by rules that the model would have to mirror.

Model: `HandOutStraight`; the pair module's `SameSequence` and `SameAtSameSpend`.

### Progress

**A call of `smlm_run` is an opportunity when its grant is at least `MAXSTEP`, its deadline is later than the clock value its entry observation reads, and its first poll finds no stop request. An opportunity commits at least one unit when anything is runnable at its first poll.**

Argument. The first poll follows the entry observation and, when the mandatory queue is empty, a `Settle`. At that poll one of three holds. The mandatory queue has work: its next tranche costs at most `MAXSTEP`, which the grant covers. A turn is in flight: `Settle` has judged it, so its worker's unit fits its credit and costs at most `MAXSTEP`. A turn can be dispatched: it holds at least `MAXSTEP`. In each case the pass prices a unit that fits `left`, arms the alarm and calls the worker with a quantum that covers the unit, with no poll in between.

**No clock reading lies between the entry observation and the first poll** (RV2 H5). A saved turn can be invalid at an entry: between two runs the host stopped the worker's app, or posted a message that changed the cost of the worker's pending unit beyond the credit. If the end of that turn read the clock, a run entered at 100 with a deadline of 101 could read 101 there and return DEADLINE with nothing spent, although it met the definition and mandatory work was waiting. A `TurnEnd` observes only when a unit has committed since the last observation, and at an entry none has, so the turn is settled against the entry's own reading and the deadline test uses that reading too. A host call never ends a turn or reads the clock for one: `smlm_stop` changes an app's state, and the next run judges the turn.

**What is runnable at a return need not be runnable at the next first poll.** An entry observation only adds work. A host call can take a turn's work away, as above, and the app may then be asleep. So the statement is about the first poll, the wake time is valid only until the host next calls the engine, and `needed` is exact for the state the run returned in (RV2 H4): a next run with exactly that grant commits the unit when nothing in between has changed what is next or what it costs, no host call and an entry observation that takes nothing new, and otherwise reports the new cost. The review's example is a process that is about to execute `receive` on an empty mailbox as the grant runs out: the fuel needed is 1; a host endpoint posts a byte; the same process at the same PC needs 3. The mandatory queue has the same property: a scope that becomes due at an entry goes ahead of a pending mark removal.

**What the host owes** (RV H4, RV2 H6). The host owes a call while the wake time of the last result is zero, once its clock has reached that wake time, after any other call of the engine, and after a producer has posted. While it owes one, opportunities keep coming among its calls. RV H4 gives three hosts that meet weaker wording and starve the engine: one that grants 1 and then requests a stop before a run of 16, forever; one whose deadline is always the present; and one that never supplies the fuel needed. RV2 H6 gives a fourth: an app that has used its cap while it holds a loan, a last result of IDLE with a wake time in the future, and a host that never enters again. Nothing in the saved engine becomes runnable, because the engine learns the time only when it is entered, so an obligation stated as "while something is runnable" is met forever and the loan is never reclaimed. None of the four makes the opportunities it owes, and the engine promises them nothing.

Model: `OpportunityCommits`, `Settled`, `NeedExact`, `WakeAhead`, and the liveness properties `AppProgress`, `SourceProgress`, `MarksRemoved` and `ExpiryReclaimed` under `EnvOpportunity`.

### Common prefix

**With inputs that take nothing new and no host call between runs but `smlm_run`, the engine has one sequence of units and decisions. Every division of fuel into grants commits a prefix of it, in single-step mode as in the ordinary one. At a return for want of fuel, the engine's state is a function of the fuel spent.**

RV H2 shows why the property cannot be stated of the fuel granted. One process whose steps cost 10: a grant of 32 commits three units and returns 2, and two grants of 16 commit two units and return 12. The two schedules were given the same fuel and have spent different amounts. They are on the same sequence, one behind the other, and the host that wants the third unit supplies more fuel.

Argument. The sequence is that of `Pending`, which reads no grant, no quantum and no mode, and by [Call boundaries](#call-boundaries) a call skips none of its applications. `left` enters in one comparison, the refusal of a priced unit, and a refusal changes nothing that a larger grant would not also have done: `Settle`, the end of a turn and the observation before it happen in the same order whatever is left. An entry observation that takes nothing new leaves the state as it was, `Settle` is idempotent, and a turn that was valid at a return is valid at the next entry, so no `TurnEnd` without an observation occurs. So the run after a GRANT return prices the same unit, and by induction on the units the sequence is the same. At a GRANT return every transition that costs nothing has been made up to the pricing of the next unit, so the state depends only on how many units have been committed, which the fuel spent determines.

Model: the pair module's `SameSequence` and `SameAtSameSpend`, `ObserveIdempotent`. `spec/sched` keeps its twin for a turn that is cut and resumed.

### Replay

**The same build, images, configuration and policies, given the same sequence of intakes, produce the same sequence of results, decisions and fuel counts on every host.**

Argument. The engine is a function of its state and of the answer to each intake, and everything a decision uses that the engine thread did not write is read at an intake: the clock, each queue's published index, the stop flag, the result of an import. A published record does not change until its source has released it, so reading its bytes later reads what the observation admitted. Three build checks keep the list closed ([Tests M2 derives](#tests-m2-derives), "Chokepoints").

**A stop is addressed by its run and the fuel that run had spent.** A fuel count alone does not address an intake: an idle engine that is entered twice makes two observations at one count. Within a run it does address a poll, because every pass between two polls commits a unit (RV2 M7), so the simulator's port requests a recorded stop from `port.poll`, which the engine calls before each poll in trace builds with the fuel the run has spent. The run keeps its recorded grant, the `stop` record is compared like any other, and no rule of the replay is special to a stop. *Rejected:* replaying a stop as a grant of the fuel the run spent. A grant that is used up returns GRANT with a priced unit, which is another result and another `return` record. *Rejected:* a number for each poll. It is a second coordinate for what the fuel spent already names, and a grant of 2³² − 1 in single-step mode has more polls than 32 bits count from 1 (RV2 H15).

**What a replay needs from outside** (RV H14, RV2 H12). The `load` record names the image by its digest and carries the policy the app was loaded under, and the result of every host call is an output that the replay compares. A value that an interrupt handler writes and a decision uses has an intake that reads it once and records it: the published index of a ring at the observation, here; the done flag, the status and the overflow flag of the transfer records, and the bytes a device delivered, at the intake that the ownership gate defines for them. A scan that reads a completion flag after the observation that admitted its doorbell is a second intake and is recorded as one.

The loss count of a ring is not such a value. RV2 H12: with an empty ring of capacity one, an observation loads a published index of 0, the producer then posts A and loses B, and an observation that also read the loss count would record no record and one loss, a pair that no sequence of posts into an empty ring produces. No decision of the engine reads the count, so the observation does not read it, `smlm_health` reads it when asked, and the one word an observation takes from a ring is reproduced exactly: the replay's port posts the admitted records from inside `port.now`, and they find room because the replay has released every record that the recorded run had released by then. A replay loses nothing and reports no losses of its own. *Rejected:* a producer function that adds to the loss count, so that a replay could state a recorded loss. It is a second way into the ring for a number that decides nothing.

Model: the engine's side is one operator, `Decide`, so it is a function by construction. The engine tests are the replay of every trace of the suite and the injection of a stop at every poll.

### Conservation

`left` falls by exactly the cost of each unit committed and never below zero, on every path, a fault included. The worker that commits a unit adds the same cost to exactly one account and to the engine's fuel count at the same moment. Nothing else changes `left`, an account or the count. So the fuel a run spent is the sum of the costs of the units it committed, and the grants equal what was returned unspent plus the accounts. A run that returns for want of fuel has less than the cost of the next unit left, which is less than `MAXSTEP`. A run that is stopped, meets its deadline or goes idle can return any part of its grant.

**Where the equalities hold** (RV2 M2). Inside a call the worker holds the quantum. The fuel count and the account rise as each unit commits; the loop's `left` and the turn's credit are brought up to date when the call returns. During a call their values are therefore those at the call less what the call has spent, and that is the `left` the model keeps, one unit at a time. The engine's tests check `spent + left = grant` at every return of a worker call and of a run, and check the worker's own arithmetic, quantum = spent + left, where G1's suite does. A record written inside a call carries the fuel count as the worker has advanced it.

These are statements about totals. The counters that report them are 64 bits wide and saturate (RV M5).

Model: `Conservation`, `EveryUnitPaid`, `NoOverdraw`, `FragmentBound`, `PeriodCap`.

### Interference and capacity

**What one app can make the others wait for.** Mandatory work is ahead of everyone, so it needs a bound that the planning report can state for a period, and a count over the life of an app is not one (RV2 H13): an app can begin a period with marks outstanding and make and retire more in it. For an app with a cap the most mandatory fuel it can cause in one period is

```text
T × 2 × (M + floor((C + Q) / m))  +  H × (S + ceil(S / 8))
```

with T the largest cost of an expiry or of the removal of a mark, M the marks that the app's processes can hold at once, C its cap, so that C + Q is the most its turns spend in a period, m the least cost of a step that makes a mark, S its process slots, and H the most halts that its restart rule allows in a period. The first term counts every mark that exists at the start of the period or that the app can pay to make in it, removed once and expired at most once. An app with no cap has no figure: only the host's window bounds what it spends. Ordinary service work has an aggregate bound and no bound for one app. In a period all of it together spends at most the service cap and one turn. A quota limits the timers and requests an app holds at once, not how often one repeating timer fires, so what one app causes is reported by its ordinary service account and not promised.

**No promise of capacity.** RV H6: two apps with caps of 128, weights 2 and 1, and one grant of 271 in each period. A is alone in the old round, and a stop after 32 of its turn leaves 96 of credit. In the new period the saved turn takes 96, A's next turn takes 128, and B gets 47 of its 128 although the host supplied a window that a sum of caps and one fragment accepts. Credit lent in one period is spent in the next, a run that is stopped returns more than a fragment, uncapped service has no sum at all, and the fragments of successive grants are not independent.

The check is therefore a planning test and promises nothing (design section 11, "What the host owes"). It adds Q for the one turn that can be in flight at a boundary and the mandatory figure of each app, it applies only when every app and the service work are capped, and the planning report says so when it does not apply. Its subtraction of `MAXSTEP` − 1 for each grant is a safe estimate and not a worst case that occurs: two grants of 16 in a row that both return for want of fuel with one unit of 16 pending spend 17 between them, where the estimate allows for 2. What the engine guarantees is the order of the agenda, the caps as upper limits and the shares within a round.

*Rejected:* a capacity promise with the missing terms added. It would hold only for hosts that never stop a run and never set a deadline inside one, which is not the host the stop flag exists for.

## Observation, clock, alarm and stop

### Observation

An observation happens when `smlm_run` is entered, when a turn ends after a unit has committed since the last observation, and in a host endpoint's `post` before it sends. It reads the clock once, restores the allowances when the reading is in a later period, and reads each queue's published index. Its work is bounded by the numbers of apps and queues. Within a run, every observation but the first follows a unit, so no two are made at one fuel count.

The `post` is there because the message it sends carries the engine's clock value as its arrival time ([design section 12](../design/12-applications-and-processes.md), "Messages"), and the engine may have been idle for an hour. It is the only host call besides `smlm_run` that needs the clock. The other host calls use the value of the last observation, and `smlm_health` reads a `const` engine, so the ages it reports are against that value; what the health policy makes of an engine that has not run is G8b's.

**Intakes and how each is named** (R3 D2, RV M5, RV2 L1). One thing is called a position: the sequence number of a record in a trace. An intake is named by the record that holds its answer. An observation is one intake of several records, its `observe` and the `admit` and `record` records after it. A poll that finds nothing has no record. A poll that finds a stop is named by its run and the fuel the run had spent. The number of the run and the engine's fuel count are recomputed on replay and compared.

| Example of R3 D2 | Under this rule |
|---|---|
| An import's result is needed by the next instruction | The result is an intake taken at the crossing, inside the step |
| An idle engine sees two clock readings and a post without spending fuel | Two entries are two observations with equal fuel counts and different records. The post is admitted by the second observation and needs no third entry. |
| A stop, a period boundary, a completion and a host entry at one fuel count | One order, fixed by the listings: the call, then the entry observation (the clock, then the period, then the queues by index), then the poll |

**A cutoff is an observation point.** The engine cannot know how long it was away, a loan may have expired meanwhile, and an entry that did not look would run the borrower for up to `POLL` more fuel when it could have known.

### The clock

The contract is in design section 14. Its decisions:

- A 64-bit count that never decreases, never wraps and stays below 2⁶² for the life of the engine, at a constant `tick_hz`. *Rejected:* a 32-bit count with wrap-safe comparison. Every comparison of two times would carry a window assumption.
- **One horizon for every time** (RV2 M5). A duration becomes ticks once, at load, rounded up, and one of 2⁶² ticks or more is refused; so is a period of 2⁶² or more, by `smlm_init`. A deadline is a clock value plus a duration and a period boundary is a clock value plus at most a period, so every time the engine computes is below 2⁶³: no addition wraps, none reaches `SMLM_NEVER`, and the clock can reach each of them while it keeps its contract. *Rejected:* a clock that may reach 2⁶³ and a period of any size. A reading of 2⁶³ − 10 and a duration of 10 give a deadline that the clock may not reach, and a period of 2⁶⁴ − 1 gives a boundary equal to `SMLM_NEVER`. At the largest `tick_hz`, 2⁶² ticks are 146 years. A reading at or above it is a broken port: the engine keeps 2⁶² − 1 and its time stands still, which the health report shows. A deadline that the host passes to `smlm_run` is not checked: one that the clock does not reach means what `SMLM_NEVER` means.
- Ticks are never converted back. An arrival time and an age are clock values, reports give ticks, and the host has `tick_hz`.
- **A duration starts at the engine's clock value**, the reading of the last observation (RV M3). An operation that begins at tick 950 of a run whose last observation read 900, with a duration of 100, has its deadline at 1,000. Rounding never makes a timeout early. The age of the reading can, by at most the time of one turn and of the mandatory work that follows it, which the board measures and the planning report states. *Rejected:* reading the clock at the operation. It would be a second place where the clock is read, an intake inside every step that starts a timeout, and a record in the trace for each.
- **The duration of a scope is at least one tick** (RV2 H8), so no scope is due in the step that opens it. A manifest duration of zero for a scope is refused at load.

### The alarm

The port has one alarm. One function, `arm`, computes the earlier of the run's deadline and the first scope deadline, and calls the port when that differs from what is armed. Nothing else arms.

- **A due scope is never armed** (RV H9). With a loan that is due at entry and the alarm armed for it, the port requests a stop at once, the next poll returns before a tranche runs, and the next entry repeats it. While a scope is due its `Expire` is the next unit, the hand-out goes to the mandatory queue, and `arm` arms the run's deadline alone.
- **`arm` reads one deadline** (RV2 H9). The scopes are kept in the order of their deadlines. When a hand-out goes to a turn, the mandatory queue is empty, so no scope is due and the first deadline of the set is the earliest that is later than `now`. `arm` never looks for the first deadline behind a run of due ones, and its work does not grow with the scopes that are open or due. The price is that during one hand-out of mandatory work that began with an expiry the alarm does not stand for a later scope; no holder runs in that hand-out.
- **The step that changes the set arms** (RV H10). A process that opens a loan early in a hand-out of 32 fuel, with a deadline that passes before the hand-out ends, would otherwise run to the next poll, have the alarm armed after it, and run another hand-out: almost 64 fuel past the deadline with no interrupt latency at all. `arm` is part of the step that opens or closes a scope, and the port call is inside that step's cost. It is also called before every hand-out, which covers a new run deadline and a `now` that an observation has moved.
- **A firing carries no information.** It sets the stop flag, the run returns, and the next entry's observation reads the clock. `DEADLINE` is decided from the clock, not from the alarm: in scripted logical time no alarm fires, and a deadline is honored at the observation after a turn.

### Stop

`smlm_request_stop` is one atomic store. A poll loads the flag, and a set flag returns the run. **Every return of `smlm_run` clears the flag in one exchange, and that exchange is the end of the run for a stop request** (RV2 M4). A request stored before it is consumed by this run. One stored after it, even before `smlm_run` is back in its caller, stops the next run. The exchange reads the latest store in the flag's own order, so no request is lost and none is counted twice, and because the flag guards no other data none of the three operations needs an ordering stronger than relaxed.

Where a request can land, and what follows (RV2 M7):

| The request is stored | What the run does |
|---|---|
| Between runs | The next run returns STOP at its first poll, with nothing spent |
| During a unit, the last unit that the grant can pay included | The next pass polls before it tests the grant, so the run returns STOP within `POLL` fuel, in the state in which it would otherwise have gone on or returned GRANT |
| After the last poll of a run and before the exchange | The run returns the reason it was about to return, DEADLINE, IDLE or GRANT, and the request is consumed |
| After the exchange | The next run returns STOP at its first poll |

The third row is why every return clears the flag. If only a STOP return did, a request stored in the uncharged stretch between a poll and a return for another reason would stay set, the next run would return at once with nothing done, and a property that a request leads to a return would need the host to call again. The window has no fuel in it, so in a test it is reached through the port: a request made from inside the `alarm` call that disarms on the return path lands before the exchange, and one made from the trace sink as it takes the `return` record lands after it.

The host's side has three steps, and the order matters. A requester makes its condition visible, requests a stop, and rings the port's doorbell. The stop cuts a run short. The doorbell wakes an idle host, which a stop request does not do: a thread that publishes a condition and only requests a stop, after the loop has checked its conditions and before it sleeps on a wake time of `SMLM_NEVER`, leaves the loop asleep. The loop looks at its conditions after every return, and does not sleep on a wake time after it has called the engine again: `smlm_stop`, a `post` and a `take` each make the last wake time stale. The condition and the doorbell are the host's own objects, published to its loop by the host's own means.

| Not a stop source | Why |
|---|---|
| A post from an interrupt handler | The record is admitted at the next observation and served in a service turn. Cutting the turn in flight would not serve it sooner. An idle host is woken by the doorbell. |
| A cancellation of the running process | None is produced while a process runs. `smlm_stop` is called between runs, and one process ends another only through a unit. |
| An expired loan | The alarm is its stop source. The expiry itself is a comparison with the clock. |

*Rejected:* a flag that the host clears before it calls `smlm_run`. It needs a call the interface does not have, and a host that omits it gets a run that returns at once, forever. *Rejected:* a flag that only a STOP return clears. It leaves the third row. *Rejected:* a second word for "look at the clock". Two words are two things to keep in step.

### POLL and the cost floor

The bound on a stop is in time. The engine spends at most `POLL` fuel between two polls, a unit of fuel is worth at most R cycles by the floor, and the engine does a bounded amount of uncharged work besides. Design section 16 gives the inequality, `POLL` × R + B + E within the target, with B the uncharged stretch between two polls and E the return path.

RV H12 and RV2 H9 ask what bounds B and E. Nothing in them grows with what is due or with what a process owns, because that work is units. Each remaining part has a maximum from the configuration, and design section 16 has the table: the search for an owner's first ready worker, by the process slots of the largest app or the number of sources; an observation, a dispatch and the start of a round, by the apps and the queues; the end of a turn, the asking of at most two costs and `arm`, by constants; the wake time on the return path, by the apps and the sources, each source answering from the head of the order it keeps. So B is a constant plus a figure for each app, each queue and each worker slot of the largest owner, and E a constant plus a figure for each app and each source. The planning report evaluates both for the board's configuration and states the bound. For a configuration whose bound exceeds the target, the bound that holds is the figure reported. The port's `now` and `alarm` are inside B and E, with a worst duration that the board measures.

The figures are those of the production profile. A trace build hands the sink every record an observation admits, at most the capacity of every ring, and no stop target is stated for it.

The bound is a measured one. It holds for every mix of units by construction, and it rests on the measured worst case of each instruction path and tranche, not on a proof of worst-case execution time.

A unit whose cycles depend on the alignment of its data while its charge does not is measured at its worst alignment. A chunk of bulk work is the case (design section 7): 512 bits that do not start on a byte boundary lie in 65 bytes of their source and of their destination, and cost the 10 fuel of an aligned chunk.

`POLL` = 32 and R = 56 are hypotheses. At R = 56 a path of 900 cycles costs 17 and is split. FS section 7, option C, says that at about 55 cycles per fuel such a step costs 16; it does not: 900 / 55 is above 16.

## Memory and the port

### Who owns the arenas

From the return of `smlm_init` the arenas are the engine's. The host neither reads nor writes them, uses their storage for nothing else, and keeps the descriptors, the configuration, the port structure and `*out` outside them. `smlm_init` refuses an overlap with any of the four (RV M4: an `out` that points into the `normal` arena would be overwritten by the engine it names). The engine copies the port structure and so keeps `ctx` as a pointer that it never follows (RV2 M6): what `ctx` points to, and whatever the port's functions reach through it, is the host's, lies outside every arena, and stays valid until the engine has ended and its arenas are quiet. `smlm_init` refuses a `ctx` that points into an arena. The bytes of an image lie outside the arenas and do not change while the engine lives, because admitted code runs without the checks that admission made; the refusal of an image that overlaps an arena is the admission gate's. `smlm_required` returns a multiple of the arena alignment, so two classes placed in one arena add without padding, and the sum is checked.

Placement is as design section 14 states: the engine structure at the base of `normal`, then the tables and the queues, then reservations in the order of the loads. *Rejected:* named banks with properties (R2 N32). No consumer exists before drivers with different DMA reach do.

### Quiet

RV C1: a contract that has the port disable its sources, wait for its handlers and disarm the alarm before it gives the arenas up says nothing of a transfer that the hardware is still making. A receive in progress writes into memory after its handler has returned, and a transmit reads it, and by then the memory belongs to someone else.

One contract covers initialization, a second initialization, handing the memory to other code and losing it to a sleep mode. The arenas are *quiet* when no transfer by hardware is outstanding in either direction, no publisher is running or can start on any core, the alarm is disarmed and its handler cannot run, and no copy of the engine pointer is left with a handler or a thread. A host that cannot make them quiet keeps the memory and recovers by a reset. The engine cannot check any of this: it is what the port owes, and the ring model states it.

### The queues

Each producer has its own ring. Design section 14 gives the protocol as three words: the published index, which the producer stores after the bytes are written and the engine loads at an observation; the released index, which the engine stores when a tranche has finished with a record and the producer loads before it writes; and the loss count, which the producer raises when it finds the ring full and `smlm_health` reads. A ring has one producer at a time, across cores as well as across interrupt priorities, so no handler does a read-modify-write on a shared word. A queue number outside the configuration returns false and counts nothing.

**One arithmetic** (RV2 H11). The indices are free-running 32-bit counts that wrap, and every comparison of two of them is one unsigned subtraction: the ring holds published minus released, modulo 2³², which lies between zero and the capacity; it is full when that equals the capacity. A test of the form "published is less than released plus the capacity" fails at the wrap: with a ring of two slots and both indices at `0xfffffffe` the sum is zero, the test refuses a post into an empty ring, and no release can ever make it pass. The capacity is a power of two, so at most 2³¹, and a slot is an index modulo the capacity on both sides of a wrap. The loss count stops at 2³² − 1 and never wraps to a small number.

*Rejected:* the type `smlm_port_queue_t` and a pointer to it as the argument of `smlm_post_isr`. A port would need a way to obtain the pointer and a static to keep it. *Rejected:* queue storage that the host allocates. The layout and its atomics would be in the public header.

### The port's functions

`now`, `alarm`, `trace` and `poll`. The last two are called in trace builds and may be null. `poll` is called before each poll of the stop flag with the fuel the run has spent. It is what lets a single thread answer the one intake that otherwise only another context can answer: a replay requests a recorded stop from it, a test requests a stop at a chosen poll, and the model's `Poll` action is observed through it. *Rejected:* a countdown in the engine that stops a run at a given poll. It is a second way to request a stop, with state of its own. *Rejected:* a record for every poll in the trace. A board would write one every 32 fuel.

No enumeration type crosses the interface, the arena descriptor is as built, and `smlm_port_queue_t` is deleted; design section 14 has the declarations.

## Trace and evaluator

### The trace

Design section 17 gives the format. Its decisions, against RV H16 and M5 and RV2 H14 and H15:

- **Fixed layouts.** Every field is an unsigned integer of fixed width, little-endian, written field by field and never as the memory of a C object, so no padding and no host order reaches a trace. A payload is a fixed sequence of fields, followed for a kind that carries bytes by those bytes. A member of a C structure is written at its declared width, so the period is 64 bits, and the build asserts that an event record with its queue number fits the 16-bit length.
- **Nothing in a record grows with the configuration.** An observation is its clock reading. A queue with something new has an `admit` record of its own, so no record needs a count for every queue.
- **One sequence number, and the rest computed.** The header holds the sequence number of the record and the fuel count. The number of a run, and the fuel a run had spent at a `stop`, are computed by the reader. A `stop` has no payload.
- **Host calls are inputs and their results are outputs.** `load` carries the policy. `result` carries what a call returned and what it wrote to its caller's outputs, with zero for an output it did not write, so the engine never reads a caller's storage to write a trace (RV2 M6).
- **A tranche names its subject**: the scope, the process, the app or the record it acts on, so two expiries of equal cost are told apart in a production trace (RV2 H16).
- **The configuration, not the arenas.** A board's arena that exactly holds its native `smlm_required` can be too small for a simulator whose pointers are wider, so `init` records the configuration and which classes of arena the host supplied, and a replay sizes its own arenas. What a load reserves within the three capacities is counted in the same bytes on every host, so admission replays; the layouts that make this true are the allocation and admission gates'.
- **A reader with limits of its own.** The sum of the recorded grants is chosen by whoever wrote the trace, so it limits nothing. The tool has its own limits for the bytes and records of a trace, the length of a text line, the memory the configuration requires and the total fuel of the runs, checks each count and sum before it allocates or runs, and refuses with the sequence number of the record. A reading is complete, partial, when the trace ends with `overflow`, or refused, and a trace that ends inside a call without `overflow` is refused. The binary reader and the text reader are fuzzed, and an independent decoder checks the writer.
- **A trace is a decision of the deployment.** It holds every byte the apps received. A port supplies a sink only where that is acceptable.

The kinds are one enumeration in the runtime until a second language reads traces, when they become a specification (tracker item `trace_spec_for_evaluator`). A process event is one kind for each form, with a layout that the gate defining the operation states.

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

Fourteen or fifteen of each 32 fuel go back to the host unspent. The planning test subtracts 15 for each grant and so counts 2 usable fuel in this window, far below the app's cap. That is a safe estimate over every sequence of unit costs: a configuration that it reports can still make progress, as this one does, and none can be starved.

### A deadline observed at the end of an exhausted grant

A process holds a loan with a deadline T. Its turn ends exactly as the grant is used up, and the observation after the turn reads a clock value past T. No stop is pending and the run's deadline is ahead; otherwise STOP or DEADLINE comes first, by the order of the loop, and the state is the same.

| Step | What happens |
|---|---|
| The observation | `now` passes T. The scope is due. Nothing is charged and nothing is done. |
| The same pass | The mandatory queue has work. Its `Expire` tranche is priced and nothing is left: GRANT with that cost, wake time zero. |
| While the host has control | Nothing runs. The holder is ready and cannot run: mandatory work is ahead of it. |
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

With a duration of 50 instead, the opening step moves the alarm to 950. When that fires the run returns STOP. At the next entry, say at 960 with the same deadline, the scope is due, so `arm` arms the run's deadline of 1,000, and `Expire` runs first. If the host's deadline has passed by then, the run returns DEADLINE before anything, and the scope stays due for the run after it.

### A turn whose worker is ended while mandatory work runs

The case of [Call boundaries](#call-boundaries): P holds a saved turn with 64 of credit and one scope; Q is ready with a step of 2; the entry observation makes the scope due; `Expire` and `RemoveMark` cost 16 each; P's first cleanup step costs 9.

| | One grant of 32 | Two grants of 16 | Single-step mode, 32 |
|---|---|---|---|
| `Expire` | P ends. Its slot is ready, cleanup pending. The turn is not judged. | The same, then GRANT with 16 needed | The same, in a call of its own |
| `RemoveMark` | In the same call | In the second run, after an entry observation that takes nothing new | In a call of its own |
| `Settle` | P's slot holds the turn; 9 fits 64 | The same | The same |
| Returns | GRANT, 9 needed | GRANT, 9 needed | GRANT, 9 needed |

All three have spent 32, none has spent credit, and their saved states are equal.

### A source behind a remainder

The case of [The rotations](#the-rotations): sources A and B, a service cap of 17, a record for A in every period whose tranche costs 16, and for B a record always pending whose tranche costs 2.

| Period | What happens | Source cursor after |
|---|---|---|
| 1 | The service turn has 17. A's tranche commits and puts the cursor past A. A has no work. `Settle` gives the turn to B; 2 does not fit 1; the turn ends. | At B |
| 2 | The turn goes to the first ready source at or after B, which is B. Eight of its tranches commit, the ninth does not fit 1, and the turn ends. A's record waits. | At A |
| 3 | As period 1 | At B |

Each source is served in every second period. With the cursor left at A in period 1, A would lead every turn and B would never run.

### A cost that changes between two runs

A process is about to execute `receive` on an empty mailbox, its turn has 1 of credit, and the grant runs out: GRANT with 1 needed. Between the runs a host endpoint posts one byte. The next run is entered at clock 100 with a grant of 16 and a deadline of 101, and the port's clock reads 101 from then on.

| Step | What happens |
|---|---|
| The entry observation | Reads 100. Nothing is due. |
| `Settle` | Asks the cost again, because a host call lies between: 3, which does not fit the credit of 1. The turn ends. No unit has committed since the observation, so the clock is not read, and the app's books are settled against 100. |
| The poll and the deadline test | No stop; 100 is before 101. |
| The selection | Whatever is runnable now: a turn of another owner, or this app's next turn if its books allow one. Its first unit is priced and commits. If nothing is runnable, IDLE, with a wake time later than 100. |

Had the engine kept the cost of 1, it would have handed out a quantum that commits nothing. Had the end of the turn read the clock, the run would have returned DEADLINE with nothing spent although it was an opportunity.

## Charging granularity

FS finds that the design's structure is the one Chez Scheme and BEAM use: one counter that merges the fuel left with the distance to the next poll, and a flag read only when it runs out. It proposes, for later, charging a basic block at once where the whole block fits. A different way of charging changes a decision of this note only if it breaks one of five things, and each is part of the worker contract.

| What must hold | What depends on it here |
|---|---|
| A call returns in the state, with the fuel left and the fuel needed, that per-step charging gives | Common prefix; replay; single-step mode |
| A call never spends more than its quantum | Conservation; the fragment bound; `POLL` as a bound on fuel between polls |
| The largest amount a call can report as needed is `MAXSTEP` | `POLL` ≥ `MAXSTEP`; the smallest dispatch; the carry of at most `MAXSTEP` − 1; the smallest cap; the opportunity |
| The cost floor holds for whatever is charged at once | The time between polls |
| A unit that ends a process or halts an app is the last of its call | Call boundaries |

## Concurrency and failure

One thread changes an engine. Four kinds of word are written from elsewhere: the stop flag, by any context; and for each ring the published index with the records below it, and the loss count, by that ring's producer. The engine reads the first at a poll, the second at an observation and the third in `smlm_health`. The ownership gate adds the words of a transfer record under the rule of an intake.

| Failure | Result | What is left behind |
|---|---|---|
| The grant cannot pay the next unit | GRANT with its exact cost | The agenda as it was. Nothing is spent on the unit. |
| A stop request during a run, before the exchange | The run returns within `POLL` fuel, with the reason STOP or, after its last poll, with the reason it was about to return for | The turn in flight is saved. The request is consumed. |
| A stop request between runs, or after the exchange | The next run returns STOP at its first poll | Nothing spent |
| A stale alarm | At most one run that returns STOP with nothing spent | Nothing |
| The port's clock goes back, or reads 2⁶² or more | The engine keeps its previous time, or 2⁶² − 1 | Nothing. The health report shows a clock out of range. |
| A ring is full | `smlm_post_isr` returns false and the ring counts a loss, up to 2³² − 1 | The ring as it was |
| A queue number outside the configuration | `smlm_post_isr` returns false | Nothing, and no count |
| The trace sink is full | One `overflow` record, then no more records | The engine runs on. A reader reports the trace as partial. |
| A trace exceeds a limit of its reader, or is malformed | The reader refuses, with the sequence number of the record | Nothing allocated or run for the refused part |
| `smlm_init` refuses | An error code | The arenas untouched, `*out` unchanged |
| `smlm_run` before `smlm_start` | The loop's own result: STOP if one is pending, DEADLINE if it has passed, else IDLE | Nothing |
| A host call changes what a saved turn's worker would do | The next run judges the turn at its first pass and ends it if its unit does not fit | No clock reading, no fuel |
| An engine whose apps have all stopped | Runs what is left for them, then IDLE with the wake time of what is outstanding | |
| The arenas cannot be made quiet | The host keeps the memory and resets | |
| The host makes no opportunity that it owes, or sleeps past a wake time | Nothing runs, mandatory work included. Each result says what is owed: a wake time of zero and the fuel needed, or the wake time. | The state as saved. This is outside any guarantee. |

## Ideas and their verdicts

| Idea | Verdict | Evidence, or what settles it |
|---|---|---|
| `emergency_allowance` | Refuted | The argument under [Mandatory work](#mandatory-work). The broken configuration `overdraw` shows the unaccounted form failing `NoOverdraw`. |
| `detach_then_meter` | Adopted in the design; untested until the model runs | A process is detached by the unit that ends it, a halt is one change of the app, and what follows is tranches ahead of everything. `Conservation`, `MandatoryFirst`, `HaltedNeverRuns` and `MarksRemoved` on the configurations `deadline` and `halt`. |
| `keep_poll_remainder` | Refuted | A cutoff is an observation point, and a stop is addressed by its run and the fuel spent. The broken configuration `hidden_cutoff` shows what an entry that does not observe allows. |
| `one_attention_word` | Adopted in the design; untested until the model runs | `StopWithinPoll` and `StopHonored`, the second with no assumption about the host. `bench/fuel_overhead` measures the poll. |
| `stop_consumed_by_return` | Adopted in the design; untested until the model runs | `StopHonored` under engine fairness alone, with the request placed before and after the exchange |
| `judge_turn_when_next` | Adopted in the design; untested until the model runs | A turn judged only when it is next, and an ended slot that stays ready, make every decision independent of call boundaries. The pair module's `SameAtSameSpend` on the case of RV2 H1, and its broken configuration `settle_per_call`. |
| `cursor_moved_by_unit` | Adopted in the design; untested until the model runs | `CursorPastLast` and `SourceProgress` on the configuration `sources`, and the broken configuration `cursor_at_turn_end` |
| `cost_floor_from_cycles` | Adopted as a rule of the cost profile; untested | B1.3's table of worst cycles per instruction and its measurement of B and E, compared with the profile |
| `clear_stack_in_own_turns` | Adopted in the design; untested until the model runs | The configuration `churn`: `AppProgress` of the other app and `MandatoryAnswers` |
| `zero_to_high_water` | Untested; the amount cleared is G6's and G3's | B1's measurement of clearing time with and without it |
| `drop_deferrable_class` (on `g8b_firmware_integration`) | Implemented | The class is deleted from design section 11. No source of it exists. |

## The models

Three items follow this note. None is part of it.

### The scheduler model

`spec/tla/Sched.tla`, hand-written TLA+, checked by `spec/tla/run.sh`. It models the transition system of this note: the [state](#state) is its variables, with ghosts for the properties, and the [transitions](#transitions) are its actions.

**The engine's side is one operator over one rule.** `Pending` is [the rule](#the-rule), a pure selector on the saved state. `Decide` maps the engine's variables to the one engine action that is next: a zero-fuel transition, the `Unit` that `Pending` gives, or a `Return`. `Next` is that action or an action of the environment. A `Unit` action commits exactly one unit. A hand-out is two variables, the worker it was given to and what is left of its quantum, so the model's `left` and credit are the logical values of [Conservation](#conservation), and whether a call may go on is a property, not an assumption. A ready worker has its pending unit, with its cost and outcome, from the moment it becomes ready; the environment chooses it in the same action, and an action of the environment can replace it, which is how a cost changes (RV H4, RV2 H4).

**Constants.** A configuration that is explored exhaustively may use any constants that keep the rules' conditions: `POLL` ≥ `MAXSTEP`, Q a multiple of `MAXSTEP` and at least twice it, caps of at least `MAXSTEP`. Its traces are not handed to the engine. A configuration whose trace is handed to the engine uses the design's constants, `MAXSTEP` = 16, `POLL` = 32 and Q = 128, and a script: the costs and outcomes of every worker's units, the host's calls and the clock's answers are constants of the configuration, so its behaviors are one path or the few that the scenario leaves open (RV2 H16). Costs of 1, 2, 10, 17, 19 and 271 then appear as themselves.

**Nothing in the state counts up** (RV H18, RV2 H17). Time is kept as distances that count down and stop at zero: for each scope deadline and each timer, for the run's deadline and for the returned wake time, the ticks that remain on the true clock, with one bit for each scope that says whether the engine's `now` has reached it; for the period, the phase and one bit for "a boundary has passed since the last observation". `Tick` moves all of them. No age is kept, so the host can stay away for ever without adding states, and no bound on its absence is a constant of any configuration. Fuel is kept for the run in progress only, as `left` and what the run has spent, both bounded by the grant. The accounts are not kept as totals: that every unit is paid is a property of the `Unit` action. Marks, scopes and process slots are bounded by the configuration, and what is owed for them is their present number.

**Actions and how the engine shows each.** Every transition is one named action with its parameters, and the last action is a variable, so a trace is a list of actions. A test observes each action of a trace on the engine as follows.

| Action | Side | Seen on the engine as |
|---|---|---|
| `Enter(fuel, deadline)`, `StopApp(a)`, `Change(w, unit)` | Environment | The host call the test makes: a `run` or `stop_app` record, or a call that changes what a scripted worker has pending |
| `Tick`, `Publish(q)` | Environment | The answers of the test port's `now`, which posts the records: `observe`, `admit` and `record` |
| `RequestStop` | Environment | A stop that the test port requests: from `poll`, at the fuel the trace gives, which that poll finds and a `stop` record shows; from the `alarm` call that disarms, which no poll finds; or from the trace sink at the `return` record, which the next run finds |
| `AlarmFire` | Environment | A stop requested from `poll`, as above |
| `Observe`, `Period`, `Round`, `Verdict`, `Dispatch`, `Pass`, `TurnEnd`, `Return` | Engine | The record of the same name |
| `Poll` | Engine | A call of `port.poll` with the fuel spent |
| `Arm(at)`, `Disarm` | Engine | A call of `port.alarm` |
| `Unit(w, cost, outcome)` of a process | Engine | The entry that the test's scripted worker logs when it commits a unit |
| `Unit` of a source, `Expire(s)`, `EndHalted(a)`, `RemoveMark(p)` | Engine | A `tranche` record, whose subject names the record, the scope, the app or the process |
| `End(p, why)`, `Halt(a)` | Engine | In M2 the scripted worker's log and the `tranche` record; from the messaging milestone on, a process event |

`Expire`, `End` and `RemoveMark` are the vocabulary shared with the ownership model of gate G7b, which must accept the scheduler model's expiry traces.

**Environment assumptions**, each a named formula apart from the properties.

| Name | Assumption | Needed by |
|---|---|---|
| `EnvOpportunity` | Whenever the host owes a call, an opportunity follows: a run with at least `MAXSTEP`, a deadline later than the clock, and no stop pending at its first poll. The host owes a call while the last result's wake time is zero, once the true clock has reached that wake time, after a `StopApp` or a `Change`, and after a `Publish`. | Every liveness property but `StopHonored` |
| `EnvTime` | The clock keeps advancing | `ExpiryReclaimed`; progress of a capped app or of capped service |
| `EnvBusy` | A worker named busy never waits and never ends | `AppProgress` |

Not assumed: that the scheduler selects apps fairly, that a worker yields, that a source ever runs out of records, that stops are finitely many, that the alarm fires, or that the host calls again after a stop. The engine's own action is weakly fair. The alarm is not needed for any eventuality, because every turn ends within Q fuel and is followed by an observation; what the alarm adds is the bound of `POLL` fuel, which `AlarmEarliest` and `StopWithinPoll` state.

**Properties.** An action property is a statement about every step of one action, checked as an invariant over a ghost that the action sets.

| Property | Kind | States |
|---|---|---|
| `Conservation` | Invariant | In a run, `left` plus what the run has spent is the grant; at a return, what is reported as spent is that amount |
| `EveryUnitPaid` | Action property | A `Unit` lowers `left`, and in a turn the credit, by its cost, and raises exactly one account and the fuel count by it. No other action changes them. |
| `NoOverdraw` | Invariant | `left`, every credit, deficit and allowance are never negative, and no allowance exceeds its cap |
| `FragmentBound` | Invariant | At a GRANT return, `left` is below the fuel needed, which is at most `MAXSTEP` |
| `NeedExact` | Invariant | At a GRANT return, the fuel needed is the cost of `Pending` of the saved state; at any return the wake time is zero exactly when `Pending` is not none |
| `Settled` | Invariant | At every hand-out to a turn, and at every return at which the mandatory queue is empty: the turn in flight holds a ready worker whose unit fits its credit. At every poll and return: an app that holds no turn, with no ready worker or with an allowance below `MAXSTEP`, has no deficit; the credit of a turn is at most what was lent. When a round starts: every carried deficit is below `MAXSTEP`. |
| `HandOutStraight` | Invariant | Inside a hand-out, after a unit whose worker goes on and whose next unit fits what is left of the quantum, `Pending` is that worker's next unit |
| `OpportunityCommits` | Invariant | A run that was an opportunity, with `Pending` not none at its first poll, has committed a unit when it returns |
| `ObserveIdempotent` | Invariant, on a ghost copy | After an `Observe` with the same clock and nothing newly published, the engine's variables equal the copy taken before it |
| `ObserveAfterUnit` | Invariant | Within a run, every `Observe` but the first follows a `Unit` with no `Observe` between |
| `PollsApart`, `PollDistance` | Invariants | Two polls of a run differ in the fuel the run had spent, by at most `POLL` |
| `StopWithinPoll` | Invariant | Fuel spent since a stop request that no exchange has consumed is at most `POLL` |
| `MandatoryFirst` | Invariant | No step and no ordinary tranche commits, and no `Settle` acts, while the mandatory queue has work |
| `ExpiredHolderNeverRuns` | Invariant | The holder of a scope commits no step after an entry, or the end of a turn, at which the clock itself, not the engine's value, was at or past the scope's deadline |
| `HaltedNeverRuns` | Invariant | No process of a halted app commits a step, and a `Halt` changes nothing but the app's state and generation |
| `MandatoryAnswers` | Action property | Every mandatory tranche removes one thing that exists: a due scope from the set, a process slot from those a halt has to visit, a mark from an ended process |
| `AlarmEarliest` | Invariant | Inside a run, after every unit and before every hand-out in which no scope is due, the armed value is the earlier of the run's deadline and the first scope deadline; before a hand-out in which a scope is due, it is the run's deadline |
| `AlarmNeverPast` | Invariant | The engine arms no value at or before `now` |
| `TurnEndCause` | Invariant | A turn ends only by a yield, by a unit above its credit, or with no ready worker |
| `CursorPastLast` | Invariant | Each cursor stands just past the last holder of its rotation that committed a unit, or where the last `Round` put it |
| `SourceOrder` | Action property | The tranche of a source acts on the first of its pending work in the order the source states |
| `PeriodCap` | Invariant | For an owner with a cap, the turns dispatched in a period spend at most the cap in it, and turns dispatched earlier spend at most Q more, over all owners. Mandatory tranches and owners without a cap are not counted. |
| `WakeAhead` | Invariant | A wake time other than zero is later than `now` |
| `StopHonored` | Liveness, under engine fairness alone | A stop request made during a run, before its exchange, leads to the return of that run |
| `MarksRemoved` | Liveness, under `EnvOpportunity` | A process that ended with marks eventually has none |
| `ExpiryReclaimed` | Liveness, under `EnvOpportunity`, `EnvTime` | A scope open at its deadline eventually leaves the set, and its mark is removed |
| `AppProgress` | Liveness, under `EnvOpportunity`, `EnvBusy`, `EnvTime` | A busy app commits units again and again, whatever the other apps and the sources do |
| `SourceProgress` | Liveness, under `EnvOpportunity`, `EnvTime` | An admitted record is eventually released, whatever the apps and the other sources do |

Each eventuality has a measure that the argument and the model's comments state, so that the property is not carried by fairness alone. `StopHonored`: the fuel left in the current hand-out, which every unit lowers by at least 1. `MarksRemoved` and `ExpiryReclaimed`: the due scopes, then the slots that halts have to visit, then the processes ahead in the queue, then the marks left; no scope opens while mandatory work is pending, because no step runs. `AppProgress`: the mandatory work pending, then the turns ahead of the app in the round and of the other kind. `SourceProgress`: the sources between the cursor and this one, then the records ahead in the ring, then what is left of the first record, which every tranche of it lowers and which is a variable of the model.

**The assumptions are satisfiable, and each property has something to show.** For every liveness property the table of checks has a witness row beside it: a configuration whose only property is the negation of "the assumptions hold and the progress in question happens again and again", expected to fail. Its counterexample is a behavior in which the assumptions hold and the progress happens, so a property cannot pass because its assumptions exclude every behavior or because its premise never occurs. The runner turns deadlock checking off, so nothing is left to a state with no successor: whatever must keep going is one of the temporal properties above.

**Configurations that pass**, explored exhaustively with small constants.

| Configuration | Contains | Shows |
|---|---|---|
| `Sched.cfg` | Three apps (one busy, one that yields, one that waits and ends), one source, cutoffs and stops anywhere | Every invariant |
| `Sched_step.cfg` | The same in single-step mode | Every invariant |
| `Sched_progress.cfg` | The same, smaller | The liveness properties |
| `Sched_books.cfg` | RV H5, RV H3 and RV2 H2: a cap one above a step; a process that waits beside one whose step does not fit the remainder; a turn left in flight with its owner's allowance lent out; a period boundary at every point | `Settled`, `OpportunityCommits`, `PeriodCap` |
| `Sched_grants.cfg` | The first review case, with every division of the window | `AppProgress`, `SourceProgress`, `FragmentBound` |
| `Sched_deadline.cfg` | The second review case, R3 D3, and RV2 H1: a saved turn whose worker's scope is due at entry, beside a second ready process | `Conservation`, `MandatoryFirst`, `ExpiredHolderNeverRuns`, `MarksRemoved`, `ExpiryReclaimed` |
| `Sched_alarm.cfg` | The third review case and its mirror; RV H9, a scope due at entry in single-step mode; RV H10, a scope opened inside a hand-out, with the clock advancing between units; several scopes due at once beside one that is not | `AlarmEarliest`, `AlarmNeverPast`, `StopWithinPoll`, `StopHonored` |
| `Sched_yield.cfg` | The yield loop of G1R H2 with a stop requested inside it; a turn that ends at a yield with `MAXSTEP` or more of credit | `PollDistance`, `PollsApart`, `StopWithinPoll`, `TurnEndCause` |
| `Sched_sources.cfg` | RV2 H3: two sources and a cap one above a tranche. RV2 H7: two timers due at one observation; a service tranche that wakes an app when no app is eligible. A record that takes several tranches. | `CursorPastLast`, `SourceOrder`, `SourceProgress` |
| `Sched_cost.cfg` | RV2 H4 and H5: a `Change` of the pending unit of a saved turn's worker between runs and between units of other workers; an entry whose deadline is one tick after its reading | `NeedExact`, `OpportunityCommits`, `ObserveAfterUnit` |
| `Sched_wake.cfg` | RV2 H6 and M3: an app asleep on its cap that holds a loan; a due timer behind a used-up service cap; a host that sleeps until the wake time | `WakeAhead`, `ExpiryReclaimed` |
| `Sched_halt.cfg` | RV2 H10: an app with several live processes, some with marks, halted by a fault, by an expiry and by `StopApp`, also while it holds the turn | `HaltedNeverRuns`, `MandatoryAnswers`, `MarksRemoved` |
| `Sched_churn.cfg` | A parent that spawns a child that returns at once, in a loop, beside an app that stays ready; the same with a child that makes one mark | `AppProgress` of the other app, `MandatoryAnswers` |
| `Sched_cleanup.cfg` | A cleanup and a clearing that meet an exhausted period allowance and take several periods; the same in an app that was stopped | `Settled`, `PeriodCap`, and that the slot runs no instruction before its clearing is paid |

**Broken configurations.** Each selects one fault and fails with the one property named, and every property above has at least one.

| Configuration | Fault | Fails |
|---|---|---|
| `Sched_broken_keep_fragment.cfg` | The engine adds the unspent part of a grant to the next run | `Conservation` |
| `Sched_broken_free_mandatory.cfg` | A mandatory tranche runs without a charge when nothing is left | `EveryUnitPaid` |
| `Sched_broken_overdraw.cfg` | A mandatory tranche is charged to a grant that cannot pay it | `NoOverdraw` |
| `Sched_broken_grant_fits.cfg` | A run returns GRANT for a unit that costs exactly what is left | `FragmentBound` |
| `Sched_broken_kept_cost.cfg` | The engine keeps a cost across a `Change` | `NeedExact` |
| `Sched_broken_late_books.cfg` | The books are settled when the cursor reaches the app | `Settled` |
| `Sched_broken_stale_remainder.cfg` | A remainder passes to a worker whose unit does not fit it, and the turn stays in flight | `OpportunityCommits` |
| `Sched_broken_zero_duration.cfg` | A scope may open with a duration of zero | `HandOutStraight` |
| `Sched_broken_observe_acts.cfg` | Every observation moves the source cursor | `ObserveIdempotent` |
| `Sched_broken_observe_every_end.cfg` | The end of a turn observes also when no unit has committed since the last observation | `ObserveAfterUnit` |
| `Sched_broken_idle_pass.cfg` | A pass that ends a turn goes round to the poll again without a unit | `PollsApart` |
| `Sched_broken_yield_no_poll.cfg` | No poll between a yield and the next turn | `PollDistance` |
| `Sched_broken_ack_at_entry.cfg` | The entry clears the stop flag and goes on | `StopWithinPoll` |
| `Sched_broken_turn_first.cfg` | The turn in flight resumes ahead of mandatory work | `MandatoryFirst` |
| `Sched_broken_hidden_cutoff.cfg` | An entry with a turn in flight does not observe | `ExpiredHolderNeverRuns` |
| `Sched_broken_halt_lazy.cfg` | A live process of a halted app can be selected before the tranche that ends it | `HaltedNeverRuns` |
| `Sched_broken_cleanup_mandatory.cfg` | The cleanup of an ended process runs as mandatory tranches | `MandatoryAnswers` |
| `Sched_broken_alarm_latest.cfg` | Opening a scope arms the alarm for that scope | `AlarmEarliest` |
| `Sched_broken_alarm_at_handout.cfg` | The alarm is armed before a hand-out only | `AlarmEarliest` |
| `Sched_broken_alarm_due.cfg` | A due scope is armed | `AlarmNeverPast` |
| `Sched_broken_credit_only.cfg` | A call that leaves nothing of its quantum ends the turn, whatever its result | `TurnEndCause` |
| `Sched_broken_cursor_at_turn_end.cfg` | A cursor moves only at the end of a turn, past the worker that holds it then if that worker ran | `CursorPastLast` |
| `Sched_broken_timer_as_registered.cfg` | Timers that are due together fire in the order in which they were registered | `SourceOrder` |
| `Sched_broken_period_return.cfg` | The unspent credit of a turn of an earlier period returns to the new allowance | `PeriodCap` |
| `Sched_broken_wake_due.cfg` | A due timer behind a used-up service cap contributes its deadline to the wake time | `WakeAhead` |
| `Sched_broken_free_unit.cfg` | A unit that costs nothing | `StopHonored` |
| `Sched_broken_ordinary_first.cfg` | An ordinary tranche may run ahead of mandatory work, with a source that always has work | `ExpiryReclaimed` |
| `Sched_broken_service_first.cfg` | Ordinary service runs at every entry, ahead of the turn in flight | `AppProgress` |
| `Sched_broken_no_alternation.cfg` | An app turn is always preferred to a service turn | `SourceProgress` |
| `Sched_broken_host_absent.cfg` | `EnvOpportunity` without its first clause: the host does not call again while the wake time is zero | `MarksRemoved` |
| `Sched_broken_wake_ignored.cfg` | `EnvOpportunity` without its second clause: the host sleeps past a wake time | `ExpiryReclaimed` |
| `Sched_broken_stop_every_run.cfg` | `EnvOpportunity` is dropped: the host requests a stop before every run that has enough fuel | `AppProgress` |
| `Sched_broken_deadline_now.cfg` | `EnvOpportunity` is dropped: every deadline is the present | `AppProgress` |

**Exported traces.** A witness configuration has the design's constants and a script, and states the negation of the scenario's last state, so that the checker's counterexample is the trace. The item adds `Sched_witness_<name>.cfg` rows, a line about them in the directory's README, and a Ruby tool that turns a counterexample into a file of actions, one a line. The traces are build outputs. Whether the installed checker writes a counterexample in a machine-readable form, or the tool parses its log, is checked by the item; this note has not verified it. There are four kinds of trace, and an M2 test treats each differently (RV H17).

| Kind | From | What the test requires of the engine |
|---|---|---|
| A scenario | A witness configuration | Driven by the environment's actions of the trace, the engine takes the engine's actions of the trace, all of them and in order |
| A faulty engine, finite | The same script with one fault of the broken configurations selected, failing an invariant | Driven by the environment's actions, the engine departs from the trace at the faulty action, and the test names the action it took instead |
| A faulty engine, repeating | The same, failing a liveness property with the assumptions kept | Driven round the loop of the trace, the engine commits the unit that the trace never commits, within a number of rounds that the test states |
| A host that owes | A script whose host breaks `EnvOpportunity` | The engine reproduces the trace: it commits nothing, and each result says what is owed |

The scenarios, by name:

| Trace | Scenario |
|---|---|
| `grants`, `fault_at_grant_end`, `deadline_at_grant_end` | The first two review cases and R3 D3, with tranches of 1 and of 6, 6 and 4 |
| `cutoff_then_expiry`, `expiry_then_cutoff` | The third review case and its mirror |
| `yield_stop`, `yield_credit_left`, `stale_alarm`, `saved_turn_crosses_period` | A stop inside the yield loop; a turn that ends at a yield with credit left; an alarm that fires after the last poll; a saved turn whose credit returns to the deficit alone |
| `stop_at_each_poll` | A stop found at the first poll of a run with nothing spent, at a poll inside a turn, and at the poll after the observation that ends a turn |
| `stop_in_last_unit` | A request during the last unit the grant can pay: STOP, in the state GRANT would have returned in |
| `stop_after_last_poll`, `stop_after_exchange` | A request from the disarming `alarm` call: the run returns GRANT and the next run is not stopped. A request at the `return` record: the next run returns STOP with nothing spent. |
| `prefix_10` | RV H2: steps of 10 under a grant of 32 and under two of 16 |
| `remainder_too_small`, `sleep_at_turn_end`, `turn_in_flight_books` | RV H3 and H5, with a cap of 17; RV2 H2 |
| `ended_under_mandatory` | RV2 H1, under one grant of 32, two of 16, and single-step mode |
| `source_behind_remainder`, `timers_due_together`, `wakeup_at_round_start` | RV2 H3 and H7 |
| `cost_changes_between_runs`, `turn_invalid_at_entry` | RV2 H4 and H5 |
| `asleep_with_loan`, `due_timer_behind_cap` | RV2 H6 and M3 |
| `halt_many` | RV2 H10: a fault under `restart-app` in an app of 20 processes, three of them with marks |
| `expiry_due_at_entry`, `scope_opened_in_handout` | RV H9 and H10 |
| `window_spill` | RV H6: an app below its cap in a period in which the host supplied 271 |
| `churn`, `cleanup_at_cap` | The two cases of the G6 note, with a cleanup of 19 and a clearing of 216 |
| `expiry_paused`, `expiry_running`, `expiry_exhausted` | A scope that expires while its holder is paused, while it runs, and at a grant that is used up. Shared with the ownership model. |

### The pair module

`spec/tla/SchedPair.tla` checks the two statements that are about two executions and so are not invariants of one (RV2 H17). It instantiates the engine's side of `Sched` twice against one environment: the same workers with the same scripts, a clock that does not advance, no host call but `Enter`, and no stop. The copies differ in how their fuel is divided and in their mode: each takes any grants, and one of them may be in single-step mode. Each keeps the list of the units and decisions it has made, which a bound on the total fuel keeps finite.

| Property | States |
|---|---|
| `SameSequence` | The list of one copy is a prefix of the list of the other |
| `SameAtSameSpend` | When both copies are at a return for want of fuel and have spent the same fuel, their saved states are equal |

| Configuration | Contains | Result |
|---|---|---|
| `SchedPair.cfg` | Two apps and a source; the case of RV2 H1; steps of 10 | Both hold |
| `SchedPair_broken_settle_per_call.cfg` | The turn is judged after every call, and an ended slot is not ready until its marks are removed | Fails `SameAtSameSpend` |
| `SchedPair_broken_left_decides.cfg` | With nothing left, a run returns before the end of a turn that is due | Fails `SameSequence` |

### The ring model

`spec/tla/Ring.tla`: one ring, its producer, the engine's observation and tranche, the stop flag, the alarm, and the life of the arenas. It is a small model of its own, because none of its state is the scheduler's.

| Part | Content |
|---|---|
| Variables | For each slot, whether its bytes are absent, partly written or complete, and whether a tranche of the engine still reads them; the published and released indices, in a width of a few bits so that they wrap within the run; the index loaded at the last observation; the loss count, which stops at a small maximum; whether the sources are enabled, a handler is in progress, a transfer by hardware is outstanding, the alarm is armed, its handler is in progress, a copy of the engine pointer is held; who owns the arenas |
| Environment actions | `Write`, `Publish`, `Full`, `RequestStop`, `HandlerEnter`, `HandlerExit`, `TransferStart`, `TransferEnd`, `AlarmFire` |
| Engine and port actions | `Observe`, `Read`, `Release`, `HealthRead`, `Disable`, `Abort`, `Confirm`, `Disarm`, `ClearPointer`, `Init`, `HandOff` |
| Properties | `NoTornRead`: the engine reads only complete bytes. `NoReuse`: the producer writes no slot that a tranche still reads, which the model tracks apart from the released index (RV2 H17). `FullExact`: a post is refused exactly when published minus released, modulo the index width, equals the capacity, at every position of the indices. `LossCounted`: every refused post raises the loss count by one until it stops. `QuietAtHandOff`: after `Init` requires quiet, and after `HandOff`, no `Write`, `Publish`, `RequestStop`, `AlarmFire` or transfer touches the arenas. |
| Broken configurations | `publish_first` fails `NoTornRead`. `release_early` fails `NoReuse`. `compare_with_sum`, which tests the published index against the released index plus the capacity, fails `FullExact`. `two_producers` fails `LossCounted`. `handlers_only`, which waits for handlers and not for the hardware's transfer, `alarm_armed` and `stale_pointer` each fail `QuietAtHandOff`. |

It models orders of operations. The memory orders of the C atomics are checked by the queue test under ThreadSanitizer, and the index arithmetic by CBMC at the full width.

### spec/sched

One item aligns `spec/sched` with this note. Relation names are proposals.

1. **The books.** The stored status of an app goes. Forfeiture, sleep and retirement are settled after the observation that follows a turn, and at no other time; `verdict` reads the balances of an app that holds no turn, and the balances of the owner of a turn in flight are constrained only together with its credit. A case with a period boundary between the end of a turn and the next dispatch, the case of RV2 H2, and a variant with the verdict at the cursor, which fires on `review_cap17`.
2. **A remainder passes only if the next step fits it**, for a process that waits. A process that ends, or is ended by the `:kill` event, keeps the turn for its cleanup. `idle_resume` then has no instance: a resumed turn always runs a step.
3. **Rotation by cursor.** The tables `rot`, `leave` and `wake` state a cursor that stands just past the last process that committed a step. A process that was chosen and did not run stays first. A variant that moves the cursor only at the end of a turn, which fires on the case of RV2 H3 stated for two processes.
4. **A turn that ends at a yield.** A worked case with the design's constants, and a variant in which a yield does not return the credit, firing `round_conservation`.
5. **A period overshoot of exactly Q.** `period_overspend` forbids more than Q. A case in which a boundary passes after a turn is dispatched and before its first step (tracker item `sched_forbids_overshoot_of_exactly_q`).
6. **The column `given` of `resume_credit` and of `expect_resume` is deleted.** No transition reads it.
7. **Single-step quanta.** A mode fact under which each quantum is the cost of the next step. The twin of the cut-invariance constraints must hold under it.
8. **The constraints that never fire** each get a case or a variant, or are deleted (tracker item `sched_constraints_never_fire`).
9. **The README and the table of design section 18** follow, with open findings 1 to 3 closed by the design sentences that close them.

## Tests M2 derives

Each test has a passing case and a seeded failure that shows the check ran. A seed is an edited input or a deliberately wrong worker or port that the test puts around the engine. None needs an option in the runtime's sources. M2's scripted workers can make and remove marks, open and close scopes with deadlines, change what they have pending when the test says so, and be the processes of an app that halts, so the mandatory queue, the set of deadlines and `arm` are exercised before the ownership milestone brings real scopes.

| Test | Passes when | Seeded failure |
|---|---|---|
| Conservation | Over random scripts of workers, mandatory work, grants from 0 to 64 and stop requests: after every run `spent` is at most the grant, and the sum of `spent` equals the sum of the accounts and the sum of the script's unit costs; after every call of a worker the loop's `left` is the grant less what its calls spent. This is the counting test for the funding rules. | A worker that reports one more fuel left than it had: the accounts differ from the script's costs |
| Exact need | Every GRANT return has `left` below `needed`, with nothing left as well. A next run with exactly `needed`, with no host call in between and an entry that takes nothing new, commits one unit. | A next run with `needed` − 1 commits nothing and reports the same need |
| A cost that changes | The script of [the last review case](#a-cost-that-changes-between-two-runs): after the post, a run with 1 returns GRANT with 3 needed and nothing spent, and a run with 3 commits. Over random scripts with changes between runs and between calls: no call that was handed a quantum commits nothing. | The same script with no post: the run with 1 commits |
| Call boundaries | The script of RV2 H1 under one grant of 32, two of 16 and single-step mode: the three write the same decisions, need 9 and have equal snapshots. Over random scripts with ends, halts and scopes: the ordinary mode, single-step mode and every division of the fuel write the same sequence of units and decisions. | A scripted worker that goes on in its call after a unit that ended a process with marks: the comparison reports the first difference between the modes |
| Opportunity | Over random scripts, every opportunity at whose first poll something is runnable commits a unit. The script of RV H3 returns IDLE from its first run, with the period as its wake time. A saved turn made invalid by a host call, entered with a deadline one tick after the entry's reading and a clock that advances at every reading: `port.now` is called once before the first unit, and a unit commits. | The three hosts of RV H4: no unit commits, and every result reports a wake time of zero and the reason |
| Turn results | The three cases of G1R H1, read from the `turn_end` records and the saved turn, not from the return: the turn ended with 112 returned; in flight with 112; in flight with 113 and 2 needed | The first program with its `YIELD` replaced by `NOP`: no `turn_end` record |
| The books | A cap of 17 and steps of 16: after the first step the verdict is asleep, the deficit is given up, the run returns IDLE, and after the boundary the app enters a new round. The same with the boundary at the observation after the turn: the deficit is kept. Steps of 2, 1 and 16 under a grant of 2: the turn stays in flight, no verdict is written and the deficit is kept. | A cap of 32: the second step runs in the same period |
| Rotation | The script of [A source behind a remainder](#a-source-behind-a-remainder), for 16 periods: each source commits in every second period. The same for two processes of an app. A worker that was chosen and did not run, because the grant ran out, is the first worker of the next turn. | B's tranche costing 1: it fits the remainder and runs in period 1 |
| Source order | Two timers due at one observation, registered in either order: the firings are in the order of their identities. A service tranche that wakes an app when no app is eligible: the `round` record comes at the next app dispatch and not before. | Deadlines one tick apart: the earlier fires first whatever the identities |
| Poll on every path | `YIELD`, `JMP −3` with a stop requested at each poll in turn: no unit commits after the request. Over random scripts with the request made inside a step: at most `POLL` fuel is spent after it. No two calls of `port.poll` in a run carry the same fuel. | A script built to spend exactly `POLL` after the request, checked against `POLL` − 1 |
| Stop consumed | The four rows of the table under [Stop](#stop). A request made by a scripted worker inside the last unit the grant can pay: STOP, with the snapshot that a run without the request returns GRANT in. A request from the `alarm` call that disarms: the run returns its own reason and the next run is not stopped. A request from the trace sink at the `return` record: the next run returns STOP at its first poll with nothing spent, and the run after it proceeds. | A request from the first `port.poll` of the next run: that run returns STOP |
| Mandatory first | A grant of 16 whose last step costs 16 and ends a process with marks owing tranches of 6, 6 and 4: GRANT with 16 spent, 6 needed and a wake time of zero; the next run of 16 runs the three tranches before any step, and they are added to the app's mandatory account | The same process with no mark: the next run begins with a step |
| A halt | An app of 20 scripted processes, three with marks, one of which faults under a halting policy: the faulting step is the last unit of its call and writes nothing for the other 19; three `tranche` records visit 8, 8 and 4 slots at costs 9, 9 and 5; no process of the app logs a unit after the fault; the marks are removed before any step. The same halt by `smlm_stop`: the call reads no clock, and the ends are the first units of the next run. | An app that is not halted: its other processes go on running |
| The first review case | The table of [the review cases](#a-period-allowance-of-32-in-two-grants-of-16), run for 64 periods: one step and at least one tranche in every period. With a service cap of 16: run 2 returns IDLE. | Grants of 15: no step ever, and every return needs 16 |
| Mandatory work at a used-up grant | A scope that an observation after a turn makes due, with nothing left: GRANT with the cost of `Expire`, a wake time of zero, and no unit before it in the next run | The same with fuel left for the tranche: it runs in the same run |
| Common prefix | Steps of 10 and random scripts, a constant clock, no posts: under one grant, every grant size from 16 to 64 and single-step mode, the units and decisions are prefixes of those of an unbounded grant, and two schedules that have spent the same fuel at a GRANT return have equal snapshots | A clock that crosses a period boundary at one cut: the sequences part, and each replays identically |
| Replay | One schedule run twice writes two identical traces, on the simulator and, in M2.7, on QEMU. A stop requested at every poll of a run in turn, in both modes: the replay of each trace writes the same bytes. A run in which the producer posted between two observations while the engine released records: the replay posts the admitted records from `port.now` and every post finds room. | One clock answer changed: the traces differ from that record on. A stop injected one poll later: they differ at the `stop` record. |
| Trace reader | Each refusal of design section 17 is given by a valid trace with one edit, with the sequence number of the record: among them an `admit` short of its records, a trace that ends after a `run`, and one that exceeds each of the reader's limits in turn, which is refused before anything is allocated or run for it. A trace that ends with `overflow` is reported partial. The independent decoder reads every trace of the suite to the same fields. The binary and text readers have fuzz targets, replayed in the gate. | The unedited trace is accepted and reported complete |
| Alarm | The alarm is armed once before the first hand-out and disarmed once before the return, and is not called in a run that hands out nothing, counted. A scope due at entry, in single-step mode: `Expire` commits in that run and the port is never given a time at or before the engine's clock value. Sixteen scopes due at entry beside one that is not: `arm` makes the same number of reads as with none due. A scope opened in the middle of a hand-out: the port is called inside that unit. | A port that never fires: the run goes on to the end of its grant |
| Clock | A port whose clock steps back, or reads 2⁶² or above: the clock values in the engine's decisions never decrease and stay below it. A reading several periods later restores the allowances once. `smlm_init` refuses a period of 2⁶². | The port's raw readings, checked the same way, do decrease |
| Wake time | A due timer behind a used-up service cap, and an app asleep on its cap that holds a loan: the wake time is the next period boundary. Over random scripts: a wake time is zero exactly when the next opportunity commits a unit, and is otherwise later than the entry's reading. | The service cap raised so that the timer can fire: the wake time is zero |
| Service turns | A source that always has work and a busy app alternate turns; of three such sources each commits in every three service turns; service fuel in a period stays within the cap plus one turn | With no cap configured, the same run spends more service fuel than that |
| Own work, own fuel | A parent that spawns a child that returns at once, beside a busy app: the busy app's fuel in every round is what it gets alone, to within 15; the mandatory account of the parent's app stays at zero; the cleanup and the clearing are in its steps account. A cleanup of 19 and a clearing of 216 under a cap of 16 take 2 and 24 periods, the slot takes no process before the first is done, and the new process logs no instruction before the second is. | A child that makes one mark in each life: the mandatory account grows by one tranche a life |
| Queue | A producer stepped against observations and tranches at every interleaving point: an observation admits exactly the records published before it; a slot is written again only after its release; a full ring refuses and counts one loss. With a ring of two slots and both indices started at `0xfffffffe`: a post succeeds and the next two wrap. A loss count started at 2³² − 2 stops at 2³² − 1. The same under ThreadSanitizer with a producer thread. | One post more than the capacity returns false |
| Refusals of `smlm_init` | For each rule, a valid setup with one edit is refused with that code and the arenas are untouched, an `out`, a configuration, a port structure, a descriptor array and a `ctx` inside an arena included. Two edits report the earlier rule. | The valid setup is accepted |
| Opaque engine | Code that reads a member of `smlm_engine_t` does not compile ([negative compile test](../style.md#negative-compile-tests)) | The same code using the interface compiles |
| Chokepoints | Build checks, each by operation: only the observation calls `port.now` and loads a published index; `smlm_request_stop` is the only store of the stop flag, the poll its only load and the return path its only exchange; only `arm` and the return path call `port.alarm`; only the ended path of a worker, the mandatory queue and `smlm_stop` reach the functions that end a process and halt an app | A source file that loads the stop flag elsewhere fails the check |
| Model traces | The four kinds of exported trace, each as its row under [Exported traces](#the-scheduler-model) requires | For a scenario: one engine action of the trace edited, and the test reports the first difference |
| Counting | Per run: one `now` call per observation, and none for a turn that ends with no unit since the last; one atomic exchange per return and none per poll. In the ordinary mode, no call of a worker with a quantum of zero when what is left and the credit are both at least `MAXSTEP`. In single-step mode, at most two such calls in a pass. Outside trace builds no copy of a record before its tranche. | A test port whose `now` the harness calls once more itself: the count is one too many |

The suites run in single-step mode as well as in their own, and under ASan and UBSan.

**A port test, with M2.5 and M2.6.** The host loop with a requester that makes a condition visible, requests a stop and rings the doorbell, placed at each point of the loop in turn: the loop never sleeps with the condition unseen. Seed: a requester that leaves out the doorbell, placed after the loop's check of its conditions: the loop sleeps.

**Costs.** A hand-out costs one load of the stop flag and the arithmetic on three counters. A pass costs at most one search for a ready worker, one dispatch, one end of a turn with its observation, and two askings. An observation costs one clock reading and one read of each queue's published index. A run costs one entry observation, at most two alarm calls beyond those its scopes cause, and one atomic exchange. Nothing is allocated. A record is copied once, by the handler that posts it, and the tranche that consumes it reads it in the ring; a trace build copies it once more, into the trace.

## Where the design records this

| Section | What it holds |
|---|---|
| 3 | The runtime keeps the last clock reading, not a clock. Arenas by memory class at startup. All engine state is in the arenas. |
| 11 | Four kinds of point. The engine loop: workers and the three rules that make the sequence independent of calls, the price before the payment, `settle`, the results, polls and single-step mode. `POLL` from R and the cost floor. Observation, intakes and the three properties. The rotations, the books and `dispatch`. The two classes of service work, mandatory work with the halt, what an app pays in its own turns, the figure for a period, the order within a source, service turns and alternation, the funding rules, what the host owes and the planning test. The guarantees table. |
| 13 | A scope is due by comparison with the clock and never in the step that opens it; the step that opens or closes a scope moves the alarm; ending the holder of a due scope is the first work after the observation |
| 14 | The types, with `poll` in the port; the refusals of `smlm_init`; who owns the memory and the port's context; the results of a run in their order; the port's calls; the clock and its horizon; the alarm; the three words of a ring and their arithmetic; the stop flag's exchange; the host loop; quiet; a host `post` observes; the wake time |
| 16 | The stop bound `POLL` × R + B + E, with a bound for each part of B and E |
| 17 | Single-step mode in every profile. The trace format with its field rules, the reader's refusals, limits and three outcomes, replay with the stop at the fuel its run had spent, and what the evaluator's projection checks. |
| 20 | The G2 row names what the gate settles and the two reviews of this note |
| Appendix B | The stop flag follows Chez Scheme's one pending flag, with the revision that was read |

Sections 13 and 16 and Appendix B are other gates' subjects. Each edit there is the smallest that keeps the document from contradicting section 11. One row of the cost table of section 11 is edited, the one for bulk work, which follows section 7: a chunk is 512 bits counted from the first bit of its operation. The cost of an `EndHalted` tranche is stated in the text of "Service work", and the row "Mandatory tranche" gains it when the cost rows are next edited.

## What other gates own

| Gate | Fixed here | What this note asks of it |
|---|---|---|
| G1, next revision | The engine uses the interpreter's four results and its zero quantum | The G1 note, "One call", says that the fuel needed stays true for as long as the caller waits, because the cost of a ready process's pending step does not change until the step commits, "in this slice and in every later family". This note asked for that sentence, and RV2 H4 refutes it: a `receive` that would wait costs 1, and once a message has arrived it costs what taking the message costs. G1 narrows the sentence to the bring-up slice. In its place: the cost that a call reports is the cost of the pending step in the state at the call, a call with a quantum of zero can be repeated at any time, and the engine asks again after a host call or a unit of another worker. And a step that ends a process, its own or another, is the last of its call. |
| G3 | A process clears its frame stack in its own turns before its first instruction; the scheduler needs no rule for it | With G8a: what a load reserves within the three capacities of the configuration is counted in the same bytes on every host, so that a trace recorded on a board is admitted by the simulator. With G6: whether a high-water mark shortens the clearing. |
| G6 | A slot is one worker whatever it does and stops being ready only by a unit of its own; a process becomes ready only by a unit or a host call; `post` observes; the model cases are in the scheduler model | **The halt** (RV2 H10): the transition "a halt" changes the app's state and generation and nothing for each slot; every path that resolves, delivers to or runs a process tests the state of its app as well as the state of the slot, a host endpoint's `post` between two runs included; detaching each live process and emptying each slot in backoff is the `EndHalted` tranche, 1 plus the slots visited and at most 8, charged to the app's mandatory account; the third row of "Who pays" and the row "A halt" of the restart tables follow. **An ending slot is ready from its detachment**, with its cleanup pending; mandatory work keeps the cleanup from starting before the marks are gone, which is what the sentence "a slot that is ending and has no mark left is ready" comes to. **The observation detaches nothing**: the G6 note, "Detachment" and the first row of "Who pays", name the observation as what detaches the holder of an expired scope; it is the `Expire` tranche. **The order of the timer source**: deadline, then app slot, process slot and registration slot, for one-shot and repeating timers and for `receiveBy`. **The cost of a `receive`** changes when a message arrives, and the engine asks it again. **`NoSlot`** lasts until the cleanup is done, and the first instruction of the next process waits for its clearing as well. The cost of removing a region mark. |
| G9 | A chunk of bulk work is one unit of at most 10 fuel. What waits for an operation of many chunks waits as for any work of an app, and section 11 states no bound in chunks. The cost floor of a chunk is measured at its worst bit alignment. | Nothing. Section 7 defines the chunks and the charge of a partial and of an empty one. |
| G7a | An import's result is an intake taken at the crossing, with a record of its own | The cost floor for imports: the declared longest duration, in cycles, over R is at most the declared step. |
| G7b | The alarm arms the first scope deadline, which is later than `now` whenever a holder can run; a scope is due by comparison; `Expire` and `RemoveMark` are mandatory units; the ring and its three words; quiet | A scope's deadline is the engine's clock value at the opening step plus a duration of at least one tick. The set of deadlines is kept in the order of deadline and then scope identity, so that its first element is read in constant time, and the cost of keeping it is in the steps that open and close a scope, with `arm`. The costs of `Expire` and of removing a scope mark, and the least cost of a step that makes a mark, which are T and m of the figure for a period. The intake for every word an interrupt handler writes that a decision uses: the done flag, the status and the overflow flag of the transfer records and the bytes delivered, each read once and recorded, with the scan after an overflow as an intake of its own, and conformance cases for each. For each driver, how quiet is confirmed in both directions. The ownership model accepts the three expiry traces. Cache-line alignment of the `dma` arena. |
| G8a | The inequality of the planning test and the figure for a period; `load` carries the policy in a trace | `smlm_load` refuses an image that shares a byte with an arena, a duration of 2⁶² ticks or more, and a scope duration of zero. The window and the number of grants as facts of the board description. In the planning report: the mandatory figure of each capped app from M, C, m, T, S and H, with H from the restart rule; the statement that an app or service work without a cap has no figure; B and E for the configuration with the bound that holds; a figure for the wait of a record where its inputs are bounded. The widths of the build identifier and of an image's digest in a trace. |
| G8b | The ring carries fixed-size records; `wake` is the earliest time at which a source can make progress; a requester rings the doorbell | `smlm_event_t` with members of fixed width and no padding, and a size that with its queue number fits a trace record. The records of a host's posts and takes. A heartbeat deadline contributes to the wake time only while it is ahead. In `smlm_health`: the loss count of each ring, read when asked; a clock reading out of range; what is reported of an engine that has not run since its last observation. Classes of engine fault. |

## Questions for the owner

Two decisions here touch what the working agreement keeps for the owner. Each has a recommendation. Neither is the gate's to decide. The first is reworked after RV2: option A has a third kind of mandatory work, its bound is a figure for a period, and what it says about the pace of a cleanup is corrected. The second is unchanged.

1. **What is mandatory work, and what "never deferred" promises.** The design promised that loan expiry, stop handling and process teardown are never deferred, never wait for an app's fuel, and are paid from the host's grant. Four findings show that the promise cannot stand as written, and restating a commitment about retirement is the owner's.

   R3 D3: when a grant is used up, mandatory work cannot both be done and be paid for. RV H15, with the same case in the reviews of the G3 and G6 notes: work that is mandatory is paid ahead of every other app and outside the allowance of the app that causes it, and the number of process slots does not bound how often a slot's process ends in a period. Take an app that spawns a child that returns at once and spends 5 fuel a round on it, an illustrative figure. If the whole end is mandatory, each round makes the engine spend the child's cleanup and the clearing of its stack, 19 and 216 fuel for a process of the envelope (G6 note, "Who pays"), so an app with a cap of 4,096 can cause some 190,000 fuel of mandatory work in a period, ahead of everyone. RV2 H10: halting an app inside one paid step does work in proportion to its process slots, under either option below. RV2 H13: a bound counted over the life of an app is not a figure that a planning report can state for a period.

   - *Option A, recommended, and what design sections 11 and 12 and the G3 and G6 notes carry.* Mandatory work is what somebody outside the app waits for: ending the holder of a due scope, ending the processes of an app that has halted, and removing the marks of an ended process, which returns its loans. It is recognized at once, nothing overtakes it, it is paid from grants, and it stays pending across a return when the grant is used up, with the host told. A halt itself is one change of the app's state. The cleanup of an ended process and the clearing of a stack are the app's own work, in its own turns. The promise becomes: what another party waits for never waits for an app's fuel; what an ended process held of its own app's is released at that app's pace, and `smlm_stop` completes at that pace. That pace can be slow: an app with a cap of 16 needs two periods for a cleanup of 19 fuel and 24 periods to clear a stack of 384 words, because one turn fits one step. What one app can make the others wait for in a period is the figure of [Interference and capacity](#interference-and-capacity): for each m fuel it spends on making a mark, at most 2 × T fuel of mandatory work, plus the marks it holds when the period starts and one visit of its slots for each halt. It has no figure when the app has no cap.
   - *Option B.* The whole end of a process stays mandatory, as the promise was written. It keeps the release of everything an ended process held independent of its app's fuel. Its interference bound is the 190,000 above, so it needs a limit on process ends per period, a new manifest key, or the acceptance of that figure. It reverses the rule of section 12 and of the G6 note. A halt is metered in tranches under this option too.
   - *Option C, with either.* A declared overdraw: a run may spend a configured amount beyond its grant on mandatory work. The host's bound on a call becomes the grant plus the amount, a second account and its exhaustion rule are added, and beyond the amount the rule of option A applies anyway. Both reviews recommend against it, as this note does.

   The engine loop and the scheduler model are the same under A and B: the difference is which work the mandatory queue holds. The answer is needed before G6's cleanup is built, not before M2.

2. **Replay traces start at initialization only, in 0.1.** The design says a replay trace starts at boot or at a complete checkpoint. A checkpoint needs a snapshot of the whole engine that can be loaded on another host, and none is defined: the arenas hold native addresses. RV H1 and H14 show how much such a snapshot must hold beyond the arenas. A fuel count does not identify the scheduler's state, so the snapshot must be taken at an intake and hold the saved turn, the books and the cursors as they are there. And it must hold what the engine has not yet read: records published and not admitted, the stop flag, the state of every transfer the hardware has in progress and the bytes it will deliver.
   - *Option A, recommended, as both reviews do.* 0.1 records from `smlm_init`. The release's replay gate uses such a trace. A checkpoint start is later work.
   - *Option B.* Define an address-free snapshot at the firmware integration gate and let a trace start from it. It is needed only if a board run that must be replayed is too long to record from its start, which a measurement of the trace's volume on the board would show (tracker item `trace_volume_on_board`).

   The design keeps its sentence that a trace starts at boot or at a complete checkpoint, and section 17 says that no checkpoint is defined.

These decisions change text or interfaces without touching scope, and are listed so that the owner sees them:

- The exchange on the return path of `smlm_run` consumes a stop request, whatever the reason of the return, and the engine clears the flag; the host has no call for it. A request that lands after the exchange stops the next run.
- The check of a configuration against the host's window is a planning test and promises no capacity.
- A duration starts at the engine's clock value, so a timeout can be early by the age of that reading, at most a turn and the mandatory work after it. The sentence that a timeout is never early holds of the rounding only.
- Service work has two classes. The deferrable class is deleted.
- A rotation is a cursor over slots that only a unit moves. A process that becomes ready does not join the back of a queue, and a holder that was chosen and did not run is first in line. Service and app turns alternate by the kind that ran last, not the kind dispatched last.
- An app's books are settled when its turn ends, not when the ring cursor next reaches it and not when something outside ends its last ready process. A remainder passes to a process only if its step fits.
- The holder of an expired scope is ended by the first unit after the observation, a mandatory tranche, not by the observation itself. A process that is ended keeps its slot ready and its turn, for its cleanup.
- A scope has a duration of at least one tick, and a manifest that gives one a duration of zero is refused at load.
- The clock stays below 2⁶², `smlm_init` refuses a period of 2⁶² ticks or more, and it refuses a port `ctx` that points into an arena.
- The loss count of a ring is read by `smlm_health` and not at an observation. It is not in a trace, and a replay reports no losses.
- `port.poll` exists in trace builds and is given the fuel the run has spent. `smlm_post_isr` takes an engine and a queue number, counts no loss for an unknown queue, and `smlm_port_queue_t` is deleted.
- A trace records the configuration and not the sizes of the arenas, and the tool that reads one has limits of its own and says whether the reading was complete, partial or refused.
- A host endpoint's `post` makes an observation.

## Plan wording

Edits to the implementation plan that follow from this note. The plan is not changed here.

- **G2** is size L and is four items: this note, the scheduler model with its pair module, the ring model, the alignment of `spec/sched`.
- **M2.1** returns the result of this note and validates arenas by the six refusals. `smlm_post_isr` takes the engine and a queue number. The port structure has `poll`, which takes the fuel spent.
- **M2.2** is size L and is split before work starts. Its synthetic processes are workers: scripts of unit costs, yields, waits and ends, of marks and of scopes with deadlines, of pending units that a test changes, and of apps that halt. It includes the books, the cursors and `settle`.
- **M2.3**: "the three classes" becomes two; "the ordinary budget, rotation between sources" becomes service turns that alternate with app turns, a service cap per period, sources under a cursor and an order within each source. The mandatory queue is fed by the scripted marks, scopes and halts.
- **M2.5** adds the reader of traces with its refusals, its limits and its three outcomes, the independent decoder, the two fuzz targets, and the replay of a stop through `port.poll`.
- **M2.6**: the stop flag is set by the alarm's handler and cleared by the exchange on the return path of `smlm_run`. The alarm is armed by the engine. The ring has its three words and one arithmetic. The port makes the arenas quiet at reset.
- **M2.9**: "fuel and debt arithmetic" becomes fuel arithmetic. No debt exists. The ring's index arithmetic at the full width is CBMC's.
- **B1.3** adds the worst cycles of each instruction of the slice, with a chunk of bulk work at its worst bit alignment, each part of B and E with its figure per app, per queue, per source and per worker slot, the port's `now` and `alarm`, and the longest time between two observations.

## Answers to the external review

The review is `records:reviews/2026-12-16-gpt-6.3-astra-g2.md@47a49e9`. Its verdict is another draft, keeping grants, turn credit, worker quanta, charging before execution, the saved turn and the priority of mandatory work. Each finding is taken as a claim and checked against the rules it read. Every counterexample holds against those rules. Where a suggested change is declined in part, the row says why. The answers are stated as the rules stand, which is after the second review where that changed them.

| Finding | Answer |
|---|---|
| **C1.** Arena abandonment permits access by an old DMA transfer | Right. One contract, quiet, for initialization, reuse, hand-off and loss to sleep, with hardware transfers in both directions, publishers on every core, the alarm and stale pointers; a host that cannot reach it keeps the memory. [Quiet](#quiet), design section 14, `QuietAtHandOff` in the ring model. How each driver confirms quiet goes to G7b. |
| **H1.** Replaying a STOP as a shorter grant changes state | Right. The special case is deleted. A stop is recorded at the fuel its run had spent and requested from `port.poll`; every run keeps its grant and every record is compared. [Replay](#replay), design section 17. |
| **H2.** The partition property is false with a constant clock | Right. The property is stated of the fuel spent, as a common prefix, in both modes. [Common prefix](#common-prefix); the pair module, `ObserveIdempotent`. |
| **H3.** A sufficient grant can commit nothing | Right. A remainder passes only to a worker whose unit fits it, so a turn that is next can always run, and the fuel needed is always the cost of a unit that was priced. [The rotations](#the-rotations), [Progress](#progress); `Settled`, `OpportunityCommits`, `NeedExact`. The exact need holds for the returned state. |
| **H4.** The host obligations admit starvation | Right. The obligation is stated in opportunities that the host owes, in the design and as `EnvOpportunity`, with a witness that it is satisfiable; a ready worker has its unit by construction. The three starving hosts are traces the engine must reproduce. |
| **H5.** Sleep and forfeiture happen too late | Right. The books are settled when the turn has ended, no status is stored, and the wake time follows from the balances. [The books](#the-books). |
| **H6.** The window check does not guarantee capacity | Right. The check is a planning test and the guarantee is removed. It adds Q for the turn in flight at a boundary, applies only to capped configurations, and says when it does not apply. [Interference and capacity](#interference-and-capacity). The removal is listed for the owner. |
| **H7.** The mandatory queue does not obey the worker interface | Right. It debits the grant alone, holds no turn, and its tranches are added to their accounts as they commit; every worker adds its units to their accounts, and the loop reconciles only `left` and a credit. [Mandatory work](#mandatory-work). |
| **H8.** Equal inputs can give different decisions | Right. Every collection has an order by identity and an initial state, rotations are cursors, and each source has an order for its pending work, so no order of becoming ready or due exists. [State](#state), [The rotations](#the-rotations), [Service turns](#service-turns). |
| **H9.** An expired alarm can prevent its own cleanup | Right. A due scope is never armed, expiry is a tranche that takes the scope out once, and a process joins the queue once, so nested and repeated expiries need no rule. [The alarm](#the-alarm), [Mandatory work](#mandatory-work); `AlarmNeverPast`. |
| **H10.** The alarm update can miss a deadline by two poll intervals | Right. `arm` is part of the step that opens or closes a scope, inside its cost, and the model advances the clock between units. [The alarm](#the-alarm); `AlarmEarliest`. |
| **H11.** Stop acknowledgment and sleeping are not a complete protocol | Right. Every return consumes the request at its exchange, so `StopHonored` needs no host. A requester rings the doorbell, and a wake time is stale once the host has called the engine. [Stop](#stop), design section 14. |
| **H12.** The cycle inequality omits work | Right. The interval is defined with its entry and return paths, each part of B and E has a bound from the configuration that the planning report evaluates, work in proportion to what is due is moved into units, and the bound is called measured. [POLL and the cost floor](#poll-and-the-cost-floor), design section 16. |
| **H13.** The ring's publication and reuse protocol is incomplete | Right. Three words with their writer, reader and orders; one producer at a time across cores; the point of release; one arithmetic. [The queues](#the-queues), design section 14, the ring model. |
| **H14.** Replay omits externally determined state | Right for what G2 owns: `load` carries the policy, and results of host calls are compared outputs. The loss count decides nothing and is not read at an observation. The rule for everything else an interrupt writes is stated in design sections 11 and 14, and the intakes for transfer records and device bytes are handed to G7b with it. |
| **H15.** Mandatory work has no interference bound | Right. Only expiry, the ends of a halted app's processes and the removal of marks are mandatory; cleanup and clearing are the app's own turns; a slot is unusable until its cleanup is paid and a process runs nothing before its stack is clear. [Mandatory work](#mandatory-work); `MandatoryAnswers`. A teardown hands a transfer to quarantine without waiting, in section 12. The narrowing of the promise is question 1. |
| **H16.** The trace format is insufficient for a bounded reader | Right. Fixed-width little-endian fields written one by one, no per-queue array, refusals, limits that the reader owns, an independent decoder and fuzz targets, and the sink as a deployment decision. [The trace](#the-trace), design section 17. |
| **H17.** The model cannot supply implementation traces | Right. Exported traces come from scripted configurations with the engine's own constants, every action has a stated observation on the engine, with `port.poll` for polls, and four kinds of trace are told apart. [The scheduler model](#the-scheduler-model). |
| **H18.** Temporal checks have gaps and can pass vacuously | Right. Time as distances that count down, a measure for each eventuality, a witness row for each liveness property, the true clock as the reference of `ExpiredHolderNeverRuns`, a broken configuration for every property, and the review's traces as scenarios. |
| **M1.** Alternation does not give half the fuel or service within a turn | Right. The two claims are deleted. The promise is alternation, rotation and a tranche for a ready source within as many service turns as there are sources. [Service turns](#service-turns). |
| **M2.** Single-step mode is not completely specified | Right. The quantum is the price the pass has just made, asked whenever the engine does not hold it from the call just before; no pass only asks. [Single-step mode](#single-step-mode). |
| **M3.** Rounding up does not give a minimum elapsed timeout | Right. A duration starts at the last observation and the promise says so; durations, the period and the clock have ranges that make every addition safe and every result reachable. The health report needs no conversion to milliseconds: its times are clock values (section 12). [The clock](#the-clock). |
| **M4.** Memory ownership at initialization is incomplete | Right. Overlap with the borrowed inputs and `*out` is refused, the arena's storage, the port's context and the image bytes have stated rules, and required sizes add without padding. [Who owns the arenas](#who-owns-the-arenas). The refusal of an overlapping image goes to G8a. |
| **M5.** Intake coordinates disagree with the trace | Right. One scheme: an intake is named by its record, a stop by its run and the fuel spent, and run and fuel are compared; the header stores a sequence number and the fuel count; the idle example is corrected; conservation is stated of totals. [Observation](#observation). |
| **M6.** Replaying the VM is not an independent check | Right. The projection checks the computation, each supplied outcome has a named oracle, and every argument a process produces is compared. [What the evaluator is compared on](#what-the-evaluator-is-compared-on). |
| **M7.** Lifecycle and result precedence disagree | Right. No state of the engine has a result of its own: the loop's order decides before `smlm_start`, and an engine whose apps have stopped is idle when nothing is left. Sources are not ready before start. Design section 14, "Running". |
| **L1.** Overstated statements | Right. The words written from outside are listed; a turn ends with `MAXSTEP` or more of credit and a ready process only at a yield; the count of polls in the yield example is gone; an unknown queue counts no loss in both documents. |
| **L2.** The Chez reference points at two revisions | Right. Appendix B says which revision the links are and which one the pending flag was read in. |
| **Section 5.** The hand checks | The first case states its service cap and what a cap of 16 changes. The expiry case states when STOP or DEADLINE comes first. The mirrored loan states its next entry. 900 cycles at R = 56 is 17 and is split; the sentence of FS that says otherwise is wrong, and the study is a record that is not edited. |
| **Cuts 1 to 3, 6, 7.** | Taken: no replay of a stop as a grant; grants as the only supply; one stop word and one function for the earliest deadline; the common prefix throughout; replay from initialization is option A of question 2. |
| **Cut 4.** Remove the deferrable class | Taken. |
| **Cut 5.** One settlement operation | Taken as `settle` with the end of a turn, and the books. `dispatch` and `observe` stay separate because one lends and the other reads. |
| **Cut 8.** Do not repeat the loop, the declarations and the guarantees in two places | Taken. The listings and the C types are in the design only. |
| **Section 7.** Tracker items and readiness | The list below. The blockers named are answered in the design text; the models and `spec/sched` follow as their own items. |

## Answers to the external review, round 2

The review is `records:reviews/2026-12-16-gpt-6.3-astra-g2-round2.md@4a0894a`. Its verdict is another draft that keeps the architecture: the separation of grants and credit, the funding of mandatory work, exhausted grants, the rule that selects the alarm, and the quiet contract. Its main ask is that scheduling decisions not depend on where worker calls begin and end. Each finding is taken as a claim and checked against the rules it read. Every counterexample holds against those rules. Where a suggested change is declined or replaced by a smaller one, the row says why.

| Finding | Answer |
|---|---|
| **H1.** A mandatory hand-out can change which worker resumes a turn | Right. The turn is judged only when it is next, in a pass with no mandatory work, and an ended slot stays a ready worker, so there is no moment between two tranches at which the turn could change hands. [Call boundaries](#call-boundaries), [the fourth review case](#a-turn-whose-worker-is-ended-while-mandatory-work-runs); `HandOutStraight`, the pair module, and the case in `Sched_deadline`, `Sched_step` and the M2 tests "Call boundaries" and "Common prefix". Declined: settling the turn inside the unit that invalidates it, or returning from the mandatory call when the holder changes. The first puts a clock reading inside a tranche, and both keep the turn passing to Q and back; under the rule taken, nothing passes. |
| **H2.** The settled-state invariant is false while credit is lent | Right. The predicates asleep, retired and forfeited are stated of an app that holds no turn; the owner of a turn is described by its credit; the verdict is at the end of the turn, after its observation. [The books](#the-books); `Settled` restated; `Sched_books`. |
| **H3.** The cursor rule can starve a continuously ready source | Right, both parts. A cursor stands just past the last holder that committed a unit, moved by that unit, for sources, process slots and the ring alike, so a pass moves it and a successor that could not run stays first. The promise is a tranche within as many service turns as there are sources, and the wait of a record is derived from its rank, the tranches per record and the caps. [The rotations](#the-rotations), [Service turns](#service-turns), [the fifth review case](#a-source-behind-a-remainder); `CursorPastLast`, `SourceProgress`. |
| **H4.** A ready worker's pending cost need not be stable | Right. A cost holds for the state it was asked in. The engine uses one only from the call just before, in the same run, and otherwise asks; `needed` is exact for the returned state. [Progress](#progress), [the last review case](#a-cost-that-changes-between-two-runs); `NeedExact`, `Sched_cost`. The obligation is G1's as well as this note's: the G1 note carries the sentence that a pending cost stays fixed in every later family, which this note had asked for, and [What other gates own](#what-other-gates-own) says how G1 narrows it. |
| **H5.** Entry settlement can invalidate the opportunity guarantee | Right. A host call never settles a turn; the next run judges it. The end of a turn observes only when a unit has committed since the last observation, so no clock reading lies between an entry and its first poll, and an opportunity is defined at that poll. [Progress](#progress), [Observation](#observation); `ObserveAfterUnit`, `OpportunityCommits`. |
| **H6.** The liveness assumption loses sleeping work | Right. The host owes a call in four stated cases, among them once its clock has reached the wake time. `EnvOpportunity` is "whenever a call is owed, an opportunity follows", the model keeps the returned wake time and the true clock, no bound on the host's absence exists, and `wake_ignored` is the negative case. [Progress](#progress), [The scheduler model](#the-scheduler-model), design section 11, "What the host owes". |
| **H7.** Timer ordering remains unspecified | Right. Each source has one order for its pending work; timers go by deadline and then registration identity. A round starts in the app branch of `dispatch` only, and the transition table says so. [Service turns](#service-turns), [The books](#the-books); `SourceOrder`, `Sched_sources`. The key for `receiveBy` and repeating timers is confirmed by G6. |
| **M1.** Cleanup and clearing cannot be guaranteed in the next period | Right. They go at the app's pace, which with a cap of 16 is 2 and 24 periods for the envelope, and the moment a slot can be spawned into is distinguished from the first instruction of the new process. [Mandatory work](#mandatory-work), design section 11. Question 1 is corrected with it. |
| **M2.** The conservation invariant needs a defined observation boundary | Right. Inside a call the worker holds the quantum; the logical `left` and credit are those at the call less what it has spent, which is what the model keeps; the engine's equalities are checked at the return of a call and of a run, and the worker's arithmetic apart. [Conservation](#conservation). |
| **H8.** A zero-duration scope can become mandatory inside a hand-out | Right. A scope's duration is at least one tick, so a scope becomes due only at an observation. The general rule, that a call ends where the sequence turns, is stated with the closed set of things that give the mandatory queue work. [Call boundaries](#call-boundaries), [The clock](#the-clock), design section 13; `HandOutStraight`, `zero_duration`. |
| **H9.** The stop interval still lacks a derivation for all uncharged work | Right. Design section 16 has a table of every uncharged operation with what bounds it; the search for a ready worker is by the slots of the largest owner; `arm` reads one deadline, because no scope is due when a turn is handed fuel; the wake time is by apps and sources; the extra observation of H5 is gone. The figures are the production profile's, and a trace build has no stated target. A configuration over the target is reported with the bound that holds for it. Declined: refusing such a configuration. The target is a hypothesis until the board measures it, and what a product does about its bound is the board's. [POLL and the cost floor](#poll-and-the-cost-floor), [The alarm](#the-alarm). |
| **M3.** An already due, capped timer can keep an idle host spinning | Right. A source contributes the time at which it can next make progress, which for an owner waiting on its cap is the period boundary, so a wake time other than zero is later than `now`. [Progress](#progress), design section 14, "Sleep"; `WakeAhead`. |
| **M4.** Stop consumption needs a linearization point | Right. The exchange on the return path is the end of the run for a stop request, the orderings are stated, and both sides of the exchange are tested through the port. [Stop](#stop). |
| **M5.** A representable deadline can be unreachable | Right. The clock stays below 2⁶², durations and the period are below 2⁶², so every computed time is below 2⁶³ and reachable; `smlm_init` refuses a longer period; a host deadline beyond reach means none. [The clock](#the-clock). |
| **H10.** Halting an app can put work proportional to its processes into one paid instruction | Right. A halt is one change of the app's state and generation. The ends of its processes are mandatory tranches of at most 8 slots each. Stated in design section 11; what G6 changes is in [What other gates own](#what-other-gates-own). [Mandatory work](#mandatory-work); `HaltedNeverRuns`, `Sched_halt`. It adds a kind of mandatory work to question 1. |
| **H11.** Ring arithmetic is contradictory at index wrap | Right. One arithmetic, by unsigned subtraction modulo 2³², with the capacity a power of two; the loss count stops at 2³² − 1. [The queues](#the-queues); `FullExact`, `LossCounted`, and the queue test at the wrap. |
| **H12.** A real observation of a ring cannot always be reproduced through the replay port | Right about the pair of readings. Answered by subtraction: the loss count decides nothing, so an observation does not read it and a trace does not hold it, and the one word that remains is reproduced exactly by posting the admitted records. Declined: injecting a loss snapshot through a replay interface. It is a second way into the ring for a number that only the health report shows. [Replay](#replay). |
| **H13.** A lifetime count of marks is insufficient as a declared interference bound | Right. A figure for a period, from the marks outstanding, the marks an app can pay to make, its cap and one turn, the tranche costs and its halts; none for an app without a cap, and the report says so. Ordinary service work has the aggregate bound of the service cap and no bound for one app, which is stated. [Interference and capacity](#interference-and-capacity), design section 11. |
| **H14.** The trace reader has no independent resource limit | Right. The reader's limits are its own, each count and sum is checked before use, the missing structural refusals are added, a reading is complete, partial or refused, and refusals carry numbers only. [The trace](#the-trace), design section 17. |
| **M6.** Borrowed port context and unsuccessful outputs need lifetime rules | Right. The lifetime and place of what `ctx` points to are stated and a `ctx` inside an arena is refused; a `result` record holds what the engine wrote and zero for what it did not. [Who owns the arenas](#who-owns-the-arenas), [The trace](#the-trace). |
| **H15.** The trace format still cannot represent every allowed execution | Right. Polls are not numbered: a stop is at the fuel its run had spent, which fits 32 bits for every grant. Members are written at their declared widths. The build asserts that an event record fits a payload. A process event is one kind for each form. `init` holds the configuration and not arena sizes. The widths of the build identifier and the digest are G8a's. [The trace](#the-trace), [Replay](#replay). |
| **H16.** The proposed scale cannot export several required witnesses | Right. The scale is deleted. Exhaustive configurations use small constants; witnesses use the design's constants and a script. A tranche names its subject, and a request is told apart from the poll that finds it by where the test port makes it. [The scheduler model](#the-scheduler-model). |
| **H17.** Several model properties cannot check the claims attributed to them | Right, row by row. `GrantOnlyFences` is replaced by the pair module, which compares two executions. `NeedExact` is stated with `Pending`, a pure selector on the saved state. `ObserveIdempotent` keeps its own claim, and the equivalence across calls is `HandOutStraight` and the pair module. `PeriodCap` leaves out mandatory tranches and owners without a cap. `NoReuse` tracks what the engine still reads apart from the released index. `QuietAtHandOff` has the alarm. `SourceProgress` has a measure for each record. Nothing in the state counts up. [The models](#the-models). |
| **M7.** Some proposed stop witnesses are unreachable | Right. The three unreachable witnesses are replaced by a stop at each kind of poll, a request in the last paid unit, and requests on both sides of the exchange; the examples are restated under the loop as it is. [Stop](#stop), [Replay](#replay). |
| **M8.** The proposed counting tests contradict single-step mode | Right. The counts are stated for each mode and for a pass, and the build check of the stop flag is by operation, with the requester as the one store. [Tests M2 derives](#tests-m2-derives). |
| **L1.** Intake positions still have two meanings | Right. One thing is called a position, the sequence number of a record; an intake is named by its record, a compound observation is one intake, and a poll that finds nothing has none. [Observation](#observation). |
| **Section 5.** The hand checks | Three notes taken: the turn test reads the `turn_end` record, because a new turn can be dispatched before the return; the planning subtraction is called a safe estimate; the expiry case states the precedence of STOP and DEADLINE. |
| **Cuts 1, 2, 8.** | Kept: grants as the sole supply, replay from initialization, one stop word and one alarm selector. |
| **Cut 3.** Settle changes of worker ownership at the change itself | The aim is taken and the means differ: nothing changes ownership at an end, and the turn is judged when it is next. |
| **Cuts 4 to 7.** | Taken: a cost valid for its inputs; one cursor rule for slots and sources; no claim that a source leads a turn; exploration apart from numerical witnesses. |
| **Cut 9.** Shorten the historical rationale | Taken. Each counterexample is stated against the rule it is built against, in the present tense, and the witnesses are those the loop can reach. |
| **Section 7.** Tracker items | The list below. |

## Tracker items

Found while writing this note and not settled by it. None is filed here.

1. `g2_engine_ports_scheduling`, high, update: the note is revised after its second review and waits for the owner's answers to the two questions above, of which the first is reworked (a third kind of mandatory work, a figure for a period, the pace of a cleanup). Verdicts: `clear_stack_in_own_turns`, `detach_then_meter`, `one_attention_word` and `stop_consumed_by_return` adopted in the design, untested until the model runs; `zero_to_high_water` belongs with G6 and G3. New ideas, untested: `judge_turn_when_next`, settled by the pair module's `SameAtSameSpend` on the case of RV2 H1; `cursor_moved_by_unit`, settled by `CursorPastLast` and `SourceProgress` on `Sched_sources`. The line of its body about a single-step hand-out after a yield is answered: the cost is asked with a quantum of zero whenever the engine does not hold it.
2. `sched_tla_model`, high, update: the model as [The scheduler model](#the-scheduler-model) and [The pair module](#the-pair-module) specify it: `Pending` and `Decide`, one unit to an action with the hand-out as variables, scripted witness configurations with the design's constants in place of a scale, time as distances that count down, no totals, `EnvOpportunity` with the wake time, 29 properties in `Sched` and 2 in `SchedPair`, 14 passing configurations, 33 broken ones and 2 for the pair, four kinds of exported trace.
3. `ring_tla_model`, medium, update: indices that wrap in the model, `FullExact`, `NoReuse` on what the engine still reads, a loss count that stops, the alarm in quiet, seven broken configurations.
4. `sched_spec_lags_g2`, high, update: the nine points of [spec/sched](#specsched), of which the books without a verdict outside a turn, the balances of an owner whose credit is lent, the cursor past the last process that committed, and an ended process that keeps its turn change rules and not only cases.
5. `stop_interval_fits_target`, high, update: each part of B and E has a bound in design section 16; B1.3 measures the constant and the figures per app, queue, source and worker slot, the port's functions, and a chunk of bulk work at its worst bit alignment; the bound is the production profile's. A path of 900 cycles costs 17 at R = 56, against the sentence of FS section 7.
6. `trace_spec_for_evaluator`, low, update: a `stop` without payload, an `admit` without losses, a `tranche` with its subject, a `result` with the outputs written, an `init` without arena sizes, one kind for each form of process event, and a reader with limits and three outcomes, from M2.5.
7. `padding_work_cost_rows`, update: the bulk-work row of design section 11 counts chunks of 512 bits from the first bit of an operation, as section 7 defines them, and the cost floor of a chunk is measured at its worst bit alignment; the rows of `spec/isa` remain for M7.5.
8. `observation_gap_on_board`, `trace_volume_on_board`, `event_record_stopgap`, `scheduler_state_placement`, `poll_boundary_overhead`, `fuel_check_fast_path_cost`: unchanged. The bench of `poll_boundary_overhead` counts the asking of a cost, at most two in a pass.
9. `design_rows_after_g2`, low, update: design section 18's rows for `spec/sched` and the scheduler model also name `GrantOnlyFences` and the scale, which are gone; Appendix A, rows N12 and N13, says three classes.
10. `g1_execution_contract`, update: the sentence of the G1 note, "One call", that the cost of a pending step stays fixed "in every later family" is narrowed to the bring-up slice (RV2 H4); a step that ends a process is the last of its call.
11. `g6_messaging`, high, update: the halt as one change with `EndHalted` tranches and the test of the app's state on every path into a process (RV2 H10); an ending slot ready from its detachment; the observation detaches nothing; the order of the timer source; the cost of a `receive` that changes; `NoSlot` against the first instruction; the cost row "Mandatory tranche" of design section 11, which does not name the halt tranche.
12. `g3_memory_abi_calls`, update: with G8a, what a load reserves is counted in the same bytes on every host.
13. `g7b_asynchronous_ownership`, update: a scope duration of at least one tick at the opening step; the set of deadlines with its first element in constant time; T and m; conformance cases for the device intakes; the earlier points on quiet and the expiry traces.
14. `g7a_devices_handles`, update: the cost floor applies to imports.
15. `g8a_admission_activation`, update: the refusals of `smlm_load` for an overlapping image, an over-long duration and a scope duration of zero; the inputs and the wording of the figure for a period; B and E; the widths of the build identifier and the digest in a trace.
16. `g8b_firmware_integration`, update: `drop_deferrable_class` is implemented; a heartbeat deadline in the wake time only while it is ahead; the loss count and a clock out of range in `smlm_health`; the size of `smlm_event_t` against a trace record.
17. New, `mandatory_figure_is_loose`, area `performance`, low, idea untested: the figure for a period counts every mark an app can pay to make, although mandatory work removes only the marks a process holds when it ends, and each further life costs the app the clearing of a stack; a figure from process lives is tighter. Settled by working both figures for the four-app load once G6 and G7b have fixed T and m.
18. New, `stop_flag_orderings_unverified`, area `runtime`, low: that an atomic exchange reads the latest store in the object's modification order whatever its ordering argument, so that relaxed suffices for the stop flag, is stated from C11 5.1.2.4 and 7.17 as remembered and was not read for this note. M2.6 reads the pinned text, and the queue test under ThreadSanitizer covers the flag.
19. `runtime/include/smlmicro.h` lags this note: the four types, `poll` in the port with the fuel spent, the two typedefs, the signature of `smlm_post_isr`, the constants. Belongs to M2.1. Closes `arena_descriptor_members` and `enum_width_at_c_boundary`.
20. Whether the installed TLC writes counterexamples in a machine-readable form is unverified. The model item checks it and records the version in the plan's toolchain table.
