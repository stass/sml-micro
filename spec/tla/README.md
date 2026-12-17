# TLA+ models

This directory holds the TLA+ and PlusCal models of SMLMicro and `run.sh`, the
runner that checks them with TLC. The runner was adapted from the owner's
OpenBDB project. `Sched.tla` is the scheduler model (see "The scheduler
model" below); the ring model and the driver-ownership model will be added
here.

## Running

The runner needs a JVM on `PATH` and the TLA+ tools jar, `tla2tools.jar`. It
looks for the jar at the macOS Toolbox path; set `TLA_TOOLS_JAR` to use another.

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

The runner passes TLC `-deadlock -workers auto -cleanup`. `-deadlock` turns
deadlock checking off: a state with no enabled action is not reported, and a
model that must keep going states that as a temporal property.

## The table of checks

The `CHECKS` table in `run.sh` lists every check, one row each:

```
<Module> <config-file> <expectation> <kind> <when>
```

The expectation is one of:

- `PASS`: TLC finishes with no error.
- `VIOLATION:<Invariant>`: TLC reports exactly this invariant as violated.
- `LIVENESS:<Property>`: TLC reports a violated temporal property. TLC does not
  name the property that failed, so the runner also requires the config to list
  `<Property>` as its only `PROPERTY`. A config that lists none, another one or
  several fails the row. Do not combine a temporal property with `SYMMETRY`.

Any other outcome fails the row: a different invariant, a clean pass, a parse
error. The kind is `plain` for hand-written TLA+ and `pcal` for a PlusCal
model, whose translation the runner regenerates in place before any check
starts. The last column is `always` for a row every run checks (`make spec`,
and so `make gate`) and `deep` for a row too slow for every change: it runs
only when `SPEC_DEEP` is set, which `make spec-deep` does, and the totals line
of any other run counts the deep rows it left out. `SPEC_DEEP` is the one
switch for every slow case: the ownership spec's deep cases read it too.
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

A row that met its expectation is recorded in `.cache/` (ignored by git;
`TLA_CACHE_DIR` moves it) under a hash of the module text after translation,
the config text, the expectation, the tool version and the flags. A later run
with the same inputs reports the row as `CACHED` and does not run TLC. Failures
are never cached, nor is a module that uses `INSTANCE` or extends a
non-standard module. `TLA_NO_CACHE=1` checks every row.

## Logs

Each check has its own state directory and log under a temporary directory
outside the source tree, removed when the run ends. On exit the runner copies
the logs to `${TMPDIR:-/tmp}/smlmicro-tla-logs/<config>.log` (`TLA_LOG_DIR`
moves it), replacing those of the previous run, and prints the path. A cached
row writes no log; rerun it with `TLA_NO_CACHE=1` to get one.

## Reading a counterexample

Open the log of the row. After `Error: Invariant <Name> is violated` TLC prints
the shortest sequence of states that reaches the bad state. Each state names
the action that produced it, with its line in the module, and gives the value
of every variable. The last state is the one that breaks the invariant.

After `Error: Temporal properties were violated` the trace is an infinite
behavior. It ends in `Stuttering` (the system may stop there for ever, which
usually means a missing fairness condition) or in `Back to state N` (it may
repeat the loop from state N for ever).

## The scheduler model

`Sched.tla` states the engine loop of design section 11 (with the clock,
alarm and host contract of section 14) as a transition system, checked by the
`Sched*.cfg` rows of the table. It is the first part of tracker item
`sched_tla_model`; what is left is listed at the end of this section.

**Shape.** The engine's actions are `Settle`, `Poll`, `Select` (the deadline
test, the rule, `GRANT` or a hand-out with its dispatch, round and arming),
the units `Step`, `Cleanup`, `Tranche`/`Release`, `Expire`, `EndHalted`,
`RemoveMark`, and `EndCall`; a turn ends by `TurnEnd` or `YieldEnd` (suffix
`Obs` when it observes) and a run by `Return<reason>`. A phase variable `pc`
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
State invariants: `Conservation`, `NoOverdraw`, `HandOutStraight`,
`StopWithinPoll`, `PollDistance`, `AlarmEarliest`, `CursorPastLast`,
`PeriodCap`. Action properties, evaluated on every step by `StepOK` and
recorded in the ghost `bad`: `EveryUnitPaid`, `MandatoryFirst`,
`MandatoryAnswers`, `HaltedNeverRuns`, `ExpiredHolderNeverRuns`,
`TurnEndCause`, `PollsApart`, `FragmentBound`, `NeedExact`,
`OpportunityCommits`, `ObserveAfterUnit`, `WakeAhead`, `Settled`. Liveness:
`MarksRemoved`, `ExpiryReclaimed`, `AppProgress` (per busy process, not per
app), `SourceProgress` (as `Live...` under their assumptions). `NeedExact`
and `WakeAhead` look across a return: the return records the fuel needed
(`need`) and the wake time, the host may grant exactly the fuel needed, and
a run entered with that grant, or before the wake time, with no host call,
`smlm_stop` or publication since the return and nothing new at its entry
observation (`quiet`, `NothingNew`), must commit the priced unit first, or
find nothing runnable at its first poll. `StopWithinPoll` also requires a
run entered with a stop pending to spend nothing. There is no liveness
property for the stop flag: every run ends with its grant, so "a request
makes the run return" cannot fail; `StopWithinPoll` states the bound.

**Abstractions.** A process holds at most one mark, which is a scope with a
deadline. Due scopes are expired in process order rather than deadline order.
A halt tranche visits one slot. Costs are drawn from small sets per
configuration. The environment's asynchronous actions (tick, stop, alarm,
publication) are taken between runs, before a settling and during a call,
and a stop also after the poll: between a settling and the hand-out the
engine makes no observation, so a tick or publication there is
indistinguishable from one at the start of the call. Safety configs use
`VIEW SafetyView`, which leaves out `act`: no action reads it. The
observation a host endpoint's `post` makes is not modeled (`Change` reads no
clock), and a stale alarm left from an earlier run cannot fire, since the
return disarms atomically.

**Configurations.** The exhaustive ones use small constants (`MAXSTEP` 2,
`POLL` 3, Q 4); the three cases gate G2 lists use the design's constants (16,
32, 128).

**Gate and deep.** The rows marked deep run only under `make spec-deep`.
What makes them large is not one variable or one constant: the
environment's independent choices between and inside runs (a stop request,
`smlm_stop`, a host call changing a pending unit, a publication, the clock)
each multiply the space, and the ghost variables and a bound on the depth
remove too little. The gate rows split the scenarios instead:
`Sched_turns` and `Sched_turns_step` keep the two apps and drop the stop
requests, the host calls, the source and run deadlines; `Sched_scopes_small`
keeps the two apps and drops the stop requests, `smlm_stop` and run
deadlines;
`Sched_host` has the stop requests, `smlm_stop`, the host calls and run
deadlines with one app and no source. What only the deep rows check is
these together with two apps or with a source, and stops and `smlm_stop`
beside scopes and halts. The broken configurations all stay in the gate on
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
| `Sched_scopes.cfg` (deep) | Scopes, expiry, the mandatory queue, the alarm, a halting fault and `smlm_stop`, cleanup in the app's turns |
| `Sched_scopes_small.cfg` | `Sched_scopes.cfg` without run deadlines, stop requests and `smlm_stop`, with grants of 2, a period of 1 and durations of 1 |
| `Sched_host.cfg` | One app with one process and no source: stop requests, `smlm_stop`, host calls changing the pending unit, run deadlines, grants below and above `MAXSTEP` |
| `Sched_grants.cfg` | A cap of 16 supplied by grants of 16 while ordinary service takes one fuel of each: the app and the source still progress |
| `Sched_grants_svccap.cfg` | The same with a service cap of 16 |
| `Sched_deadline.cfg` | A deadline observed at the end of an exhausted grant of 16, tranches of 6 and 4: marks removed, expiry reclaimed |
| `Sched_alarm.cfg` | One alarm shared by the run's deadline and a scope opened in the turn, later and earlier; stops from the alarm only |
| `Sched_progress.cfg` (deep) | The liveness properties: a busy capped app beside a scope holder, one source |
| `Sched_slots.cfg` | `AppProgress` per worker: one app whose two slots are both busy |
| `Sched_sources.cfg` | `SourceProgress` with two sources whose producers may keep publishing, beside a busy process |
| `Sched_broken_<fault>.cfg` | Twenty-five broken configurations: twenty-two faults selected by the constant `Fault` and a duration of zero, each on the constants of a good configuration, each failing the one property its row names. Every safety property and every liveness property has one. Two faults serve twice: `pcur_stuck` fails `CursorPastLast` and, as `slot_passed_over`, `AppProgress`; `observe_every_end` fails `ObserveAfterUnit` and, as `settle_observes`, `OpportunityCommits` (a clock reading between the entry observation and the first poll) |

**Findings.** Where the design was ambiguous, incomplete or wrong for this
model. Section 11, "Progress", says a grant of exactly the fuel needed
commits the unit it was reported for "when no host call came between and
the entry observation takes nothing new", and does not say what "new"
covers. The model reads it as: no record published since the return, no
period boundary crossed and no scope deadline reached (`quiet`,
`NothingNew`), each of which can change the rule's choice. The model also
requires what the sentence leaves implicit: a deadline later than the
clock (else `DEADLINE` comes first) and no stop at the first poll (`STOP`
may return before the unit); and it checks only the fuel needed a `GRANT`
return reports, although every return reports one. Tracker
`sched_nothing_new_undefined`. Against the retired G2
note: its `AlarmEarliest` ("after every unit") is stronger than design 14,
under which a mandatory tranche does not arm, so after an `Expire` inside a
mandatory call the alarm can still hold the run's deadline while a remaining
scope is earlier; no holder runs there and the next hand-out to a turn arms.
The model checks `AlarmEarliest` inside the calls of a turn.

**Remaining** (tracker `sched_tla_model`): witness rows for the liveness
properties, scripted witness configs and exported traces, the pair module
`SchedPair.tla`, G6's churn and cleanup cases, timers as a source, several
marks per process, and the review findings the tracker item lists.

