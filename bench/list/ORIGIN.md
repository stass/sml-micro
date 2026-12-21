# List: origin

- **Source**: Are We Fast Yet, `benchmarks/Java/src/List.java` and the
  harness's `Benchmark.java` (bench/README.md, source P1).
- **Revision**: `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6`; archive SHA-256
  `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`, as
  design appendix C records.
- **License**: MIT, the notice at the head of `List.java`, which both files
  keep.

## What the port changed

Under AWFY's rules (`docs/core-language.md`, `docs/guidelines.md`):

- `list.sml`: the nullable `Element` is an `element option`; an element is
  a record of its value and its next. `sum` and `length` are methods of a
  non-null element, so they match on its `next`. `isShorterThan`'s loop
  is tail recursion over the two options. Where the original takes the
  next of a list that would be null, a null pointer exception, the port
  ends the process with `General.unreachable ()`; a correct run never
  does. `takCount` is a `ref` passed along.
- `list.c`: written from the Java: a struct per element from `malloc`; the
  three lists a run makes are freed at its end, since `tak` only shares
  them (the C++ port's no-leak rule).
- Both: `innerBenchmarkLoop` returns 65 when every run verifies (65, tak
  count 2809) and -1 when one does not.

## Sizes and check value

- Harness: unit iteration, check 65.
- Problem size: AWFY's, lists of 15, 10 and 6; 2,809 calls of `tak`, and
  the result's length plus its sum is 65, the check value.
- Inner iterations: `innerIterations` in `list.sml`, the first argument of
  `list.c` (default 1). AWFY's `rebench.conf` runs 1,500.
- About one second on a host: about 60,000 inner iterations of the native
  C program (32,768 took 0.55 s; macOS, clang 23 at `-O2`). The VM spends
  625,007 fuel per inner iteration (chosen build).

## Check

| Evaluator | VM | C |
|---|---|---|
| 65 | 65, the differential runner's every mode and schedule agreeing, and the off-switch builds | 65, also under ASan and UBSan |
