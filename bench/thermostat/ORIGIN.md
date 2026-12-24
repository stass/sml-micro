# thermostat: origin

- **Source**: ours, a heater with a rest between two changes of its state.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `thermostat.sml`: written as a C programmer writes it first: `while` loops over
  counters and flags in `ref`s that no other function sees.
- `thermostat.c`: the same loops; `div` rounds toward minus infinity by a function.

## Sizes and check value

- Harness: unit iteration, check 2629072.
- Problem size: 1,440 minutes of 6 readings.
- The check value is a checksum of the coldest and the warmest reading and the minutes of
  heat, and the times the heater came on.
- Iterations: `iterations` in `thermostat.sml`, the first argument of
  `thermostat.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
