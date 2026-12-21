# Permute: origin

- **Source**: Are We Fast Yet, `benchmarks/Java/src/Permute.java` and the
  harness's `Benchmark.java` (bench/README.md, source P1).
- **Revision**: `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6`; archive SHA-256
  `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`, as
  design appendix C records.
- **License**: MIT, the notice at the head of `Permute.java`, which both
  files keep.

## What the port changed

Under AWFY's rules (`docs/core-language.md`, `docs/guidelines.md`):

- `permute.sml`: the benchmark object is a record of `ref`s (`count`,
  `checksum` and the array `v`, made anew by each run as the original's
  is, by `Array.tabulate`, so no list is built first). The `for` loop is tail recursion. The checksum's `& 65535` is
  `mod 65536`: its operand is never negative, so the two agree, and the
  signed integer type has no bit operations.
- `permute.c`: written from the Java: the fields in a struct, the array
  from `malloc` and freed at the end of each run (the C++ port's no-leak
  rule).
- Both: `innerBenchmarkLoop` returns 720 when every run verifies (checksum
  720, count 8660) and -1 when one does not.

## Sizes and check value

- Harness: unit iteration, check 720.
- Problem size: AWFY's, the permutations of seven elements; 8,660 calls,
  checksum 720, the check value.
- Inner iterations: `innerIterations` in `permute.sml`, the first argument
  of `permute.c` (default 1). AWFY's `rebench.conf` runs 1,000.
- About one second on a host: about 40,000 inner iterations of the native
  C program (32,768 took 0.85 s; macOS, clang 23 at `-O2`). The VM spends
  737,365 fuel per inner iteration (chosen build).

## Check

| Evaluator | VM | C |
|---|---|---|
| 720 | 720, the differential runner's every mode and schedule agreeing, and the off-switch builds | 720, also under ASan and UBSan |
