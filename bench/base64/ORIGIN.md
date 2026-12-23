# base64: origin

- **Source**: ours, written from RFC 4648, section 4.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `base64.sml`: the message is a byte string taken apart three bytes at a
  time by a bit pattern; a refused text is `NONE`. The table of what a
  character stands for is a constant, made when the program is compiled.
- `base64.c`: loops over arrays; a refused text is the length -1. The table is
  made once, before the first iteration.
- `base64.sml` joins the message from 256 byte strings of 4 bytes, which
  `base64.c` writes in place.
- Both refuse a text whose length is not a multiple of 4, a character outside
  the alphabet, and bits a padded group has no byte for that are not 0.

## Sizes and check value

- Harness: unit iteration, check 23807.
- Problem size: messages of 1,022, 1,023 and 1,024 bytes, one for each
  length of the padding, written and read back.
- The check value is a checksum of the texts and of the bytes read back;
  Ruby's `Array#pack` writes the same texts.
- Iterations: `iterations` in `base64.sml`, the first argument of
  `base64.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
