# psdes-random: origin

- **Source**: MLton, `benchmark/tests/psdes-random.sml` (bench/README.md, source
  P4).
- **Revision**: `MLton/mlton` commit
  `4906345074e3d1c494c6772ca60a0acbcb31493e`; archive SHA-256
  `62c50ee509a0b122121ca1c7fb3b44ef90806a61695b652f8d0c2b7846f64f36`, as
  design appendix C records.
- **License**: HPND, MLton's `LICENSE`, which both files keep.

## What the port changed

- `psdes_random.sml`: the original's code. Its `open Word32` is qualified
  names; a word is `U32`'s. The sum is returned where the original compares
  it with a constant and raises an exception.
- `psdes_random.c`: written from the SML; the fold over the four rounds is
  a loop, and the generator's three refs are a struct.

## Sizes and check value

- Harness: unit iteration, check 329601077.
- Problem size: the first 5,000 numbers; the original adds 150,000,000. The
  C version run at that size gives the original's constant, 0x132B1B67.
- The check value is the 32-bit sum, read as a signed number.
- Iterations: `iterations` in `psdes_random.sml`, the first argument of
  `psdes_random.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
