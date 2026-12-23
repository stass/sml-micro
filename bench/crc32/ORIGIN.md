# crc32: origin

- **Source**: ours, the reflected form of the polynomial of IEEE 802.3, one
  byte at a time by a table of 256 words.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `crc32.sml`: the table is a constant, made when the program is compiled.
- `crc32.c`: the table is made once, before the first iteration.

## Sizes and check value

- Harness: unit iteration, check -155409840.
- Problem size: a buffer of 4,096 bytes from a linear congruential generator,
  checked twice, the second time in pieces of 1 to 64 bytes.
- The check value is the check of the buffer, read as a signed number;
  Ruby's `Zlib.crc32` gives the same.
- Iterations: `iterations` in `crc32.sml`, the first argument of
  `crc32.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
