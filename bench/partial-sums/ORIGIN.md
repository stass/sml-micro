# partial-sums: origin

- **Source**: SunSpider 1.0.2's `math-partial-sums.js`, contributed by
  Isaac Gouy (bench/README.md, source P8).
- **Revision**: `WebKit/WebKit` commit
  `d55388c0286407afebf578ba9f6e320e1056fba0`; the file's SHA-256
  `3c0cca9004d6e1d1c651addeaaf59dad90e7df15973eca7c8948dd3d758c7d0c`,
  as design appendix C records.
- **License**: taken to be revised BSD (BSD-3-Clause). The file carries no
  notice of its own; it names the Computer Language Shootout, now the
  Benchmarks Game (source P5), whose license page names that project and Isaac
  Gouy as a holder. The site no longer lists the program, so that is not read
  from the site itself (tracker `shootout_program_licenses`). Both files here
  carry the Benchmarks Game's notice.

## What the port changed

- `partial_sums.sml`: the loop is a tail-recursive function with a sum for
  each series.
- `partial_sums.c`: written from the JavaScript; the sums are a struct. The
  number of terms is `volatile`, so that the compiler cannot make one run
  serve every iteration.
- The source checks the last four series only, to the last bit, and leaves
  the ones of `pow`, `sin` and `cos` unchecked. Both versions check all nine,
  to six decimal places, since those functions may differ in the last bit
  from one library to another.

## Sizes and check value

- Harness: unit iteration, check 36900.
- Problem size: one sum of 2,048 terms, where the source sums 1,024 to
  16,384 terms in five runs.
- The check value is a checksum of the nine sums. At the source's sizes the
  evaluator gives the source's check value, 60.08994194659945, to the last bit.
- Iterations: `iterations` in `partial_sums.sml`, the first argument of
  `partial_sums.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
