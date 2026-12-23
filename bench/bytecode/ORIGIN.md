# bytecode: origin

- **Source**: ours, with no outside source.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `bytecode.sml`: the loop is a tail-recursive function that matches on the
  operation's number.
- `bytecode.c`: the loop is a `for` with a `switch`.
- In both, the program of the machine is written with named operations and
  packed into integers.

## Sizes and check value

- Harness: unit iteration, check 1457.
- Problem size: the Collatz sequences that start at 1 to 60.
- The check value is the number of steps of the sequences together, as a
  direct computation in Ruby gives it.
- Iterations: `iterations` in `bytecode.sml`, the first argument of
  `bytecode.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
