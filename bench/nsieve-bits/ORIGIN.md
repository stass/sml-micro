# nsieve-bits: origin

- **Source**: ours, the sieve of Eratosthenes over bits. SunSpider's
  `bitops-nsieve-bits.js` (bench/README.md, source P8) has the same subject;
  its file states no license, so nothing is taken from it.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `nsieve_bits.sml`: two tail-recursive functions over an array of words.
- `nsieve_bits.c`: two loops.

## Sizes and check value

- Harness: unit iteration, check 4203.
- Problem size: the numbers below 40,000, an array of 5,000 bytes.
  SunSpider has 160,000.
- The check value is the number of primes below 40,000.
- Iterations: `iterations` in `nsieve_bits.sml`, the first argument of
  `nsieve_bits.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
