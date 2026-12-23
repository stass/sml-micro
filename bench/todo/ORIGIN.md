# todo: origin

- **Source**: ours, after TodoMVC's specification (`tastejs/todomvc`, commit
  `ff43b02e59dfa604386bb382034b2cd07c2bcd8a`, `app-spec.md`, SHA-256
  `5bf3ac910c720533c9fb57708fc2a5e964ea6a4d59436d145c929b4059521094`, MIT).
  No code of it is used.
- **License**: BSD-2-Clause, as the repository.

## What it does

A list of things to do. Entries are added, with the spaces at their ends taken
off and an empty one refused, completed, edited, with an edit that is saved,
one that is given up and one that is emptied and so removes the entry, shown
by the three filters, completed all at once and cleared. The specification's
storage, its routes in the address and its focus of an input are left out: the
document has none of them.

## The two versions

- `todo.sml`: the state is a record that each event makes anew; the handler of
  an input is a function from its text to an event.
- `todo.c`: the entries are an array in the state, changed in place; the
  handler of an input holds an event, in which the text is put.

## Sizes and check value

- Harness: unit iteration, check 63761917.
- Problem size: a session of 36 steps with at most 10 entries at a time, played
  6 times.
- The check value is a sum of the document and of the counts of the work
  (`bench/components/ORIGIN.md`).
- Iterations: `iterations` in `todo.sml`, the first argument of `todo.c`
  (default 1).
- A heap of 128 KiB, which the smallest board's program has, holds it.
- The evaluator, the compiled image and the C version give the check value
  (`make check C=bench-programs`).
