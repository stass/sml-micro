# fir: origin

- **Source**: ours, the definition of the filter, in fixed-point numbers with 15
  bits after the point, summed in 64 bits.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `fir.sml`: the coefficients are a constant, made when the program is
  compiled; an output's sum is an argument of a tail-recursive function.
- `fir.c`: the coefficients are made once, before the first iteration; loops.

## Sizes and check value

- Harness: unit iteration, check 49093.
- Problem size: 512 samples in blocks of 64, 32 coefficients.
- The check value is a checksum of the output.
- Iterations: `iterations` in `fir.sml`, the first argument of
  `fir.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
