# number-text: origin

- **Source**: ours, with no outside source.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `number_text.sml`: writes with `Int.toString`, `Real.fmt` and
  `Real.toString`, and reads integers with `Int.fromString`. The Basis reads no
  real number from text, so the program has its own reader for short ones.
- `number_text.c`: writes with `snprintf` and reads integers with `strtol`; the
  reader of real numbers is the same.
- The two write a real number's shortest form differently (`1E3` and `1000`),
  so that text is read back and compared but is not in the checksum.

## Sizes and check value

- Harness: unit iteration, check 4123.
- Problem size: 200 integers of up to 31 bits, and 200 real numbers of
  three decimal places in two forms.
- The check value is a checksum of the integers and of the texts of fixed
  form; a number that is not read back as it was gives a negative result.
- Iterations: `iterations` in `number_text.sml`, the first argument of
  `number_text.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
