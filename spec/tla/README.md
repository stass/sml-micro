# TLA+ models

This directory holds the TLA+ and PlusCal models of SMLMicro and `run.sh`, the
runner that checks them with TLC. The runner was adapted from the owner's
OpenBDB project (its `specs/tla/run.sh`): the parallel checks, the cache and
the timing report are that runner's design. `Sched.tla` is the scheduler model, `SchedPair.tla` its
pair module and `Window.tla` the window module (see "The scheduler model" below); `export_trace.rb` writes the
exported traces. `Device.tla` is the ownership model of devices and `Watch.tla`
its companion for signals; `DeviceRuns.tla` and `WatchRuns.tla` hold their
executions and `Execution.tla` the vocabulary they share (see "The device
model"). `Loader.tla` is the model of the firmware that is loaded over its serial port
(see "The loader model"). The ring model will be added here.

## Running

The runner needs a JVM on `PATH` and the TLA+ tools jar, `tla2tools.jar`,
release 1.8.0 or later (the [plan's toolchain
table](../../docs/implementation-plan.md#2-repository-and-toolchain) gives the
release URL, its SHA-256 and the reason for the floor), named by
`TLA_TOOLS_JAR`; unset, the runner stops and says so. It also needs Ruby
(`RUBY`, default `ruby`) for its clock, its cache key and the trace export. It reads the
version from TLC's banner (`TLC2 Version 2026.12.16...` for 1.8.0) and refuses
an older jar, such as the Toolbox's 1.7.4, before checking anything.

```sh
cd spec/tla
./run.sh                    # every row of the table
./run.sh RunnerSmoke        # rows whose module name contains the argument
SPEC_DEEP=1 ./run.sh        # also the rows marked deep (make spec-deep)
```

The exit status is 0 only if every row met its expectation. Checks run in
parallel: `TLA_JOBS` at a time (default cores/8, at most 6; `TLA_JOBS=1` is
serial), each with `TLA_WORKERS` TLC workers (default `auto`). `TLA_JVM_MEM`
replaces the JVM heap option.

The runner passes TLC `-deadlock -noTE -workers auto -cleanup`. `-deadlock`
turns deadlock checking off: a state with no enabled action is not reported, and a
model that must keep going states that as a temporal property. `-noTE` stops
TLC from writing a `<Module>_TTrace_<time>.tla` module beside the model after a
counterexample.

## The table of checks

The `CHECKS` table in `run.sh` lists every check, one row each:

```
<Module> <config-file> <expectation> <kind> <when>
```

The expectation is one of:

- `PASS`: TLC finishes with no error.
- `VIOLATION:<Invariant>`: TLC reports exactly this invariant as violated.
- `LIVENESS:<Property>`: TLC reports exactly this temporal property as
  violated (`Temporal property <Property> was violated.`); its unnamed report
  (`Temporal properties were violated`) fails the row. The config must also list
  `<Property>` as its only `PROPERTY`, so that each such config is about one
  property; a config that lists none, another one or several fails the row. Do
  not combine a temporal property with `SYMMETRY`.

Any other outcome fails the row: a different invariant, a clean pass, a parse
error.

A run in which TLC throws an exception of its own ("TLC threw an unexpected
exception") reaches no verdict: the row reads `TOOL`, whatever TLC printed
before the exception, the totals line counts it apart from failures, the exit
status is non-zero, and nothing is cached. Read the log: it is either a fault
in TLC or an error in the model that TLC could not handle.

The kind is `plain` for hand-written TLA+ and `pcal` for a PlusCal
model, whose translation the runner regenerates in place before any check
starts. The kinds `scenario`, `fault`, `loop` and `owes` are hand-written
TLA+ whose counterexample is exported as a trace (see "Exported traces"):
such a row runs TLC with `-workers 1 -fp 7 -lncheck final`, so that neither
worker scheduling, nor the fingerprint polynomial TLC otherwise draws at random,
nor the moments TLC checks liveness during the search can change its
counterexample: every run exports the same trace. Its cache entry keeps the
trace, so a cached trace row writes it too; the row fails if the trace cannot
be written. A
kind the runner does not know stops the run. The last column is `always` for a row every run checks (`make spec`,
and so `make gate`) and `deep` for a row too slow for every change: it runs
only when `SPEC_DEEP` is set, which `make spec-deep` does, and the totals line
of any other run counts the deep rows it left out. `SPEC_DEEP` is the one
switch for every slow case.
Every `.cfg` file in the directory must appear in the table; the runner
refuses to start if one does not, because no row would check it.

## Broken configs

A good config is `<Module>.cfg` or `<Module>_<variant>.cfg` and expects `PASS`.
A broken config is `<Module>_broken_<what>.cfg`. It selects one fault (a
constant, or an alternative `Init`, `Next` or specification) and must fail with
the specific property that fault is meant to expose, which shows that the
property can fail. `RunnerSmoke.tla` shows the pattern for an invariant and for
a temporal property under fairness; `RunnerSmokePcal.tla` is a PlusCal model.

## Cache

A row that met its expectation is recorded in the cache under the SHA-256 of
every input its verdict depends on: the config text, the text of the modules
it reads (after the PlusCal translation), the expectation, the kind, the TLC
flags, the TLC banner and the SHA-256 of the jar, the JVM options a caller
passes in `TLA_JVM_MEM`, and the runner's per-check script, which is what reads
a log as a verdict; a trace row adds `export_trace.rb` and the Ruby version,
and its entry keeps the trace. The modules are every `.tla` here, not the ones
a model's `EXTENDS` and `INSTANCE` lines appear to name, so an edit to one model
reruns the others. A later run with the
same inputs reports the row as `CACHED`, with the time it took when it was
checked, and does not run TLC; a cached trace row writes its stored trace. An
entry is stored only if the inputs still hash to the key after TLC ran, and
is written whole or not at all, as one file (the seconds, then the trace).
Failures and `TOOL` rows are never cached. A cached row's log says it was not
checked by this run.

The cache is a build output: `TLA_CACHE_DIR` names it; `make` sets
`$(BUILD)/tla-cache` and exports it, so the runtime builds' trace export uses
the same one. Without `TLA_CACHE_DIR` there is no cache: an entry is trusted, so
the runner has no default in a shared place, and it does not use a directory
this user does not own or others may write. `TLA_NO_CACHE=1` checks every row.
A trace reaches `TLA_TRACE_DIR` only as a whole file renamed into place.

## Timing

Each checked row shows the wall time of its TLC run; a `CACHED` row shows the
earlier run's time as `(Ns earlier)`. The totals line counts passed, cached and
failed rows apart, so a cached row never reads as a pass of this run. Below
it the runner lists the slowest checked rows, the time by module, the total
TLC time of this run, the time the cached rows took when they were checked,
and the run's own wall time.

## Logs

Each check has its own state directory and log under a temporary directory
outside the source tree, removed when the run ends. On exit the runner copies
the logs to `TLA_LOG_DIR/<config>.log` (`make` sets `$(BUILD)/tla-logs`; a
bare `run.sh` uses `${TMPDIR:-/tmp}/smlmicro-tla-logs`), replacing those of
the previous run, and prints the path. A cached row writes no log; rerun it
with `TLA_NO_CACHE=1` to get one. Relative `TLA_CACHE_DIR`, `TLA_LOG_DIR` and
`TLA_TRACE_DIR` are read from the directory the runner was started in.

## Reading a counterexample

Open the log of the row. After `Error: Invariant <Name> is violated` TLC prints
the shortest sequence of states that reaches the bad state. Each state names
the action that produced it, with its line in the module, and gives the value
of every variable. The last state is the one that breaks the invariant.

After `Error: Temporal property <Name> was violated.` the trace is an infinite
behavior. It ends in `Stuttering` (the system may stop there for ever, which
usually means a missing fairness condition) or in `Back to state N` (it may
repeat the loop from state N for ever).

## The scheduler model

`Sched.tla` states the engine loop of design section 11 (with the clock,
alarm and host contract of section 14) as a transition system, checked by the
`Sched*.cfg` rows of the table (tracker item `sched_tla_model`; what it
leaves out is listed at the end of this section).

**Shape.** The engine's actions are `Settle`, `Poll`, `Select` (the deadline
test, the rule, `GRANT` or a hand-out with its dispatch, round and arming),
the units `Step`, `Cleanup`, `Clear`, `Tranche`/`Release`, `EndHalted`,
`StartReset`, a worker's `Draw`, or `Stopped` when that draw's poll finds
the flag set, and `EndCall`; a turn ends by `TurnEnd` or `YieldEnd` (suffix
`Obs` when it observes) and a run by `Return<reason>`.

A turn is one call. The hand-out gives the worker its quantum: the smaller
of the credit and what is left of the grant, and for the mandatory queue what
is left of the grant. The call holds it in two counts, `win`, at most
`POLL`, and `rsv`. A unit whose price fits `win` is paid from it. One that
does not and fits the two together makes the worker draw: it loads the flag,
and `win` becomes the smaller of `POLL` and what the call has left. A draw
that finds the flag set ends the call with the answer `"stopped"`, and the
next action is `ReturnSTOP`, with nothing in between. Settling, the passing
of a remainder among it, comes before the engine's poll and reads no grant.
The hand-out arms the alarm for the run's deadline, and nothing else arms.

**Ends.** A process that ends, by its own step or by a halt's tranche, joins the
mandatory queue once if its slot holds devices (`Devs`), and each `StartReset`
starts one of their resets (`rowed` counts those owed). A return keeps what its
grant could not pay. What a reset does is the device model's subject, and the
scheduler sees no scope.

A phase variable `pc`
enables exactly one of them in a running engine, so the engine is
deterministic up to the environment's choices inside an action (the next
pending unit of a worker). `Pending` is the rule of section 11, a pure
function of the saved state. The environment's actions are `Enter(grant,
deadline)`, `RequestStop`, `AlarmFire`, `Tick`, `Publish(s)`, `StopApp(a)`
and `Change(p)`. The last action's name is the variable `act`, so a trace
reads as a list of actions.

**Time counts down.** `lag` is the true clock minus the engine's clock value
and saturates; every deadline, the alarm and the next period boundary are
distances from the engine's value. `Tick` moves only `lag`, and an
observation subtracts it from every distance, so a host that stays away adds
no states.

**Environment assumptions** are apart from the properties: `EnvOpportunity`
(whenever the host owes a call an opportunity follows; `owed` is set exactly
when section 11's "What the host owes" says), `EnvTime` (the clock keeps
advancing), `EnvBusy` (an `ASSUME` over the constants: a busy process never
waits or ends and its app is never halted). The engine's own steps are weakly
fair. Each liveness property is stated as `assumptions => property`.

**Properties.** Each names the design rule it checks in a comment beside it.
State invariants: `Conservation`, `NoOverdraw`, `WindowExact`,
`HandOutStraight`, `StopWithinPoll`, `PollDistance`, `AlarmArmed`,
`CursorPastLast`, `AloneIsNext` (the question that a call asks before it goes on into its
worker's next turn names the turn of the rule), `PeriodCap`, `SourceHasWork`. Action properties, evaluated on
every step by `StepOK` and recorded in the ghost `bad`: `EveryUnitPaid`,
`MandatoryFirst`, `MandatoryAnswers`, `HaltedNeverRuns`, `ResetsStarted` (every
reset owed is started before a process or a source runs), `EndOwes` (an end
owes one start for each device of its slot, stated over the end and not over
what the engine has noted), `ResetsInOrder` (the resets of several ended
processes start in the order of their ends), `EntryObserves`, `TurnEndCause`, `PollsApart`,
`FragmentBound`, `NeedExact`, `OpportunityCommits`, `ObserveAfterUnit`,
`WakeAhead`, `Settled`, `StopAnswers` (a `STOP` return answers a request made
since the previous return, so no return but `STOP` may leave the flag set).
Liveness: `ResetsAllStarted`, `AppProgress` (per busy process, not per app),
`SourceProgress` (from publication; as `Live...` under their assumptions). Each
liveness property has a witness, `Witness...`, the negation of "its assumptions
hold and its progress happens again and again"; the witness rows expect it to
fail, so no `Live...` property passes because its assumptions exclude every
behavior or its premise never occurs. `NeedExact` and `WakeAhead` look across a
return: the return records the fuel needed (`need`) and the wake time, the host
may grant exactly the fuel needed, and a run entered with that grant, or before
the wake time, with no host call, `smlm_stop` or publication since the return
and nothing new at its entry observation (`quiet`, `NothingNew`), must commit
the priced unit first, or find nothing runnable at its first poll.
`StopWithinPoll` also requires a run entered with a stop pending to spend
nothing. `PollDistance`, `PollsApart` and `StopWithinPoll` are stated over the
polls made, the engine's and the workers' together, and the fuel spent, never
over the window, so a window filled wrongly cannot hide from them.
`WindowExact` says that the window and the reserve hold all that the worker may
spend and nothing more, at the hand-out, after every unit and after every draw.
`AlarmArmed` holds in every call, the mandatory queue's included: the alarm is
armed for the run's deadline, and set at the port until it has fired. There is
no liveness property for the stop flag: every run ends with its grant, so "a
request makes the run return" cannot fail; `StopWithinPoll` states the bound.

**Abstractions.** A device is a count of its slot. A halt tranche visits one
slot. A request is visible when it is made (the port's publication delay is no
fuel). A call pays unit by unit; that an interpreter that pays a run of steps
at once polls and answers alike is the window module's subject. Costs are drawn
from small sets per configuration. A spawned process starts in the state
`start`, clearing its stack in `Clear` units of its slot drawn from the
cleanup's costs, and is live, with a step pending, after the last one; no step
runs before (by construction: `Step` needs a live process). The environment's
asynchronous actions (tick, stop, alarm, publication) are taken between runs,
before a settling and during a call, and a stop also after the poll, but
nothing between the answer `"stopped"` and the return, which reads nothing
more: between a settling and the hand-out the engine makes no observation, so a
tick or publication there is indistinguishable from one at the start of the
call. Safety configs use `VIEW SafetyView`, which leaves out `act`: no action
reads it. The observation a host endpoint's `post` makes is not modeled
(`Change` reads no clock), and a stale alarm left from an earlier run cannot
fire, since the return disarms atomically.

**Configurations.** The exhaustive ones use small constants (`MAXSTEP` 2,
`POLL` 3, Q 4; `Sched_remainder` Q 3), so a full turn draws once and a
window's rest of 1 is met by a unit of 2; the three cases gate G2 lists, the pair module and every
exported trace use `MAXSTEP` 16, `POLL` 32 and Q 128, a turn of four
windows. The shipped Q is 512, sixteen windows. The model's one condition on Q
is `Q >= MAXSTEP`, no rule reads the number of windows in a turn, and a draw
behind the fourth is one like the second and third, so a longer turn adds
states of a kind already explored and no new rule.

**Gate and deep.** The rows marked deep run only under `make spec-deep`.
What makes them large is not one variable or one constant: the
environment's independent choices between and inside runs (a stop request,
`smlm_stop`, a host call changing a pending unit, a publication, the clock)
each multiply the space, and the ghost variables and a bound on the depth
remove too little. The gate rows split the scenarios instead:
`Sched_turns` and `Sched_turns_step` keep the two apps and drop the stop
requests, the host calls, the source and run deadlines; `Sched_ends_small`
keeps the two apps and drops the stop requests, `smlm_stop` and run
deadlines;
`Sched_reset_tail`, `Sched_remainder` and `Sched_draws` hold what no other row
reaches: the mandatory queue drawing, a stop behind a passed remainder, and a
cleanup and a source drawing;
`Sched_host` has the stop requests, `smlm_stop`, the host calls and run
deadlines with one app and no source. What only the deep rows check is
these together with two apps or with a source, and stops and `smlm_stop`
beside ends and halts. The broken configurations all stay in the gate on
their large scenarios, where they stop at the first violation. Every property is listed by at least one
gate configuration and fails in at least one gate broken configuration.
`Sched_progress` checks `AppProgress` and `SourceProgress` together, a busy capped
app beside a process the source wakes; the gate checks each in `Sched_slots`, `Sched_sources` and the
grants configurations.

| Config | Contains |
|---|---|
| `Sched.cfg` (deep) | Two apps, one capped, one source: turns, books, rounds, alternation, grants below and above `MAXSTEP`, run deadlines, stops, host changes of a pending unit, period boundaries |
| `Sched_step.cfg` (deep) | The same in single-step mode |
| `Sched_turns.cfg` | `Sched.cfg` without the source, run deadlines, stops and host calls, with grants of 4: turns, books, rounds, a cap, alternation between the apps, period boundaries |
| `Sched_turns_step.cfg` | The same in single-step mode |
| `Sched_ends.cfg` (deep) | Ends with one device and with two, the mandatory queue, a halting fault and `smlm_stop`, run deadlines, cleanup in the app's turns |
| `Sched_ends_small.cfg` | `Sched_ends.cfg` without run deadlines, stop requests and `smlm_stop`, with grants of 2 and a period of 1 |
| `Sched_halt.cfg` | `smlm_stop` between any two runs, of an app whose two processes hold devices, so that two ended processes owe resets at once; beside it an app that goes on; grants of 2 |
| `Sched_host.cfg` | One app with one process and no source: stop requests, `smlm_stop`, host calls changing the pending unit, run deadlines, grants below and above `MAXSTEP` |
| `Sched_grants.cfg` | A cap of 16 supplied by grants of 16 while ordinary service takes one fuel of each: the app and the source still progress |
| `Sched_grants_svccap.cfg` | The same with a service cap of 16 |
| `Sched_deadline.cfg` | A holder with no scope open whose last paid step uses up a grant of 16 and ends it: the resets of its two devices are owed across the return, and started |
| `Sched_alarm.cfg` | The alarm armed for a run's deadline; stops from the alarm only |
| `Sched_reset_tail.cfg` | One app of three slots with a device each that halts or not: more than `POLL` of mandatory work, a halt's tranches and the resets behind them, in one call of the mandatory queue, run deadlines, a turn saved across the call, a stop at a mandatory draw |
| `Sched_remainder.cfg` | A remainder that fits the next ready worker and one that does not, each with a stop at the poll behind the settling, a grant too short for the unit, and a host call that wakes the first worker before the next run |
| `Sched_draws.cfg` | Every kind of a turn's worker in calls of up to four windows (Q 8, `POLL` 3): a step, a cleanup of several units, a source's record of several tranches, with stops anywhere |
| `Sched_progress.cfg` (deep) | The liveness properties: a busy capped app beside a process that waits, one source |
| `Sched_slots.cfg` | `AppProgress` per worker: one app whose two slots are both busy |
| `Sched_sources.cfg` | `SourceProgress` with two sources whose producers may keep publishing, beside a busy process |
| `Sched_withdraw.cfg` | `SourceHasWork` with a process that waits and whose steps may take a due entry out of a source, as a step that takes a message does with its deadline |
| `Sched_churn_small.cfg` | The gate's share of the churn cases: `Sched_churn_reset`'s constants, every invariant, no liveness property |
| `Sched_churn.cfg` (deep) | G6's churn case: a parent that spawns a child that returns at once, again and again, each life paying its clearing and cleanup in its app's turns, beside a busy app: `AppProgress` of the busy app, every invariant |
| `Sched_churn_reset.cfg` (deep) | The same with a child whose slot holds a device: one reset a life, started by mandatory work (`MandatoryAnswers`, `ResetsAllStarted`) |
| `Sched_cleanup.cfg` | G6's cleanup case: a capped app (cap 2) whose cleanups and clearings take several units and so several periods, and which the host may stop: `Settled`, `PeriodCap`, every invariant |
| `Sched_witness_<property>.cfg` | One witness per liveness property, each on the constants of a configuration that checks the property: `app` (`Sched_slots`) and `source` (`Sched_sources`) in the gate; `resets` on the churn case with one reset a life (deep), because resets are started again and again only where processes are made again and again |
| `Sched_witness_two_draws.cfg`, `Sched_witness_clean_stop.cfg`, `Sched_witness_source_stop.cfg`, `Sched_witness_mand_stop.cfg`, `Sched_witness_pass_stop.cfg` | Witnesses that the states the window rules are about are reached: a slot's call in its third window, a cleanup and a source's call stopped at a second draw (`Sched_draws`), a stop at a draw of the mandatory queue behind a saved turn and with a reset owed (`Sched_reset_tail`), a stop at the poll behind a passed remainder (`Sched_remainder`) |
| `Sched_broken_<fault>.cfg` | The broken configurations: faults selected by the constant `Fault`, each on the constants of a good configuration, each failing the one property its row names. Every safety property and every liveness property has one. Two faults serve twice: `pcur_stuck` fails `CursorPastLast` and, as `slot_passed_over`, `AppProgress`; `observe_every_end` fails `ObserveAfterUnit` and, as `settle_observes`, `OpportunityCommits` (a clock reading between the entry observation and the first poll). `poll_once` (only the first poll reads the flag) seeds the during-run bound of `StopWithinPoll`, which `ack_at_entry` does not reach. The window rules' faults: `fill_unpolled` (a window filled without a load) fails `PollDistance`; `draw_unpaid` (a draw for a unit that the call cannot pay) `PollsApart`; `quantum_poll` (a quantum capped at `POLL`) and `rest_lost` (a draw that loses the window's rest) `WindowExact`, and so does `step_wide` in single-step mode (a quantum of `MAXSTEP`); `arm_unset` (an alarm armed and not set at the port) `AlarmArmed`; `reset_once` (one tranche for a process, whatever its devices) and `reset_at_return` (a return forgets the unpaid ones) `ResetsStarted`, which `MandatoryFirst` implies and design section 11 names; `end_unqueued` and `halt_unqueued` (an end by the process's own step, or by a halt's tranche, owes nothing) `EndOwes`; `halt_goes_on` (the call goes on behind the step that ended its process) `HandOutStraight`; `entry_unobserved` (an entry with a turn in flight does not observe) `EntryObserves`; `pass_unfit` (a remainder passed to a worker whose unit does not fit it) `Settled`. `period_return` runs on the constants of `Sched_turns`, where it fails sooner |
| Trace rows | See "Exported traces" below |
| `SchedPair*.cfg` | See "The pair module" below |

**Findings.** Where the design was ambiguous, incomplete or wrong for this
model. Section 11, "Progress", says a grant of exactly the fuel needed
commits the unit it was reported for "when no host call came between and
the entry observation takes nothing new", and does not say what "new"
covers. The model reads it as: no record published since the return, no
period boundary crossed (`quiet`,
`NothingNew`), each of which can change the rule's choice. The model also
requires what the sentence leaves implicit: a deadline later than the
clock (else `DEADLINE` comes first) and no stop at the first poll (`STOP`
may return before the unit); and it checks only the fuel needed a `GRANT`
return reports, although every return reports one. Tracker
`sched_nothing_new_undefined`. Section 11's common-prefix property excluded runs that a stop cuts, against
"A stop is a prefix" ("Windows"); it covers them, and `SchedPair_stops`
checks it. Against the
retired G2 note's pair module: its broken configuration `settle_per_call`
(the turn judged after every call, an ended slot not ready until its marks
go) cannot fail inside property 2's premises, which exclude a deadline and
`smlm_stop`: there a turn's worker can end only by its own step, and the
pass after that step is judged the same way in either mode. The rule it
breaks shows only when mandatory work ends the turn's worker, which
`Sched_ends` explores for one execution. The pair module seeds `entry_acts` instead. The note's
`ASSUME Q >= 2 * MAXSTEP` and `Q % MAXSTEP = 0` are not section 11's and
are dropped; the model needs only `Q >= MAXSTEP`.

**Left out** (tracker `sched_tla_model`): timers as a source, with their
own order (`SourceOrder`); the rest of the retired G2 note's list of scenario traces
(the three cases here are the review cases); and the lower-severity review
findings the tracker item lists. None changes a G2 decision: each is a
finer abstraction of a rule the model already checks in its coarse form.

### Exported traces

Design section 11 ("Verification") asks for "scripted configurations in the
design's constants whose traces the engine's tests replay". The model
carries the trace itself: in
`SpecTrace` every step also sets the variable `arg`, a record of the
action's parameters as a test of the engine sees them (`TraceArg`, beside
the action vocabulary), and `export_trace.rb` reads `act` and `arg` from
the counterexample in the log. Under `Spec` `arg` never changes, so the
other rows check the same state space as without it. A trace row uses no
`VIEW`, because TLC rebuilds a counterexample from fingerprints and would
otherwise print an `arg` of its choosing. TLC 1.8.0's `-dumpTrace json` and
`ALIAS` could export the counterexample directly, in place of reading it from
the log; whether that makes `export_trace.rb` or `arg` simpler is tracker
`tla_dump_trace_json`.

A trace is a build output, never committed: `make spec` writes
`$(BUILD)/tla-traces/<config>.trace` (`TLA_TRACE_DIR`; a bare `run.sh` uses
`${TMPDIR:-/tmp}/smlmicro-tla-traces`). The file is plain text, one line
each: `kind <kind>`; then one line per state, the action and its
parameters as `key=value` (the first line is `Init`, with the initial
pending units and the constants a test sets up: `q`, `poll`, `maxstep`,
`step` (1 in single-step mode), `period`, `sources`, and per slot `owner`,
per app `weight` and `cap`, as comma lists, and `svccap`); then `end` (the last state is where the invariant failed),
`loop N` (from the last state, the action of the Nth line leads back to
that line's state, and the behavior repeats from there for ever) or
`stutter` (it stays at the last state). A unit is `cost:effect`, and
`pend=` lists every worker's pending unit after the step, in worker order,
which is how the script's choices (a worker's next unit, a process woken
or spawned) reach the test. Every other choice the model draws is recorded
too: `phase` (ticks to the next period boundary) after an observation, and `inrun` and `spent` for a stop request.
Values hold no spaces.

| Row | Kind | What the engine's test requires |
|---|---|---|
| `Sched_witness_grants.cfg`, `Sched_witness_deadline.cfg`, `Sched_witness_alarm.cfg` | `scenario` | The three review cases. Driven by the environment's actions of the trace, the engine takes the engine's actions of the trace, all of them and in order. The config's only invariant is the negation of the scenario's end (`Scenario...`), so the trace is the shortest behavior of the script that reaches it. `deadline` ends a holder of two devices with a step that uses up its grant: the run returns with both resets owed, and the next one starts them. |
| `Sched_witness_window.cfg` | `scenario` | A stop inside a turn: every grant is 128, a request made in the call is found by the worker's draw (`Stopped`), and a later run resumes the turn with its credit and worker and completes it |
| `Sched_broken_overdraw_deadline.cfg` | `fault` | The deadline script with a fault, failing an invariant: driven by the environment's actions, the engine departs from the trace at the faulty action, and the test names the action it took instead |
| `Sched_broken_slot_passed_over_16.cfg` | `loop` | A liveness failure with the assumptions kept: driven round the loop, the engine commits the unit the trace never commits, within a number of rounds the test states |
| `Sched_owes_short_grant.cfg` | `owes` | A host that calls again and again with grants below the fuel needed (`OwedAppProgress`): the engine reproduces the trace, commits nothing, and each result says what is owed |

**The replay.** `runtime/test/test_sched_replay.c` replays every trace row
against the app scheduler (`runtime/src/sched.c`); the runtime build runs
the rows with `run.sh` (several filters select any row whose module or
config file name contains one) and `tools/gen/sched_traces.rb` turns the
traces into its test data. The trace's environment actions drive the
scheduler: Enter's grant, Tick, a stop request or the alarm (the stop
flag), Change, and the units each worker commits, from the unit lines and
`pend`; a worker that becomes ready in `pend` is woken, and the mandatory queue
has the work that `mand` states, the cost of its next tranche or 0. Each
scheduler step is paired with the trace's next engine action:

| Scheduler step | Model action |
|---|---|
| `END` | `TurnEnd`, `YieldEnd` (`Obs` exactly where the scheduler observes; `back` the turn's remainder) |
| `PASS` | `Pass` |
| `POLL` | `NoSettle` or `Settle` where the pass starts with one, then `Poll`, or `ReturnSTOP` where the flag is set |
| `ROUND`, `DISPATCH`, `HAND_OUT` | `RoundDispatch` (kind, owner, worker, credit, quantum) |
| `DISPATCH`, `HAND_OUT` | `Dispatch` |
| `HAND_OUT` and its call | `HandOut`, then the call's units, with a `Draw` where the worker polls (`spent`, the run's fuel at that poll), up to `EndCall`, a yield, or `Stopped`, which the scheduler takes as the answer and returns `ReturnSTOP` |
| `IDLE`, `GRANT` | `ReturnIDLE`, `ReturnGRANT` (`need`) |
| `ASK` | none: `Settle` and `Select` read the cost the scheduler asks |

The map is not one to one in three places, none of which hides a step:
`Settle` (keep) and `NoSettle` have no scheduler step and are checked at
the `POLL` that follows (`NoSettle` exactly when no turn is in flight or the
mandatory queue has work); `RoundDispatch` and `Dispatch` are two or three
scheduler steps; `ASK` has no action. `ReturnDEADLINE`, `StopApp` and a
loop back to `Init` are the engine's, outside the scheduler: the replay
fails on them as unsupported, never skips them. A scenario or owes trace
must be followed to its end or for three laps of its loop; a fault trace
must depart in its last pass; a loop trace must depart by a dispatch or a
hand-out to a worker the trace never steps. Seeded faults
(`SMLM_SCHED_SEED_STOP_AFTER_GRANT`, `_SERVICE_ROUND`, `_SLOT_CURSOR_STUCK`)
show each check bites.

### The pair module

`SchedPair.tla` checks the two statements of section 11 about two
executions: `SameSequence` (the units and decisions of one are a prefix of
the other's) and `SameAtSameSpend` (at returns for want of fuel with the
same fuel spent, the saved states are equal). Copy A is `Sched` over its
own variables in the mode `StepMode`; copy B is an instance over the `b_`
variables in the mode `ModeB`. They start from one initial state, see the
same publications, and each takes any grants, in the environment of
property 2: no clock, deadline or host call but `smlm_run`. Where a
configuration sets `EnvStops`, copy A is stopped anywhere after its first entry and
copy B never, and `SameAtSameSpend` compares A's return for a stop with B's
return for want of fuel at the same spend. A copy
enters a run only while the other is between runs, which removes
interleavings and keeps every pair of states between runs. Every unit is
fixed by the configuration, so both follow one script; `MaxFuel` bounds
the logs.

| Config | Contains | Result |
|---|---|---|
| `SchedPair.cfg` | P holds a device and halts its app; a halt tranche and the start of the reset; app 2's process; one source. A in the ordinary mode, B in single-step mode, grants of 16, 32 and the fuel needed, up to 96 | Both hold |
| `SchedPair_witness_reached.cfg` | The same | Fails `PairReached`: both copies reach a GRANT return at one spend of at least 32, so the comparison is not empty |
| `SchedPair_broken_credit_by_left.cfg` | A turn is lent no more than the grant has left | Fails `SameSequence` |
| `SchedPair_broken_entry_acts.cfg` | An entry adds to a deficit | Fails `SameAtSameSpend` |
| `SchedPair_stops.cfg` | A stopped, B not and in single-step mode: P holds a device and halts its app, whose three slots give the mandatory queue 48 of work, more than a window; app 2's process draws in its turn | Both hold |
| `SchedPair_witness_stop.cfg`, `SchedPair_witness_mand_stop.cfg` | The same | Fail: A is stopped at a draw of a slot, and at one of the mandatory queue behind a saved turn, at a spend at which B is at a GRANT return |
| `SchedPair_broken_stop_ends_turn.cfg` | The answer stopped ends the turn | Fails `SameSequence` |

### The window module

`Window.tla` is one call of a worker as a function of its script, its
quantum and the fuel count from which its polls find the flag set. The
initial states are all calls of a script of four steps, each of price 1 or
2, with quanta to 8 and `POLL` 3; there are no transitions. A call that ends
before the end of its script, as at a fault, is the same up to there and
adds no case.

| Property | What it says | Broken by |
|---|---|---|
| `PollGap` | 1 to `POLL` fuel between two polls, and at most `POLL` behind the last | `wide_window`: a draw fills the window with all that is left |
| `OneWindow` | A call not stopped gives the result of one window as large as its quantum | `rest_lost`: a draw fills the window from the reserve alone |
| `StopIsPrefix` | A stopped call has committed the steps of a call whose quantum ends at the same fuel | `pay_first`: a step's price is taken before the poll of its draw |

`Window_witness_stopped.cfg` shows that a call is stopped at its second draw.

### The device source module

`DeviceSource.tla` has the order in which the devices' service source serves its
owed deliveries: the first owed device after the one served last. `OnceEach`: an
owed delivery waits for at most one of each other device; `Delivered`: a device
that keeps signaling holds back no other that signaled once. Serving the first
owed device of the table instead breaks both. `Sched.tla` has this source as any
other, one that is ready while it has work.

## The device model

`Device.tla` checks what design section 13 promises of the ends of a device's
holder and of its long operations; `Watch.tla` checks its rule of a watch. No
report of the hardware and no expiry of the timer carries an identity the unit
could read: the identities in the model belong to the environment, and the
properties compare them with what the unit made of the event. This tests the
claim that quiet replaces transfer identities.

**Shape of `Device.tla`.** Two process slots of two apps each hold a device of
one transaction unit; native code is its third client. In some configurations
slot 1 holds a stream too, so that its callbacks nest. The unit is a pure state
with functions (`Accept`, `Reported`, `Expired`, `Cleared`); every action is one
crossing, one tranche or one context of the driver.

| Actions | Who |
|---|---|
| `OpenFill`, `CloseFill`, `OpenTake`, `CloseTake`, `Receive` | A program, in any order, its scopes closed innermost first |
| `End`, `Restart`, `Reset`, `GiveUp`, `Reuse` | Ends: a process at any point, the start of one reset by the engine or by the host in its place, the engine given up and its storage used again |
| `NativeStart` | Native code on the same unit |
| `Report`, `Sent`, `SendFails` | The hardware, whenever it likes; a report covers a finish, an error and the confirmation of an abort |
| `Expire`, `TimerRuns` | The time of an operation passes; the timer's handler runs, perhaps long after |
| `SetFlag` | The last act of a driver's context that has published |

**The reset needs no state.** What a reset leaves of an operation at the
hardware is the state behind a timeout whose answer was taken: aborted, no
outcome, `Busy`. So the unit has no state for a reset at work, a second reset
finds nothing to do, and the engine has nothing to forget.

**Shape of `Watch.tla`.** One stream, reader or writer, in the finest steps that
matter: a driver's context publishes, sets the flag and rings the doorbell; the
host clears the doorbell, runs and sleeps; an observation clears a set flag and
owes the message; the program receives it and attempts. An attempt opens and
closes in one step, so nothing arrives while a callback runs, and a stream has no
end and no failure: the cases of every stream's driver
(`runtime/test/stream_cases.c`) check both.

### Properties

| Property | What it says | Broken by |
|---|---|---|
| `OnlyTheTurnActs` | Whatever can still act for the unit is the operation that has the turn, so old work finds no later storage, record or hardware | `unit_freed_at_timeout` |
| `OutcomeIsOwn` | An outcome was caused by the operation it is given as | `reports_twice`: a bus driver reports a finish and then the abort too; `expiry_trusted`: the timer's handler does not look whether the time of the operation it finds has passed |
| `OneOutcome` | At most one outcome for each accepted operation | `late_reply_kept` |
| `NothingInherited` | A running program finds no outcome and no failure of an earlier holder | `outcome_over_reset`; `reset_with_scope_only`; `reset_dropped`: a reset is not taken while that of another device of the unit is at work; `drain_failure_kept`: a failure while a reset drains stays |
| `LentIsOpen` | A span is lent exactly while a scope of a running process is open on it or its reset is owed | `span_over_reset` |
| `LentIsPrivate` | Nothing else reaches bytes while they are lent | `lends_unit_storage` |
| `LentIsThere` | A lent reply exists: no message is taken for an answer | `hint_is_answer` |
| `TurnIsAccepted` | The bus is held by an accepted operation, never by a callback | `turn_at_opening` |
| `OneTurnEach` | A waiting client waits for at most one operation of each other client | `fixed_order` |
| `ReuseAfterQuiet` | Storage is used again only when nothing can touch it | `reuse_at_once`, `reuse_native`, `reuse_signal`, `reuse_expiry` |
| `Told` (`Device`) | A program that was refused and waits has a signal on its way once it would be answered | `quiet_unsignaled`, `own_change_awaited` |
| `Recovers` | A device whose reset is owed accepts work again | `abort_forgotten` |
| `Retires` | The storage of an engine given up is used again | none: a witness that `CanReuse` is not too strong |
| `Answered` | An accepted operation is answered, by the timer alone | `bound_from_turn` |
| `Served` | An accepted operation gets its turn, whatever callbacks stay open | `fixed_order_served` |
| `Told` (`Watch`) | When a waiting program's operation would be answered, a signal is on its way | `flag_before_publication`, `cleared_after_look`, `flag_counts`: a count that wraps, `install_owes_nothing`, `told_after_busy_only`, `more_untold`, `loss_not_input`, `cut_untold`: a frame that a loss cuts is dropped and nobody told |
| `Awake` | The host does not sleep through a signal | `bell_cleared_after_run` |
| `Attempts` | The program attempts again | none: it follows from `Told` and the assumptions |
| `ComesToRest` | An incomplete frame wakes nobody | `owes_what_remains` |

A broken configuration names one property, the one its fault is about, and its
row fails if TLC reports another. Several faults have consequences that break
others too: a transfer beside a later operation (`unit_freed_at_timeout`,
`reports_twice`, `reuse_native`, `reuse_at_once`) also fails `OutcomeIsOwn` and
`LentIsPrivate`, `late_reply_kept` also `NothingInherited`, `reset_dropped` also
`LentIsOpen`, `span_over_reset` also `LentIsThere`, and `hint_is_answer` also
`LentIsPrivate`.

**Assumptions of progress**, one specification for each question:

- `SpecProgress` of `Device.tla` (`Recovers`, `Retires`): the host goes on
  running the engine, or on giving it up; time passes; a driver's context
  finishes; an aborted transfer reports in the end; a stream's hardware sends or
  fails; a host that gives the engine up starts no more native work on the
  unit, without which `Retires` fails. Nothing is assumed of a transfer that
  was not aborted, or of a program.
- `SpecTimer` (`Answered`): time passes and its handler runs. Nothing is assumed
  of the hardware.
- `SpecTurns` (`Served`): a bus with no timer on which every transfer reports.
  Nothing is assumed of a program.
- `SpecProgress` of `Watch.tla`: a driver's context that has published finishes;
  the host goes round its loop; a program that can step again and again does
  (strong fairness: a run may return for want of fuel before any step of it, but
  not always).

### Configurations

| Config | Contains | Distinct states |
|---|---|---|
| `Device.cfg` | Both slots, native code, the timer, the engine given up: all safety properties but the three below | 851,538 |
| `Device_nested.cfg` | Slot 1 with the stream, native code: the same properties with nested callbacks | 164,314 |
| `Device_told.cfg` | Slot 1 with the stream, native code: `Told` for both devices | 890,542 |
| `Device_turns.cfg`, `Device_served.cfg` | Both slots and native code, no timer | 17,113 and 4,697 |
| `Device_recovers.cfg`, `Device_retires.cfg`, `Device_answered.cfg` | Slot 1 and native code, the first with the stream | 164,314, 6,656 and 4,309 |
| `Device_deep.cfg`, `Device_recovers_deep.cfg` | `spec-deep`: everything at once; `Recovers` with both slots | 20,840,454 and 851,538 |
| `Watch.cfg`, `Watch_send.cfg`, `Watch_attempts.cfg`, `Watch_rests.cfg` | A reader and a writer; a reader's progress | below 3,000 each |

Operations are not counted, so a configuration covers runs of any length. An
identity is one bit, taken so that nothing old carries it: `IdentitiesSuffice`
says that one is always free. It rests on a client having one timer, whose new
expiry takes the place of an older one not yet handled.

### Executions

A row of `DeviceRuns` or `WatchRuns` gives the model a script of steps with
their answers. The model accepts it whole exactly when `Unfinished` fails, and
the counterexample is exported as a trace in the format of "Exported traces",
its first line the setup, then each step with its parameters.

| Trace | Execution |
|---|---|
| `DeviceRuns_ends_in_a_call` | A holder ended in a fill's callback, just behind the commit, and in a take's callback, with a restart each time |
| `DeviceRuns_ends_at_work` | A holder ended with its operation at the hardware and the other device's behind it, which gets its turn at the old report |
| `DeviceRuns_ends_beside` | An end in a callback while another process has one open, which is closed as if nothing had ended |
| `DeviceRuns_ends_in_nested` | An end while a frame is built inside the callback of a reply: the frame is not sent, an earlier one drains |
| `DeviceRuns_old_work_first` | A timeout, a restart, a start refused as `Busy`, the old completion, a start accepted |
| `DeviceRuns_broken_accepted_early` | The same with the start accepted early: the old report becomes the new operation's reply |
| `DeviceRuns_callback_kept` | A callback kept while the other device and native code use the bus |
| `DeviceRuns_late_report` | A timeout at the hardware while the other device waits, and an expiry left behind that answers nothing |
| `DeviceRuns_ends_twice` | An outcome not taken at an end; a restart and a second end while the reset is at work |
| `DeviceRuns_given_up` | The engine given up with a scope open, a device not quiet and a native operation behind it |
| `WatchRuns_merged_then_loss` | Merged changes, an attempt that takes nothing, a loss with a frame behind it and the start of one in front |
| `WatchRuns_room_grows` | A frame that finds too little room, and room that grows |
| `WatchRuns_signal_between` | A signal between the end of a holder and the watch of the next: neither is told by it |

### What it leaves out

Memory ordering between contexts, which the port's discipline gives: each
context acts whole and in one order. The contents of bytes: the properties
speak of who may reach a storage. Fuel and the order of apps, which `Sched.tla`
has; a reset goes before every step of a program, as mandatory work does, in any
order among resets. An unavailable device has no state of its own: one whose
abort is never confirmed stays `Busy`, safety holds, and `Recovers` assumes it
away; a stream that failed answers `Busy` where the design has an error. Input
that arrives across a reset: `Watch.tla` clears it in one step and has no
property for it, so it is left to a stream's conformance cases. A stream that drops
instead of draining is covered, since `SendFails` during a drain is the same
step as the end of its abort.

### Findings

The two claims hold: quiet replaces the identity of a transfer, and a reset can
be started and forgotten. They need the following, which design sections 13 and
14 state; the broken configuration named shows what happens without it.

- **Quiet of every device is not quiet of the storage.** A host that waits for
  the devices alone can use the storage again under native code's transfer
  (`reuse_native`), so it waits for the units. It must also wait for the context that
  published quiet to set its flag (`reuse_signal`) and for an expiry not yet
  handled (`reuse_expiry`), which a handler cannot publish of itself.
- **A change that the program makes itself** (`own_change_awaited`). A start
  refused inside a callback on the same device, or because an outcome is not
  taken, is useful once the program closes or takes. No signal is owed for it: the
  program knows what it did and tries again itself.
- **A failure behind a reset** (`drain_failure_kept`) ends the drain and leaves
  the device usable: the reset that would discard the failure has passed, and an
  unavailable device would hold the next holder to bytes that were not its own.
- **One report for each start** (`reports_twice`) and **a look at the deadline by
  the timer's handler** (`expiry_trusted`) are obligations of a bus driver and
  of the unit. Without them, quiet does not replace identities.

## The loader model

`Loader.tla` checks what design section 28 promises of a board that is loaded
over its serial port: a firmware that starts in one of two modes, a computer
that gives commands one after another, the lines between them, and a memory that
a cut leaves in doubt. The lines, states and marks are those of
`spec/slot/loader.dl`.

**Shape.** A place in memory is the set of the values that a read may give: one
after an operation that completed, several after a cut. Two programs of one
block and of two stand for an image, and may bring the firmware down; the header's unit reads as either
program's header, erased, or foreign. The wire is two queues in order. A command
loads a program or stops, may be given at any step, and replaces the one before.

| Actions | Who |
|---|---|
| `Start`, `Leave`, `Read`, `Completes` | The board: a start, the reset behind a mark, one line read, one operation of the memory done |
| `Silence`, `Deadline`, `Reports`, `FirmwareFails` | The load mode's time and end; the report at its interval; a program that brings the firmware down each time |
| `Give`, `Hears`, `TimesOut` | The computer: a new command, a line, no answer coming |
| `PowerLost`, `ResetByHand`, `Hangs`, `MemoryFails`, `LineLost`, `Early`, `Late` | The faults, each at any step: a loss of power with the mark kept or lost, the reset button, the watchdog, an operation that fails, a line lost or damaged, a deadline amid a load, an answer that comes after the computer gave up on it |
| `ProgramPrints`, `PeerSends` | A program whose lines look like the firmware's; someone else at the port |

| Property | Says | Broken by |
|---|---|---|
| `NoWriteBesideEngine` | No write while an engine lives | `normal_writes`: the normal mode serves begin |
| `Whole` | What runs is one whole program, and each byte of it reads the same for good | `header_first`: the header written before the image; `end_uncounted`: an end served before the last byte, beside a peer |
| `StaysStopped` | A program whose stop was reported runs only once a load of it has come to write its header | `stop_unsigned`: a stop's success taken from a report without its number; `memory`: a cut leaves anything |
| `ResetIsNormal` | A start after a loss of power or a reset by hand is no load mode | `mark_any_reset`: a mark taken whatever reset the chip |
| `Loaded` | A load whose result was reported had written its header | No seed: checked beside the others |
| `OwnAnswers` | The computer acts on no line that another command caused, and on none of a loader that a program printed | `answer_unsigned`: a loader's line taken without its number compared |
| `EveryCommandEnds` | A command that no later one replaces ends in its result, whatever was before it and whatever fails amid it | `starts_at_begin`: the computer starts over with begin; `result_unheard`: a result taken only while it is waited for; `report_behind_prints`: a report that waits until a program prints nothing |
| `LoadModeEnds` | A load mode that was asked for ends, whoever sends | `deadline_renewed`: a refused frame renews the deadline |

Each fault of the first six rows fails its property alone: with that property left
out, its configuration passes. Two exceptions list fewer properties: `memory` breaks
`Whole` as well, and beside a peer, who has the authority to load, `StaysStopped` and
`Loaded` are not claimed.

**The memory.** The one assumption is design 28's "What a cut can leave", in
`AfterCut`: an operation that completed reads the same for good; one that was cut
leaves each bit it was changing as it was or as the target has it, readable either
way from then on; a bit that already has its target's value is not disturbed. RRAM
that behaved worse would break the model at these points:

- *An erase of an erased unit that is cut leaves other bytes than erased ones.*
  A stopped program comes back: stop A, then stop again or begin B, a reset in the
  erase of the header that is erased already, and the unit reads as A's header over
  A's image, which no data has touched yet (`Loader_broken_memory`).
- *A completed write or erase that later reads otherwise.* `Whole` and
  `StaysStopped` both rest on it, and nothing in the protocol could repair it.
- *A write that disturbs bytes outside its blocks*, such as the header's unit while
  the image is written. The model changes nothing outside the operation's target.

**What it leaves out.** The bytes of a header and an image: a mixture of two is
foreign, or a block that no digest passes. A foreign unit that something else
wrote, whose cut erase happens to read as a header, is therefore not modeled; the
digest judges it. The erase of the image's units, which this memory does not need.
The port neither repeats nor reorders. That a
reported load stays in the slot is not claimed: when several answers came late and the
firmware then fails, frames of the same command that are still on the wire can load its
program once more, and a cut amid that leaves none. The number of tries is unbounded here and
stated by the computer's program. Without a peer, time is not counted, and `Early`
is the deadline at any step; beside one every line takes its time. The peer knows
the present command's number and sends its frames; one that sends requests of its own
gives commands, and can keep the board in load modes for good, as whoever holds the
cable can. The check of a line, the step from the list of ports to a board, and a
line without an end are host tests.

**Progress assumes** that the board and the computer go on, and that a due report goes
out before a program's lines (strong fairness of `Reports`). A program that brings the
firmware down may do so before its report is read; its command then ends with the
header that its load wrote; the computer of the model goes on trying, where design 28
has it stop at the watchdog's opening line.

| Configuration | Distinct states | Time, 8 workers, two checks at a time |
|---|---|---|
| `Loader` (three commands, three faults, a program that prints and one that fails) | 2,354,190 | 23 s |
| `Loader_peer` (one command, one fault, a peer) | 791,573 | 6 s |
| `Loader_progress` (two commands, two faults, a program that fails) | 100,855 | 17 s |
| `Loader_progress_prints` (one command, one fault, a program that prints) | 5,452 | 3 s |
| `Loader_ends` (one command, a peer) | 18,623 | 3 s |
| `Loader_deep` (four commands, four faults) | 20,741,197 | 111 s |
| `Loader_progress_deep` (three commands, two faults) | 426,523 | 73 s |
### Findings of the loader model

Each was answered in design 28 first.

- **A command could not go on** (`starts_at_begin`). The load mode's deadline, the
  watchdog or an end that was carried out leaves no loader of the command's number;
  the computer started over with begin, which only such a loader answers. A late
  answer did the same harm: each later one answered an earlier try. The computer
  starts over with the request, which every start answers.
- **A result went unheard** (`result_unheard`). The end is carried out and the board
  reports, while the computer gave up and waits for another line. The report with the
  number ends the command whatever the computer waits for.
- **The deadline is compared before each line is read**: beside a peer that never
  stops, a deadline looked at only when nothing arrives never comes.
