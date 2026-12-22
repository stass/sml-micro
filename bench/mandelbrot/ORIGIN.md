# Mandelbrot: origin

- **Source**: Are We Fast Yet, `benchmarks/Java/src/Mandelbrot.java` (bench/README.md, source P1).
- **Revision**: `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6`; archive SHA-256
  `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`, as
  design appendix C records.
- **License**: BSD-3-Clause, the Benchmarks Game's, at the head of the source file;
  both files keep the notice.

## What the port changed

- `mandelbrot.sml`: the loops are tail-recursive functions, and what a loop
  assigns is their arguments. The shift of the bitmap's byte goes through
  `U32`, the signed type having no bit operations.
- `mandelbrot.c`: written from the Java, with `for` loops.
- Both: AWFY gives this benchmark its size through the count of inner
  iterations, so one of its iterations is not one of ours, and its Lua and
  JavaScript ports are not run beside it.

## Sizes and check value

- Harness: unit iteration, check 37233.
- Problem size: 50 by 50 points, one of the sizes AWFY verifies; 37,233 is
  its value there. The C version at AWFY's size 750 gives AWFY's 7,201,862.
- Iterations: `iterations` in `mandelbrot.sml`, the first argument of
  `mandelbrot.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
