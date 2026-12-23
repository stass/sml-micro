# sha1: origin

- **Source**: SunSpider 1.0.2, `crypto-sha1.js` (bench/README.md, source
  P8), by Paul Johnston.
- **Revision**: `WebKit/WebKit` commit
  `d55388c0286407afebf578ba9f6e320e1056fba0`; file SHA-256
  `967f4dda44c6225118cdaaca3fdf4302c12b0ea44ecf553470ffc8b4b6bc1aa1`.
- **License**: BSD-3-Clause. The head of the source says "Distributed under
  the BSD License"; the terms are those of its author's site,
  `http://pajhome.org.uk/site/legal.html` (SHA-256
  `2f5fb66a6a44fd8f1cb1dd30a103d71e331bfc2b8b11f88d82d88ee0b7fdc5cc`).
  Both files keep the notice and the terms.

## What the port changed

- `sha1.sml`: a digest is an immutable record, and the steps of a block are
  a tail-recursive function. `sha1.c`: a struct changed in place and loops.
- Both take the message as bytes and gather a block's 16 words, padding
  included, into the schedule; the original first turns the whole text into
  an array of words. They extend the schedule in a pass before the steps;
  the original does it in the steps.
- `sha1.sml` makes a new byte string at each doubling of the text,
  `sha1.c` doubles it in place.
- Both add 32-bit words directly, where the original adds halves of 16 bits
  to stay exact in JavaScript's numbers.
- The digest is not written as hexadecimal text.

## Sizes and check value

- Harness: unit iteration, check 623170148.
- Problem size: the original's text, the prologue of Romeo and Juliet
  doubled 4 times: 10,064 bytes, 158 blocks.
- The check value is the first word of the digest, `2524d264`, read as a
  signed number. The original expects the digest
  `2524d264def74cce2498bf112bedf00e6c0b796d`, and Ruby's `Digest::SHA1` gives
  the same.
- Iterations: `iterations` in `sha1.sml`, the first argument of
  `sha1.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
