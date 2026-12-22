# Crypto: origin

- **Source**: Octane 2.0, `crypto.js`, after Tom Wu's `jsbn`, and
  `BenchmarkSuite.ResetRNG` of `base.js` for its random numbers
  (bench/README.md, source P2).
- **Revision**: `chromium/octane` commit
  `570ad1ccfe86e3eecba0636c8f932ac08edec517`; archive SHA-256
  `c355dd9a37df421826f3d8028d89e8c8b58faa12a49da88fa2641788f9482fe7`, as
  design appendix C records.
- **License**: MIT-style (Tom Wu), with the condition that redistributions
  keep the notice intact, and BSD-3-Clause (V8 authors) for `base.js`; both
  files keep both notices.

## What the port changed

- Both keep the original's algorithms and its digits of 28 bits: products of
  digits from halves (`am3`), the square that doubles products, the division
  that estimates a digit in floating point, Montgomery's reduction, powers
  bit by bit for the public exponent and by windows for the private ones,
  Arcfour for the padding, and decryption by the two factors.
- A digit is a 32 bit word. A number has room for the longest result from the
  start, where a JavaScript array grows.
- The numbers here are never negative, so the sign is left out, with the
  branches that serve it. So is what the benchmark does not reach: the
  classic and Barrett reductions, other radices, quotients, key generation.
- The hexadecimal text is not padded to an even length, and the private
  exponent `d`, which decryption by the factors does not use, is not read.
- A number is read and written in digits of 4 or 8 bits by one pair of
  functions. The hexadecimal text between encryption and decryption is a
  vector of its digits, since the Basis has no strings to index yet, and the
  key is written in words.
- The last step of the inverse modulo 2^28 is one more doubling step in
  arithmetic modulo 2^32, where the original needs products of 48 bits.
- The random generator starts anew in each iteration, so that each encrypts
  alike; the original's goes on. One iteration is an encryption and a
  decryption, which Octane times apart.
- `crypto.c`: numbers are structs on the stack; multiplication and addition
  are never fused, so that the estimates round alike.

## Sizes and check value

- Harness: unit iteration, check 44448.
- Problem size: a key of 384 bits, made for this program from a fixed seed,
  and a text of 35 characters. Octane's key has 1024 bits and its text 111
  characters, which takes the evaluator over 20 seconds.
- The check value is a checksum of the encrypted text's hexadecimal digits,
  given when it decrypts to the text again; Octane checks only the latter.
- With Octane's key and text the evaluator, the compiled image and the C
  version decrypt to the text and agree on the checksum, 58882.
- Iterations: `iterations` in `crypto.sml`, the first argument of `crypto.c`
  (default 1).
- The evaluator, the compiled image and the C version give the check value
  (`make check C=bench-programs`).
