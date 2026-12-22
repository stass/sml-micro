# NavierStokes: origin

- **Source**: Octane 2.0, `navier-stokes.js` (bench/README.md, source P2),
  after Oliver Hunt's fluid simulation.
- **Revision**: `chromium/octane` commit
  `570ad1ccfe86e3eecba0636c8f932ac08edec517`; archive SHA-256
  `c355dd9a37df421826f3d8028d89e8c8b58faa12a49da88fa2641788f9482fe7`, as
  design appendix C records.
- **License**: MIT (Oliver Hunt, V8 authors), at the head of the source; both
  files keep the notice.

## What the port changed

- `navier_stokes.sml`: the solver's variables are a record of arrays, and
  the original's exchange of arrays between steps is the order of the
  arguments. The three cases of the border share their loops, given the
  function that copies or negates.
- `navier_stokes.c`: written from `navier-stokes.js`, with multiplication and
  addition never fused, so that both round alike.
- Both: the fluid's diffusion is always 0 in the original, so the solver of
  that step only copies and its other branch is left out. The solver of the
  pressure is only called with 1 and 4, which are constants here.
- Both: the grid is a square, so the root of the product of its sides, which
  the original takes, is the side.
- Both: one function adds the points, in the frames where the original's
  callback does. The display's callback, which is empty, is left out.

## Sizes and check value

- Harness: unit iteration, check 913.
- Problem size: a grid of 20 by 20 with 20 relaxations, 7 steps from a fluid
  at rest, with points added in the first and the last. Octane has 128 by 128
  and checks after 15 steps, which takes the evaluator minutes.
- The check value is the sum over all cells of ten times the density, cut to
  an integer. Octane sums 100 cells.
- With Octane's grid, steps and cells the compiled image and the C version
  gave Octane's checksum, 77.
- Iterations: `iterations` in `navier_stokes.sml`, the first argument of
  `navier_stokes.c` (default 1).
- The evaluator, the compiled image and the C version give the check value
  (`make check C=bench-programs`).
