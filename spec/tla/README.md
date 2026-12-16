# TLA+ models

This directory holds the TLA+ and PlusCal models of SMLMicro and `run.sh`, the
runner that checks them with TLC. The runner was adapted from the owner's
OpenBDB project. The scheduler/service model and the driver-ownership model
will be added here.

## Running

The runner needs a JVM on `PATH` and the TLA+ tools jar, `tla2tools.jar`. It
looks for the jar at the macOS Toolbox path; set `TLA_TOOLS_JAR` to use another.

```sh
cd spec/tla
./run.sh                    # every row of the table
./run.sh RunnerSmoke        # rows whose module name contains the argument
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
<Module> <config-file> <expectation> <kind>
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
starts. Every `.cfg` file in the directory must appear in the table; the runner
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
