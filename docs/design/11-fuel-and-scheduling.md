# 11 Fuel and scheduling

## Decisions every reader needs

- **Fuel limits logical work. A board timer limits elapsed time.** The engine model follows Chez Scheme's engines, the fairness goal follows Erlang reductions, and the separation of deterministic fuel from wall-time interruption follows Wasmtime. [S1] [S2] [S3] [S4]
- **One agenda, one rule.** The engine's work is a sequence of **units**, a step of a process or a tranche of service work, each costing 1 to `MAXSTEP` fuel, priced before it runs and run only when its whole cost fits. One rule selects the next unit after every unit from the saved state alone. A grant decides how many units a run commits and nothing else, so neither the division of fuel into grants, nor where a hand-out of fuel ends, nor single-step mode changes a decision.
- **One intake.** The engine takes in the outside world only at intakes: the arguments of a host call, the clock and the queue marks at an observation, the stop flag at a poll, the result of an import at its crossing. The same intakes give the same results, fuel counts and decisions on every host.
- **One stop word.** The stop flag means "return to the host". A poll precedes every hand-out of at most `POLL` fuel, and every return of `smlm_run` consumes the request.
- **Fuel is shared between apps**, by weighted deficit round robin with an optional cap per period, whatever the number of processes. Every rotation is a cursor over a fixed order that only a unit moves.
- **What another party waits for never waits for an app's fuel.** Mandatory work (ending the holder of a due scope, ending the processes of a halted app, removing the marks of an ended process) goes ahead of everything and is paid from the host's grant. What grows with what a process owned is its own app's work, in that app's turns.

## Context and requirements

One thread changes an engine. It is freestanding and reads no clock and touches no device except through the port (section 14). Many apps share one core, so a process must be preemptible at any step boundary, a stop must be honored within the time target of section 16, and what one app can make the engine spend outside its own share must be bounded and stated. Replay of a run from a board or a POSIX host, in logical time on a host (section 17), requires that every decision follow from inputs the engine records.

The section serves the virtual machine (section 9, whose interpreter is a worker of the engine), apps and processes (section 12), host I/O (section 13: scopes, loans, imports), firmware integration (section 14: `smlm_run`, the port, clock, alarm and queues), budgets (section 16: the stop bound and the planning report) and diagnostics (section 17: single-step mode and the replay trace). Fuel is a share of logical work, not of CPU time, and response time is not promised.

## Overview

### Four kinds of point

Resumability and collection are instruction metadata in the opcode table. The stop poll and the observation follow from the engine loop.

| Name | Where | What can happen there |
|---|---|---|
| Step boundary | Between any two instructions, and between the steps of a resumable instruction | The process can be paused because fuel ran out. A paused process is in a consistent state and the engine can end it without running it again. |
| Collection point | A `RESERVE` instruction, or a heap allocation whose size is computed at run time (section 6) | The collector can run. A root map exists (section 6). |
| Stop poll | Before every hand-out of fuel, so at most `POLL` fuel apart | The engine reads the stop flag and nothing else. If it is set, `smlm_run` returns. |
| Observation | When `smlm_run` or a host endpoint's `post` is entered, and when a turn ends after a unit has committed since the last observation | The engine reads the clock once and how far each queue has been published. It acts on nothing: what the reading makes due or ready is the work of a unit. |

### Engine loop

**Units and workers.** A unit's cost is known before it runs, from its operands or a bounded scan, and the complete charge is taken before any observable effect. The engine hands fuel to three kinds of **worker**, a process slot, a service source and the mandatory queue, and does not look inside them. A worker is called with a quantum under the contract of section 9: it commits its pending unit and further units while each fits, adds each cost to the account the unit names and to the engine's fuel count, and answers *out of fuel* with the cost of the unit that did not fit, *yielded*, *waiting* or *ended*. A quantum of zero commits nothing and returns the cost. A worker is **ready** when it has a pending unit. A process becomes ready only by a unit or a host call; a source, when the engine is started and an observation has made work available.

**The rule.** After every unit the next unit is the next tranche of the mandatory queue if it has work; else the pending unit of the worker of the turn in flight; else the first unit of the worker a dispatch selects; else none. The rule reads no grant, quantum or mode. Three rules make a hand-out of several units the same sequence as one unit at a time:

- **A process slot stops being ready only by a unit of its own**: a step that waits, or the last step of its cleanup. A slot whose process is ended from outside stays ready with its cleanup pending (section 12), which cannot run before the process's marks are removed, because mandatory work comes first. An end takes no turn from its worker and no ready process from its app.
- **A cost holds for the state it was asked in.** Another worker's unit or a host call can change it: a `receive` that would wait costs 1, and once a message has arrived it costs what taking it costs. The engine uses a cost only from the worker's answer in the call just before, in the same run with no unit in between, and otherwise asks.
- **A call ends where the sequence turns.** A unit after which the rule would not select the same worker's next unit is the last of its call. Mandatory work arises only at an observation, when a process ends with marks and when an app halts; no observation is made inside a call, no scope is due in the step that opens it (section 13), and a process is ended and an app halted only by the last unit of a call, by the mandatory queue or by a host call.

**Three amounts of fuel.** A *grant* is what the host passes to `smlm_run`, a *credit* what a turn holds, a *quantum* what one call of a worker is handed, never more than the credit, `POLL` or what remains of the grant. Fuel exists only in a grant; a credit, a deficit and an allowance are limits on spending, lent and returned.

**The next unit is priced before it is paid.** When its cost is more than the run has left, the run returns `GRANT` with that exact cost, so the fuel needed is always the cost of the unit that would run next in the returned state, and **a run that returns for want of fuel leaves less than `MAXSTEP` unspent**. In the ordinary mode a cost need not be asked when what is left and the credit are both at least `MAXSTEP`.

**The turn is judged when it is next.** At the top of every pass in which the mandatory queue has no work, the engine settles the turn in flight on the state it finds; while mandatory work is pending the turn is left as it is, and is judged once on the state the tranches leave. After settling, a turn in flight holds a ready worker whose unit fits its credit.

| A worker's answer, or its state at settling | What happens to the turn |
|---|---|
| Out of fuel, the unit costs more than the credit left | The turn ends, with less than `MAXSTEP` of credit left |
| Out of fuel, the unit fits the credit but not what is left of the grant | Suspended: the run returns `GRANT`, and a later run resumes the turn with the same credit and worker |
| Yielded | The turn ends, with whatever credit is left |
| Waiting, or its cleanup is done | The owner's first ready worker at or after the cursor takes the remainder if its unit fits; otherwise the turn ends and the cursor stays where it is |
| Ended | The slot keeps the turn for its cleanup |

When a turn ends, an observation is made first if a unit has committed since the last one; the unspent credit returns to what it was lent from, to an allowance only if the turn was dispatched in the current period; and after an app's turn its books are settled.

**Results.** `smlm_run` returns for one of five reasons. `ENDED` comes ahead of the others, at the observation that leaves the engine's clock value at the end of its range, and at the entry of every later run, which does nothing else; the rest of this section describes an engine whose time has not ended (section 14, "The end of the engine's time"). The other four are tested in this order: `STOP` at a poll that finds the flag set, `DEADLINE` once the engine's clock value reaches the run's deadline, `IDLE` when nothing is runnable, `GRANT` when the priced unit costs more than is left. **Runnable** means that the mandatory queue has work, a turn is in flight, or a turn can be dispatched, and the result's wake time is zero exactly then (section 14). An engine that has not been started has no ready worker. Every return disarms the alarm if the run armed it, clears the stop flag in one atomic exchange, and reports the reason, the fuel spent, the fuel needed and the wake time.

**Polls.** A poll, one load of the stop flag, precedes every hand-out of fuel, and a hand-out is at most `POLL`, so the engine spends at most `POLL` fuel between two polls on every path, a program that yields early included. Between two polls it also does at most one stretch of uncharged work, each part of which section 16 bounds: one settling, one observation, one dispatch with at most one start of a round, at most two askings of a cost, the end of one call of a worker that runs out of fuel, one call of `arm`. Every pass returns or commits a unit, so two polls of one run never fall at one fuel count. Because `POLL` ≥ `MAXSTEP`, a unit that fits the credit and the grant fits the next quantum, so a turn that is cut off and resumed commits the units of an uncut one.

**Conservation.** `spent + left = grant` holds at every return, a fault included, which is the outcome of a step that was paid for. Nothing of a grant is kept from one run to the next, budgets cannot wrap into credit, and the fuel count is the sum of the costs of the committed units. During a call the loop's `left` and the turn's credit are those at the call less what the call has spent. The counters that report these totals saturate.

**Progress.** A call of `smlm_run` is an **opportunity** when its grant is at least `MAXSTEP`, its deadline is later than the clock value its entry observation reads, that value is below the end of the clock's range, and its first poll finds no stop request. An opportunity commits at least one unit when anything is runnable at its first poll: the next mandatory tranche costs at most `MAXSTEP`, a settled turn's unit fits its credit, a dispatched turn holds at least `MAXSTEP`, and no clock reading lies between the entry observation and that poll. A host call between runs can take a turn's work away by changing a cost, which is why the statement is about the first poll. A grant of exactly the fuel needed commits the unit it was reported for when no host call came between and the entry observation takes nothing new.

**The stop flag** means "return to the host" and nothing else. `smlm_request_stop` sets it from any context, and so does the port's alarm. Every return of `smlm_run` clears it in one atomic exchange, which is the end of the run for a stop request: a request is consumed by the first exchange after its store in the flag's order, so one stored after a run's exchange is consumed by the next run's, and the run that consumes it returns `STOP` only if one of its polls read the request first, while a run that returns for another reason consumes it all the same. A request has three moments: it is **issued** when the requester stores the flag, **visible** once every later poll reads it, and **consumed** by the exchange. A poll that the store happens before, in the sense of the C memory model, reads it unless an earlier return consumed it, because a load reads a store that happens before it or a later one in the flag's own order. A handler on the engine's own core makes its store visible when it returns, because a core reads its own stores in order, which covers the alarm of a port that runs its handler there. A requester on another thread or core makes it visible to every poll after a synchronization between the two; without one the C standard asks only that a store become visible "within a reasonable amount of time" and states no figure (C11 committee draft N1570 of 12 April 2011, §5.1.2.4 for coherence and §7.17.3 paragraph 16, SHA-256 `208969fec021e4f4ce87a1873765298c73e7bbb5209b1c5868967c7adfc8492e`). So the bounds start at visibility: a request visible during a run makes it return after at most `POLL` more fuel, and one visible before a run makes it return by its first poll with nothing spent. The time from issue to visibility is the port's: zero for a handler on the engine's core, and for another core or thread a figure that the port states and the board measures, which the stop bound adds (section 16). Posting a record does not set the flag.

**Clock and alarm.** The engine reads the clock at an observation and nowhere else. A deadline that falls inside a turn, a scope's or the run's own, is signaled by the port's alarm, which sets the stop flag; the next entry's observation reads the clock. From its first hand-out until it returns, a run keeps the alarm armed for the earliest deadline the engine holds (section 14).

**Resumable steps** store their progress after each commit, so a submitted write is never repeated because fuel ran out. A VM is never entered recursively.

**Single-step mode** is an option of the configuration in every build, the stress mode that pauses at every step boundary: each hand-out is the cost of the pending unit, so every call commits one unit and a poll precedes each. Given the same intakes and no stop inside a run, it commits the same units and makes the same decisions as the ordinary mode; only the polls differ, so a stop is replayed in the mode it was recorded in.

**`POLL` and the cost floor.** The bound on a stop is in time, and fuel bounds it only if a unit of fuel is worth a bounded number of cycles. Every cost profile names R, its cycles per fuel on the reference core, and obeys a floor: every path of every instruction, and every tranche, costs at least its worst measured cycles on the reference board divided by R, rounded up, measured at the worst alignment where cycles depend on alignment and the charge does not, as for a chunk of bulk work (section 7), and at the worst operands where cycles depend on operand values and the charge does not, as for a floating-point step on subnormal or NaN operands or in a helper routine (section 9), with block fuel charging on and off and under every dispatch strategy that the reference board offers (section 9), the work of a check point counted to the step after it, and the work at the end of a call that runs out of fuel, which no step follows, counted with the uncharged work (section 9). A path whose worst case exceeds `MAXSTEP` × R cycles is split into resumable steps, or, when it is one operation such as a floating-point step, R may rise instead. A scalar kernel row has neither remedy: a function whose worst path does not fit one price is split into rows by its Basis code or is not a row, and R never rises for one; the worst case it is measured at is the worst work that its design identifies by argument, not the longest path that a set of vectors happens to reach (section 22). `POLL` is the largest number, not below `MAXSTEP`, for which the publication delay, `POLL` × R and the worst uncharged work together fit the stop target of section 16. With T the target in cycles, P the longest time a request the target covers takes to become visible ("The stop flag" above; zero for a handler on the engine's core), B the worst uncharged work between two polls and E the worst return (section 16), R and `POLL` are feasible when every path, of worst cycles C and price p, has C ≤ p × R and p ≤ `MAXSTEP`, and `MAXSTEP` ≤ `POLL` ≤ ⌊(T − P − B − E) / R⌋. Raising R lets a slow path fit its price and lowers the largest `POLL` with it, so R rises only while a `POLL` of at least `MAXSTEP` remains. When none does, `POLL` is `MAXSTEP` and the stop bound is the larger figure that section 16 reports, or the path's implementation changes, before the target is claimed. The rules here use `POLL` ≥ `MAXSTEP` and nothing else about its value.

### Observation

An observation reads the port's clock once and keeps the larger of that reading and the engine's clock value; if the value lies in a later period it restores every allowance to its cap, once however many periods passed; and it reads, once and in queue order, how far each queue's producer has published. It costs no fuel, its work is bounded by the numbers of apps and queues, and it processes nothing. A period is the interval between two multiples of the configured period on the port's clock, and serves the app caps and the service cap alike. Reading a queue is a snapshot: a record published later waits for the next observation, and a published record does not change until its source has released it (section 14). Being due is a comparison with the engine's clock value, so a deadline needs no action at an observation. An observation that takes nothing new leaves the state as it was. The count of records a full ring refused is not read: no decision uses it, and the health report reads it when asked.

An observation follows units, not bookkeeping: a turn that ends before anything ran is settled against the reading the engine already has. A host endpoint's `post` observes before it sends because the message carries the engine's clock value as its arrival time (section 12).

### Determinism

**Logical time.** Whatever another context writes and a decision uses is read at an intake, once; a gate that adds such a value names its intake. An external occurrence is therefore the answer to a question the engine asks at an intake, not a point in fuel, and a **schedule** is the sequence of those answers. Given the same build, images, configuration and policies and the same schedule, results, fuel counts and scheduling decisions are identical on a POSIX host, on QEMU and on a board. Floating-point results are among them, because a float step's result depends on its operand patterns alone (section 9, "Floating point"). A host runs this way in its logical-time mode, which a replay and a test schedule use (section 21).

A fuel count does not identify a state, because a dispatch, the end of a turn and an entry spend none. An intake is identified by the record that holds its answer, in trace order (section 17); a poll that finds nothing has no record; a poll that finds the flag set is identified by its run and the fuel that run had spent. Run number and fuel count are recomputed on replay and compared. Occurrences at one fuel count have one order: the call, the entry observation (clock, period, queues by index), the poll.

Three properties are claimed about dividing fuel.

1. **Replay.** One schedule replays identically.
2. **Common prefix.** If every observation after the first takes nothing new, the host makes no other call between runs and no stop or deadline intervenes, the engine has one sequence of units and decisions, and every division of fuel into grants commits a prefix of it, in either mode. At a return for want of fuel the state is a function of the fuel spent, not of the fuel granted.
3. **Observation.** Schedules whose observations differ may differ in outcome. A cutoff is an observation point: an entry can find expired a loan that an uncut run would have seen returned.

**Physical time.** On a board, and on a host in real time, the same inputs can arrive at different fuel counts from run to run, and nothing is claimed about two physical runs being equal. To reproduce one, the engine writes a lossless **replay trace** and `smlm` replays it in logical time. In 0.1 it starts at `smlm_init`, and the release's replay evidence is such a trace; a start at a checkpoint is later work (section 17). It holds every intake with its data, and stops with a marked overflow when its storage is full. Scheduling decisions are its outputs, compared and never fed back in. Section 17 gives the format; its bounded diagnostic recorder cannot drive a replay.

### Cost profile 1

A cost profile gives the charge of every success, failure and resumption path of every instruction and of every kind of engine work, under the cost floor. Its number is stored in the image and identifies all of it. `spec/isa` holds the instruction costs, those of calls and returns stated with their contract in section 9; `spec/sched` holds the costs of engine work. The profile follows six decisions:

- A step that writes a message is priced by the largest message of its type, a step that takes one by the item's bytes, and a receive that waits, times out or removes a canceled marker is charged the least a unit can cost (section 12).
- A chunk of bulk movement or zero fill is one unit whatever the grant, alignment or helper (section 7). What waits for an operation of many chunks waits as for any work of an app; no bound is stated in chunks.
- A failed reservation and its retry after collection are charged separately, the retry being the collector's finishing step, which completes the collection point (section 6); collection, the clearing of a frame stack and the cleanup of an ended process are charged per bounded step of the slot.
- A native import is charged its crossing plus a declared step ("Native imports and time").
- A floating-point step is priced by its opcode alone, whatever its operands and whether the core computes it in hardware or in software, so an image's fuel counts are the same on every host (section 9, "Floating point").
- A chunk of a bulk kernel is one unit at its row's price, whatever the core and whether a port's override or the reference kernel runs it; under the cost floor, the price covers the worst chunk of every implementation enabled on the reference board, and an override whose worst path does not fit is not enabled (section 22).

### Scheduling across apps

The scheduler holds one ready entry per app however many processes it runs, and a turn goes to one process slot of the app. The policy is weighted deficit round robin applied to fuel. [S5]

**Every rotation is a cursor over a fixed order, and only a unit moves it.** Apps are in a ring in admission order, the processes of an app in slot order, the service sources in number order. The next holder is the first that qualifies at or after the cursor. A unit of a turn puts its owner's cursor just past its worker and, in an app's turn, the ring cursor just past the app; nothing else moves a cursor but the start of a round. A holder that was chosen and did not run keeps no place: the cursor stays where it is, so a worker that becomes ready between the cursor and that holder goes first. A worker that becomes ready takes no place either, and a turn in flight is never taken over. A worker that stays ready commits a unit within as many of its owner's turns as the owner has workers.

A process slot is one worker whatever it is doing. A process that is collecting spends its turns on the collector, one just started spends its first turns clearing its frame stack (section 9), and a slot whose process has ended spends its turns on the cleanup once the marks are removed (section 12), in a halted app too, which is dispatched for its cleanups and for nothing else. All three are units of the slot, lent from its app's deficit and allowance, and go at the app's pace. A slot can be spawned into when its cleanup is done, and the process spawned into it runs its first instruction when its stack is cleared.

1. An app has a weight w, and a turn's base quantum is Q. Its **books** are a **deficit**, which a round grants, and an **allowance**, which a period grants to an app with a cap. Its **offer** is the smallest of Q, its deficit and its allowance, and it is **eligible** when it has a ready process and an offer of at least `MAXSTEP`. A smaller offer is never dispatched.
2. A turn goes to the first eligible app at or after the ring cursor. The offer is lent from the deficit and the allowance, and the unspent part returns when the turn ends.
3. **The books are settled** when an app's turn has ended, after the observation that follows its units: an app with no ready process, or an allowance below `MAXSTEP`, gives up its deficit. While a turn is in flight its owner's books say nothing, and no other moment needs a verdict, because an app loses its last ready process only in its own turn. With a ready process and an allowance below `MAXSTEP` an app *sleeps* until the next period; with enough allowance and a deficit below `MAXSTEP` it has *retired* for the round and carries that deficit. Neither is stored.
4. **A round** starts exactly when an app's turn is to be dispatched, no app is eligible, and some app has a ready process and an allowance of at least `MAXSTEP`. Every such app adds Q × w to its deficit. An app that became ready during a round joins at the next; nothing is replenished on a wakeup. Each round starts one position further along the ring. A service turn starts no round.
5. Spawning and failed sends are charged. Event storms are limited by per-source quotas and by the service cap.

**Dispatch.** With no turn in flight, a service turn is dispatched if a source is ready, the smaller of Q and the service allowance is at least `MAXSTEP`, and either the kind of turn that ran last was an app's or no app turn can be dispatched; otherwise an app turn, after starting a round if no app is eligible. The kind that ran last is that of the last turn that committed a unit, an app's before the first. A dispatched turn holds at least `MAXSTEP`.

**A host interrupt is not a new turn.** The credit, the worker, the books and the cursors are saved across a host cutoff, and a new grant only raises what the next run may spend. If the worker of a saved turn is ended meanwhile, its slot keeps the turn for its cleanup. A host call never ends a turn; the next run judges it. A turn is charged to the period in which it was dispatched, cut off or not; what it leaves unspent returns to the deficit and not to a later period's allowance, and its app's books are settled against the allowance of the period it ends in, so the accounting does not depend on where the host cut. Within one period an app can therefore spend its cap plus the rest of one turn dispatched before it, and over all apps and sources that addition is at most Q.

**Time and overload.** An app may have a fuel cap per host period, of at least `MAXSTEP`, with no banking; it limits what is dispatched in a period. The whole engine also runs inside a host CPU window. Under overload the engine coalesces periodic timers, rejects new work and reports missed deadlines; it never drops a completion that owns a resource.

### Service work

Work that belongs to no process slot is **service work**: processing completions, delivering timers, ending the holder of an expired loan, ending the processes of a halted app, removing the marks of an ended process, retiring quarantined transfers. It is done in **tranches**, each costing 1 to `MAXSTEP`, known before it runs, at least the floor, and naming one account: the app it serves, or the engine. Service fuel comes from the host's grant, never from an app's deficit or allowance.

| Class | What | When it runs | Limit |
|---|---|---|---|
| Mandatory | Ending the holder of a due scope; ending the processes of a halted app; removing the region and scope marks of an ended process, which gives back what its open scopes held | Before anything else | None per period. Every tranche discharges one thing that exists. |
| Ordinary | Processing completions and timers | In service turns, which alternate with app turns | The service cap per period, if one is configured |

**Mandatory work** is done by one worker, the mandatory queue, which holds no turn and no credit: its tranches are paid from the grant alone and added to the mandatory account of the app they serve. Its next tranche is the first that exists of: the expiry of the due scope with the earliest deadline, ties in scope identity order; the end of the next processes of a halted app, in slot order; the removal of the innermost mark of the first process in the queue. An expiry takes the scope out of the set of deadlines, once, and ends its holder with `LoanExpired` unless it has already ended.

A process ends by its own step (a return or a fault, paid before it could end), by the expiry of a scope it holds, or by the tranche that ends it because its app has halted. It is detached at that moment (section 12) and runs no instruction again, and if it has marks it joins the back of the mandatory queue once, whatever ended it.

**A halt is one bounded change.** An app halts by `smlm_stop`, at the call, or by its own policy, in the step or expiry that ends the process whose end halts it: a fault whose policy restarts the app, or a restart past the allowance after a fault or a return, the escalation that stops it (section 12). The halt changes the app's state and generation and nothing per process. Every path into a process tests the state of its app (section 12), so from that change no process of the app runs and nothing resolves to one. Its processes are then ended by mandatory tranches in slot order, each visiting one slot at one price, ending a live process or emptying a slot waiting to restart, so the halt of an app of S slots takes S tranches; the next slot to visit is part of the halted app's state, and a stop of an app that has already halted cancels the restart it may be waiting for and changes nothing else, so a traversal is never begun again; a process that ends while its app is halted, by its tranche or by an expiry, starts no restart decision, and the halted app starts again only by the one start change of section 12, once every slot is empty, unless a stop or an escalation has canceled it. `spec/sched` holds the price of a halt tranche. No paid instruction and no host call does work that grows with the processes of an app.

**Mandatory work is never skipped, never overtaken and never waits for an app's fuel; it can wait for the host's.** While the queue has work no step and no ordinary tranche runs, in this run or a later one, so the holder of a scope an observation made due never runs again. If the grant cannot pay the next tranche, the run returns `GRANT` with its cost and a wake time of zero. Before `smlm_run` returns, no ended process and no process of a halted app will run an instruction again; what can remain pending is the ends of a halted app's processes and the removal of marks, and with it the return of a loan to its driver. There is no reserve beyond a grant and no debt.

**What one app can make the others wait for is bounded and stated.** A mark is made by an instruction charged to its app, a scope expires at most once, a mark is removed once, and a halt visits each slot of its app once, so over an app's life its mandatory tranches never exceed twice the marks it made plus the slot visits of its halts, H halts of an app of S slots taking H × S visits and as many tranches. Nothing that grows with what a process owned is mandatory: the search of its app's registration and request slots, its mailbox and its heap are the cleanup, the zeroing of a stack is the clearing, and both run in its app's turns. For an app with a cap, the planning report (section 16) states the most mandatory fuel it can cause in a period, from the largest cost of an expiry or mark removal, the marks its processes can hold at once, the marks its cap and one turn can pay to make, its process slots, the price of a halt tranche, and H, the most halt traversals that can do work in one period: those its restart rule allows to begin in the period, which the restart histories of its started slots whose policy restarts the app give, plus the one escalation that stops it (section 12); one begun in an earlier period whose visits are carried into it; and those the host causes with `smlm_stop`, which the host decides and the report therefore states as a figure per host stop. A host start adds none, because a second `smlm_start` does nothing (`smlmicro.h`), a premise gate G8a keeps (section 10, "Activation and restart"). `spec/budget` owns the figure and `spec/lifecycle` the restart allowance that gives H. An app with no cap has no figure, and the report says so.

**Service turns.** Ordinary service work takes turns outside the ring. A service turn's credit is lent from the service allowance and its unspent part returns. It goes to one source; when that source has no work left, the next ready source takes the remainder if its tranche fits. The sources are a closed set fixed when the engine is initialized: one per port queue in queue order, then the engine's own. Work beyond the cap waits for the next period and is counted in the health report.

**Each source has one order for its pending work**, fixed by identities and values the engine holds, never by the order in which work became pending. A queue serves its records in ring order; the source of timers serves what is due by due time, then by app slot, process slot and position, where a process's positions are, in order, each of its registration slots, then its receive deadline, then its restart wait (section 12, "Due times"). A gate that adds a source states its order. A record or firing takes a bounded number of tranches, each lowering what is left of it, whatever the record holds: a record its source cannot use is released by a charged tranche that reports it, and never stays at the head of its queue. **A gate that adds a due time** (a timeout, a backoff, a deadline the engine must act on) names the worker whose unit that time makes pending at the observation that reaches it, the unit's key in that worker's order, and the account that pays for it, so a host that enters at the wake time it was given finds a unit to run.

**Alternation.** When both kinds of turn can be dispatched, the one dispatched is of the other kind than the one that ran last, so neither shuts the other out, however the host divides its fuel. No share of fuel is promised to either; the service cap limits the sources. A source that stays ready commits a tranche within as many service turns as there are sources. How long one record waits follows from the records ahead of it, their tranches, the turns between and the service cap; the planning report derives a figure where each is bounded.

**The funding rules.** A run spends at most its grant. A unit runs only if its whole cost fits what the run has left and, in a turn, the credit, and the cost is taken before the unit has any effect. A unit names one account: per app, steps, ordinary service and mandatory service; for the engine, ordinary and mandatory service. Claims on a run's fuel are served in one order: mandatory work, the turn in flight, a new turn. Over the engine's life the grants equal what was returned unspent plus the accounts.

**What the host owes.** The host owes a call of `smlm_run` while the last wake time is zero, once its clock has reached that wake time, after any other call of the engine (a `post`, a `take` or `smlm_stop`, which make the wake time stale), and after a producer has posted, which the doorbell reports (section 14). While it owes a call, opportunities must keep coming. Nothing in a saved engine becomes runnable by itself, because the engine learns the time only when entered: a host that sleeps past a wake time leaves a loan unreclaimed and a timer unfired. A host that stops every run, sets every deadline to the present or grants less than the fuel needed can hold the engine still; no division of fuel into grants of at least `MAXSTEP` can.

**The planning test.** The planning report (section 16) checks the caps, Q for the one turn dispatched before a period, and each app's mandatory figure against the fuel the host gives in a period less a fragment per grant (`spec/budget`). It finds configurations that cannot fit and promises no capacity: a run that is stopped or meets its deadline can return any part of its grant. A configuration with an uncapped app or uncapped service work has no such sum, and the report says so. Ordinary service work is bounded per period by the service cap and one turn for all apps together, not per app, because a quota limits what an app holds, not how often it fires; the accounts report it per app.

### What is guaranteed

| Property | Guarantee |
|---|---|
| Fuel share | Apps that stay eligible through a round receive deficits in proportion to their weights, each carrying less than `MAXSTEP` unspent. An app that sleeps on its cap or waits receives less. |
| Event acceptance | An event for a process is recorded in storage reserved when it was registered, and is not lost because the process or its app has no fuel. |
| Resource retirement | Mandatory work is never skipped or overtaken and waits only for the host's grants. Completions and timers can wait for the next period. Neither waits for an app's fuel. The cleanup of what an ended process held of its own app's waits for that app's fuel (section 12). |
| Host fuel | A run spends at most its grant. Returning for want of fuel, it reports the exact cost of the next unit and has left less than that. An opportunity commits a unit when anything is runnable at its first poll. |
| Division of fuel | Units and decisions do not depend on how the host divides its fuel, on where hand-outs end, or on single-step mode, given the same intakes. |
| Service and apps | When both can run they alternate. No share of fuel is promised to either. |
| Interference | What one app can make the engine spend outside its turns is bounded and stated: mandatory work by its marks and halts, with a figure per period when it has a cap; ordinary service work by the service cap for all apps together. Its instructions, collection, clearing and cleanup come from its own deficit and cap. |
| Stop | A request visible to a run's polls makes it return after at most `POLL` more fuel; one visible before a run makes it return by its first poll. The return consumes it. The time from issuing a request to its visibility is the port's stated figure. |
| Response time | Not guaranteed. An app that has used its allowance waits for the next period, and a process waits through its own collection. |

A percentile from a benchmark is never a deadline guarantee. Work with a deadline shorter than the engine can show on the target board belongs in native code (section 13).

### Native imports and time

A fuel charge cannot bound the duration of C code. A synchronous import therefore declares a maximum duration in microseconds, measured on the target board, its maximum input size and the contexts it may run in. It must not block, poll for a device or take a contended lock; longer work is split into resumable steps or done by a driver as an asynchronous request. Under the cost floor its declared duration in cycles, divided by R, is at most the fuel of its declared step. Profiling builds time every call, overruns are counted per import and reported through the health interface (section 14), and board policy can disable an import that keeps overrunning. The result of an import is an intake taken at the crossing, inside the step; a replay supplies it from the trace.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| No process escapes preemption | Every unit costs at most `MAXSTEP` and runs only if its cost, taken first, fits | An unsplit path longer than `MAXSTEP` × R cycles; a charge after the effect | `spec/isa`; B1's cycle table; the tests of section 9 |
| `spent + left = grant`, and the fuel count is the sum of unit costs | Only a committing unit changes `left`, a credit, an account or the count | A free unit; a kept fragment; a tranche charged to a grant that cannot pay it | Scheduler model (`Conservation`, `EveryUnitPaid`, `NoOverdraw`); a counting test |
| Decisions do not depend on the division of fuel, hand-out boundaries or mode | One rule after every unit; a turn judged only when next; an ended slot stays ready; a cost used only from the call just before | Judging a turn after every call; an ended slot not ready until its marks go; a cost kept across a change | Pair module (`SameSequence`, `SameAtSameSpend`) for hand-out boundaries and mode; `HandOutStraight`; for the turn judged only when next, which shows only when mandatory work ends a turn's worker, a test in both modes with a scope expiring between two tranches, run under one grant of 32, two of 16 and single steps, that fails when the turn is judged after every call |
| The fuel needed is exact, and an opportunity commits a unit | The next unit is priced before a return; settling leaves a turn that can run; no clock reading between entry and first poll | A remainder handed to a worker it does not fit; an end of a turn that observes with no unit since the last | `NeedExact`, `FragmentBound`, `Settled`, `OpportunityCommits`, `ObserveAfterUnit` |
| A stop is honored within `POLL` fuel of becoming visible and consumed once | A poll before every hand-out of at most `POLL`; every return exchanges the flag | A path with no poll, such as a yield loop; a flag only `STOP` clears | `StopWithinPoll`, `PollDistance` |
| Mandatory work goes first and never waits for an app's fuel | It is the first branch of the rule and is paid from the grant | A turn resumed ahead of it; an entry that does not observe | `MandatoryFirst`, `ExpiredHolderNeverRuns`, `HaltedNeverRuns`, `MarksRemoved` |
| What one app can make others wait for is bounded | A mandatory tranche discharges one mark, due scope or slot visit; cleanup and clearing are the app's units; a halt is one change | Cleanup as mandatory work; a halt that detaches every process in one step | `MandatoryAnswers`; the model's churn and halt cases; `spec/budget` |
| A worker that stays ready is not passed over | A cursor moves past a holder only by its own unit | A cursor moved at the end of a turn | `CursorPastLast`, `SourceProgress`, `AppProgress` |
| Shares follow weights; a cap limits dispatch, with at most Q more per period over all owners | Lend and return; books settled after the observation that follows a turn | Books settled at the cursor's next visit; credit of an earlier period returned to the new allowance | `spec/sched`; `PeriodCap` |
| A value written from outside is read only at its intake | The intakes are a closed set kept by build checks | A second clock reading; a decision that reads a ring's loss count | Chokepoint checks; replay tests |

## Interfaces

- **Virtual machine (section 9).** The interpreter is a worker: four answers, the exact fuel needed, a zero quantum that asks, no fuel kept between calls, and a step that ends a process is the last of its call. Block fuel charging (section 9) pays for a run of steps at once and gives every answer that per-step charging gives, so the engine cannot tell the two apart, and no dispatch strategy changes an answer either (section 9); the cost floor holds for each step in both modes and under each strategy the reference board offers ("`POLL` and the cost floor" above).
- **Apps and processes (section 12).** A slot is one worker and stops being ready only by its own unit; an ended slot keeps its turn for its cleanup; clearing and cleanup are its units in its app's turns; a halt is one change followed by mandatory tranches; the prices of messaging steps; H from the restart rule.
- **Host I/O (section 13).** A scope's deadline is the engine's clock value at the opening step plus at least one tick; the step that opens or closes a scope moves the alarm within its cost; the gate that defines a mark states the costs of its expiry and removal and the least cost of a step that makes one; an import declares its duration and step.
- **Firmware integration (section 14).** The results of `smlm_run` and the wake time; `smlm_request_stop`; the port's `now`, `alarm` and, in trace builds, `poll` with the fuel spent; the queues; the clock contract; the host loop and doorbell; quiet arenas.
- **Budgets (section 16).** The stop bound: the port's publication delay, `POLL` × R, and the uncharged work between two polls and on the return path; the planning report's figures.
- **Diagnostics (section 17).** Single-step mode in every profile; the replay trace, with a stop at the fuel its run had spent; the evaluator compared on a trace's process events.

Precise facts that several parties must agree on live in specifications, never here:

| Fact | Specification |
|---|---|
| `MAXSTEP`, `POLL` and Q; the instruction costs of cost profile 1, the creation chunk that bounds an allocation step's price, and R | `spec/isa` |
| The costs and step sizes of engine work: collection, clearing, cleanup, expiry, mark removal, the price of a halt tranche | `spec/sched` |
| Turn, round and period accounting, the books, the rotations | `spec/sched` |
| Weights, app caps, the service cap and the period of a configuration; the mandatory figure per period and the planning test | `spec/budget` |
| The restart allowance from which H follows | `spec/lifecycle` |
| The engine's transition system, its properties and exported traces | Scheduler model and pair module, `spec/tla` |
| A queue's three words, their orders and arithmetic, and quiet | Ring model, `spec/tla` (planned) |
| The record kinds of the replay trace and their byte layouts, the reader's refusals and their order, which the writer, the reader, the independent decoder and the evaluator share | `spec/trace`; section 17 states what each record holds |

## Failure handling

A run that cannot pay its next unit returns `GRANT` with the exact cost and the agenda as it was. A fault is the outcome of a paid step; what follows it is units at the head of the agenda. A host call that changes what a saved turn's worker would do costs nothing and reads no clock: the next run judges the turn and ends it if its unit does not fit. An engine whose apps have all stopped runs what is left for them, then returns `IDLE` with the wake time of what is outstanding.

| Failure | Result |
|---|---|
| A stop request visible during a run, before its exchange | The run returns within `POLL` fuel, with `STOP` or, after its last poll, the reason it was about to return; the turn in flight is saved |
| A stop request visible between runs, or stored after the exchange and visible before the next run | The next run returns `STOP` at its first poll, with nothing spent |
| A stale alarm | At most one run that returns `STOP` with nothing spent |
| The port's clock goes back or leaves its range | The engine keeps its previous value or the top of the range (section 14); every computed time saturates at the top; a clock value at the top ends the engine's time, and every later run returns `ENDED` (section 14) |
| A ring is full, or a queue number is unknown | `smlm_post_isr` returns false; only a full ring counts a loss |
| The arenas cannot be made quiet | The host keeps the memory and resets |
| The host makes no opportunity it owes | Nothing runs, mandatory work included; each result said what was owed. Outside every guarantee. |

## Security

What one app can cost another is bounded by construction, not checked at run time: its own work comes from its own deficit and cap, and what it can put ahead of everyone is mandatory work it paid to cause ("Interference" above). No app escapes preemption or delays a visible stop by more than `POLL` fuel plus bounded uncharged work; how soon a request becomes visible is the port's, and no app can change it. A word another context writes is read once at its intake, so a producer cannot change what a decision has read. A replay trace holds every byte the apps received, so whether a port has a trace sink is a decision of the deployment (section 17). A host that withholds the opportunities it owes can stop the engine and is outside every guarantee.

## Verification

`spec/sched` explores turn, round and period accounting over small configurations, with worked cases in the design's constants and a broken variant per constraint. The scheduler model states this section's transition system in TLA+, with environment assumptions apart from its properties, a passing and a broken configuration for each property, a witness that each liveness property's assumptions are satisfiable, and scripted configurations in the design's constants whose traces the engine's tests replay; its pair module compares two executions that divide fuel differently. The ring model checks publication, release, wrap, loss count and quiet. The engine's tests run in both modes under ASan and UBSan, each with a seeded failure, and each cost below has a counting test. Among them, a schedule that sets the clock to 2⁶² − 1 while work is outstanding: the run returns `ENDED` after the units committed before that observation, and a later run returns `ENDED` with nothing spent; the seeded failure treats the clamped value as an ordinary reading, so a unit commits there and the test fails.

**Chokepoints are build checks:** only the observation calls the port's clock and loads a published index; `smlm_request_stop` is the only store of the stop flag, the poll its only load and the return path its only exchange; only `arm` and the return path call the port's alarm; only a worker's ended path, the mandatory queue and `smlm_stop` reach the functions that end a process and halt an app.

## Costs

| Operation | Cost |
|---|---|
| A hand-out | One load of the stop flag and arithmetic on three counters |
| A pass | At most two searches for a ready worker, one when settling and one when dispatching (section 16), one dispatch, one end of a turn with its observation, two askings of a cost |
| An observation | One clock reading and one read of each queue's published index |
| A run | One entry observation, at most two alarm calls beyond those its scopes cause, one atomic exchange |
| A record | Copied once, by the handler that posts it, and read in the ring by its tranche; a trace build copies it once more |

The engine allocates nothing.

## Alternatives considered

Gate G2 makes the decisions below, before M2. It takes the interpreter's results and zero quantum from G1 (section 9) and decides the edges of G3 (clearing at start, in the process's turns) and G6 (who pays for clearing, marks and cleanup; the halt's tranches; the timer order). The owner chose what mandatory work is and that a replay trace starts at `smlm_init` in 0.1 (section 20, Decisions recorded).

**Engine loop**

- *One rule after every unit*, so single-step mode is the definition and a longer call the same sequence.
- *A turn is judged only when it is next, and an ended slot stays ready.* Rejected: settling the turn inside the unit that invalidates it, which puts a clock reading inside a tranche and makes every unit that can end a process know about turns; returning from a mandatory call when the holder changes, a rule about calls.
- *A cost holds for the state it was asked in.* Rejected: a kept cost, which hands out a quantum that commits nothing once a message has arrived.
- *The next unit is priced before a return*, so the need is exact. Rejected: the need as a lower bound.
- *A remainder passes only to a worker whose unit fits it.* Rejected: a remainder of any size, under which a sufficient grant can commit nothing.
- *Single-step mode is an option of the configuration.* Rejected: a build option, under which the engine tested is not the engine shipped.
- *A unit of a process is one step, however much the interpreter pays at once.* Block fuel charging is an implementation of per-step charging; the options that would have made a run of steps the unit, or checked fuel only at loop heads, are rejected in section 9 ("Block fuel charging").

**Books and rotations**

- *Books settled when an app's turn ends, after its observation; no status stored.* Rejected: a stored status with the verdict at the cursor's next visit, four values that can disagree with the balances and leave an app with a large deficit and nothing runnable; walking the ring before an idle return, uncharged work per app; settling when something outside ends an app's last ready process, which forfeits a deficit over a state that lasts a few tranches.
- *A cursor stands just past the last holder that committed a unit.* Rejected: a queue joined on becoming ready, which needs an order for simultaneous wakeups and a list through the process records; moving the cursor at the end of a turn, which starves a source behind a remainder.
- *A round starts only in the app branch of a dispatch.*

**Service work**

- *Mandatory work is what somebody outside the app waits for, paid from grants, pending across a return.* What is never deferred is therefore what another party waits for, and it waits only for the host's grants, never for an app's fuel; the bound is a figure per period for a capped app and none for an uncapped one. Rejected: an emergency allowance beyond the grant, which removes the host's bound or has its own exhaustion case; expiry recognized free at the observation, uncharged work in proportion to the scopes due; a quota of process ends per period, a new key for work its cause would still not pay.
- *A halt is one change, and its processes end in mandatory tranches.* Rejected: a slot limit small enough for the halt to fit one step; ending them in the app's own turns, which makes a driver wait for the fuel of the app holding its loan. Each tranche visits one slot. Rejected: a batch of slots per tranche, which adds a batch figure, a price by slots visited and a last tranche of its own to save dispatches, whose overhead a bench weighs (`halt_dispatch_overhead`).
- *Cleanup and clearing are units of the slot in its app's turns.* Rejected: the whole end as mandatory work, under which an app capped at 4,096 that spawns children that return at once could cause about 190,000 fuel of mandatory work per period, and which would need a limit on ends per period or a new manifest key. With a cap of 16 a cleanup takes two periods and clearing a stack of 384 words 24, at the app's own pace.
- *Ordinary service work takes turns that alternate with app turns.* Rejected: service work at every entry within a budget, under which an app whose step costs a whole small grant never runs; service as one more app in the ring, under which a completion waits up to a round; a deferrable class below ordinary, which has no source and adds a priority to every liveness argument.
- *Each source orders its own pending work by identity.* Rejected: the order of registration or of becoming due, which two runs can see differently.

**Observation, stop and replay**

- *An observation follows units.* Rejected: observing at every end of a turn, under which a run entered just before its deadline returns `DEADLINE` with nothing spent although work was waiting.
- *A cutoff is an observation point.* Rejected: an entry that does not observe, which runs the holder of an expired loan for up to `POLL` more fuel.
- *A duration starts at the engine's clock value*, so a timeout can be early by the age of that reading, at most a turn and the mandatory work after it. Rejected: reading the clock at the operation, an intake inside every step that starts a timeout.
- *Every return clears the stop flag in one exchange.* Rejected: a flag the host clears, which a host can forget and then returns at once forever; a flag only `STOP` clears, which leaves a request made after the last poll to stop the next run; a second word for "look at the clock".
- *A stop is replayed at the fuel its run had spent, through the port's `poll`.* Rejected: a shorter grant, which gives another result; numbered polls, a second coordinate; a countdown in the engine, a second way to stop; a trace record per poll.
- *In 0.1 a replay trace starts at `smlm_init`.* Rejected for 0.1: a start at a checkpoint, which needs a snapshot of the engine taken at an intake that does not depend on addresses and holds the saved turn, books and cursors and what the engine has not yet read (published records not admitted, the stop flag, every transfer in progress and the bytes it will deliver); it is defined only if a board run that must be replayed is too long to record from its start (`trace_volume_on_board`).
- *A ring's loss count is read only by the health report.* Rejected: reading and replaying it, a second way into the ring for a number that decides nothing.
- *The planning test promises no capacity.* Rejected: a promise with the missing terms added, which holds only for hosts that never stop a run.

**Port and memory** (stated in section 14)

- *One quiet contract for initialization, reuse, hand-off and sleep*, including transfers the hardware is still making. Rejected: waiting for handlers only.
- *Ring indices compared by one unsigned subtraction.* Rejected: published against released plus capacity, which fails at the wrap.
- *A post names the engine and a queue number.* Rejected: a queue passed by pointer, which a port would keep in a static; host-allocated queue storage, which puts the layout in the public header; named memory banks, which have no consumer yet.

## Risks and open questions

- **`POLL` and R are hypotheses** until B1 measures the worst cycles of each instruction path and tranche and each part of the uncharged work (`stop_interval_fits_target`). The bound is measured, not a proof of worst-case execution time.
- **The mandatory figure is loose**: it counts every mark an app can pay to make, though mandatory work removes only those a process holds when it ends (`mandatory_figure_is_loose`).
- **The stop flag's atomic orderings and its visibility** rest on N1570's coherence and visibility rules as cited under "The stop flag"; the references hold no fetched, pinned copy of the C23 text (`stop_flag_orderings_unverified`).
- **A timeout is early or late by the age of the last observation**, which the board measures (`observation_gap_on_board`).
- **A floating-point step computed in software may not fit `MAXSTEP` × R.** A step that a helper routine or the runtime's own routine computes costs far more cycles than one in hardware. A core without the FPU computes every step so, and even the M55 with its FPU, which has double precision in hardware [H1, page 2-39], converts between floats and 64-bit integers in software (section 9). If a float step does not fit at the measured R, R rises and `POLL` falls, as long as the inequality above leaves a `POLL` of at least `MAXSTEP`; otherwise the larger stop bound is reported or the step's implementation changes (`fp_step_fits_maxstep`). On the ESP32-S3 and the ESP32-P4, whose FPUs are single precision [H10, page 3; H11, page 40], every `real` step runs in a helper routine; whether one cost profile serves them as well is `cost_profile_reference_core`.
- **Parts other gates decide.** G3 and G6: whether a high-water mark shortens the clearing. G7b: the costs of expiry and mark removal and the least cost of a step that makes a mark; the ordered set of scope deadlines; the intake of every word an interrupt handler writes that a decision uses; how each driver confirms quiet. G8a, decided in section 10 ("Catalog, load and activation") and section 14: the refusals at load of an image overlapping an arena, an over-long duration and a scope duration of zero; the window and the grants of the planning report as board facts. G8b: the event record, loss counts and clock range in the health report, a heartbeat in the wake time only while ahead, and the classes of engine fault.
