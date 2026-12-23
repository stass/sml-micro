# oscillator: origin

- **Source**: ours, a phase that moves through a table of one wave, with values
  between two entries on the line that joins them. Kraken's
  `audio-oscillator.js` (bench/README.md, source P9) states no license in its
  files, so nothing is taken from it.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `oscillator.sml`: an oscillator is a record with its phase in a `ref`; the
  wave is a constant, made when the program is compiled.
- `oscillator.c`: an oscillator is a struct; the wave is made once, before the
  first iteration. Multiplication and addition are never fused, so that both
  round alike.

## Sizes and check value

- Harness: unit iteration, check 1433752.
- Problem size: 4 buffers of 512 samples, each of a tone and its third
  harmonic; a buffer takes 4 KB, the wave 2 KB.
- The check value is the sum of the samples' absolute values in thousandths,
  cut to an integer.
- Iterations: `iterations` in `oscillator.sml`, the first argument of
  `oscillator.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
