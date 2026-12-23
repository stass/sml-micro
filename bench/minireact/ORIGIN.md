# minireact: origin

- **Source**: the MiniReact benchmark of Hermes (`facebook/hermes`, branch
  `static_h`, commit `d660d29e6a5cf6b861ccdae196684a9a4dea98af`, directory
  `benchmarks/MiniReact`):
  - `no-deps/MiniReact.js`, the renderer, SHA-256
    `5f683489197fbc8333f00a06b87569cd6794016d5e7e5add604f69d50b806831`;
  - `no-objects/src/app/simple/App.js`, the form it renders, SHA-256
    `7cbb6d7538ba3dcbe8af6c7b14df68f1138f9944bd85f6a65a29a7a2f0e06834`;
  - `no-objects/src/app/simple/index.js`, what one run does, SHA-256
    `77f85a8c5f8d9204572361789e0f6cb37b43d8bbe1190e0ac1690a1a1b7728ee`;
  - `no-objects/src/packages/react/index.js`, the renderer of that form, for
    the text it writes and the events by name, SHA-256
    `276f675948210ac7a50fb157cd5652df15116636ef0053d089a1a170a9a84430`.
- **License**: MIT, Meta Platforms; `LICENSE` is the repository's (SHA-256
  `da6d3703ed11cbe42bd212c725957c98da23cbff1998c05fa4b3d976d1a58e93`), and
  both programs keep the notice.

## What the port changed

The structure is the original's: elements, one fiber for each linked to its
parent, first child and next sibling, a walk in preorder that renders each
component and reconciles its element with the fiber below, a list of states
that the hooks go along, a queue of updates and the tree written as text.

- Both: a fiber is kept when its type is the element's, as the original's
  comments say. Its code compares an object that holds the type with the type
  itself, which never holds, so each update there makes every fiber below the
  root anew.
- Both: a child with a key that no old child has gets a new fiber. The
  original falls back to the fiber in its place, which, once fibers are kept,
  could stand in two places. In the same way a child without a key gets a new
  fiber where the one in its place has a key.
- Both: each root has its own handlers, those of clicks apart from those of
  changes, where one table for all roots holds the last handler of an id.
- Both: the updates that wait are run by the next render where the original
  queues a task for the engine. A state set while a component renders, a value
  computed from the old state, and fragments are left out: the form uses none.
- Both: every render is written as text, where the original's timed loop
  leaves the text out.
- `minireact.sml`: elements, components with their properties and the
  properties of hosts are datatypes, where the original has dictionaries. A
  hook for each type of state takes the place of the unchecked cast; the
  update that a setter queues is a closure over its state.
- `minireact.c`: a component is a struct of the properties that any has, and a
  handler a function with the state it sets. An element is allocated for each
  render and freed when it is reconciled; a fiber that is not kept is freed.
  The text is written into one buffer that grows, where the source and
  `minireact.sml` make each line and then join them.

## Sizes and check value

- Harness: unit iteration, check 85914225.
- Problem size: 24 roots, each rendered twice: with the dialog closed, and
  open after two events.
- The check value mixes the sizes of all the texts, the last round's two texts
  and the counts of components rendered, fibers made and kept, texts changed
  and updates run.
- Iterations: `iterations` in `minireact.sml`, the first argument of
  `minireact.c` (default 1).
- The evaluator, the compiled image and the C version give the check value
  (`make check C=bench-programs`).
