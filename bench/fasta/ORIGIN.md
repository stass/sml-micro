# fasta: origin

- **Source**: SunSpider 1.0.2's `string-fasta.js`, contributed by
  Ian Osgood (bench/README.md, source P8).
- **Revision**: `WebKit/WebKit` commit
  `d55388c0286407afebf578ba9f6e320e1056fba0`; the file's SHA-256
  `b790324ca6c5caa25da93638fa0cf9a9014a3764cbf4f04b4ff3babf6999f6dd`,
  as design appendix C records.
- **License**: revised BSD (BSD-3-Clause). The file carries no notice of its
  own, but the Benchmarks Game (source P5) publishes the same program, Ian
  Osgood's `fasta-node-1`, under its license, whose notice both files here
  carry.

## What the port changed

- `fasta.sml`: a table of frequencies is a list of pairs. A line of the
  repeated sequence is a substring, which is a view, or two joined; a random
  one is made from a list of its letters.
- `fasta.c`: written from the JavaScript. A line of the repeated sequence is
  a pointer into it, or two pieces copied into a buffer.
- The source adds up the sizes of the lines only. Both versions take a
  checksum of each line's size and of its first and last letters, so the
  letters drawn there matter to the result.
- Every iteration starts the random numbers anew.

## Sizes and check value

- Harness: unit iteration, check 50611.
- Problem size: `count` is 1, where the source has 7: 200,000 letters of the
  repeated sequence and 8,000 random ones, in lines of 60.
- At `count` 7 the sizes add up to the source's check value, 1,456,000, in
  the evaluator.
- Iterations: `iterations` in `fasta.sml`, the first argument of
  `fasta.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
