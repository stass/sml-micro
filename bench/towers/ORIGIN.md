# Towers: origin

- **Source**: Are We Fast Yet, `benchmarks/Java/src/Towers.java` and the
  harness's `Benchmark.java` (bench/README.md, source P1).
- **Revision**: `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6`; archive SHA-256
  `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`, as
  design appendix C records.
- **License**: MIT, the notice at the head of `Towers.java`, which both
  files keep.

## What the port changed

Under AWFY's rules (`docs/core-language.md`, `docs/guidelines.md`):

- `towers.sml`: the disk object is a record whose mutable `next` is a
  `ref` of a `disk option` (null is `NONE`); the benchmark's fields `piles`
  and `movesDone` are a record of an array and a `ref`. The two
  `RuntimeException`s, which a correct run never throws, are
  `General.unreachable ()`, which ends the process with a fault. Loops are
  tail recursion.
- `towers.c`: written from the Java: a struct per disk from `malloc`, the
  benchmark's fields in a struct, `abort ()` for the exceptions. The C++
  port's memory rule (no leaks) is kept by freeing the disks at the end of
  each run.
- Both: `innerBenchmarkLoop` returns 8191 when every run verifies and -1
  when one does not, instead of a boolean, so a runner reads the check
  value as the program's scalar result.

## Sizes and check value

- Harness: unit iteration, check 8191.
- Problem size: AWFY's, 13 disks; 8,191 moves, the check value.
- Inner iterations: `innerIterations` in `towers.sml`, the first argument
  of `towers.c` (default 1). AWFY's `rebench.conf` runs 600.
- About one second on a host: about 40,000 inner iterations of the native
  C program (32,768 took 0.80 s; macOS, clang 23 at `-O2`). The VM spends
  1,015,655 fuel per inner iteration (chosen build).

## Check

| Evaluator | VM | C |
|---|---|---|
| 8191 | 8191, the differential runner's every mode and schedule agreeing, and the off-switch builds | 8191, also under ASan and UBSan |
