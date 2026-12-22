# Sieve: origin

- **Source**: Are We Fast Yet, `benchmarks/Java/src/Sieve.java` (bench/README.md, source P1).
- **Revision**: `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6`; archive SHA-256
  `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`, as
  design appendix C records.
- **License**: MIT, the notice at the head of the source file, which both files keep.

## What the port changed

- `sieve.sml`: the loops are tail-recursive functions. The flags are
  an array on the heap, as the original's are.
- `sieve.c`: written from the Java; the flags are on the stack.
- A flag takes a word in the SMLMicro array and a byte in C's.

## Sizes and check value

- Harness: unit iteration, check 669.
- Problem size: AWFY's, 5,000 flags; 669 is its check value.
- Iterations: `iterations` in `sieve.sml`, the first argument of
  `sieve.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
