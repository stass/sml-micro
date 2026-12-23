# components: origin

- **Source**: ours. The order of work on a list of children follows React's
  algorithm, read in `packages/react-reconciler/src/ReactChildFiber.js` of
  `facebook/react`, commit `8a1563f469e1ea5aeb42ff192b132a894c3efd96`,
  SHA-256
  `06788ec1a731b3bf296b1ba404ee998c6b9d976f4aed1322de48efc070ba7f38`
  (MIT): a pass along both lists while the keys agree, then a table of the
  old children by key, and a child moves only if it stood before one that
  stayed. No line of it is translated.
- **License**: BSD-2-Clause, as the repository.

## What it does

The library of `feed`, `grid`, `rows` and `todo`; no benchmark itself. An
element is a text, a host with attributes, handlers and children, or a part,
which is a component with its properties in a datatype of the program. A
program gives four functions: the first part of a state, the change of the
state by an event, the element of a part, and how two parts compare. A part
that compares as the same is skipped with all below it.

The document stands in for a browser's: nodes in lists linked both ways, with
insertion before a sibling, removal, attributes and texts. A step of a session
finds an element by its path, takes the event of its handler, changes the
state, renders the page, compares and applies.

## The two versions

- `components.sml`: what is shown is a tree of values, made anew where it
  changed; only the document, the table of children and the counts are
  changed in place. The old children by key are lists in an array.
- `components.h`: an element is allocated for each render, text included. The
  element that is shown makes way for the new one, which takes its node, and
  is freed. The program's four functions are called by name.

## What is counted

The elements that were shown or compared, the comparisons, the parts that
were skipped, the nodes inserted, moved and removed, and the texts and
attributes changed. The check value of a program mixes the counts and a sum of
the whole document after every seventh step.

That the document is right after each step was checked once with every program:
a page mounted afresh from the same state has the same document.
