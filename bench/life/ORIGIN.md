# Life: origin

- **Source**: SML/NJ benchmark suite, `programs/life/main.sml` (bench/README.md, source
  P3).
- **Revision**: `smlnj/benchmarks` commit
  `29ccea598f40f0fbe916457fc512cdb7e9fb0e47`; archive SHA-256
  `755d23aa01de907e60cc955f505d001000499012dad17e5036cd10b3f672ca07`, as
  design appendix C records.
- **License**: BSD-3-Clause, the suite's `LICENSE`, which both files keep
  with the copyright line of the source files.

## What the port changed

- `life.sml`: the original's list functions, kept in place of the Basis's.
  The type of generations is an opaque structure where the original has
  `abstype`, and the equality of cells that `member` needs is written out.
  `@` is the Basis's. The code the measured run does not reach is left out:
  `plot`, `show` and the generation `genB` with what builds it.
- `life.c`: written from the SML: the same lists built in the same order,
  with loops. The gun's table is in order, so it is not sorted. The program shares list tails, so the C version takes
  cells from blocks and releases a run's cells together.

## Sizes and check value

- Harness: unit iteration, check 27271.
- Problem size: 10 generations of the gun; the suite runs 50, which the
  evaluator could not check in the time of a test. The gun and all its
  neighborhoods are the original's.
- The check value is a checksum of the 61 live cells after them, since the
  original prints the cells. An independent program that counts neighbors
  in a table gives the same cells.
- Iterations: `iterations` in `life.sml`, the first argument of
  `life.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
