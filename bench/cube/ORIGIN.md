# cube: origin

- **Source**: ours, from the published algorithms: rotation matrices in
  homogeneous coordinates, and J. E. Bresenham, "Algorithm for computer
  control of a digital plotter", IBM Systems Journal 4 (1), 1965, in its form
  for all directions. SunSpider's `3d-cube` does the same kind of work, but its
  file states no license, so nothing of it is used.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `cube.sml`: a matrix is an immutable vector and a point a tuple; a line
  calls a function that draws one cell.
- `cube.c`: a matrix and a point are structs, passed and returned by value.
- In both, a cell of the screen holds the number of the last frame that drew
  on it, so no frame clears the screen.

## Sizes and check value

- Harness: unit iteration, check 22875.
- Problem size: 100 frames on a screen of 64 by 64 cells, each turned from
  the one before.
- The check value is a checksum of the cells drawn in each frame and of
  where a corner falls.
- Iterations: `iterations` in `cube.sml`, the first argument of
  `cube.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
