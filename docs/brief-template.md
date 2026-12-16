# Item brief template

Every plan item and tracker item is handed to whoever implements it with a
written brief in this form ([plan section 5](implementation-plan.md#5-working-method)).
The brief is the only context the implementer starts with, so it names
sources by file and line instead of retyping them, and it states the
owner's constraints in the owner's words.

```text
Item: <plan item id, e.g. M1.3> -- tracker item: <id, or none>
      (run `tools/track <id>` first)

Goal: <one sentence: what exists or holds when the item is done>

Governing sources:
- docs/design/<NN-name>.md (section <n>, lines a-b): <what it decides for this item>
- docs/gates/<note>.md: <the decisions this item implements>
- spec/<name>/: <relations or cases the tests derive from>

Files to read: <path:line, one per line, with why>

Constraints from the owner (verbatim, from CLAUDE.md or the conversation):
- "<quoted rule>"
Everything else in this brief is guidance; push back where it is wrong.

Out of scope: <what not to touch, and which item or gate owns it>

Tests while developing: <make check C=... or the exact command>; the full
`make gate` runs once, when the change is complete.

Stop condition: <the observable state that ends the work: tests passing,
review findings fixed, commit made or handed back, and what to report>

Report: what changed (files), decisions taken and why, review findings and
how each was settled, and a "Tracker items" list (or "none").
```
