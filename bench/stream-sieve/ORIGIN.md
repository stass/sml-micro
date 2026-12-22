# stream-sieve: origin

- **Source**: SML/NJ benchmark suite, `main.sml`, `sieve.sml` and `streams.sml` of
  `programs/stream-sieve` (bench/README.md, source
  P3).
- **Revision**: `smlnj/benchmarks` commit
  `29ccea598f40f0fbe916457fc512cdb7e9fb0e47`; archive SHA-256
  `755d23aa01de907e60cc955f505d001000499012dad17e5036cd10b3f672ca07`, as
  design appendix C records.
- **License**: BSD-3-Clause, the suite's `LICENSE`, which both files keep
  with the copyright line of the source files.

## What the port changed

- `stream_sieve.sml`: `primes` is a function of `()`: a top-level value is
  computed at build time and cannot hold a closure over a local. `get`
  keeps no test for a negative index, which no caller gives, and `take`,
  which only the suite's test uses, is left out.
- `stream_sieve.c`: written from the SML: a stream is a record of its first
  element and a closure, a function pointer with the values it captured.
  Closures share streams, so a run's streams are released together.

## Sizes and check value

- Harness: unit iteration, check 877.
- Problem size: the prime at index 150; the suite takes index 20,000. The
  calls nest as deep as the primes found so far, which the stack the bench
  runner gives a process, 64 KiB, bounds.
- 877 is the 151st prime.
- Iterations: `iterations` in `stream_sieve.sml`, the first argument of
  `stream_sieve.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
