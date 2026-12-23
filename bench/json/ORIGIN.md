# Json: origin

- **Source**: Are We Fast Yet's `benchmarks/JavaScript/json.js`, by Stefan
  Marr (bench/README.md, source P1); SHA-256
  `dac008b4a95930d380b32c15b923b500dfa85d4fbf43ec071b25ed954f59a900`.
- **Revision**: `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6`.
- **License**: MIT; both files carry the notice of `json.js`.

## What the port changed

- The text parsed is the source's, character for character (25,820 of them).
- `json.sml`: the classes of values are one datatype. An error, an exception
  in the source, is an `Err` with the position and what was expected; the
  source also counts lines and columns, which neither version does. The
  elements of an array and the members of an object are collected in a list
  and become vectors at the end. A string without an escape is a view of the
  text.
- `json.c`: written from the source with the same parser; a value is a tagged
  struct that owns its elements, and a growing array stands for the source's
  vector. An error is a false return.
- An object keeps the source's small table over the hashes of its names, with
  the source's hash. The source leaves the search for a name that the table
  misses unwritten; both versions have it.

## Sizes and check value

- Harness: unit iteration, check 156.
- Problem size: the source's.
- The check value is the number of operations in the text, which the source
  checks for.
- Iterations: `iterations` in `json.sml`, the first argument of
  `json.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
