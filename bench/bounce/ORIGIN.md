# Bounce: origin

- **Source**: Are We Fast Yet, `benchmarks/Java/src/Bounce.java`,
  `som/Random.java` and the harness's `Benchmark.java` (bench/README.md,
  source P1).
- **Revision**: `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6`; archive SHA-256
  `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`, as
  design appendix C records.
- **License**: MIT, the notice at the head of `Bounce.java` and
  `Random.java`, which both files keep.

## What the port changed

Under AWFY's rules (`docs/core-language.md`, `docs/guidelines.md`):

- `bounce.sml`: a ball is a record of four `ref`s. The balls are made by
  `Array.tabulate` with a closure, as the original's `Arrays.setAll`, and
  visited by `Array.app` with a closure that counts bounces in a `ref`,
  the guidelines' `forEach` with a captured variable. The random generator
  is a `ref` of its seed; its `& 65535` is `mod 65536` and the original's
  `%` is `mod`, which agree since the operands are never negative, the
  signed integer type having no bit operations. The original's local
  `bounced` is four `let`-bound booleans joined by `orelse`, no cell. A
  ball's four `ref`s are four objects where the original has one (tracker
  `bench_mutable_object_shape`).
- `bounce.c`: written from the Java: a struct per ball, `for` loops (C's
  idiom for the iteration). The balls are a local array of structs, as
  AWFY's C++ port keeps them (`Ball balls[100]` in `bounce.h`): the set's
  C memory rule is that port's ownership, so a run allocates nothing.
- Both: `innerBenchmarkLoop` returns 1331 when every run verifies and -1
  when one does not.

## Sizes and check value

- Harness: unit iteration, check 1331.
- Problem size: AWFY's, 100 balls for 50 steps; 1,331 bounces, the check
  value.
- Inner iterations: `innerIterations` in `bounce.sml`, the first argument
  of `bounce.c` (default 1). AWFY's `rebench.conf` runs 1,500.
- About one second on a host: about 60,000 inner iterations of the native
  C program (32,768 took 0.56 s; macOS, clang 23 at `-O2`). The VM spends
  526,348 fuel per inner iteration (chosen build).

## Check

| Evaluator | VM | C |
|---|---|---|
| 1331 | 1331, the differential runner's every mode and schedule agreeing, and the off-switch builds | 1331, also under ASan and UBSan |
