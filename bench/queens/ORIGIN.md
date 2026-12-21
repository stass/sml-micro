# Queens: origin

- **Source**: Are We Fast Yet, `benchmarks/Java/src/Queens.java` and the
  harness's `Benchmark.java` (bench/README.md, source P1).
- **Revision**: `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6`; archive SHA-256
  `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`, as
  design appendix C records.
- **License**: MIT, the notice at the head of `Queens.java`, which both
  files keep.

## What the port changed

Under AWFY's rules (`docs/core-language.md`, `docs/guidelines.md`):

- `queens.sml`: the benchmark object is a record of `ref`s: the four
  arrays, replaced by new ones on each solve as the original's are, and
  `count` and `checksum`. The `for` loop with an early `return` is a tail
  recursive `tryRow`. The checksum's `& 65535` is `mod 65536`: its operand
  is never negative, so the two agree, and the signed integer type has no
  bit operations.
- `queens.c`: written from the Java: the object's fields in a struct, each
  solve's four arrays from `malloc` and freed after it (the C++ port's
  no-leak rule).
- Both: `innerBenchmarkLoop` returns 20884, the checksum, when every run
  verifies (result true, count 1130, checksum 20884) and -1 when one does
  not.

## Sizes and check value

- Harness: unit iteration, check 20884.
- Problem size: AWFY's, eight queens solved ten times per run; 1,130 calls
  of `placeQueen`, checksum 20884, the check value.
- Inner iterations: `innerIterations` in `queens.sml`, the first argument
  of `queens.c` (default 1). AWFY's `rebench.conf` runs 1,000.
- About one second on a host: about 100,000 inner iterations of the native
  C program (65,536 took 0.68 s; macOS, clang 23 at `-O2`). The VM spends
  408,624 fuel per inner iteration (chosen build).

## Check

| Evaluator | VM | C |
|---|---|---|
| 20884 | 20884, the differential runner's every mode and schedule agreeing, and the off-switch builds | 20884, also under ASan and UBSan |
