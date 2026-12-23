# rows: origin

- **Source**: ours, after the operations that the README of
  js-framework-benchmark lists (`krausest/js-framework-benchmark`, commit
  `b1b9f732a174c03f5bc9ecc8b1aeec89ff04b144`, SHA-256
  `b8678fe76b52b19cee55950697ddb4ef02db2dc1b25bb2cce6fe85d96cdd611e`,
  Apache-2.0), and after its React version of the page,
  `frameworks/keyed/react-hooks/src/main.jsx`, SHA-256
  `cb9e96021a22cb2114933778864b3f17b2810b44fceb2dcfe6dd38436585488b`: the
  buttons and their labels, a row of four cells with a link to select it and
  one to remove it, the class `danger` of the selected row, the labels of an
  adjective, a color and a noun, the ` !!!` that an update adds, and rows that
  are skipped by comparing their properties.
- **License**: Apache-2.0 for what follows that page, whose text is
  `LICENSE-APACHE`, the suite's own; BSD-2-Clause, as the repository, for the
  rest.
- **Changed**: the programs are written anew over `bench/components`, with
  fewer rows, other words for the labels, one button to create rows in place
  of two and another generator.

## What it does

A table of rows with keys. Clicks on the buttons of the page and on the cells
of its rows create the rows, replace them all, change the label of every tenth,
select a row and then another, swap the second with the last but one, remove
two, append more, change every tenth again and clear the table. A row that is
the same is skipped.

## The two versions

- `rows.sml`: the rows are a list of records, rebuilt by an event as far as it
  changes them.
- `rows.c`: the rows are an array in the state, changed in place; a row's part
  has a copy of the row.

## Sizes and check value

- Harness: unit iteration, check 84113199.
- Problem size: 24 rows created and 12 appended, where js-framework-benchmark
  creates 1,000 or 10,000 and appends 1,000, which no board holds; the 11
  operations are played 4 times.
- The check value is a sum of the document and of the counts of the work
  (`bench/components/ORIGIN.md`).
- Iterations: `iterations` in `rows.sml`, the first argument of `rows.c`
  (default 1).
- A heap of 128 KiB, which the smallest board's program has, holds it.
- The evaluator, the compiled image and the C version give the check value
  (`make check C=bench-programs`).
