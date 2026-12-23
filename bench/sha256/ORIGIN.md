# sha256: origin

- **Source**: ours, written from the description of the algorithm in FIPS
  180-4.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `sha256.sml`: the working variables are an immutable record, the steps of
  a block a tail-recursive function.
- `sha256.c`: the working variables are a struct, the steps a loop.
- Both gather a block's 16 words, padding included, into the schedule.
- `sha256.sml` joins the long message from 250 byte strings of 4 bytes, which
  `sha256.c` writes in place.

## Sizes and check value

- Harness: unit iteration, check -1882045605.
- Problem size: the sample messages, "abc" and one of 56 bytes,
  and a message of 1,000 bytes: 19 blocks.
- The check value is the exclusive or of the first words of the three
  digests, read as a signed number; Ruby's `Digest::SHA256` gives the same.
  Those of the samples are `ba7816bf` and `248d6a61`.
- Iterations: `iterations` in `sha256.sml`, the first argument of
  `sha256.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
