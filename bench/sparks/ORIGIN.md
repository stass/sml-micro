# sparks: origin

- **Source**: ours, after the fire of https://todbot.com/blog/?p=2063 (its code is CC0): three sparks
  a frame, and every color fades by 3. Only the idea is taken, no code.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `sparks.sml`: tail-recursive functions over flat arrays, as the program was first timed
  on an RP2040.
- `sparks.c`: the same work in `for` loops, with no test of a bound or an overflow.

## Sizes and check value

- Harness: unit iteration, check 48499.
- Problem size: 40 frames; three new sparks a frame, then 768 bytes that fade, one read, one test and
  one write each.
- The check value is a checksum of the 768 bytes of the last picture.
- Iterations: `iterations` in `sparks.sml`, the first argument of
  `sparks.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
