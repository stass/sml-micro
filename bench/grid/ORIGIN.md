# grid: origin

- **Source**: ours, no outside source.
- **License**: BSD-2-Clause, as the repository.

## What it does

A table of 10 rows of 14 cells. Each step changes the levels of three cells
picked by a generator, or of one that is clicked. The rows and the cells are
components, so all that did not change is compared and skipped, and hardly
anything is inserted: the work that the other programs of the family have
least of.

## The two versions

- `grid.sml`: the levels are a vector of vectors, of which an event copies the
  row that it changes and the outer one.
- `grid.c`: the levels are an array in the state, changed in place; a row's
  part has a copy of its levels.

## Sizes and check value

- Harness: unit iteration, check 586369476.
- Problem size: 120 steps over 140 cells.
- The check value is a sum of the document and of the counts of the work
  (`bench/components/ORIGIN.md`).
- Iterations: `iterations` in `grid.sml`, the first argument of `grid.c`
  (default 1).
- A heap of 128 KiB, which the smallest board's program has, holds it.
- The evaluator, the compiled image and the C version give the check value
  (`make check C=bench-programs`).
