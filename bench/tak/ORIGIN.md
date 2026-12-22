# Tak: origin

- **Source**: MLton's benchmark program `benchmark/tests/tak.sml`
  (bench/README.md, source P4).
- **Revision**: `MLton/mlton` commit `4906345074e3d1c494c6772ca60a0acbcb31493e`;
  archive SHA-256 `62c50ee509a0b122121ca1c7fb3b44ef90806a61695b652f8d0c2b7846f64f36`,
  as design appendix C records.
- **License**: HPND, MLton's `LICENSE` at that commit. `tak.sml` carries no
  notice of its own, so both files carry the notice of MLton's `LICENSE`.

## What the port changed

- `tak.sml`: `Main.doit n` raises `Fail "bug"` when a run does not give 22;
  SMLMicro has no exceptions, so `doit` returns the first result that is
  not 22, and 22 when every run gives it. `main ()` runs `doit` on the
  constant `iterations`. The function `tak` is unchanged.
- `tak.c`: written from the SML: the same function, the same loop, the
  iteration count from the command line; it prints the value `doit`
  returns and exits 1 when it is not 22. The arguments are `volatile`
  variables, read by every iteration, so the compiler cannot make one call
  of the pure function serve the whole loop.

## Sizes and check value

- Harness: unit iteration, check 22.
- Problem size: `tak (33, 22, 11)`, MLton's, which makes 650,352,389 calls
  and returns 22, the check value.
- Iterations: `iterations` in `tak.sml`, the first argument of `tak.c`
  (default 1). MLton's program takes the count from its driver.
- About one second on a host: 1 iteration of the native C program (macOS,
  clang 23 at `-O2`, about 1.0 to 1.3 s).

## Check

The evaluator takes too long at MLton's size, and the differential test
runner caps a run below its fuel. `make check C=bench-programs` runs all
three at (23, 22, 12), whose value is 22 too. The same program was also
checked at other arguments, the function and the loop unchanged:

| Arguments | Calls | Check value | Evaluator | VM (fuel) | C |
|---|---|---|---|---|---|
| (18, 12, 6) | 63,609 | 7 | 7 | 7 (1,033,668), every mode and schedule agreeing | 7 |
| (23, 22, 12) | 180,637 | 22 | 22 | 22, on the bench runner | 22 |
| (24, 16, 8) | 2,493,349 | 9 | 9 | 9 (40,516,943) | 9 |
| (33, 22, 11) | 650,352,389 | 22 | not run | 22 (8,454,581,075), on the bench runner | 22 |
