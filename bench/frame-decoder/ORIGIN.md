# frame-decoder: origin

- **Source**: ours, after the HDLC-like framing of RFC 1662 (flag and escape
  bytes, the 16-bit check sequence by table), whose text it was written from;
  no code of the RFC is copied.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `frame_decoder.sml`: the decoder is a record of `ref`s and a byte array,
  and answers each byte with an event, a datatype. The table of the check
  sequence is a vector computed at build time.
- `frame_decoder.c`: the decoder is a struct, an event an enum. The table
  is computed on first use.

## Sizes and check value

- Harness: unit iteration, check 40603.
- Problem size: a line of 13 frames of 16 to 100 bytes and the start of one
  broken off, decoded 10 times. In each pass 11 frames are accepted, one
  fails its check and one is too long.
- The check value is a checksum of the events and the frames' bytes. The
  check sequence's table form gives 0x906E for "123456789", its published
  check value.
- Iterations: `iterations` in `frame_decoder.sml`, the first argument of
  `frame_decoder.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
