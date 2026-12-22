# charger: origin

- **Source**: ours, no outside source. The states are the usual ones of a
  lithium cell's charge: precharge, constant current, constant voltage and
  full, with faults that are tried again after a time.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `charger.sml`: the states are a datatype whose constructors carry their
  timers, and a step matches the state with the temperature's fault.
- `charger.c`: the states are an enum with one timer field, and a step is a
  `switch`.

## Sizes and check value

- Harness: unit iteration, check 56230.
- Problem size: 4,000 ticks of a script in which the plug bounces, is loose
  and is pulled, the cell is too hot for a while, and the cell reaches
  full. The timeout and overvoltage faults and the cold one do not occur.
- The check value is a checksum of the state and the voltage at each tick.
- Iterations: `iterations` in `charger.sml`, the first argument of
  `charger.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
