# flames: origin

- **Source**: ours, with no outside source.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `flames.sml`: tail-recursive functions over flat arrays, as the program was first timed
  on an RP2040.
- `flames.c`: the same work in `for` loops, with no test of a bound or an overflow.

## Sizes and check value

- Harness: unit iteration, check 48230.
- Problem size: 40 frames; a panel of 16 by 16 lights; a light reads three neighbors of the row below and
  then its color, three bytes of a table of `bytes`.
- The check value is a checksum of the 768 bytes of the last picture.
- Iterations: `iterations` in `flames.sml`, the first argument of
  `flames.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
