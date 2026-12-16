# G2 · Engine, ports and scheduling

This note settles gate G2 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M2. It fixes what one call of `smlm_run` does, how fuel is shared between apps and the engine's own work, and what the engine asks of a port and of its clock, so that M2 can be built and the scheduler model written from [design](../design.md) sections 3, 11, 14 and 17, `spec/sched` and this note. The rules are stated in the design. This note gives the reasons and the alternatives that were rejected, works the review cases, and lists what the TLA+ model, `spec/sched` and the M2 tests take from them.

It builds on [gate G1](g1-execution-contract.md). The interpreter's four results, its exact fuel needed and its rule that no fuel is kept between calls are used as given, and nothing here changes them.

## Questions and evidence

Design section 20 and the tracker item `g2_engine_ports_scheduling` list the questions. The findings behind them are cited by path and commit in the records repository: R2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, R3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`, G1R is the external review of the G1 note, `records:reviews/2026-12-15-gpt-6.3-astra-g1.md@e8da783`, and FS is the study of fuel accounting in other runtimes, `records:studies/2026-12-16-fuel-accounting.md@e6a4038`.

| Question | Source | Answered in |
|---|---|---|
| What `run_turn` returns, and which results end a turn or suspend it | G1R finding H1 | [One run](#one-run) |
| A stop check on every path, a yield loop included | G1R finding H2; R2 N11 | [Polls](#polls) |
| A turn that ends at `YIELD` with credit left; the G1 edit of the engine loop | G1 note, tracker item 4 | [Yield, wait and end](#yield-wait-and-end) |
| Quanta when every step is paused | G1 note | [Single-step mode](#single-step-mode) |
| Grants too small for a step; usable fragments | R3 D4; R2 N14 | [Funding and conservation](#funding-and-conservation) |
| How mandatory work is funded when a grant is exhausted | R3 D3; R2 N13 | [Mandatory work](#mandatory-work) |
| The service classes, their minimum guarantees and rotation | R2 N13; R3 D4 | [Service work](#service-work) |
| Where an observation happens, an idle engine and an import included | R3 D2; R2 N14 | [Observation](#observation) |
| The three replay properties; whether a cutoff is an observation point | R3 D1; R2 N14 | [Three replay properties](#three-replay-properties) |
| Publication and acknowledgment of a stop | R2 N11 | [Stop](#stop) |
| One alarm for several deadlines | R3 D6 | [One alarm](#one-alarm) |
| The clock contract | R3 P4, 6.1; R2 section 4 | [The clock](#the-clock) |
| The poll interval against the 10 µs target | R3 D5; FS sections 6 to 9 | [POLL and the cost floor](#poll-and-the-cost-floor) |
| Arena placement; the arena descriptor; enumeration widths | R2 N32; R3 P4; three tracker items | [Arenas](#arenas), [C types](#c-types) |
| Quiescence at boot and reset | R2 N35; R3 3.1 | [Quiescence](#quiescence) |
| The format of the replay trace | R2 N15 | [The trace](#the-trace) |
| What part of a VM trace the evaluator is compared on | R3 G5 | [What the evaluator is compared on](#what-the-evaluator-is-compared-on) |
| The scheduler specification proves accounting more than progress | R2 F07 | [Model and spec changes](#model-and-spec-changes) |

## What exists

No engine, scheduler or port exists. `runtime/include/smlmicro.h` declares the interface of design section 14 and leaves four types incomplete for this gate: the configuration, the port, the port queue and the result of a run. It defines the arena descriptor with three members that this gate confirms.

Design section 11 gives a `run_turn` loop that returns only the credit, a stop flag that the host clears by a means the design does not name, service work in three classes that "draws on the host's grant" and is "never deferred", and observation points at the end of a turn and at a stop poll.

`spec/sched` explores turn, round and period accounting for two apps. It has no host grant that limits steps, no service work, no clock and no turn that ends at `YIELD` (its README, "Abstractions" and open findings 2 and 3). `spec/tla` holds the runner and two smoke models.

## The construction

Three statements carry the contract. Every answer below follows from them.

1. **One agenda.** The engine's work is a sequence of *units*. A unit is a step of a process or a tranche of service work. It costs between 1 and `MAXSTEP` fuel, its cost is known before it runs, and it runs only when its whole cost fits what the run has left. Which unit comes next is decided by the engine's saved state alone. A grant decides how many units a run commits, and nothing else.

2. **One intake.** The engine takes in the outside world at an *intake* and nowhere else: the arguments of a host call, an observation, the stop flag at a poll, and the result of an import at its crossing. Between two intakes the engine is a function of its state.

3. **One hint.** The stop flag is the only word that anything outside the engine thread writes for the engine to read while it runs. It means "return to the host" and carries no other meaning. Whatever the engine decides, it decides from values it reads at an observation.

What disappears under this construction:

- **A fund for mandatory work.** A fault is the outcome of a step that was paid for. What remains is cleanup, and cleanup is units at the head of the agenda. No reserve, no debt and no unpaid work exist.
- **"Deferred" as a state of mandatory work.** Nothing else on the agenda can run before it, whichever run that is.
- **Rules of their own for service work.** A service source is a worker with the interpreter's contract, and ordinary service work takes turns as an app does.
- **A second kind of host entry.** Every entry observes. An "administrative" cutoff that keeps a poll position is not needed.
- **The clock at a stop poll, and with it the case of a borrower that is running when its loan expires.** A poll reads one word. A set word returns the run, and the next entry's observation finds every deadline that has passed, with the borrower paused.
- **An acknowledgment call.** The poll that honors a stop request clears it, by returning.
- **Fuel counts as the address of an occurrence.** An occurrence is the answer to a question the engine asks. Its position is its place in the sequence of answers. Fuel count and phase are checked, not looked up.
- **The port queue as a type.** An interrupt handler names its queue by number.
- **The work-pending flag.** A wake time of zero says it.

## The engine loop

### Fuel and workers

G1 named three amounts. This note keeps them and adds who decides each.

| Amount | Who gives it | To what | Kept across a return of `smlm_run` |
|---|---|---|---|
| Grant | The host | One call of `smlm_run` | No. What is unspent is the host's again. |
| Credit | The scheduler | A turn | Yes, with the turn |
| Quantum | The engine loop | One call of a worker | No |

Fuel exists only in a grant. A credit, a deficit and a period allowance are limits on spending. They are lent and returned, and they pay for nothing.

The engine hands fuel to three kinds of **worker**: a process, a service source, and the mandatory queue. It does not look inside any of them. Each is called with a quantum and answers in the form of design section 9:

| Answer | The worker afterwards | Who can give it |
|---|---|---|
| Out of fuel, with the fuel needed | Ready. Its pending unit costs that much. | All three |
| Yielded | Ready. It gave up its turn. | A process |
| Waiting | Not ready until an observation or another worker's unit makes it ready | A process (from the messaging gate), a source with no admitted work, the mandatory queue when it is empty |
| Ended | Never ready again. Its teardown is mandatory work. | A process: halted or faulted |

Every worker obeys the rules that G1 states for the interpreter: a unit is paid for in full before it has any effect; no fuel is kept between calls; a quantum of zero changes nothing and reports the need; a ready worker given at least its need commits a unit. The scheduling rules below use only the fuel a call spent and the fuel it reports as needed.

### One run

```text
smlm_run(engine, fuel, deadline):                          // on the engine thread
    left = fuel
    observe()                                              // the entry observation
    loop:
        if the stop flag is set: clear it;      return STOP        // the poll
        if now >= deadline:                     return DEADLINE
        if nothing is runnable:                 return IDLE
        if left = 0:                            return GRANT, needed 1
        keep the alarm armed for the earliest of deadline and the open scopes' deadlines
        if mandatory work is pending:
            hand_out(the mandatory queue, min(left, POLL))
        else:
            if a turn is in flight and its worker is not ready: end the turn; continue
            if no turn is in flight: pick()                // dispatches a turn of at least MAXSTEP credit
            hand_out(the turn's worker, min(left, POLL, turn.credit))

hand_out(worker, quantum):
    result, rest = run(worker, quantum)                    // interpret, for a process
    spent = quantum - rest
    left -= spent;  each unit that ran is charged to its account;  a turn's credit -= spent
    case result of
        out of fuel, needing n:
            if the worker holds a turn and n > turn.credit:  end the turn
            else if n > left:                                 return GRANT, needed n     // from smlm_run
        yielded:   end the turn
        waiting:   pass the turn                           // the mandatory queue holds no turn: it is empty
        ended:     its teardown joins the mandatory queue; pass the turn

pass the turn:  if the owner has another ready worker and the turn has credit, that worker holds the turn;
                otherwise end the turn
end the turn:   return the unspent credit (see Scheduling); rotate; observe()
```

Keeping the alarm armed calls the port only when the earliest deadline differs from what is armed, so a run arms once before its first hand-out and again only when a scope changes the earliest. A return disarms the alarm if the run armed it. `now` is the clock value of the last observation. `spent + left = fuel` holds at every return.

**Runnable** is a predicate on the saved state, and computing it changes nothing: mandatory work is pending, or a turn is in flight, or a service source is ready and the service allowance is at least `MAXSTEP`, or some app has a ready process and an allowance of at least `MAXSTEP`. `pick()` is called only when one of the last two holds, and it then always dispatches.

The loop is written one hand-out per pass so that the order of the checks is plain. An implementation may keep a worker in hand and call `interpret` in an inner loop, and may inline it: while a turn is in flight with a ready worker, `now`, the deadline and runnability cannot change, so the four checks reduce to one load of the stop flag and a test of `left`. Nothing here requires the interpreter to be left at a poll in any way but its out-of-fuel result.

**What ends a turn and what suspends it** (G1R H1). The turn's credit is state of the engine and is never confused with the grant.

| The call returns | And | The turn |
|---|---|---|
| Out of fuel, needing n | n is more than the credit | Ends for want of credit. At most `MAXSTEP` − 1 of credit is unspent. |
| Out of fuel, needing n | n fits the credit and not what the run has left | Stays in flight. The run returns GRANT with n. The next run resumes it with the same credit. |
| Out of fuel, needing n | n fits both | Stays in flight. The quantum was cut by `POLL`. The next pass polls and goes on. |
| Yielded | | Ends, whatever credit is left |
| Waiting or ended | the owner has another ready worker and credit is left | Passes to that worker with the remainder |
| Waiting or ended | otherwise | Ends |
| Any | at a later pass the worker is found not ready, because mandatory work ended it | Ends |

The two programs of G1R H1, with a turn credit of 128 and a grant of 16: `NOP` × 15, `YIELD`, `JMP −2` from PC 0 spends 16 and yields, so the turn ends and 112 of credit goes back to the app; the next pass finds nothing left and returns GRANT. From PC 16 the same code spends 16 on jumps and is out of fuel needing 1, which fits the credit and not the grant: the run returns GRANT with 1 needed and the turn stays in flight with 112. After fifteen `NOP`s and an `ENTER`, 1 is left of the grant, the credit is 113 and the step needs 2: GRANT with 2 needed, 15 spent, and the turn in flight.

### Results of a run

| Reason | When | `needed` | What the host does |
|---|---|---|---|
| `IDLE` | Nothing is runnable | 0 | Sleeps until `wake` or a post |
| `GRANT` | The pending unit costs more than what is left, or nothing is left | The cost of that unit, from 1 to `MAXSTEP`; 1 when nothing is left and no unit was refused | Calls again with at least that much |
| `STOP` | A poll found the stop flag set | 0 | Whatever it was stopped for, then calls again |
| `DEADLINE` | The clock value of the last observation is at or past `deadline` | 0 | Its own work, then calls again |

In every case the result carries `spent`, which is never more than the grant, and `wake`: zero when something is runnable, otherwise the earliest clock value at which something will be, or `SMLM_NEVER`. A run on an engine that has not been started, or whose apps have all stopped, returns `IDLE` with `SMLM_NEVER`.

`needed` is exact whenever a unit was refused. A run returns GRANT only with `left < needed`, so **a run leaves less than `MAXSTEP` of its grant unspent while work is pending**. That is the fragment bound.

### Polls

**A poll precedes every hand-out of fuel, and a hand-out is at most `POLL`.** Between two polls the engine therefore spends at most `POLL` fuel, whatever the work is: steps, ordinary tranches or mandatory tranches. Between two polls it also does at most one stretch of work that is not charged: the end of a turn, an observation and a pick.

The yield loop of G1R H2, `YIELD` then `JMP −3`, spends one or two fuel a turn. Each turn ends at the `YIELD`, and the pass that dispatches the next turn begins with a poll. Seventeen turns are seventeen polls.

A poll is one load of the stop flag. It reads no clock, no queue and no deadline.

### POLL and the cost floor

The bound on a stop is in time, and fuel bounds it only if a unit of fuel is worth a bounded number of cycles. R3 D5 shows that the design's illustration does not establish that: three steps of cost 10 fit between polls, and at 900 cycles each they take 13.5 µs at 200 MHz. FS section 7, option C, gives the rule that does.

- **R** is a number of cycles per fuel on the reference core. It is a fact of the cost profile.
- **The cost floor.** Every path of every instruction, and every tranche, costs at least its worst measured cycles on the reference board divided by R, rounded up. A path whose worst case exceeds `MAXSTEP` × R cycles is split into resumable steps.
- **`POLL`** is the largest number, not below `MAXSTEP`, with `POLL` × R + B at most the stop target in cycles. B is the worst uncharged work between two polls: writing back and reloading the interpreter's cached state, the cost scan of a step that is then refused, one turn end, one observation and one pick, for the board's number of apps and queues.

Then the longest interval between two polls is at most `POLL` × R + B for every mix of units, by construction, and checking it is one inequality per instruction and per tranche instead of a search over mixes. With the design's illustrative 2,000 cycles and a B of 200, a `POLL` of 32 gives an R of 56. Both figures are hypotheses. B1.3 measures the worst cycles of each instruction and B, the profile's costs then fix R, and `POLL` follows. If `POLL` comes out below `MAXSTEP`, the slowest paths are split or charged more.

Nothing else in this note depends on the value of `POLL`. The rules use `POLL` ≥ `MAXSTEP` and nothing more, so `spec/sched` and the model keep it a named fact.

### Single-step mode

Pausing at every step boundary is a choice of quanta (G1). In the engine it is one option of the configuration, present in every build: the quantum of a hand-out is the smallest of what is left, the turn's credit and **the fuel that the worker's previous call in this run reported as needed**, zero if it has not been asked. `POLL` plays no part. The first call of a worker asks, and each later call runs exactly one unit and reports the next need.

The mode changes where calls end and nothing else. The units, their order, their accounts and the points at which turns end are those of the ordinary mode, by the partition property below. It polls before every unit.

*Rejected:* a build option. The engine under test would not be the engine that ships, which is the reason G1 gave for the interpreter.

### Decisions and reasons

**`run_turn` returns the reason, the need and what was spent** (G1R H1). The listing above folds it into the pass: the result of each call is read, and the table says what each means. *Rejected:* returning the credit alone. Two calls that leave the same credit can differ in whether the turn is over.

**A poll before every hand-out** (G1R H2, R2 N11). *Rejected:* a poll only after an out-of-fuel result. A loop that yields before its quantum is used is never polled. *Rejected:* a count of fuel since the last poll carried across turns. The poll is one load, and placing it before every hand-out needs no counter.

**With nothing left, the run returns before it picks.** A grant is then an exact fence: a run stopped at a poll and a run whose grant ends at the same fuel count leave the engine in the same state, which is what lets a recorded stop be replayed in a single thread ([The trace](#the-trace)). *Rejected:* picking and dispatching a turn to learn the exact need. The dispatch would lend credit before the next entry's observation, which may change what should be picked.

**`needed` is 1 when nothing was refused.** It is a lower bound in that one case and exact in every other. A host that grants at least `MAXSTEP` never looks at it.

**A set stop flag returns the run, even when only an alarm for a scope set it.** The engine cannot tell who set the flag, and does not need to: the host loop calls again, and the entry observation reads the clock. *Rejected:* an observation in place at the poll. It adds the case of a process that is ended in the middle of its own turn, and a second place where the clock is read. The price is one trip through the host loop when a scope's alarm fires, which happens only when a scope is still open at its deadline.

**`DEADLINE` is decided from the clock, not from the alarm.** The alarm only makes the engine look sooner. In scripted logical time no alarm fires, and a deadline is honored at the observation after a turn.

## Observation, clock, alarm and stop

### Observation

An observation is where the engine learns what happened outside. It happens when `smlm_run` is entered and after every turn, and nowhere else.

```text
observe():
    now = the larger of now and port.now()                  // one reading
    if now is in a later period: every allowance becomes its cap, and no app is asleep on its cap
    every open scope whose deadline is at or before now becomes mandatory work, earliest deadline first
    every timer and every wait whose deadline is at or before now makes its source or its process ready
    for each queue in index order: the records published so far are admitted
```

- It costs no fuel. Its work is bounded by the number of queues and, for the two deadline lines, by an ordered structure that later gates define.
- **Admitting is a snapshot.** The engine reads how far the producer has published, once. The source of that queue may consume records up to that mark and no further. A record published later waits for the next observation. A published record is immutable, so reading it later, in a tranche, reads what was there at the observation. A trace build also writes the admitted records to the trace at the observation.
- **An observation that takes nothing new changes nothing.** If the clock reading equals the last one and no queue has a new record, the engine's state is the same after it as before.
- The clock value is used for every decision until the next observation. No other code reads the clock.
- A period is the interval between two multiples of the configured period on the port's clock. An observation in a later period replenishes once, however many periods passed. A turn in flight keeps the allowance it borrowed from: its unspent credit returns to the deficit and, only if no boundary has passed since it was dispatched, to the allowance.

**Intakes and their coordinates** (R3 D2). An occurrence is not addressed by a fuel count. The engine asks, at an intake, and the occurrence is the answer. Every intake has four coordinates, and the engine can compute all four:

| Coordinate | Meaning |
|---|---|
| Ordinal | Its position in the sequence of intakes since `smlm_init` |
| Invocation | The number of calls of `smlm_run` so far |
| Fuel count | The engine's total fuel spent: the sum of the table costs of every unit committed |
| Phase | `host` (a call between runs), `entry`, `between` (after a turn), `poll`, or `unit` (inside a step: the return of an import) |

The ordinal alone identifies an intake. The other three are recomputed on replay and compared, so a divergence is found at the first intake whose coordinates differ. The three examples of R3 D2:

| Example | Under this rule |
|---|---|
| An import's result is needed by the next instruction | The result is an intake of phase `unit`, taken at the crossing. It needs no poll. |
| An idle engine sees two clock readings and a post without spending fuel | Three entries: three intakes with equal fuel counts and different ordinals and invocations |
| A stop, a period boundary, a completion and a host entry at one fuel count | One order, fixed by the listings: the call, then the entry observation (clock, then period, then scopes, then queues by index), then the poll |

### The clock

The port's clock is one function, `now`, and this is its contract.

- It returns a 64-bit count of ticks. The count never decreases and never wraps: a port whose hardware counter is narrower extends it. At the highest tick rate allowed, 2⁶⁴ ticks last 584 years.
- It advances at `tick_hz` ticks per second of real time, a constant of the port between 1,000 and 1,000,000,000. It keeps counting in every sleep mode in which the engine stays initialized, and it does not depend on the CPU frequency.
- Every time that crosses the interface is an absolute tick count on this clock: the `deadline` of `smlm_run`, `wake` in its result, the argument of `alarm`. `SMLM_NEVER`, the largest value, means no deadline.
- The engine converts a duration from a manifest to ticks once, when the app is loaded, with checked arithmetic and rounding up, so a timeout is never early. It never converts ticks back. Reports give ticks, and the host has `tick_hz`.
- The engine calls `now` once per observation and at no other time. It keeps the larger of the reading and its previous one, so engine time cannot go back even if a port's clock does.
- In scripted logical time the clock is whatever the schedule says, and is constant between two lines of the schedule.

*Rejected:* a 32-bit tick count with wrap-safe comparison in the engine. Every comparison of two times would carry a window assumption, and a deadline further away than half the range would be wrong. One extension in the port removes the question. *Rejected:* a conversion ratio as two integers. A rate in hertz with a stated range covers the ports in the plan, and conversion happens in one function.

### One alarm

The port has one alarm, `alarm(at)`. The engine owns it from the entry of `smlm_run` to its return. Outside a run the engine has nothing armed, and the host may use the same hardware for its own wake.

- **What the port promises.** After `alarm(at)` returns, once the clock reaches `at` the port calls `smlm_request_stop`, as soon as its interrupt latency allows. If `at` has already passed, it does so at once. `alarm(SMLM_NEVER)` disarms. A new call replaces the previous one.
- **What the engine arms.** One function gives the earliest of the run's `deadline` and the deadlines of the open scopes. The engine arms that value before the first hand-out of a run, arms again whenever opening or closing a scope changes it, and disarms before returning. A run that hands out nothing does not touch the alarm. There is no second call site, so arming for a scope cannot push back an earlier cutoff (R3 D6).
- **A firing carries no information.** It sets the stop flag, the run returns, and the next entry's observation compares the clock with every deadline it holds. All scopes that have expired are found, whichever programming of the alarm fired.
- **A stale or early firing is harmless.** If the alarm fires after the last poll of a run, or the hardware delivers an interrupt left from an earlier setting, the flag is set with nothing behind it. The next poll returns STOP, the host calls again, and that run proceeds. The cost is one empty run.

### Stop

- **Request.** `smlm_request_stop` is one atomic store that sets the stop flag. It may be called from any context: an interrupt handler, another thread, the engine thread inside a port call.
- **Honor and acknowledge.** A poll loads the flag. If it is set, the engine clears it with an atomic exchange and returns STOP. The flag is cleared nowhere else.
- **Nothing is lost.** A request made after the exchange sets the flag again and is honored by the next poll. Requests made before one poll merge into one STOP. After a request, the engine spends at most `POLL` fuel before it returns.
- **A request made while the engine is not running** stays set. The next run returns STOP after its entry observation, with nothing spent.
- **The host's side.** A requester that wants the host loop to notice something makes it visible first and requests second. The host loop looks at its own conditions after every return of `smlm_run`. No order of the two can lose the condition: either the host sees it before it calls, or the run it calls returns STOP.

The flag is the engine's one attention word (FS option B). Two sources set it: a host's stop request and the alarm. Three things do not, and the reasons are part of the decision:

| Not a stop source | Why |
|---|---|
| A post from an interrupt handler | A posted record is admitted at the next observation and served in a service turn. Cutting the turn in flight would not serve it sooner, because the saved turn resumes first. An idle host is woken by the port's own doorbell. |
| A cancellation of the running process | No cancellation is produced while a process runs. `smlm_stop` is called between runs, and one process ends another only through mandatory work, which the agenda puts first. |
| An expired loan | The alarm is its stop source. The expiry itself is found by the clock at an observation. |

*Rejected:* a flag that the host clears before it calls `smlm_run`, the rule that this gate replaces in design section 11. It needs a call that the interface does not have, the host must place it before its own checks, and a host that omits it gets a run that returns at once, forever. *Rejected:* an epoch counter that the engine compares with the last value it saw. It is equivalent, and the request becomes a read-modify-write in an interrupt handler. *Rejected:* a second word for "look at the clock", so that an alarm for a scope does not return the run. Two words are two things to keep in step, and the trip through the host loop is rare.

## Scheduling

### Turns

A turn belongs to an app or to service work. An app's turn is chosen by the ring rules of design section 11, which `spec/sched` states. A service turn is described under [Service work](#service-work). Both hold a credit of at least `MAXSTEP` when dispatched, are saved across a return of `smlm_run` with their credit, their worker and the period they were dispatched in, and end by the table under [One run](#one-run).

```text
pick():                                    // nothing mandatory is pending, no turn is in flight
    if a service turn can be dispatched and (the last turn was not a service turn or no app turn can be):
        dispatch a service turn
    else:
        dispatch an app turn

dispatch an app turn:                      // some app has a ready process and an allowance of at least MAXSTEP
    loop:
        if no app is in the round: start a round
        a = the app under the cursor
        if a is in the round:
            if a has no ready process:         a leaves the round; its deficit is forfeited
            else:
                offer = min(Q, a.deficit, a.allowance)
                if offer >= MAXSTEP:           lend the offer; a's next process in rotation holds the turn; return
                if a.allowance < MAXSTEP:      a sleeps until the next period; its deficit is forfeited
                else:                          a retires for the round and carries its deficit
        move the cursor to the next app

start a round:
    the round's first app is the one after the previous round's first; the cursor starts there
    every app with a ready process that is not asleep enters with a deficit of Q × weight plus what it carried

end an app's turn:
    the unspent credit returns to the deficit, and to the allowance if no period boundary passed since dispatch
    the process that held the turn goes to the back of the app's rotation if it ran a unit in this turn
    the cursor moves to the next app
```

The listing restates rules 1 to 3 of design section 11 in the order an implementation makes its decisions. It adds nothing to them. The order is what makes two implementations write the same dispatch trace: one verdict per app under the cursor, the cursor moving one app at a time, a round started exactly when no app is in the round.

A process that becomes ready joins the back of its app's rotation. It does not take over a turn in flight (R2 N12).

**Progress.** Every pass of the engine loop returns, commits a unit, ends a turn that was in flight, or dispatches a turn whose first hand-out commits a unit. A turn in flight can end without a unit only once after an entry, when it is resumed with less credit than its worker needs. Every iteration inside "dispatch an app turn" dispatches, removes an app from the round, moves the cursor, or starts a round in which the app of the precondition is given at least Q.

### Yield, wait and end

A `YIELD` ends the turn. The unspent credit returns to the app's deficit and allowance, the process goes to the back of its app's rotation, and the cursor moves on. The app stays in the round, and when the cursor comes back it is offered the smallest of Q, its deficit and its allowance like any other app. A turn can therefore end with `MAXSTEP` or more of credit left, which no other result does.

This confirms the two edits that G1 made to the loop of section 11: a turn ends at `YIELD`, and `POLL` is at least `MAXSTEP`. The second is what makes a step that fits the credit fit the next quantum whenever the grant allows.

A program that yields in a loop gets many short turns in a round and the same deficit as one that does not. Each of its turns costs one observation and one pick, which are not charged; the cost floor counts them in B.

A worker that waits or ends by its own unit passes the turn, and the next ready worker of the same owner continues with the remainder, whatever its size. A worker that is ended from outside, by mandatory work, does not: the turn is over at the next pass. Both rules are the design's, and `spec/sched` holds them as the remainder rule and the `:kill` event.

*Rejected:* a yield that passes the remainder to the app's next process. With one process, the yield would hand the turn back to the process that gave it up.

### Service work

Work that belongs to no running step is service work. It is done by workers, in tranches, and paid from the grant like any unit.

**A tranche** costs between 1 and `MAXSTEP` fuel, known before it runs, and at least the floor. It names one account before it runs: the app it serves, where there is one, or the engine.

| Class | What | When it runs | Limit | Minimum |
|---|---|---|---|---|
| Mandatory | Ending the holder of an expired scope and reclaiming its resource; the teardown of an ended process; the drain that `smlm_stop` starts | Before anything else on the agenda | None per period. The total is bounded by the quotas of the processes and scopes that exist. | Every grant goes to it first. See below. |
| Ordinary | Processing completions and timers | In service turns | The service cap per period, if one is configured | One service turn between any two app turns |
| Deferrable | Diagnostics and reporting | In a service turn, when no ordinary source is ready | The same cap | None |

**Service turns.** Ordinary service work takes turns as an app does, outside the ring. A service turn can be dispatched when a source is ready and the offer, the smaller of Q and what is left of the service allowance, is at least `MAXSTEP`. Its credit is lent from the allowance and what it leaves unspent returns. It goes to one source. When that source has no admitted work left, the next ready source continues with the remainder. The sources rotate as the processes of an app do, so a source that always has work holds one service turn in every round of the sources and no more. A deferrable source is reached only when no ordinary source is ready.

**Alternation.** When both a service turn and an app turn can be dispatched, they alternate. So between two service turns an app runs at least one step, and between two app turns a ready source runs at least one tranche. Neither can shut the other out, whatever the sizes of the grants (R2 N13, R3 D4). A source that floods gets at most one turn of Q between two app turns, so apps that use their turns keep at least half of the fuel. When the service cap for the period is used, the source waits for the next period, and its sleeps are counted in the health report.

**Sources** are a closed set fixed when the engine is initialized: one per port queue, and the engine's own (timers, and others that later gates name). What is fair inside one source, between the apps it serves, belongs to the gate that defines the source.

*Rejected:* ordinary service work when the engine is entered and between turns, ahead of everything, within a budget, the rule that this gate replaces in design section 11. With grants of 16 and one fuel of service work per entry, an app whose next step costs 16 never runs (R3 D4). *Rejected:* the service work as one more app in the ring. It would need no rule of its own. But a newly ready ring member joins at the next round boundary, so a completion would wait up to a round to be processed, and the process it wakes would wait up to another round to run. With alternation the first wait is at most one turn. The price is one bit of state, the kind of the last turn. *Rejected:* charging service fuel to the app's deficit as a debt. A balance could go negative, which `spec/sched` forbids for good reason, and the amount an app can cause is already bounded by its quotas.

The deferrable class has no source before diagnostics exist. It is kept because it costs one sentence: the rotation reaches it last. If no source of that class exists by the firmware integration gate, the class is deleted (see [Tracker items](#tracker-items)).

### Mandatory work

R3 D3: a host grants 16, the last step costs 16 and faults, and the process must be torn down. Charging the teardown to this grant breaks conservation, waiting breaks "never deferred", and doing it free breaks the service account.

The fault itself needs nothing. The step was paid for before it could fault (G1), and its outcome is that the process has ended: it is not ready, and no call can run it again. What is left is cleanup, and the rule is:

1. **Recognized at once, at no charge.** An ended process is ended by the step that ended it. An expired scope is found by the observation that reads a clock value at or past its deadline, and becomes mandatory work in that observation.
2. **Nothing overtakes it.** While mandatory work is pending, no step of any process and no ordinary tranche runs, in this run or any later one. The first tranche for an expired scope ends its holder, so the holder never runs a step after the observation.
3. **Paid like any unit.** Each tranche is paid from the grant of the run that runs it. If the grant cannot pay the next tranche, the run returns GRANT with its cost, and `wake` is zero.
4. **Bounded.** The tranches owed for one process or one scope are bounded by that object's quotas of registrations, requests, loans and cleanup records. The planning report states the bound per app. A process ends only by its own step or by an expiry, and restarts are limited by supervision, so the rate at which an app can cause mandatory work is bounded by its own fuel and its restart limits.

"Never deferred" therefore means this, and the design says it in these words: mandatory work is never skipped, never overtaken and never waits for an app's fuel. It can wait for the host's. A host that stops granting fuel stops the engine, and no rule can change that.

What is guaranteed before `smlm_run` returns: the holder of an expired scope, and every ended process, will not run again. What can remain pending: the release of what they held. How the host learns it: the reason GRANT, the fuel needed, and a wake time of zero.

*Rejected:* an emergency allowance, a reserve that mandatory work may spend beyond the grant. Either it is sized for the worst case, the teardown of every process at once, and then every run may overdraw its grant by that much and the host's bound on a call is gone; or it is smaller, and then it has its own exhaustion case, which needs the rule above anyway. It adds an account, a replenishment rule and an admission check, and removes no case.

## Funding and conservation

**The rules.**

1. Fuel exists only in a grant. A run spends at most its grant. What it does not spend is not kept by the engine.
2. A unit runs only if its whole cost is at most what the run has left and, for a unit in a turn, at most the turn's credit. The cost is taken before the unit has any effect.
3. A unit names one account before it runs, and its cost is added to that account when it is taken. The accounts are, per app, steps, ordinary service and mandatory service, and for the engine, ordinary, mandatory and deferrable service.
4. Service fuel is not taken from any app's deficit or allowance.
5. The claims on a run's fuel are served in one order: mandatory work, the turn in flight, a new turn.

**Conservation.** By rule 2, `left` falls by exactly the cost of each unit committed and never below zero, on every path, a fault included, since a fault is the outcome of a unit that was paid for. By rule 3 the same cost is added to exactly one account at the same moment. Nothing else changes `left` or an account. So for every run, `spent` is the sum of the costs of the units it committed, and over the life of the engine the sum of the grants equals the sum of what was returned unspent plus the sum of the accounts. There is no other place for a unit of fuel to be: no reserve, no debt, no remainder carried from one run to the next. The engine's fuel count is the sum of the accounts. Lifetime counters saturate at 64 bits.

The scheduler's own books are separate and are those of `spec/sched`: for each app, the deficit, the credit lent and what its steps spent add up to the round's grant, and likewise for the allowance and the cap. They limit which units run. They do not hold fuel.

**Progress.** A run whose grant is at least `MAXSTEP`, and which is neither stopped nor past its deadline, commits at least one unit if anything is runnable. Mandatory work pending: its next tranche costs at most `MAXSTEP` and is handed at least that. Otherwise a turn in flight either runs a unit or ends, once, and the turn then dispatched holds at least `MAXSTEP` of credit and is handed at least `MAXSTEP`. With the fragment bound, a run with a grant of g spends more than g − `MAXSTEP` while work is pending.

**What the host owes.** Three things, and the engine promises progress under them and not otherwise: it calls `smlm_run` again when `wake` is zero or has passed; it grants at least the fuel needed, which `MAXSTEP` always covers; and it does not request a stop before every run. The order of the agenda does not depend on how the host divides its fuel, so no division can starve an app, a source or mandatory work. It can only slow all of them.

**The window check.** The design rejects a configuration in which the caps together exceed the host's window. The fragment bound makes the check exact: the usable part of a grant of g is g − (`MAXSTEP` − 1). The check is that the app caps, the service cap and the stated bound on mandatory work fit in the window less `MAXSTEP` − 1 for each grant the host divides it into. The window and the number of grants are facts of the board description. A window of 32 in two grants of 16 has a usable 2, and the configuration of R3 D4, an app cap of 16 and a service budget of 2, is rejected by it. The check guarantees that the host's fuel is never what keeps an app below its cap. It is not what guarantees progress: the order of the agenda is.

## The port interface

A port is the code that fits the engine to one host. The engine calls three functions of it. The port and the host loop call the engine.

| Call | Who calls it, from which context | What it does | What it may not do |
|---|---|---|---|
| `port.now(ctx)` | The engine, on the engine thread, once per observation | Returns the tick count | Block; call the engine, except as an interrupt handler may |
| `port.alarm(ctx, at)` | The engine, on the engine thread, inside `smlm_run` | Replaces the alarm; `SMLM_NEVER` disarms | The same |
| `port.trace(ctx, bytes, count)` | The engine, on the engine thread, in trace builds; may be null | Stores one record; returns false when it has no room | The same |
| `smlm_request_stop(e)` | The alarm's handler, any interrupt handler, any thread | Sets the stop flag | Nothing: it is one store |
| `smlm_post_isr(e, queue, event)` | The one producer of that queue: one interrupt handler, or handlers that cannot preempt each other | Copies the record into the queue's ring and publishes it; returns false, and counts a loss, when the ring is full | Be called for one queue from two contexts of which one can preempt the other |
| `smlm_run` and every other call | The engine thread | | Be called from inside a port function or an import |

A port function may call the two functions that an interrupt handler may call, and no other. An interrupt can arrive while any of them runs, so the engine is built for exactly that. The simulator uses it: its port posts a schedule's records from inside `now`.

The idle primitive and the doorbell are the port's own, and the engine neither calls nor sees them. A host loop on bare metal is:

```c
for (;;) {
	port_doorbell_clear();
	result = smlm_run(engine, SLICE_FUEL, port_now() + SLICE_TICKS);
	firmware_work();
	port_idle_until(result.wake);	/* returns at once if the doorbell rang or wake has passed */
}
```

The doorbell is cleared before the run, an interrupt handler that posts rings it after the post, and the idle primitive tests it and sleeps atomically. A post that lands after the engine's last observation therefore keeps the host awake. Under Zephyr the loop is the body of the engine thread and the doorbell is a semaphore.

**The queue.** Each producer has its own ring of fixed-size records, in the `normal` arena, sized by the configuration. The producer writes a record and then publishes it by advancing its index. The engine reads the producer's index at an observation and its own index is the only thing it writes. Indices are 32-bit and free-running, and the ring is full when they differ by the capacity. The field-by-field protocol of a transfer record, and what a sticky overflow does, belong to the ownership gate.

*Rejected:* the type `smlm_port_queue_t` and a pointer to it as the argument of `smlm_post_isr`. A port would need a way to obtain the pointer, which the interface lacks, and a static to keep each one. *Rejected:* queue storage that the host allocates and describes in a public structure. The layout and its atomics would be in the public header, and the storage would be outside what `smlm_required` reports.

## C types

The types this gate owns, as `runtime/include/smlmicro.h` will define them.

```c
typedef uint32_t	smlm_err;		/* SMLM_OK or an SMLM_ERR_ constant */
typedef uint32_t	smlm_memory_class;	/* an SMLM_MEMORY_ constant */

#define	SMLM_NEVER		UINT64_MAX	/* no deadline, no wake time */
#define	SMLM_ARENA_ALIGN	8

struct smlm_arena {
	void			*base;
	size_t			 bytes;
	smlm_memory_class	 memory_class;
};

struct smlm_config {
	uint64_t	period;		/* ticks in a period; 0: none, and then nothing has a cap */
	uint32_t	fast_bytes;	/* room for what smlm_load reserves in each class */
	uint32_t	normal_bytes;
	uint32_t	dma_bytes;
	uint32_t	apps;		/* app slots */
	uint32_t	queues;		/* producer rings */
	uint32_t	queue_records;	/* records in each ring, a power of two */
	uint32_t	service_cap;	/* fuel per period for service turns; 0: no cap */
	uint32_t	options;	/* SMLM_OPTION_SINGLE_STEP */
};

struct smlm_port {
	void		*ctx;
	uint64_t	(*now)(void *ctx);
	void		(*alarm)(void *ctx, uint64_t at);
	bool		(*trace)(void *ctx, const void *bytes, size_t count);
	uint32_t	tick_hz;
};

struct smlm_result {
	uint64_t	wake;		/* 0: runnable; else a tick count or SMLM_NEVER */
	uint32_t	reason;		/* an SMLM_RUN_ constant */
	uint32_t	spent;		/* at most the grant */
	uint32_t	needed;		/* 0 unless the reason is SMLM_RUN_GRANT */
};

bool	smlm_post_isr(smlm_engine_t *e, uint32_t queue, const smlm_event_t *event);
```

- **No enumeration type crosses the interface** (tracker item `enum_width_at_c_boundary`). The size of an enumeration type is implementation-defined, and a firmware and a runtime built with different settings would disagree on the layout of a structure. A member, a parameter or a return value that carries a code is a `uint32_t` under a typedef, and the names stay enumeration constants. The header asserts the size of each structure. The decision does not depend on which toolchains shorten enumerations by default, which this note has not verified.
- **The arena descriptor** is confirmed as built: base, bytes and memory class (tracker item `arena_descriptor_members`). Classes are numbered from 1, so a zeroed descriptor names none.
- **The reasons** are `SMLM_RUN_IDLE`, `SMLM_RUN_GRANT`, `SMLM_RUN_STOP` and `SMLM_RUN_DEADLINE`, numbered from 1.
- **`smlm_port_queue_t` is deleted**, and `smlm_post_isr` takes the engine and a queue number. A number outside the configuration returns false.
- The engine copies the configuration and the port structure when it is initialized. The host's copies need not outlive the call.
- The three `_bytes` members are capacity that the host states. How the build derives them from the catalog is the admission gate's. Weights and caps of apps come with the policy, which is that gate's too.
- The firmware integration gate adds what a driver reports about sleep to the result.

**Refusals of `smlm_init`.** It checks in this order and returns the first that fails. On a refusal it has written nothing to the arenas and `*out` is unchanged.

| Code | Refused when | The failure it prevents |
|---|---|---|
| `SMLM_ERR_CONFIG` | No app slot; a queue size that is not a power of two; a service cap below `MAXSTEP` and not zero; a cap with no period; an option bit that is not defined; a size that overflows | An engine whose tables cannot be laid out, or a cap that can never dispatch |
| `SMLM_ERR_PORT` | `now` or `alarm` is null, or `tick_hz` is outside its range | A call through a null pointer; a duration that overflows in conversion |
| `SMLM_ERR_ARENA_CLASS` | More than three arenas, a class that is not defined, two arenas of one class, no `normal` arena, or no `dma` arena when `dma_bytes` is not zero | A reservation with nowhere to go, or two candidates for one |
| `SMLM_ERR_ARENA_ALIGN` | A base that is null or not a multiple of `SMLM_ARENA_ALIGN` | A misaligned engine structure |
| `SMLM_ERR_ARENA_OVERLAP` | Two arenas share a byte, or a base plus its size wraps | Two reservations in the same memory |
| `SMLM_ERR_ARENA_SIZE` | An arena is smaller than `smlm_required` gives for its class | A reservation past the end of an arena |

Each gate names the refusals of the calls it settles, in the same form (tracker item `smlm_err_codes_unowned`).

## Arenas, quiescence and the runtime as C

### Arenas

- The host supplies at most one arena per memory class. `normal` is required. Without a `fast` arena, what would be placed in `fast` is placed in `normal`, and the `normal` arena must then hold what `smlm_required` gives for both classes. `dma` may be absent when the configuration reserves nothing in it.
- An arena is one contiguous range. Its base is a multiple of 8, which is the strictest alignment of any engine structure. The alignment of DMA blocks to cache lines is added with the pools.
- The engine structure is at the base of the `normal` arena, followed by the app table and the queues. Every later reservation is taken from the front of what is free in the arena of its class, in the order of the calls of `smlm_load`. A load that fails gives back exactly what it took. Nothing is moved or reused for the life of the engine.
- Placement is therefore a function of the configuration and the order of loads. A raw dump of the arenas can be decoded from those two (design section 17).
- `smlm_required` returns `SIZE_MAX` for a class that is not defined and for a size that overflows.

Design section 15 lists scheduler state among what goes to tightly coupled memory first, and section 16 places every engine table in `normal`. This note follows section 16. A host that wants the engine's tables in tightly coupled memory backs `normal` with it. Whether a separate placement pays is a measurement of B1.3 (see [Tracker items](#tracker-items)).

*Rejected:* named banks with properties, as R2 N32 proposes. No consumer exists before drivers with different DMA reach do, and the ownership gate can add a class when one appears.

### Quiescence

The engine cannot make hardware quiet. The port can, and this is what it owes.

1. **Before `smlm_init`.** Nothing can write to the arenas: every interrupt that posts or requests a stop is disabled at its source, the alarm is disarmed, and no DMA transfer into the arenas is in progress. This holds at power-on, after a warm reset, in which devices may still run while the startup code has reset every static, and before a second initialization.
2. **A source is enabled only after `smlm_init` has returned** and the port has stored the engine pointer for its handlers. Records posted before `smlm_start` wait in their rings.
3. **Before the arenas are reused or abandoned.** The port disables every source, waits until none of its handlers is running, and disarms the alarm. Only then may the arenas be initialized again, lost to a sleep mode or handed to other code.

`smlm_init` zeroes the engine structure, the tables and the rings, so nothing of an earlier engine is read. There is no call that ends an engine: an engine ends when the host stops calling it and the port has done step 3.

### The runtime as C

The tracker item `runtime_freestanding_rules_not_in_design` asks for the statement, and design section 14 carries it:

- The portable runtime is freestanding C11. It has no heap allocator: its memory is the arenas and the buffers a call hands it.
- It uses no C library beyond the freestanding headers and `memcpy`, `memmove`, `memset` and `memcmp`, and no stdio.
- It has no mutable object of static storage duration. All state is reached through the engine pointer or the arguments of the call. A port may keep statics, because an interrupt handler has no argument to carry a pointer.
- It recurses only through tail calls that the compiler must turn into jumps, and uses no variable-length array and no `alloca`, so its native stack has a static bound.
- Every global symbol begins with `smlm_`.

What this buys: several engines in one host process, which tests and fuzzers use; a runtime image that is read-only apart from the arenas; one engine per core later; and an engine whose whole state is in its arenas. The checks are a link assertion that `.data` and `.bss` are empty, a symbol check, and `clang-tidy`'s `misc-no-recursion`.

The item names section 9 as well. Section 9 already says that no C recursion implements a call, and it is being edited for the calls gate, so the statement is in section 14 alone.

## Replay

### Three replay properties

1. **Replay.** The same build, configuration and images, given the same sequence of intakes, produce the same sequence of results, decisions and fuel counts, on every host. This follows from statement 2 of the construction.
2. **Partition.** Dividing the same fuel into different grants adds entries, and an entry is an observation. If each added observation takes nothing new, the engine commits the same units in the same order, charged to the same accounts, and ends its turns at the same points. This follows from statement 1 and from the rule that an empty observation changes nothing. Single-step mode is a partition of quanta and has the same property.
3. **Observation.** Schedules whose observations differ may differ in outcome, and each still has property 1. A run cut at fuel 20, whose next entry reads a clock value past a loan's deadline, ends the borrower. The uncut run, in which the borrower returns the loan at fuel 25, does not.

**A cutoff is an observation point** (the question the design left to this gate). The engine cannot know how long it was away, a loan may have expired meanwhile, and an entry that did not look would run the borrower for up to `POLL` more fuel when it could have known. The partition property keeps what is useful about hiding cutoffs: a cut that observes nothing changes nothing.

### The trace

A replay trace is the ordered record of every intake, with its data, and of every decision. Intakes are the inputs of a replay. Decisions are its outputs and are compared.

**Record.** Sixteen bytes of header, little-endian, then the payload, with no padding.

| Bytes | Field |
|---|---|
| 1 | Kind |
| 1 | Phase |
| 2 | Length of the payload in bytes |
| 4 | Ordinal: the position of the record in the trace, from zero, modulo 2³² |
| 8 | Fuel count when the record was written |

**Kinds** in the engine of M2. Later gates add kinds with the operations they define.

| Kind | Role | Payload |
|---|---|---|
| `init` | Input | Format version, cost profile, `tick_hz`, the build identifier, the configuration |
| `load` | Input | App slot, the image's digest, the result |
| `start` | Input | The result |
| `run` | Input | Fuel, deadline |
| `observe` | Input | The clock reading; for each queue, the number of records newly admitted |
| `record` | Input | Queue, the bytes of one admitted record. The records that an observation admits follow its `observe`, by queue and in order. |
| `stop` | Input | None. A poll took the stop flag. |
| `stop_app` | Input | App |
| `return` | Output | Reason, spent, needed, wake |
| `period` | Output | The period entered |
| `round` | Output | The round's first app |
| `verdict` | Output | App; forfeit, sleep or retire |
| `dispatch` | Output | Owner, worker, credit |
| `pass` | Output | Worker |
| `turn_end` | Output | Cause: credit, yield, no worker, or worker gone; the credit returned |
| `tranche` | Output | Class, source, account, cost |
| `process` | Output | A process event (next subsection) |
| `overflow` | | None. The last record of a trace whose storage filled. |

Reserved for their gates: the return of an import, with its results, and the host's posts and takes on a route.

- The engine hands each record to `port.trace`. When the sink returns false, the engine hands it one `overflow` record, for which a sink keeps room, and writes nothing more. A trace never overwrites.
- Steps are not recorded. The fuel counts of the records around them locate them.
- The record kinds are one enumeration in the runtime. A specification that generates them for a second language is owed when the evaluator reads traces (see [Tracker items](#tracker-items)).
- A trace starts at `smlm_init`. A trace that starts at a checkpoint needs a snapshot of the engine that does not depend on addresses, which nothing defines (see [Questions for the owner](#questions-for-the-owner)).

**Replaying.** The simulator makes the host calls of the trace in order, with their recorded arguments, and its port answers each observation and each record from the trace. The trace that the replay writes is compared with the original, record by record, and the first difference is the divergence.

One return cannot be replayed as it happened: STOP at a poll, whose cause is a store from another context. It is replayed as a grant that ends there. A `run` whose `return` has the reason STOP is given the fuel that `return` says it spent, and the comparison skips the `stop` record and, for that one run, the fuel of `run` and the reason and needed of `return`. This is exact because a run that finds nothing left returns before it picks: the state after a STOP at a poll and the state after a grant that ends at the same fuel count are the same state. It is the only special case of the replay, and a test of its own checks it.

**A schedule** is the input records of a trace, written by hand or taken from a run. In a schedule written by hand, every occurrence is placed between two runs, the clock is constant inside a run, and every observation inside a run takes nothing. The simulator's text form of a schedule and of a trace carries the same fields as the binary form, one record a line.

### What the evaluator is compared on

The evaluator has no fuel, and the compiler may remove or merge the steps of a source program, so no fuel count of the VM corresponds to a position in the evaluator (R3 G5). What the two share is what a process does that something outside it can see.

- **A process event** is an action of a process that takes something from outside it or gives something to it: its start with its argument, its end with its result or fault, and each operation that later gates define with such an effect, among them a send, a receive, a spawn, an import call and a log record. A trace carries each as a `process` record with the identity of the process and its count of events so far.
- **The projection** of a trace is its sequence of process events, in trace order. Preemption, turns, rounds, collections and fuel are not in it. Processes share nothing, so where a process was paused between two of its events cannot change either.
- **The evaluator is driven by the projection.** It performs the events in the trace's order. What the outside supplied is an input, taken from the trace: resource outcomes such as `Full` and `NoSlot`, clock readings, the results of imports, an end imposed from outside, such as `LoanExpired` or a resource fault. What the process produced is compared: which process acts, the kind of event, the bytes it sends, its result or language fault.
- A process that the trace shows ended from outside is compared as a prefix.
- **The second comparison** is of the scheduler and of resource decisions, and it does not involve the evaluator: the VM is replayed from the trace and its decisions are compared with the recorded ones (property 1), and the traces of the model are replayed against the engine.

In M2 the only process events are the start and the end. Each gate that adds an operation with an effect outside the process adds its event.

## The review cases

All three use the design's constants: Q = 128, `MAXSTEP` = 16, `POLL` = 32.

### A period allowance of 32 in two grants of 16

One app with a cap of 16 whose step costs 16. One source, with one record posted before each entry and a tranche of 1. The host makes two calls of 16 fuel in each period.

| Run | What happens | Spent | Returns |
|---|---|---:|---|
| 1 | Observation: the source is ready. A service turn runs the tranche. An app turn of 16 is dispatched; the step needs 16 and 15 is left. | 1 | GRANT, 16 needed; the turn in flight |
| 2 | Observation: the source is ready again. The turn in flight comes first: the step runs. The turn has no credit left and ends. Nothing is left. | 16 | GRANT, 1 needed |
| 3, next period | Observation: allowances are restored. The last turn was the app's: a service turn runs two tranches. An app turn is dispatched; 14 is left. | 2 | GRANT, 16 needed |
| 4 | The step runs. | 16 | GRANT, 1 needed |

The app runs its step in every period and the source is served in every period. Under the rule this note rejects, service work at every entry, each run would begin with one fuel of service, leave 15, and the app would never run.

Fourteen or fifteen of each 32 fuel go back to the host unspent. The window check warns of it: the usable fuel of 32 in two grants is 2, which is less than the caps. The check is a worst case over every sequence of unit costs. A configuration that it rejects can still make progress, as this one does, and none can be starved.

### A deadline observed at the end of an exhausted grant

A process holds a loan with a deadline T. Its turn ends exactly as the grant is used up, and the observation after the turn reads a clock value past T.

| Step | What happens |
|---|---|
| The observation | The scope becomes mandatory work. Nothing is charged. |
| The next pass | Something is runnable and nothing is left: GRANT, 1 needed, `wake` zero. |
| While the host has control | Nothing runs. The holder is ready and cannot run: mandatory work is ahead of it. |
| The next run, with 16 | The first tranche ends the holder with `LoanExpired`. The following ones reclaim the block and release what the process held. Each is charged to the app's mandatory account. If 16 does not cover them, the run returns GRANT with the cost of the next. |

The same holds for R3 D3's grant of 16 whose last step faults: the step is paid, 16 is spent, the run returns GRANT with `wake` zero, and the next run begins with the teardown.

### One alarm, a host cutoff and a later scope expiry

`smlm_run` is called at clock 900 with a deadline of 1,000. In the turn, a process opens a loan with a deadline of 1,400.

| Clock | What happens |
|---|---|
| 900 | The entry observation. The alarm is armed for 1,000. |
| 950 | The loan opens. The earliest deadline is still 1,000, so the port is not called. |
| 1,000 | The alarm fires and sets the stop flag. The next poll returns STOP. The alarm is disarmed. |
| 1,300 | The host calls again with a deadline of 1,500. The entry observation finds nothing expired. The alarm is armed for 1,400. |
| 1,400 | If the process has closed the scope, the alarm was moved to 1,500 when it closed, and nothing happens. If not, the alarm fires, the run returns STOP, and the next entry's observation makes the scope mandatory work. |

With the loan's deadline at 950 instead, opening it moves the alarm to 950. When that fires the run returns STOP, and the next entry arms 1,000 again. The fault that R3 D6 describes, arming for the loan and losing the earlier cutoff, would need a second place that arms.

## Charging granularity

FS finds that the design's structure is the one Chez Scheme and BEAM use: one counter that merges the fuel left with the distance to the next poll, and a flag read only when it runs out. It proposes, for later, charging a basic block at once where the whole block fits. This note is written so that such a change is invisible to it.

- **Every fuel count here is a count of per-step costs**: the sum of the table costs of the units committed. Coordinates, the fragment bound, the turn-end rule and the replay of a STOP all use it.
- **The rules read two numbers from a worker**, what a call spent and what it reports as needed. They do not depend on how the worker arrives at them.

A different way of charging changes a decision of this note only if it breaks one of four things, and each is already part of G1's contract:

| What must hold | What depends on it here |
|---|---|
| A call returns in the state, with the fuel left and the fuel needed, that per-step charging gives | Property 2; the replay of a STOP as a grant; single-step mode |
| A call never spends more than its quantum | Conservation; the fragment bound; `POLL` as a bound on fuel between polls |
| The largest amount a call can report as needed is `MAXSTEP` | `POLL` ≥ `MAXSTEP`; the smallest dispatch; the carry of at most `MAXSTEP` − 1; the smallest cap; the grant that always makes progress |
| The cost floor holds for whatever is charged at once | The time between polls |

A scheme that charges after the work, or only at calls and loop heads, breaks the second and is rejected by FS for the same reason. Block charging with a per-step fallback keeps all four, with one consequence: a block is at most `MAXSTEP` × R cycles of work that runs without a step boundary inside it.

The cost of leaving the interpreter at each poll is FS's `poll_boundary_overhead`. This note adds nothing to it: the engine may inline `interpret`, and it leaves it only on the results that G1 defines.

## Concurrency and failure

One thread changes an engine. Two words are written from elsewhere: the stop flag, by any context, and each ring's producer index and records, by that ring's producer. The engine reads the first at a poll and the second at an observation.

| Failure | Result | What is left behind |
|---|---|---|
| The grant cannot pay the next unit | GRANT with its cost | The agenda as it was. Nothing is spent on the unit. |
| A stop request during a run | STOP at the next poll, within `POLL` fuel | The turn in flight is saved |
| A stop request between runs | The next run returns STOP after its observation | Nothing spent |
| A stale alarm | One run that returns STOP with nothing spent | Nothing |
| The port's clock goes back | The engine keeps its previous time | Nothing |
| A ring is full | `smlm_post_isr` returns false and the loss is counted | The ring as it was |
| A queue number outside the configuration | `smlm_post_isr` returns false | Nothing |
| The trace sink is full | One `overflow` record, then no more records | The engine runs on |
| `smlm_init` refuses | An error code | The arenas untouched |
| `smlm_run` before `smlm_start` | IDLE, `SMLM_NEVER` | Nothing |
| The host never calls again | Nothing runs, mandatory work included | The state as saved. This is outside any guarantee. |

## Ideas and their verdicts

The tracker item carries three ideas, and FS added one to it and one to `stop_interval_fits_target`.

| Idea | Verdict | Evidence, or what settles it |
|---|---|---|
| `emergency_allowance` | Refuted | The argument under [Mandatory work](#mandatory-work): sized for the worst case it removes the host's bound on a run, and smaller it needs the adopted rule for its own exhaustion. The broken configuration `overdraw` of the model shows the unaccounted form failing `NoOverdraw`. |
| `detach_then_meter` | Adopted in the design; untested until the model runs | The adopted rule is its reduced form: recognition at no charge, then tranches ahead of everything. The model settles it on the configuration `deadline`, where `Conservation`, `MandatoryFirst` and `MandatoryCompletes` must hold together for a grant of `MAXSTEP` whose last unit ends its process. |
| `keep_poll_remainder` | Refuted | A cutoff is an observation point, so no poll position survives it, and the property the idea was meant to give is the partition property. The broken configuration `hidden_cutoff` shows what an entry that does not observe allows: a borrower that runs after its deadline. |
| `one_attention_word` | Adopted in the design; untested until the model runs | Two sources set the stop flag, and a poll reads nothing else. `StopWithinPoll` and `StopHonored` settle that no stop is lost. `bench/fuel_overhead` measures the poll. |
| `cost_floor_from_cycles` | Adopted as a rule of the cost profile; untested | B1.3's table of worst cycles per instruction and its measurement of B, compared with the profile. |

## Model and spec changes

Two items follow this note. Neither is part of it.

### The scheduler model

`spec/tla/Sched.tla`, hand-written TLA+, checked by `spec/tla/run.sh`. Its constants are scaled: `MAXSTEP` = 2, `POLL` between 2 and 4, Q = 4, clocks and counts bounded. The design's own numbers are in `spec/sched` and in the M2 tests.

**Variables.**

| Group | Variables |
|---|---|
| Environment | `clock`; `flag`; `alarmAt`; `published[q]`; the host's fuel left in its window |
| The call | Whether the host is inside `smlm_run`; `left`; `deadline`; the last result |
| Engine | `now`; the period; the mandatory queue, as a sequence of tranches with their accounts; the turn in flight (owner, worker, credit, period) or none; the kind of the last turn; per app its status, deficit, carry and allowance; the service allowance; the cursor and the round's first app; each owner's rotation; `ready[w]`; `need[w]`, the cost of the worker's pending unit, fixed from the moment it is drawn until the unit commits; `admitted[q]`; the open scopes with holder and deadline; the armed value |
| Ghosts | The sum of grants; the sum returned unspent; the accounts; the sum of the costs of committed units; fuel since the last poll; fuel since a stop request that no STOP has answered; the last action |

**Action vocabulary.** Every transition is one named action with its parameters, and the last action is a variable, so a trace is a list of actions.

| Side | Actions |
|---|---|
| Environment | `Tick`; `Post(q)`; `RequestStop`; `AlarmFire`; `Enter(fuel, deadline)`; `StopApp(a)`; `Draw(w, cost, outcome)`, the cost and the outcome (more, yield, wait, end, open a scope, close a scope) of a worker's next unit |
| Engine | `Observe`; `Period`; `Expire(s)`; `Admit(q, n)`; `Arm(at)`; `Disarm`; `Poll`; `Return(reason, needed)`; `Tranche(class, account, cost)`; `Round(first)`; `Verdict(a, what)`; `Dispatch(owner, w, credit)`; `Unit(w, cost, outcome)`; `Pass(w)`; `TurnEnd(cause, returned)`; `End(w, why)`; `Reclaim(s)` |

`Expire`, `End` and `Reclaim` are the vocabulary shared with the ownership model of gate G7b, which must accept the scheduler model's expiry traces.

**Environment assumptions**, each a named formula apart from the properties.

| Name | Assumption | Needed by |
|---|---|---|
| `EnvTime` | The clock keeps advancing | `ExpiryReclaimed`; progress of a capped app or of capped service |
| `EnvHost` | When the last result has a wake time of zero or one that has passed, the host enters again, with at least the fuel needed | Every liveness property |
| `EnvAlarm` | An armed alarm whose time has passed fires | `StopHonored` for a deadline |
| `EnvStops` | Stop requests are finitely many | `AppProgress`, `ServiceProgress`, `MandatoryCompletes` |
| `EnvBusy` | A worker named busy never waits and never ends | `AppProgress` |

Not assumed: that the scheduler selects apps fairly, that a worker yields, that a source ever runs out of records, or that grants are larger than the fuel needed. The engine's own steps are weakly fair.

**Properties.**

| Property | Kind | States |
|---|---|---|
| `Conservation` | Invariant | Grants = returned unspent + the accounts + what the run in progress has left |
| `EveryUnitPaid` | Invariant | The accounts sum to the costs of the units committed |
| `NoOverdraw` | Invariant | `left`, every credit, every deficit and every allowance are never negative, and no allowance exceeds its cap |
| `FragmentBound` | Invariant | At a GRANT return, `left` is below the fuel needed, which is at most `MAXSTEP` |
| `PollDistance` | Invariant | Fuel since the last poll is at most `POLL` |
| `StopWithinPoll` | Invariant | Fuel spent since a stop request that no STOP return has answered is at most `POLL` |
| `MandatoryFirst` | Invariant | No step and no ordinary tranche commits while the mandatory queue is not empty |
| `ExpiredHolderNeverRuns` | Invariant | The holder of a scope commits no unit after an entry, or the end of a turn, at which the clock was at or past the scope's deadline |
| `AlarmEarliest` | Invariant | Inside a run, after arming, the armed value is the earliest of the deadline and the open scopes' deadlines |
| `TurnEndCause` | Invariant | A turn ends only by a yield, by a need above its credit, with no ready worker, or because its worker is gone |
| `PeriodCap` | Invariant | Turns dispatched in a period spend at most the cap, and at most the cap plus Q is spent in a period |
| `MandatoryCompletes` | Liveness, under `EnvHost`, `EnvStops` | Pending mandatory work is eventually done |
| `AppProgress` | Liveness, under `EnvHost`, `EnvStops`, `EnvBusy`, `EnvTime` | A busy app commits units again and again, whatever the other apps and the sources do |
| `ServiceProgress` | Liveness, under `EnvHost`, `EnvStops`, `EnvTime` | A source with an admitted record eventually consumes it, whatever the apps do |
| `ExpiryReclaimed` | Liveness, under `EnvTime`, `EnvHost`, `EnvStops` | A scope open at its deadline is eventually reclaimed |
| `StopHonored` | Liveness, under `EnvAlarm` | A stop request during a run leads to a STOP return |

**Configurations that pass.**

| Configuration | Contains | Shows |
|---|---|---|
| `Sched.cfg` | Three apps (one busy, one that yields, one that waits and ends), one source, the host's window, cutoffs anywhere | Every invariant |
| `Sched_progress.cfg` | The same, smaller | The liveness properties |
| `Sched_grants.cfg` | The first review case, scaled: a window of two grants of `MAXSTEP`, a step of `MAXSTEP`, one fuel of service per entry | `AppProgress`, `ServiceProgress`, `FragmentBound` |
| `Sched_deadline.cfg` | The second review case and R3 D3: a deadline seen as the grant is used up; a grant of `MAXSTEP` whose last unit ends its process | `Conservation`, `MandatoryFirst`, `ExpiredHolderNeverRuns`, `MandatoryCompletes`, `ExpiryReclaimed` |
| `Sched_alarm.cfg` | The third review case and its mirror: a cutoff before and after a scope's deadline | `AlarmEarliest`, `StopWithinPoll`, `StopHonored` |
| `Sched_yield.cfg` | The yield loop of G1R H2 with a stop requested inside it; a turn that ends at a yield with `MAXSTEP` or more of credit | `PollDistance`, `StopWithinPoll`, `TurnEndCause` |

**Broken configurations.** Each selects one fault and fails with the one property named. The runner's rule that a liveness row lists one property applies.

| Configuration | Fault | Fails |
|---|---|---|
| `Sched_broken_free_mandatory.cfg` | A mandatory tranche runs without a charge when nothing is left | `EveryUnitPaid` |
| `Sched_broken_overdraw.cfg` | A mandatory tranche is charged to a grant that cannot pay it | `NoOverdraw` |
| `Sched_broken_turn_first.cfg` | The turn in flight resumes ahead of mandatory work | `MandatoryFirst` |
| `Sched_broken_hidden_cutoff.cfg` | An entry with a turn in flight does not observe | `ExpiredHolderNeverRuns` |
| `Sched_broken_alarm_latest.cfg` | Opening a scope arms the alarm for that scope | `AlarmEarliest` |
| `Sched_broken_ack_at_entry.cfg` | The entry clears the stop flag and goes on | `StopWithinPoll` |
| `Sched_broken_yield_no_poll.cfg` | No poll between a yield and the next turn | `PollDistance` |
| `Sched_broken_credit_only.cfg` | A call that leaves nothing of its quantum ends the turn, whatever its result | `TurnEndCause` |
| `Sched_broken_service_first.cfg` | Ordinary service runs at every entry, ahead of the turn in flight | `AppProgress` |
| `Sched_broken_no_alternation.cfg` | An app turn is always preferred to a service turn | `ServiceProgress` |
| `Sched_broken_ordinary_first.cfg` | An ordinary tranche may run ahead of mandatory work, with a source that always has work | `ExpiryReclaimed` |
| `Sched_broken_host_absent.cfg` | `EnvHost` is dropped | `MandatoryCompletes` |

**Exported traces.** A witness configuration states the negation of a scenario as an invariant, so that the checker's counterexample is the shortest trace that reaches it. The item adds `Sched_witness_<name>.cfg` rows, a line about them in the directory's README, and a Ruby tool that turns a counterexample into a file of actions, one a line, in the vocabulary above. The traces are build outputs. An M2 test replays the environment actions of a trace against the engine and compares the engine's actions. Whether the installed checker can write a counterexample in a machine-readable form, or the tool parses its log, is checked by the item; this note has not verified it.

| Trace | Scenario |
|---|---|
| `grants` | The first review case |
| `fault_at_grant_end` | R3 D3 |
| `deadline_at_grant_end` | The second review case |
| `cutoff_then_expiry`, `expiry_then_cutoff` | The third review case and its mirror |
| `yield_stop` | A stop requested inside the yield loop |
| `yield_credit_left` | A turn that ends at a yield with credit left, and the app's next offer |
| `stale_alarm` | An alarm that fires after the last poll of a run |
| `saved_turn_crosses_period` | A turn saved across a period boundary; its credit returns to the deficit alone |
| `expiry_paused`, `expiry_running`, `expiry_exhausted` | A scope that expires while its holder is paused, while it runs, and at a grant that is used up. These three are shared with the ownership model. |

The counterexample of each broken configuration is exported too. The engine must not reproduce it.

### spec/sched

One item aligns `spec/sched` with this note. Relation names are proposals.

1. **A turn that ends at a yield.** A step may yield: the turn ends, the credit returns, the process goes to the back of its rotation, the app stays in the round. `turn_ends_early` excludes it. A worked case with the design's constants, and a variant in which a yield does not return the credit, firing `round_conservation`.
2. **A period overshoot of exactly Q.** `period_overspend` becomes strict in the other direction: it forbids more than Q. A case in which a boundary passes after a turn is dispatched and before its first step, which a grant too small for that step produces (README open finding 2; tracker item `sched_forbids_overshoot_of_exactly_q`).
3. **The column `given` of `resume_credit` and of `expect_resume` is deleted.** No transition reads it (R2 F07; `sched.dl`, section `resume`), and what a run hands out of a saved turn depends on the host's fuel, which is the model's. `host_grant` stays: it is the range over which `resume_depends_on_grant` shows that a grant does not change a saved credit.
4. **Single-step quanta.** A mode fact under which each quantum is the cost of the next step. The twin of the cut-invariance constraints must hold under it.
5. **The constraints that never fire** each get a case or a variant, or are deleted (tracker item `sched_constraints_never_fire`).
6. **The README.** Its first paragraph names the design section as it stands, and the design sentences it quotes follow the text of section 11. "Not modeled" names the model for service work, mandatory work, the host's fuel, the clock and the alarm. Open findings 1 to 3 move to the closed list with the design sentences that close them: the credit of an earlier period's turn returns to the deficit alone; the bound is the cap plus Q; one period serves caps and service, and only mandatory work comes before a saved turn. Costs redrawn at every step, and a poll distance read from the quantum, stay as stated abstractions, because the model fixes the pending cost and counts fuel since the last poll.
7. **The table of design section 18** is rewritten for both rows in the same commits.

## Tests M2 derives

Each test has a passing case and a seeded failure that shows the check ran. A seed is an edited input or a deliberately wrong worker or port that the test puts around the engine. None needs an option in the runtime's sources.

| Test | Passes when | Seeded failure |
|---|---|---|
| Conservation | Over random scripts of workers, mandatory work, grants from 0 to 64 and stop requests: after every run `spent` is at most the grant, and the sum of `spent` equals the sum of the accounts and the sum of the script's unit costs. This is the counting test for the funding rules. | A worker that reports one more fuel left than it had: the accounts differ from the script's costs |
| Exact need | Every GRANT return has `left` below `needed`, or nothing left and `needed` 1. A next run with exactly `needed` commits one unit, or reports the exact need when the first was 1. | A next run with `needed` − 1 commits nothing and reports the same need |
| Turn results | The three cases of G1R H1 give the turn states of the table under [One run](#one-run): ended with 112 returned; in flight with 112; in flight with 113 and 2 needed | The first program with its `YIELD` replaced by `NOP`: the turn stays in flight |
| Poll on every path | `YIELD`, `JMP −3` with a stop requested from the port's clock function at each observation in turn: no unit commits after the request. Over random scripts with the request made inside a step: at most `POLL` fuel is spent after it. | A script built to spend exactly `POLL` after the request, checked against `POLL` − 1 |
| Mandatory first | A grant of 16 whose last step costs 16 and ends a process owing tranches of 6, 6 and 4: GRANT with 16 spent and `wake` zero; the next run of 16 runs the three tranches before any step, and they are charged to the app's mandatory account | The same process owing nothing: the next run begins with a step |
| The first review case | The table of [the review cases](#a-period-allowance-of-32-in-two-grants-of-16), run for 64 periods: one step and at least one tranche in every period | Grants of 15: no step ever, and every return needs 16 |
| Mandatory work at a used-up grant | Mandatory work that appears at the observation after a turn, with nothing left: GRANT, `wake` zero, and no unit before its tranches in the next run | The same with one fuel left and a tranche of 1: it runs in the same run |
| A stop is a grant that ends | For random scripts and a stop requested inside step k: the engine after the STOP, and the engine after the same schedule with that run's grant set to what it spent, write the same trace from there on | The second run with one more fuel, on a script whose next unit costs 1: the traces differ |
| Partition | One script, a constant clock, no posts: one grant, every grant size from 16 to 64, and single-step mode commit the same units in the same order to the same accounts | A clock that crosses a period boundary at one cut: the traces differ, and each replays identically |
| Replay | One schedule run twice writes two identical traces, on the simulator and, in M2.7, on QEMU | One clock answer changed: the traces differ from that record on |
| Alarm | The port's alarm is armed once before the first hand-out of a run and disarmed once before its return, and is not called in a run that hands out nothing, counted. A request made by the port after a run has returned makes the next run return STOP with nothing spent, and the run after it proceeds. | A port that never fires: the run goes on to the end of its grant |
| Clock | A port whose clock steps back: the clock values in the engine's decisions never decrease. A reading several periods later replenishes once. | The port's raw readings, checked the same way, do decrease |
| Service turns | A source that always has work and a busy app alternate turns; two such sources alternate service turns; service fuel in a period stays within the cap plus one turn | With no cap configured, the same run spends more service fuel than that |
| Queue | A producer stepped against observations at every interleaving point: an observation admits exactly the records published before it; a full ring refuses and counts; indices started near 2³² wrap. The same under ThreadSanitizer with a producer thread. | One post more than the capacity returns false |
| Refusals of `smlm_init` | For each of the six rules, a valid setup with one edit is refused with that code and the arenas are untouched. Two edits report the earlier rule. | The valid setup is accepted |
| Opaque engine | Code that reads a member of `smlm_engine_t` does not compile ([negative compile test](../style.md#negative-compile-tests)) | The same code using the interface compiles |
| Model traces | Each exported witness trace, replayed, gives the engine's actions of the trace | The counterexample of each broken configuration is not reproduced |
| Counting | Per run: one `now` call per observation, at most two `alarm` calls without scopes, no atomic exchange unless STOP is returned, and outside trace builds no copy of a record before its tranche | A test port whose `now` the harness calls once more itself: the count is one too many |

The suites run in single-step mode as well as in their own, and under ASan and UBSan.

**Not testable in M2.** The engine of M2 has no scopes, so the third review case and the expiry traces are checked by the model and replayed against the engine when the ownership milestone adds scopes. M2 arms the alarm for the run's deadline through the one function that will also take the scopes.

**Costs.** A hand-out costs one load of the stop flag and the arithmetic on three counters. A turn costs one clock reading, one read of each queue's index and one pick. A run costs one observation and at most two alarm calls beyond its turns. Nothing is allocated. A record is copied once, by the handler that posts it, and the tranche that consumes it reads it in the ring; a trace build copies it once more, into the trace.

## Where the design records this

| Section | What it gains |
|---|---|
| 3 | The runtime keeps the last clock reading, not a clock. Arenas by memory class at startup. All engine state is in the arenas. |
| 11 | Four kinds of point. The engine loop with workers, results, polls and single-step mode. `POLL` from R and the cost floor. Observation, intakes and the three properties. Service turns, mandatory work and the funding rules. Yield. The guarantees table. |
| 13 | The running borrower of an expired loan is stopped at the next poll and ended at the next entry |
| 14 | The types, the refusals of `smlm_init`, the result of a run, the port's calls, the clock, the alarm, the stop flag, arenas, quiescence, the runtime as C, the wake time |
| 16 | The stop interval follows from the cost floor |
| 17 | Single-step mode in every profile. The trace format, replay and the projection for the evaluator. |
| 20 | The G2 row names what the gate settled in addition |
| Appendix B | The stop flag follows Chez Scheme's one pending flag |

Sections 13 and 16 and Appendix B are other gates' subjects. Each edit there is the smallest that keeps the document from contradicting section 11: the two sentences on a running borrower, the paragraph that derived the stop interval from hypothetical figures, and the prior-art entry that the working agreement requires with an adopted technique.

## What other gates own

| Subject | Fixed here | Owner of the rest |
|---|---|---|
| A process that waits | The scheduler's answer "waiting" and what it does with it | G6: what makes a process wait and wake |
| The tranches of a teardown and their costs | They are mandatory work, bounded by quotas | G6 for registrations and mailboxes, G7b for requests and scopes |
| Scope identities, deadlines and the ordered set of them | The alarm arms their earliest; an observation expires them | G7b |
| The transfer record and the overflow scan | The ring and its snapshot | G7b |
| The members of `smlm_event_t` | The ring carries fixed-size records | G8b |
| An import's result as an intake | Phase `unit`, taken at the crossing, replayed from the trace | G7a |
| The catalog, the policy, weights and caps of apps, where the window check runs | The check's inequality | G8a |
| Wake sources beyond the period | `wake` is their earliest | G8b |
| Classes of engine fault | None | G8b |
| Cache-line alignment of the `dma` arena | Alignment of 8 | G7b |
| A process's events beyond start and end | The rule | The gate that defines each operation |

## Questions for the owner

Two decisions here touch what the working agreement keeps for the owner. Each has a recommendation. Neither is the gate's to decide.

1. **What "never deferred" promises for mandatory work.** The design promised that loan expiry, stop handling and teardown are never deferred, and also that they are paid from the host's grant. R3 D3 shows that both cannot hold when a grant is used up. This is a commitment about how soon a loaned buffer is taken back, so restating it is the owner's. M2 cannot be built without a rule, so design section 11 carries option A until the owner answers. Option B would change the paragraph on mandatory work there, the funding rules, and add a member to the configuration.
   - *Option A, recommended.* The rule of this note: recognized at once; nothing overtakes it; paid from grants; pending across a return when the grant is used up, with the host told. A buffer is reclaimed as soon as the host supplies the fuel. The host's bound on a call is kept exactly.
   - *Option B.* A declared overdraw: a run may spend up to a configured amount beyond its grant on mandatory work. The buffer is reclaimed in the same call up to that amount. The host's bound on a call becomes the grant plus the amount, a second account and its exhaustion rule are added, and beyond the amount option A applies anyway.

2. **Replay traces start at initialization only, in 0.1.** The design says a replay trace starts at boot or at a complete checkpoint. A checkpoint needs a snapshot of the whole engine that can be loaded on another host, and no gate defines one: the arenas hold native addresses.
   - *Option A, recommended.* 0.1 records from `smlm_init`. The release's replay gate uses such a trace. A checkpoint start is later work.
   - *Option B.* Define an address-free snapshot at the firmware integration gate and let a trace start from it. It is needed only if a board run that must be replayed is too long to record from its start.

   The design keeps its sentence that a trace starts at boot or at a complete checkpoint, and section 17 says that no checkpoint is defined.

Three decisions change text or interfaces without touching scope, and are listed so that the owner sees them: the stop flag is cleared by the engine when it returns STOP, not by the host; `smlm_post_isr` takes an engine and a queue number, and `smlm_port_queue_t` is deleted; ordinary service work runs in service turns that alternate with app turns, not at every entry.

## Plan wording

Edits to the implementation plan that follow from this note. The plan is not changed here.

- **G2** is size L and is three items: this note, the model, the alignment of `spec/sched`.
- **M2.1** returns the result of this note and validates arenas by the six refusals. `smlm_post_isr` takes the engine and a queue number.
- **M2.2** is size L and is split before work starts. Its synthetic processes are workers: scripts of unit costs, yields, waits and ends.
- **M2.3**: "the ordinary budget, rotation between sources" becomes service turns that alternate with app turns, a service cap per period, and sources that rotate. The mandatory queue is fed by synthetic work.
- **M2.6**: the stop flag is set by the alarm's handler and cleared by the engine. The alarm is armed by the engine after its entry observation, not by the port before the slice.
- **M2.9**: "fuel and debt arithmetic" becomes fuel arithmetic. No debt exists.
- **B1.3** adds the worst cycles of each instruction of the slice and the uncharged work between two polls, from which R and `POLL` are fixed.

## Tracker items

Found while writing this note and not settled by it. None is filed.

1. **The scheduler model.** `spec/tla/Sched.tla` with the configurations, broken configurations and exported traces of [Model and spec changes](#the-scheduler-model). Area `spec`, high: M2.2 replays its traces. It settles `detach_then_meter` and `one_attention_word`.
2. **`spec/sched` lags this note.** The alignment item of [spec/sched](#specsched). Area `spec`, high. It closes `sched_forbids_overshoot_of_exactly_q` and `sched_constraints_never_fire`.
3. **Verdicts to record on `g2_engine_ports_scheduling`:** `emergency_allowance` refuted, `keep_poll_remainder` refuted, each with this note as evidence; `detach_then_meter` and `one_attention_word` stay untested, with the model property that settles each. On `stop_interval_fits_target`: `cost_floor_from_cycles` adopted as a rule, untested until B1.3.
4. **`runtime/include/smlmicro.h` lags this note.** The four types, the two typedefs that replace enumeration types, the signature of `smlm_post_isr`, the constants. Belongs to M2.1. Closes `arena_descriptor_members` and `enum_width_at_c_boundary`. `runtime_freestanding_rules_not_in_design` closes with the design edit.
5. **`smlm_event_t` has no members before the firmware integration gate, and M2.6 posts records.** A stopgap of two words, a kind and a value, behind the type, until G8b defines it. Area `runtime`, low, status stopgap.
6. **The third review case and the three expiry traces cannot be replayed against the engine before scopes exist.** Owed by the ownership milestone. Add to `g7b_asynchronous_ownership`.
7. **The expiry vocabulary shared with the ownership model.** `Expire`, `End`, `Reclaim`, and the three traces. Add to `g7b_asynchronous_ownership`.
8. **The cost floor applies to imports.** An import's declared longest duration, divided by R, must not exceed its declared step of at most 12 fuel, or the import is split. Add to `g7a_devices_handles`.
9. **The window check needs two facts of the board description**, the window and the number of grants it is divided into, and a home, the build or the engine. Add to `g8a_admission_activation`. `spec/budget` gains the inequality.
10. **Design sections 15 and 16 disagree on where scheduler state lives.** Idea: backing the engine's tables with tightly coupled memory lowers cycles per dispatch enough to justify a placement of its own; B1.3, with `normal` backed by each kind of memory, settles it. Untested. Area `performance`, low.
11. **Idea: the deferrable class has no consumer.** Claim: no source of that class exists when the firmware integration gate closes, and deleting the class loses nothing. Settled by listing the sources at that gate. Untested. Tag `simplify`.
12. **A specification for trace records.** When the evaluator reads traces, at M8.4, the kinds and payloads become facts that C and OCaml must agree on, and are generated. Until then they are one C enumeration. Area `spec`, low.
13. **Design section 9, "A slot machine", and section 16, "Optimization order", item 4** are named by FS section 9 and are not edited here: the first belongs to the G1 revision, the second to `block_fuel_charging`.
14. **Design section 8 or 18 should point at the projection** that section 17 defines for the evaluator. One sentence, with the next edit of either.
15. **Whether the installed TLC writes counterexamples in a machine-readable form** is unverified. The model item checks it and records the version in the plan's toolchain table.
