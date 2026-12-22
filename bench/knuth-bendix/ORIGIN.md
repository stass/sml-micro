# Knuth-Bendix: origin

- **Source**: SML/NJ benchmark suite, `programs/knuth-bendix/main.sml` (bench/README.md, source
  P3).
- **Revision**: `smlnj/benchmarks` commit
  `29ccea598f40f0fbe916457fc512cdb7e9fb0e47`; archive SHA-256
  `755d23aa01de907e60cc955f505d001000499012dad17e5036cd10b3f672ca07`, as
  design appendix C records.
- **License**: BSD-3-Clause, the suite's `LICENSE`, which both files keep
  with the copyright line of the source files.

## What the port changed

- `knuth_bendix.sml`: the original's code, with these changes. A function
  that raises an exception for failure returns an `option`; an exception
  that cannot happen is `General.unreachable ()`. An operator is a nullary
  datatype where the original has a string, since the Basis cannot compare
  strings yet, and the equality of terms is written out. `map` and
  `@` are the Basis's. Matching looks a variable up once, where the original
  tests for it and then looks it up. The function the two kinds of critical pairs share
  is one function. What the measured run does not reach is left out: the
  multiset ordering, the group axioms and the check of the rules completion
  starts from, of which there are none.
- The original prints each rule entered and deleted and the rules found;
  the port takes a checksum of the rules found.
- `knuth_bendix.c`: written from the SML: the same steps give the same
  lists in the same order, but C builds a list onto its tail where the SML
  appends one it built. A term holds its sons in an array. Terms and lists are shared, so a run's
  are taken from blocks and released together.

## Sizes and check value

- Harness: unit iteration, check 7819.
- Problem size: the suite's, the completion of seven axioms of geometry,
  once; the suite runs it 300 times.
- The completion enters 136 rules and keeps 24. The check value is a
  checksum of those.
- Iterations: `iterations` in `knuth_bendix.sml`, the first argument of
  `knuth_bendix.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
