# Boyer: origin

- **Source**: the SML/NJ benchmark suite's `programs/boyer`: `terms.sml`,
  `rules.sml`, `boyer.sml` and `main.sml` (bench/README.md, source P3),
  after the Gabriel Lisp benchmarks.
- **Revision**: `smlnj/benchmarks` commit
  `29ccea598f40f0fbe916457fc512cdb7e9fb0e47`; archive SHA-256
  `755d23aa01de907e60cc955f505d001000499012dad17e5036cd10b3f672ca07`, as
  design appendix C records.
- **License**: BSD-3-Clause, the suite's `LICENSE`, which both files keep
  with the copyright line of the source files.

## What the port changed

- `boyer.sml`: the original's code, with these changes. Its exceptions
  `failure` and `Unify` are options. A function symbol is a numbered constant
  where the original has a string, since the Basis cannot compare strings
  yet. The equality of terms is written out: two heads are the same when
  their symbols are, where the original's equality compares the string and
  the reference. The table of heads is made by `main` and passed along.
- A rule is written as its two sides, where the original writes a term
  headed by `equal`, which it takes apart. The 106 rules are the original's,
  in its order.
- The term that is no conditional is not printed.
- `boyer.c`: written from the SML: the same terms, rewritten in the same
  order. A term holds its arguments in an array. Terms are shared, so those
  of a run are taken from blocks and released together.

## Sizes and check value

- Harness: unit iteration, check 27745.
- Problem size: the suite's proposition, once; the suite checks it 1300
  times. The rules are made once, before the first iteration, as the suite
  makes them before its loop.
- The original drops the answer. The port returns the number of symbols and
  variables of the rewritten proposition when it is found a tautology.
- Iterations: `iterations` in `boyer.sml`, the first argument of `boyer.c`
  (default 1).
- The evaluator, the compiled image and the C version give the check value
  (`make check C=bench-programs`).
