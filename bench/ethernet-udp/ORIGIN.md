# ethernet-udp: origin

- **Source**: ours, after the header layouts of RFC 791 (IPv4) and RFC 768
  (UDP) and the checksum of RFC 1071; no code of an RFC is copied. The frames
  are made by the program from a fixed seed, with addresses from the ranges
  set aside for documentation.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `ethernet_udp.sml`: each header is one bit pattern, which tests the fixed
  fields and the lengths and cuts the payload as a view; later clauses name
  the reason a header was refused. An answer is one heap build around an IPv4
  header built twice in a region, first with a checksum of 0 to take its sum.
  An address is a datatype, passed as one word: a call takes 12 words at most.
- `ethernet_udp.c`: a frame is a struct with an array, its fields are read
  and written at byte offsets with range tests before them, and every answer
  goes to one buffer.
- Both settle each layer before the next, in the same order. Ethernet: too
  short, another station, another type. IPv4: too short, another type,
  another station, a length that cannot be true, a wrong checksum. UDP: too
  short, another port, a length that cannot be true, a wrong checksum.
- The C version holds frames and answers of at most 256 bytes and aborts on a
  longer one, which the benchmark never makes; the SMLMicro version has no
  such limit.

## Sizes and check value

- Harness: unit iteration, check -1338597408.
- Problem size: 18 frames of 10 to 215 bytes, taken 10 times. Nine are
  answered in each pass, one of them without a UDP checksum and two with IPv4
  options. The others end inside the Ethernet or the IPv4 header, are for
  another station, are ARP or TCP, claim more bytes than the frame has or
  fewer than a UDP header, or fail the IPv4 or the UDP checksum.
- The check value is a checksum of the bytes of the answers and of the
  reasons for the refusals. `tcpdump` finds both checksums right in the sound
  frames and in their answers.
- Iterations: `iterations` in `ethernet_udp.sml`, the first argument of
  `ethernet_udp.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
