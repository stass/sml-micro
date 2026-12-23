# text-build: origin

- **Source**: ours, with no outside source.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `text_build.sml`: texts are immutable, so the page is built from the texts
  of its parts, with `String.concat`, `concatWith`, `translate` and `^`.
- `text_build.c`: every piece is added to the end of one buffer, which grows.

## Sizes and check value

- Harness: unit iteration, check 5103.
- Problem size: a page of 120 table rows with four cells each.
- The check value is a checksum of the page's characters.
- Iterations: `iterations` in `text_build.sml`, the first argument of
  `text_build.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
