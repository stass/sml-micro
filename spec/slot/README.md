# spec/slot

The app slot of a board's flash and what the ready-made firmware says about it: the slot's place and capacity on each chip, the header in the slot's first erase unit, the states that unit puts the slot in, the place of the identity line in the firmware's flash, and the lines of the firmware's report with the order they stand in. Run with `ruby -I tools/strata/lib spec/slot/test_slot.rb`.

The program is `slot.dl`; the cases of the header's unit are `cases/units.dl` and those of a report's order `cases/reports.dl`. Design 28 keeps the contract: who writes the slot and in which order, what the firmware does with each state, and what `smlm` tells a person. `tools/gen/gen.rb` renders the tables into `smlm_slot.h`, for the firmware and for `smlm`: the constants, the header's offsets and its one writer (`smlm_slot_put_header`), and the lines with their fields, forms and order. The readers over them are `runtime/src/slot_header.c` and `runtime/src/slot_report.c`.

## Relations and the design they come from

| Relation | Content | Design 28 |
|---|---|---|
| `constant` | The slot's format number, the header's magic, the byte that erased flash reads as, the bounds of a line and of the processes and names of a report; and, derived, each chip's addresses and capacity | "The slot", "What the firmware says" |
| `text_constant` | The constant start of the identity line of this format, for the firmware that keeps the line in flash | "What the firmware says" |
| `header_field`; `layout`, `field`, `header_offset` | The header's fields in order; their offsets and the header's size are derived | "The slot" |
| `chip`, `chip_figure` | Where a chip's flash is mapped, the smallest flash of a supported board, the erase unit, the bytes the chip fixes at a firmware's start, and the places of the identity line and of the slot | "The slot", "What the firmware says" |
| `slot_state`, `decided`, `unit_erased`, `holds_header` | The three states and the bytes of the header's unit that give each | "The slot" |
| `alphabet`, `form`, `app_state`, `process_state`, `state_word` | The forms of a field | "What the firmware says" |
| `line_kind`, `field_of`, `line_field`, `longest` | The lines, their fields in order, and the longest line of each kind | "What the firmware says" |
| `opening`, `closing`, `state_line`, `follow`, `line_order`, `repeated`; `taken_whole` | The order of a report's lines, and what bounds a line that repeats; whether a case's report is whole | "What the firmware says", "At power on" |

| Rule | What it refuses |
|---|---|
| `header_gap`, `header_past_unit` | A header field with no offset; a header larger than its erase unit |
| `slot_unaligned`, `capacity_unaligned`, `capacity_empty`, `slot_past_flash` | A slot that is not whole erase units inside the smallest flash |
| `identity_over_start`, `identity_past_unit`, `slot_over_identity` | An identity line over what the chip fixes at the start, past the firmware's first erase unit, or inside the slot |
| `state_differs`, `state_not_one`, `present_past_flash`, `magic_reads_erased` | A case decided otherwise than it states; a unit of no state or of two; a present header whose image ends past the flash; a magic that erased flash reads as |
| `number_not_fixed`, `state_word_long`, `state_without_words` | A number of no fixed width; a state its form has no room for; a form of states with none |
| `identity_start_long` | A format whose digits the identity line's constant start does not write |
| `tag_not_letters`, `field_gap`, `text_not_last`, `line_bound_short` | A tag that is not 1 to 16 lower-case letters; a gap in a line's fields; text that is not a line's last field; a line that fills the reader's room, so that a cut line could read as whole |
| `line_unreached`, `line_never_closes`, `opening_follows`, `line_after_close` | A line no report holds; one that leads to no end; a second opening line; a line after the closing one |
| `repeat_unbounded`, `repeat_without_bound` | A line that may repeat without a count; a count with no figure |
| `whole_differs` | A case's report taken as whole otherwise than it states |
| `state_unsaid`, `state_line_out_of_place`, `second_line_no_state` | A state that no line says; a state's line elsewhere than second; a second line that says no state |

The tests break each rule by an edit of the specification, listing everything the edit breaks, and plant three faults in the decision (a length that nothing bounds, a unit called erased for its header's bytes alone, an erased unit that is foreign as well) and two in the order (a damaged image that runs, a second name refused). The cases use every pair of lines that the order allows, and the names of the rules and faults that other specifications state are held to the field that carries them.

## What is abstracted

A unit's bytes are what the decision looks at: the header's fields, and whether the bytes after the header are all erased. The digest's comparison with the image is the loader's. Time, the pieces a stream arrives in, and when the firmware writes a report are the implementation's; the host tests of the readers cover the bytes. That process lines ascend by slot and that `more` stands only after the most of them is the reader's to check, over values that a case's kinds do not carry.

## Choices this specification makes

- **One number for the whole format.** `format` stands in the header and in the identity line, and changes with the slot's place, its capacity, the header or the report's lines. The identity line alone keeps its shape in every format.
- **The whole unit counts.** Erased flash follows a present header, and a unit with any other byte is foreign, so each state has one form.
- **An image of no bytes is present.** The loader refuses it by its own rules, so the decision has no lower bound of its own.
- **A line's tag says the state or the outcome,** rather than a field of it, so the order of a report is one relation over tags, and a line that contradicts another has no place: a process that never ended has no line about its end, and a holder needs a need.
- **An escalation is a state of the app** (`escalated`), beside the plain stop, so it cannot stand with any other state.
- **A fault's callers are at most `report_callers`,** the innermost first, one for each run of equal ones.
- **`more` counts at least one process,** and stands only after `report_processes` of them.
- **A process is `live` whether it runs or waits.** Which of the two changes at every turn, and each change would be cause for a report.
- **The capacity is 256 KiB at 1 MiB** on the RP2040: four times the largest image expected, inside the Pico's 2 MiB, with 1 MiB below it for the firmware.

## Findings

1. **A whole report had no end.** Design 28 let a line follow on a later pass and had `smlm` wait for "a whole report", with nothing to tell one from a part. Resolved: a report closes with a line of its own, and says what held at its first line, so it always ends and never mixes two states; design 28 says so.
2. **The processes had no bound.** Design 28 bounded the report in count and had a line for each process slot, whose number the image chooses. Resolved: `report_processes` lines, then the count of the rest; design 28 says so.
3. **A cut line ran into the next report.** A report for a console opened anew, behind part of a line, would lend that part to its identity line. Resolved: a newline goes before the identity line on the console; design 28 says so.
4. **A process's state changes at every turn.** Design 28 reported section 14's state, which tells running from waiting, and wrote a report at each change of what it says. Resolved: `live` covers both, and since an app that spawns changes its slots as often as it likes, changes are said at most once in an interval; design 28 says so. The interval is the firmware's.
5. **Bytes after a header.** Design 28 called a unit present for its header alone, and foreign for "anything else". Resolved: erased flash follows the header; design 28 says so.
