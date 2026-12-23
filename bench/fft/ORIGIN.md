# fft: origin

- **Source**: ours, the radix-2 transform of Cooley and Tukey, decimation in
  time. Kraken's `audio-fft.js` (bench/README.md, source P9) states no license
  in its files, so nothing is taken from it.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `fft.sml`: the passes, the groups of a pass and the pairs of a group are
  tail-recursive functions; the tables of the sine, the cosine and the order
  of the samples are constants, made when the program is compiled.
- `fft.c`: loops; the tables are made once, before the first iteration.
  Multiplication and addition are never fused, so that both round alike.

## Sizes and check value

- Harness: unit iteration, check 35407.
- Problem size: 512 samples, 9 passes over two arrays of 4 KB. Kraken has
  1,024.
- The check value is the mean of the lower half of the frequencies weighted by
  power, in thousandths, cut to an integer. The definition of the transform,
  written apart in Ruby, gives 35407.26.
- Iterations: `iterations` in `fft.sml`, the first argument of
  `fft.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
