# astar: origin

- **Source**: ours, from P. E. Hart, N. J. Nilsson and B. Raphael, "A Formal
  Basis for the Heuristic Determination of Minimum Cost Paths", IEEE
  Transactions on Systems Science and Cybernetics 4 (2), 1968. Kraken's
  `ai-astar` does the same kind of work, but its file states no license, so
  nothing of it is used.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `astar.sml`: a node is a record with `ref` fields, and the node it was
  reached from an `option`. The queue is a binary heap of records in an array.
- `astar.c`: a node is a struct, and the queue an array of structs; each
  search allocates its queue.
- Both keep the same heap order, so they settle the same nodes.

## Sizes and check value

- Harness: unit iteration, check 7482.
- Problem size: a grid of 32 by 32 nodes, one of four of them a wall, and
  three searches between its corners.
- The check value is a checksum of the lengths of the paths (62, 62 and 43
  steps) and of the nodes each search settled.
- Iterations: `iterations` in `astar.sml`, the first argument of
  `astar.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
