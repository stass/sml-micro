# Storage: origin

- **Source**: Are We Fast Yet, `benchmarks/Java/src/Storage.java`,
  `som/Random.java` and the harness's `Benchmark.java` (bench/README.md,
  source P1).
- **Revision**: `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6`; archive SHA-256
  `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`, as
  design appendix C records.
- **License**: MIT, the notice at the head of `Storage.java` and
  `Random.java`, which both files keep.

## What the port changed

Under AWFY's rules (`docs/core-language.md`, `docs/guidelines.md`):

- `storage.sml`: the original's `Object[]` tree is a datatype: a leaf is an
  `int array` of as many zero words as the original's array of nulls has
  elements, an inner node an array of four trees built by
  `Array.tabulate` with a closure, as the original's `Arrays.setAll`. The
  random generator is a `ref` of its seed; its `& 65535` is `mod 65536`,
  which agrees since the operand is never negative, the signed integer
  type having no bit operations. `count` and `leafSum` are `ref`s.
- `storage.c`: written from the Java: each array from `calloc`, a leaf's
  pointers null; the tree is freed at the end of each run (the C++ port's
  no-leak rule).
- Both: `innerBenchmarkLoop` returns 22420 when every run verifies (leaf
  sum 22420, count 5461) and -1 when one does not.

## Sizes and check value

- Harness: unit iteration, check 22420.
- Problem size: AWFY's, a tree of depth 7; 5,461 arrays, leaf lengths
  summing to 22420, the check value.
- Inner iterations: `innerIterations` in `storage.sml`, the first argument
  of `storage.c` (default 1). AWFY's `rebench.conf` runs 1,000.
- About one second on a host: about 3,000 inner iterations of the native C
  program (2,048 took 0.65 s; macOS, clang 23 at `-O2`). The VM spends
  532,472 fuel per inner iteration (chosen build).

## Check

| Evaluator | VM | C |
|---|---|---|
| 22420 | 22420 | 22420, also under ASan and UBSan |

The differential runner's checked run, which collects at every
reservation, passes its fuel cap on this program, so only the plain run
gave the VM's value.
