# recursive: origin

- **Source**: SunSpider 1.0.2's `controlflow-recursive.js`, contributed by
  Isaac Gouy (bench/README.md, source P8).
- **Revision**: `WebKit/WebKit` commit
  `d55388c0286407afebf578ba9f6e320e1056fba0`; the file's SHA-256
  `7689048105ae415ad60df2a882384063df640371d806d7a7d91446f2881b7d83`,
  as design appendix C records.
- **License**: taken to be revised BSD (BSD-3-Clause). The file carries no
  notice of its own; it names the Computer Language Shootout, now the
  Benchmarks Game (source P5), whose license page names that project and Isaac
  Gouy as a holder. The site no longer lists the program, so that is not read
  from the site itself (tracker `shootout_program_licenses`). Both files here
  carry the Benchmarks Game's notice.

## What the port changed

- `recursive.sml`: the three functions by pattern matching or `if`; the loop
  over the sizes is a tail-recursive function.
- `recursive.c`: written from the JavaScript. The sizes are `volatile`, so
  that the compiler cannot make one run serve every iteration.
- Tak is one of the three functions, so the program is of Tak's family.

## Sizes and check value

- Harness: unit iteration, check 57775.
- Problem size: the source's, Ackermann's function of 3 and 3 to 5, the
  Fibonacci numbers 20 to 22, and Tak of (12, 8, 4) to (18, 12, 6).
- The check value is the source's own.
- Iterations: `iterations` in `recursive.sml`, the first argument of
  `recursive.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
