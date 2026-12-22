# mpuz: origin

- **Source**: MLton, `benchmark/tests/mpuz.sml` (bench/README.md, source
  P4).
- **Revision**: `MLton/mlton` commit
  `4906345074e3d1c494c6772ca60a0acbcb31493e`; archive SHA-256
  `62c50ee509a0b122121ca1c7fb3b44ef90806a61695b652f8d0c2b7846f64f36`, as
  design appendix C records.
- **License**: HPND, MLton's `LICENSE`, which both files keep.

## What the port changed

- `mpuz.sml`: the original's code. A row is a vector of characters where
  the original has a string, since the Basis has no `String.sub` yet. A
  solution adds its letters' values, read as one decimal number, to the
  result where the original prints them.
- `mpuz.c`: written from the SML; the continuation passed to the loop over
  the ten values is that loop's body.

## Sizes and check value

- Harness: unit iteration, check 2841.
- Problem size: a puzzle of our own with 5 letters, 14 * 82 = 1148 with
  rows 028 and 112, so 30,240 assignments; the original's has 10 letters
  and 3,628,800, too long for the evaluator. The C version run on the
  original's puzzle gives its one solution, as the source states it.
- 2841 is the values 0, 2, 8, 4 and 1 of E, D, C, B and A in the one solution.
- Iterations: `iterations` in `mpuz.sml`, the first argument of
  `mpuz.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
