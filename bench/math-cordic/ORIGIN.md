# math-cordic: origin

- **Source**: SunSpider 1.0.2, `math-cordic.js` (bench/README.md, source
  P8), by Rich Moore.
- **Revision**: `WebKit/WebKit` commit
  `d55388c0286407afebf578ba9f6e320e1056fba0`; file SHA-256
  `ad8710fb0e502fb0d214179751102861eff3b3d5c4603344e3129afa693305a6`.
- **License**: BSD-2-Clause, at the head of the source; both files keep the
  notice.

## What the port changed

- `math_cordic.sml`: the steps are a tail-recursive function of the point and
  the angle. `math_cordic.c`: a loop, as in the original.
- Both keep the original's numbers, doubles that are cut to an integer where
  it shifts them.
- The total starts at 0 in every iteration.

## Sizes and check value

- Harness: unit iteration, check 414502.
- Problem size: one angle 1,000 times, 12 steps each. The original takes it
  25,000 times.
- The check value is 1,000 times the total, cut to an integer. Taken
  25,000 times, the same computation gives the original's total,
  10362.570468755888.
- Iterations: `iterations` in `math_cordic.sml`, the first argument of
  `math_cordic.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
