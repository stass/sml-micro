# ripples: origin

- **Source**: ours, the wave equation by differences.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `ripples.sml`: tail-recursive functions over flat arrays, as the program was first timed
  on an RP2040.
- `ripples.c`: the same work in `for` loops, with no test of a bound or an overflow.

## Sizes and check value

- Harness: unit iteration, check 37203.
- Problem size: 40 frames; a panel of 16 by 16 lights; a light reads five 16-bit levels and writes one,
  then reads two and writes three bytes.
- The check value is a checksum of the 768 bytes of the last picture.
- Iterations: `iterations` in `ripples.sml`, the first argument of
  `ripples.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
