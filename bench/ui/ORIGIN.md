# ui: origin

- **Source**: ours, no outside source; the glyphs were drawn for it.
- **License**: BSD-2-Clause, as the repository.

## What it does

The panel of a thermostat, on a screen of 96 by 64 pixels: rows of labels,
buttons, a slider and gauges. For each recorded event the touched widget
responds, every widget is asked what it has to show, the ones that changed
are damaged, the tree is laid out again when a text changed its length, and
the damaged rectangles, which are joined where they overlap, are drawn again
from the tree. The framebuffer is bytes, two for each RGB565 pixel.

## The two versions

- `ui.sml`: a widget is a record of its bounds and a datatype of its kind;
  its text, level and action are closures over the thermostat. A text is a
  list of characters.
- `ui.c`: a widget is a struct with its kind, function pointers that take the
  thermostat, and a buffer for its text. The panel is allocated for each
  iteration and freed after it.
- The damaged rectangles may be kept, and so drawn, in another order. As none
  overlap, the pixels are the same.

## Sizes and check value

- Harness: unit iteration, check 40137.
- Problem size: 69 events: seconds that pass, taps on each button, one let
  go of outside its button, and three drags of the slider, two of them past
  its ends.
- The check value is a checksum of the framebuffer after the last event.
  Drawing the whole panel anew at that point changes no pixel, which was
  checked with the C version.
- Iterations: `iterations` in `ui.sml`, the first argument of `ui.c`
  (default 1).
- The evaluator, the compiled image and the C version give the check value
  (`make check C=bench-programs`).
