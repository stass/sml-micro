# DeltaBlue: origin

- **Source**: Are We Fast Yet, the Java port: `DeltaBlue.java`,
  `deltablue/*.java`, and `Vector.java` of its `som` library
  (bench/README.md, source P1).
- **Revision**: `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6`; archive SHA-256
  `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`, as
  design appendix C records.
- **License**: the source files refer to Mario Wolczko's terms, which were
  not read; the owner accepted the port with them unread (bench/README.md,
  DeltaBlue; tracker `deltablue_source_license`). Both files keep the
  source's notice. `Vector.java` is MIT (the SOM authors). Octane's
  `deltablue.js`, which is GPL, was not read.

## What the port changed

- `deltablue.sml`: the classes of constraints are a datatype, unary or
  binary and then of a kind, as the class hierarchy is, and their methods
  are functions that match on it. A constraint has an integer id where the
  original compares references.
- `deltablue.c`: written from the Java port, with a table of functions for
  each class of constraint. A planner owns the variables and constraints
  made with it and frees them at the end of its test.
- Both: a strength is an enumeration with a function to its arithmetic
  value, where the original looks a symbol up in two dictionaries when a
  constraint is made.
- Both: a planner has a flag that is set where the original raises an error
  (a cycle, a required constraint that cannot be satisfied); a test that
  ends with it set has failed. It does not stop the test at once.
- Both: the constraints found when one is removed are sorted by insertion.
  The suite's `sort` raises "not implemented" at its first exchange, so it
  never meets a list out of order.

## Sizes and check value

- Harness: unit iteration, check 224775.
- Problem size: 100 constraints in the chain and 100 pairs of variables in
  the projection, where the suite's configuration has 12,000 and needs more
  than the bench runner's heap of 4 MiB.
- At the suite's 12,000 the C version passes the suite's checks and gives
  383970025, the sum that the relation predicts.
- The suite's own checks are kept. The check value is the sum of the
  projection's second set, which follows from the relation: the first 99
  are 5 i + 2000 and the last, whose source the test set to 5, is 2025.
- Iterations: `iterations` in `deltablue.sml`, the first argument of
  `deltablue.c` (default 1).
- The evaluator, the compiled image and the C version give the check value
  (`make check C=bench-programs`).
