# fannkuch: origin

- **Source**: SML/NJ benchmark suite, `programs/fannkuch/main.sml` (bench/README.md, source
  P3), which its README calls a port of the Benchmarks Game's OCaml
  program.
- **Revision**: `smlnj/benchmarks` commit
  `29ccea598f40f0fbe916457fc512cdb7e9fb0e47`; archive SHA-256
  `755d23aa01de907e60cc955f505d001000499012dad17e5036cd10b3f672ca07`, as
  design appendix C records.
- **License**: BSD-3-Clause, the suite's `LICENSE`, which both files keep
  with the copyright line of the source files.

## What the port changed

- `fannkuch.sml`: the original's code, its loop's two local functions named.
  `Word.andb (Word.fromInt nPerm, 0w1) = 0w0` is `nPerm mod 2 = 0`, since
  `int` has no bit operations and `nPerm` is never negative.
- `fannkuch.c`: written from the SML; its arrays are on the stack.
- Both: the checksum and the most flips, which the original prints, are one
  number, the first times 1,000 plus the second.

## Sizes and check value

- Harness: unit iteration, check 228016.
- Problem size: `fannkuch 7`, the suite's test size, whose `ANSWER` file
  gives the checksum 228 and 16 flips. The suite's measured size, 11, takes
  thousands of times the work.
- The C version at size 10 gives 73196 and 38, the Benchmarks Game's
  published result.
- Iterations: `iterations` in `fannkuch.sml`, the first argument of
  `fannkuch.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
