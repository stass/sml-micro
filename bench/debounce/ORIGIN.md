# debounce: origin

- **Source**: ours, the presses of a button counted from its noisy level.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `debounce.sml`: written as a C programmer writes it first: `while` loops over
  counters and flags in `ref`s that no other function sees.
- `debounce.c`: the same loop.

## Sizes and check value

- Harness: unit iteration, check 20081120.
- Problem size: 4,000 samples, 20 presses of 20 to 115 samples of the finger.
- The check value is the presses times 100 and the long ones, times 10,000, and the samples
  the button was held for.
- Iterations: `iterations` in `debounce.sml`, the first argument of
  `debounce.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
