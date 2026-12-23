# dft: origin

- **Source**: ours, the definition of the transform. Kraken's `audio-dft.js`
  (bench/README.md, source P9) states no license in its files, so nothing is
  taken from it.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `dft.sml`: a frequency's sums are arguments of a tail-recursive function;
  the tables of the sine and cosine are constants, made when the program is
  compiled.
- `dft.c`: loops; the tables are made once, before the first iteration.
  Multiplication and addition are never fused, so that both round alike.

## Sizes and check value

- Harness: unit iteration, check 9119.
- Problem size: 128 samples, 64 frequencies: 8,192 samples weighed twice.
- The check value is the mean frequency weighted by power, in thousandths, cut
  to an integer. A transform written apart in Ruby gives 9119.35.
- Iterations: `iterations` in `dft.sml`, the first argument of
  `dft.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
