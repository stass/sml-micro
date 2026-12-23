# aes: origin

- **Source**: ours, written from FIPS 197 with the usual table of words for a
  round, and the same table rotated for the other bytes of a column.
  Kraken's AES test (bench/README.md, source P9) states no license in its
  file, so nothing is taken from it.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `aes.sml`: the state is four arguments of a tail-recursive function; the
  tables are constants, made when the program is compiled.
- `aes.c`: the state is four variables of a loop; the tables are made once,
  before the first iteration.
- Both decrypt with the function that encrypts, on the columns in another
  order, with unmixed keys and the inverse tables.

## Sizes and check value

- Harness: unit iteration, check 293358924.
- Problem size: the keys of 128, 192 and 256 bits of the standard's examples,
  each expanded for both directions; 8 blocks encrypted and 8 decrypted with
  each. The tables take 4 KB.
- The check value is the exclusive or of the first words of the sample block
  encrypted 8 times over with each key, read as a signed number; OpenSSL gives
  the same, and after one encryption the ciphertexts of the standard.
- Iterations: `iterations` in `aes.sml`, the first argument of
  `aes.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
