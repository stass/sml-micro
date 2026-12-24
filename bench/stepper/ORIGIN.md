# stepper: origin

- **Source**: ours, the moves of a stepper motor with a ramp of its speed.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `stepper.sml`: written as a C programmer writes it first: `while` loops over
  counters and flags in `ref`s that no other function sees.
- `stepper.c`: the same loops, one of them a function that
  gives the coils through a pointer.

## Sizes and check value

- Harness: unit iteration, check 16766.
- Problem size: 40 moves of 1 to 199 steps, over positions 0 to 199.
- The check value is a checksum of the time of each move and of the coils on at its end.
- Iterations: `iterations` in `stepper.sml`, the first argument of
  `stepper.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
