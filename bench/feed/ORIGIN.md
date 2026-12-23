# feed: origin

- **Source**: ours, no outside source.
- **License**: BSD-2-Clause, as the repository.

## What it does

A scrolled list of 48 posts of five kinds: a note that can be unfolded, a
photo, a poll that can be voted in once, a link, and a post that shares
another. The posts whose place falls in the window, or near it, have elements;
the rest is an empty element of their height above and below. Posts are
components with components in them. Scrolling removes posts at one end and
inserts them at the other; a like, a fold or a vote changes one part of one
post.

## The two versions

- `feed.sml`: the posts are a vector, copied with one post changed by an event.
  Two posts compare by their id and by the number of their changes, since the
  language has no comparison of references.
- `feed.c`: the posts are allocated once and changed in place; a post's part
  has its id and the number of its changes as they were.

## Sizes and check value

- Harness: unit iteration, check 252402718.
- Problem size: a session of 83 steps, 56 of them scrolls, over 48 posts and a
  window that shows 3 to 5 of them.
- The check value is a sum of the document and of the counts of the work
  (`bench/components/ORIGIN.md`).
- Iterations: `iterations` in `feed.sml`, the first argument of `feed.c`
  (default 1).
- A heap of 128 KiB, which the smallest board's program has, holds it.
- The evaluator, the compiled image and the C version give the check value
  (`make check C=bench-programs`).
