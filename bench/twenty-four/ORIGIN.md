# twenty-four: origin

- **Source**: SML/NJ benchmark suite, `twenty-four.sml` and `main.sml` of
  `programs/twenty-four` (bench/README.md, source
  P3).
- **Revision**: `smlnj/benchmarks` commit
  `29ccea598f40f0fbe916457fc512cdb7e9fb0e47`; archive SHA-256
  `755d23aa01de907e60cc955f505d001000499012dad17e5036cd10b3f672ca07`, as
  design appendix C records.
- **License**: BSD-3-Clause, the suite's `LICENSE`, which both files keep
  with the copyright line of the source files.

## What the port changed

- `twenty_four.sml`: the original's code. The two branches that raise an
  exception cannot be reached, so they are `General.unreachable ()`. The
  functions that print a solution are left out.
- `twenty_four.c`: a function that takes a success and a failure
  continuation becomes a generator that calls a visitor, a function pointer
  with the values it captured, once for each result; returning takes the
  place of resuming. Both build the same expressions in the same order and
  evaluate each. Hands and permutations are arrays and slices of them where
  the original conses lists. An expression is freed after its visit.

## Sizes and check value

- Harness: unit iteration, check 44.
- Problem size: one hand, 4, 7, 8 and 8, whose 44 solutions the suite's own
  test checks. The suite's measured run solves the 715 hands of cards 1 to
  10, 250 times.
- Iterations: `iterations` in `twenty_four.sml`, the first argument of
  `twenty_four.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
