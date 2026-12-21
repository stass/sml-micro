# binary-trees: origin

- **Source**: the Computer Language Benchmarks Game's C program
  `binarytrees.gcc-1`, contributed by Kevin Carson, and the binary-trees
  rules (bench/README.md, source P5).
- **Revision**: site version 25.03; the program's page
  `https://benchmarksgame-team.pages.debian.net/benchmarksgame/program/binarytrees-gcc-1.html`
  read with SHA-256
  `a1a9a49ebafe8799d078b738d9a12756c8078c28aaf737c06954e071835c9258` and
  the license page with SHA-256
  `87645b8af7dd17b77fda7349eb9135716a5526b69bd5e52c44e6cdb493e3ce21`, the
  hashes design appendix C records.
- **License**: revised BSD (BSD-3-Clause), the Benchmarks Game's license
  page; both files keep its notice, `Copyright (c) 2004-2008 Brent Fulgham,
  2005-2025 Isaac Gouy`, written with `(c)` to keep the sources ASCII.

## What the port changed

- `binary_trees.c`: the program as published, marked as altered at its
  head: `<malloc.h>`, which not every C library has, left out
  (`<stdlib.h>` declares `malloc`); N 10 when no argument is given; a failed
  `malloc` aborts; and a last line, `sum of checks: S`, the sum of every
  check printed before it. One `malloc` per node, single threaded, as the
  game's rules require; every tree but the long-lived one is freed, and
  that one, as in the published program, is left to the program's exit
  (a leak checker reports it). Neither program compares its own result:
  the runner compares the sum with the check value of its size.
- `binary_trees.sml`: written from the C: `datatype tree = Empty | Node of
  tree * tree`; every tree is a `Node`, a leaf too, with `Empty` children
  for the C's null pointers, so each node is one allocation as in the C.
  The collector frees what the C frees with `DeleteTree`. `pow (2, k)` is
  an integer function. `main ()` returns the sum of the checks the C
  prints. SMLMicro has no output in a program's result, so the lines
  themselves are not printed.

## Sizes and check value

- Harness: unit node, sizes 4 and 14.
- Problem size: `n` in `binary_trees.sml`, the first argument of
  `binary_trees.c` (default 10, a smaller size than the game's 21, as the
  set asks). At 10 the checks are: stretch tree 4095, 1024 trees of depth
  4 check 31744, 256 of depth 6 32512, 64 of depth 8 32704, 16 of depth 10
  32752, long-lived tree 2047; their sum, 135854, is the check value.
- About one second on a host: N 17 for the native C program (N 16 took
  0.69 s, checks summing to 14985902; macOS, clang 23 at `-O2`). The VM
  spends 5,647,367 fuel at N 10 (chosen build).

## Check

| Size | Evaluator | VM | C |
|---|---|---|---|
| N 10 | 135854 | 135854 | 135854, also under ASan and UBSan |

The run at N 10 passes the differential runner's fuel cap, so the VM's
value came from one plain run of a runner with a larger cap.
