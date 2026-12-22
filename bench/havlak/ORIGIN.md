# Havlak: origin

- **Source**: Are We Fast Yet, the Java port: `Havlak.java`, `havlak/*.java`,
  and `Vector.java`, `Set.java`, `IdentitySet.java`, `Dictionary.java` and
  `IdentityDictionary.java` of its `som` library (bench/README.md, source
  P1).
- **Revision**: `smarr/are-we-fast-yet` commit
  `8443f811988b9d8774c5c164abb939cf4a8135b6`; archive SHA-256
  `e6f056068458a93338e72cb43ca1d869a8a12e9c6c4432186f1de96a52b8853f`, as
  design appendix C records.
- **License**: Apache-2.0 for the loop finder, the graph and its builder
  (Google), whose text is `LICENSE-APACHE`, fetched from
  `https://www.apache.org/licenses/LICENSE-2.0.txt`; MIT for `Havlak.java`
  (Stefan Marr) and the library (the SOM authors). Both files keep the
  notices and say that they are changed.

## What the port changed

- `havlak.sml`: a class is a datatype whose changing fields are `ref`s, and
  null is `NONE`. A block and a loop are known by the integer they already
  have (`name`, `counter`) and a node by its `dfsNumber`, where the original
  compares references. The dictionary, from blocks to integers, is the
  library's: chained buckets by the block's name, doubled when full.
- `havlak.c`: written from the Java port, with pointers for identity. The
  graph owns its blocks and edges, a loop structure its loops, and a search
  what it keeps for the nodes; each is freed once.
- Both: a node that represents its set has no parent, where the original's
  is its own. The nodes and the arrays of a search are made at its start,
  since a finder searches once. The start is the graph's first block.
- Both: a vector gets its storage at its first element, where the original
  makes that of a set, and of a block's edges, at once.

## Sizes and check value

- Harness: unit iteration, check 1650525.
- Problem size: 2 trees of 5 outer loops of 5 loops, 525 blocks, searched 6
  times, after one search of the 11 blocks the builder starts with. The suite has 10 trees of 10 (5213 blocks) searched 52 times or
  more, which takes the evaluator minutes.
- The check value is 10000 times the number of loops, the root included,
  plus the number of blocks: the suite's two results, here 165 and 525.
- With the suite's graph the evaluator and the compiled image, at 2
  searches, and the C version, at its 52, gave the suite's 1605 loops and
  5213 blocks; the C version also gave its 1647 at 15 dummy loops.
- Iterations: `iterations` in `havlak.sml`, the first argument of
  `havlak.c` (default 1).
- The evaluator, the compiled image and the C version give the check value
  (`make check C=bench-programs`).
