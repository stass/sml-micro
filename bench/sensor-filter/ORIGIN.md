# sensor-filter: origin

- **Source**: ours, with no outside source.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `sensor_filter.sml`: each filter is a record of arrays and `ref`s; the
  loops are tail-recursive functions.
- `sensor_filter.c`: each filter is a struct with its arrays inside.
- In both, the median keeps its samples in order and moves the few between
  the one that leaves and the one that comes; the average keeps its sum.

## Sizes and check value

- Harness: unit iteration, check 17910.
- Problem size: 2,000 samples of 12 bits through a median of 9 and then an
  average of 16.
- The check value is a checksum of the filtered samples.
- Iterations: `iterations` in `sensor_filter.sml`, the first argument of
  `sensor_filter.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
