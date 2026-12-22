# md5: origin

- **Source**: ours, written from RFC 1321's description of the algorithm. RFC
  1321's reference code, which has a license of its own, was not used, nor
  was MLton's `md5.sml`, whose header claims all rights and states no
  license.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `md5.sml`: a digest is an immutable record; the steps of a block are a
  tail-recursive function.
- `md5.c`: a digest is a struct changed in place, the steps a loop.
- Both gather a block's 16 words, padding included, into one array.

## Sizes and check value

- Harness: unit iteration, check 1125158077.
- Problem size: a message of 1,000 bytes, 16 blocks.
- The check value is the first word of the digest, low byte first, read as
  a signed number; Ruby's `Digest::MD5` gives the same digest.
- Iterations: `iterations` in `md5.sml`, the first argument of
  `md5.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
