# Splay: origin

- **Source**: Octane 2.0, `splay.js`, and `BenchmarkSuite.ResetRNG` of `base.js`
  for its random numbers (bench/README.md, source P2).
- **Revision**: `chromium/octane` commit
  `570ad1ccfe86e3eecba0636c8f932ac08edec517`; archive SHA-256
  `c355dd9a37df421826f3d8028d89e8c8b58faa12a49da88fa2641788f9482fe7`, as
  design appendix C records.
- **License**: BSD-3-Clause (V8 authors), at the head of both source files;
  both files keep the notice.

## What the port changed

- `splay.sml`: a node is a record with two `ref`s, and the null pointer a
  constructor. Where the original gathers the smaller and the larger nodes
  under a dummy node, the port keeps the two links where the next one goes.
  `find` and `findGreatestLessThan` give a truth value and a key, all that
  their callers use.
- `splay.c`: written from `splay.js`, with pointers to the two links. A
  node owns its payload and its children, and what is removed is freed.
- Both: a payload's text holds the key with nine decimals, where JavaScript
  writes its shortest digits; nothing reads it. The text is a vector of
  characters in SMLMicro, whose Basis has no way to join strings yet.
- Both: the random numbers start anew in each iteration, and the check at
  the end, the original's size and order of the keys, also takes a checksum
  of them. The measurement of pauses is left out.
  The check folds over the tree where Octane exports the keys to an array.
- `remove` does not test that the key is there, which its caller knows.

## Sizes and check value

- Harness: unit iteration, check 47373.
- Problem size: a tree of 100 nodes, where Octane has 8,000, which needs
  more than the bench runner's heap of 4 MiB; 80 replacements and payload
  trees of depth 5, as Octane's. One iteration builds the tree, makes
  the replacements and checks the keys; Octane times the replacements.
- The check value is a checksum of the keys in order.
- Iterations: `iterations` in `splay.sml`, the first argument of
  `splay.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
