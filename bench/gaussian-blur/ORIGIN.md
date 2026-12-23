# gaussian-blur: origin

- **Source**: ours, the definition of the convolution. Kraken's
  `imaging-gaussian-blur.js` (bench/README.md, source P9) states no license in
  its files, so nothing is taken from it.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `gaussian_blur.sml`: a pixel's four sums are arguments of a tail-recursive
  function over the window; the kernel is a constant, made when the program is
  compiled.
- `gaussian_blur.c`: loops; the kernel is made once, before the first
  iteration. Multiplication and addition are never fused, so that both round
  alike.

## Sizes and check value

- Harness: unit iteration, check 11041.
- Problem size: an image of 20 by 16 pixels of four bytes and a kernel of 5
  by 5.
- The check value is a checksum of the blurred image.
- Iterations: `iterations` in `gaussian_blur.sml`, the first argument of
  `gaussian_blur.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
