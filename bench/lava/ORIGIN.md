# lava: origin

- **Source**: ours, with no outside source.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `lava.sml`: tail-recursive functions over flat arrays, as the program was first timed
  on an RP2040.
- `lava.c`: the same work in `for` loops, with no test of a bound or an overflow.

## Sizes and check value

- Harness: unit iteration, check 49965.
- Problem size: 40 frames; a panel of 16 by 16 lights; three divisions a light, and its color, three
  bytes of a table of `bytes`.
- The check value is a checksum of the 768 bytes of the last picture.
- Iterations: `iterations` in `lava.sml`, the first argument of
  `lava.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
