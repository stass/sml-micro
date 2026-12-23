# dot-product: origin

- **Source**: ours, fixed-point numbers with 15 bits after the point, summed in
  64 bits.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `dot_product.sml`: the sum is an argument of a tail-recursive function.
- `dot_product.c`: a loop.

## Sizes and check value

- Harness: unit iteration, check 55016.
- Problem size: 16 vectors of 64 numbers of 16 bits, 136 products of two
  vectors.
- The check value is a checksum of the products.
- Iterations: `iterations` in `dot_product.sml`, the first argument of
  `dot_product.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
