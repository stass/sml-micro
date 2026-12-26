# spec/slot

The app slot of a board's flash and what the ready-made firmware says about it: the slot's place and capacity on each chip, the header in the slot's first erase unit, the states that unit puts the slot in, the place of the identity line in the firmware's flash, and the lines of the firmware's report with the order they stand in; and, for a board whose chip has no loader of its own, the lines that load it over its serial port, the states of its load mode and the mark that brings a start into it. Run with `ruby -I tools/strata/lib spec/slot/test_slot.rb`.

The program is `slot.dl`, and `loader.dl` over it for the serial port, whose cases are `cases/arrivals.dl`; the cases of the header's unit are `cases/units.dl` and those of a report's order `cases/reports.dl`. Design 28 keeps the contract: who writes the slot and in which order, what the firmware does with each state, and what `smlm` tells a person. `tools/gen/gen.rb` renders the tables into `smlm_slot.h`, for the firmware and for `smlm`: the constants, the header's offsets and its one writer (`smlm_slot_put_header`), and the lines with their fields, forms and order; and of `loader.dl` the loader's constants, its lines, the mark's layout and kinds, and the reasons of a reset. The readers over them are `runtime/src/slot_header.c`, `runtime/src/slot_report.c` and `runtime/src/loader_line.c`. The states, the refusals and the starts are not tables of the firmware: `tools/gen/loader_vectors.rb` renders them as test data, which the C must agree with.

## Relations and the design they come from

| Relation | Content | Design 28 |
|---|---|---|
| `constant` | The slot's format number, the header's magic, the byte that erased flash reads as, the bounds of a line and of the processes and names of a report; and, derived, each chip's addresses and capacity | "The slot", "What the firmware says" |
| `text_constant` | The constant start of the identity line of this format, for the firmware that keeps the line in flash | "What the firmware says" |
| `header_field`; `layout`, `field`, `header_offset` | The header's fields in order; their offsets and the header's size are derived | "The slot" |
| `chip`, `chip_figure`, `erase_way` | Where a chip's flash is mapped, the smallest flash of a supported board, the erase unit and how a unit is erased, the write block, and the place of the slot | "The slot" |
| `identity_place`, `kept_range` | On a chip with a loader of its own, the bytes the chip fixes at a firmware's start and the place of the identity line; the ranges of a chip's flash that belong to the firmware and to Zephyr's storage | "What the firmware says"; design 30, "Flash" |
| `loader_constant`, `serial_chip` | The bytes of a frame, the bounds of a line each way, the report's interval, the load mode's deadline; the chips loaded over their serial port, with the port's rate | "The loader over a serial port" |
| `loader_alphabet`, `shape`, `word_of`, `loader_line`, `loader_field`, `field_name`, `loader_line_field`, `names_board`, `opens_report`, `loader_longest`, `loader_bound` | The request, the four frames, the loader's three lines and the line that opens the report of a result: their fields, forms and longest length, and the room of the request's reader | "The frames", "One number for a command" |
| `header_write`, `load_wire` | The header with its fill, in whole write blocks; the characters and the time of the largest load | "The frames", "Costs" |
| `loader_state`, `admits`, `request_outcome`, `leads`, `after_failure`, `refused_in`, `refusal`; `arrival`, `dropped`, `judged` | The load mode's states with the lines each admits and where they lead, what is dropped, the rules that refuse a frame, and the judgment of a frame by them | "The frames" |
| `mark_field`, `mark_offset`, `mark_kind`, `reset_reason`, `mark_taken`, `start` | The mark's bytes and kinds, and how a start goes on for each reason of a reset and each mark | "The request and the mark", "When the firmware fails" |
| `slot_state`, `decided`, `unit_erased`, `holds_header` | The three states and the bytes of the header's unit that give each | "The slot" |
| `alphabet`, `form`, `app_state`, `process_state`, `state_word` | The forms of a field | "What the firmware says" |
| `line_kind`, `field_of`, `line_field`, `longest` | The lines, their fields in order, and the longest line of each kind | "What the firmware says" |
| `of_radio`, `opens_radio` | The lines of a firmware with a radio, and the two of them that may come first | "What the firmware says"; design 31, "The firmware's part" |
| `opening`, `closing`, `state_line`, `follow`, `line_order`, `repeated`; `taken_whole` | The order of a report's lines, and what bounds a line that repeats; whether a case's report is whole | "What the firmware says", "At power on" |

| Rule | What it refuses |
|---|---|
| `header_gap`, `header_past_unit` | A header field with no offset; a header larger than its erase unit |
| `slot_unaligned`, `capacity_unaligned`, `capacity_empty`, `slot_past_flash` | A slot that is not whole erase units inside the smallest flash |
| `slot_over_kept`, `unit_not_blocks` | A slot over the firmware's range or the storage partition; an erase unit that is not whole write blocks |
| `identity_over_start`, `identity_past_unit`, `slot_over_identity` | An identity line over what the chip fixes at the start, past the firmware's first erase unit, or inside the slot |
| `state_differs`, `state_not_one`, `present_past_flash`, `magic_reads_erased` | A case decided otherwise than it states; a unit of no state or of two; a present header whose image ends past the flash; a magic that erased flash reads as |
| `number_not_fixed`, `state_word_long`, `state_without_words` | A number of no fixed width; a state its form has no room for; a form of states with none |
| `identity_start_long` | A format whose digits the identity line's constant start does not write |
| `tag_not_letters`, `field_gap`, `text_not_last`, `line_bound_short` | A tag that is not 1 to 16 lower-case letters; a gap in a line's fields; text that is not a line's last field; a line that fills the reader's room, so that a cut line could read as whole |
| `line_unreached`, `line_never_closes`, `opening_follows`, `line_after_close` | A line no report holds; one that leads to no end; a second opening line; a line after the closing one |
| `repeat_unbounded`, `repeat_without_bound` | A line that may repeat without a count; a count with no figure |
| `whole_differs` | A case's report taken as whole otherwise than it states |
| `state_unsaid`, `state_line_out_of_place`, `second_line_no_state` | A state that no line says; a state's line elsewhere than second; a second line that says no state |
| `serial_chip_unknown`, `shape_unknown`, `word_long` | A serial chip or a field's form that nothing states; a word its form has no room for |
| `line_unchecked`, `line_unnumbered`, `loader_field_gap`, `loader_text_not_last` | A line without its check or its number in their places; a gap in its fields; text that is not last |
| `loader_tag_not_letters`, `tag_taken` | A tag that is not 1 to 16 lower-case letters; one that a line of the report has, whose echo would then be a line to the board |
| `frame_bound_short`, `answer_bound_short`, `report_line_longer` | A line that fills the reader's room, on either side; a line of a report longer than the computer's reader of the port holds |
| `opens_as_another`, `opens_without_board` | A report of a result that opens in another place than the identity line's, or does not say the board |
| `header_not_blocks`, `data_not_blocks`, `data_not_groups` | A header's write that is not whole write blocks; a full frame that is not whole write blocks, or whose base64 needs padding |
| `deadline_short` | A deadline under twice the wire's time of the largest load |
| `line_undecided`, `line_decided_twice`, `admits_an_answer`, `request_not_admitted`, `unasked_takes_frame` | A line that a state neither admits nor refuses, or both; a loader that admits its own answers, refuses a request, or takes a frame without a number |
| `request_undecided`, `own_request_enters` | A mode that says nothing of a request; a late request that stops the program its own command started, or a transfer |
| `leads_nowhere`, `failure_keeps_transfer` | A line that is taken and leads to no state; a transfer that goes on after a failed erase or write |
| `data_without_begin`, `end_before_last_byte` | A state that writes before begin, or a header over a part of an image |
| `verdict_differs`, `verdict_not_one` | A case's frame judged otherwise than it states, or by two rules |
| `start_not_one`, `mark_after_other_reset`, `load_mode_unasked`, `watchdog_starts_normal` | A start that goes no way or two; a mark taken after a loss of power or a reset by hand; a load mode that nothing asked for; a failure that starts the program again |

The tests break each rule by an edit of the specification, listing everything the edit breaks, and plant three faults in the decision (a length that nothing bounds, a unit called erased for its header's bytes alone, an erased unit that is foreign as well) and two in the order (a damaged image that runs, a second name refused). The cases use every pair of lines that the order allows, those of a radio's line behind every line that may end a report made from the other cases, and the names of the rules and faults that other specifications state are held to the field that carries them.

## What is abstracted

A unit's bytes are what the decision looks at: the header's fields, and whether the bytes after the header are all erased. The digest's comparison with the image is the loader's. Time, the pieces a stream arrives in, and when the firmware writes a report are the implementation's; the host tests of the readers cover the bytes. That process lines ascend by slot and that `more` stands only after the most of them is the reader's to check, over values that a case's kinds do not carry.

## Choices this specification makes

- **One number for the whole format.** `format` stands in the header and in the identity line, and changes with the slot's place, its capacity, the header or the report's lines. The identity line alone keeps its shape in every format.
- **The whole unit counts.** Erased flash follows a present header, and a unit with any other byte is foreign, so each state has one form.
- **An image of no bytes is present.** The loader refuses it by its own rules, so the decision has no lower bound of its own.
- **A line's tag says the state or the outcome,** rather than a field of it, so the order of a report is one relation over tags, and a line that contradicts another has no place: a process that never ended has no line about its end, and a holder needs a need.
- **An escalation is a state of the app** (`escalated`), beside the plain stop, so it cannot stand with any other state.
- **A fault's callers are at most `report_callers`,** the innermost first, one for each run of equal ones.
- **A radio's lines stand last,** before the closing one, since they hold whatever the slot has. The first says that the radio did not start (`silent`) or that it did (`started`), so a report without one is of a firmware that has no radio. A radio that nothing asked for did not start either: `silent` does not say why, and `smlm`, which holds the image, knows whether the program has anything of the radio. What only a started radio does has no place after `silent`. `advertises` and `connected` exclude each other, as the firmware does not advertise while a phone is connected; a firmware that did both would add a pair.
- **The default name's end is four digits,** the number whose upper-case digits the name shows (`spec/bluetooth`), and stands with `started`, since the name is only on the air then.
- **`more` counts at least one process,** and stands only after `report_processes` of them.
- **A process is `live` whether it runs or waits.** Which of the two changes at every turn, and each change would be cause for a report.
- **The capacity is 256 KiB at 1 MiB** on the RP2040: four times the largest image expected, inside the Pico's 2 MiB, with 1 MiB below it for the firmware.

- **The capacity is 256 KiB at 0xC2000** on the nRF54L15, the start of the second image partition of Zephyr's map, which ends at 0x174000, where the storage partition begins. The storage partition and the range below the slot are `kept_range`.
- **A chip added leaves `format` as it is.** What a writer of this format knows of the other chips still holds.
- **The check is a line's first field,** since a line that names the board ends in text.
- **A line's tag has one meaning on the port,** so `end` is spelled `publish` and the report's last line keeps `end`.
- **A frame brings 384 bytes:** 24 write blocks of the nRF54L15 and 128 groups of base64, so only the last frame has padding. The largest load is then 396,140 characters with its answers, 4.0 s at the nRF54L15's 1,000,000 baud; what longer frames would save as measured is in design 28, "The rate".
- **A data frame may be shorter than the most,** if it is whole write blocks or ends the image: the loader keeps no part of a block between frames.
- **The refusal `memory` has no case,** since a frame's fields do not decide it.
- **The console's rate is a column of `serial_chip`:** the nRF54L15's board is qualified at 1,000,000 baud (design 28, "The rate"), and the deadline is held against that rate. The board's test firmware, through which nothing is loaded, has a rate of its own. A second board with this chip and another rate would give the relation a board's column.

## Findings

1. **A whole report had no end.** Design 28 let a line follow on a later pass and had `smlm` wait for "a whole report", with nothing to tell one from a part. Resolved: a report closes with a line of its own, and says what held at its first line, so it always ends and never mixes two states; design 28 says so.
2. **The processes had no bound.** Design 28 bounded the report in count and had a line for each process slot, whose number the image chooses. Resolved: `report_processes` lines, then the count of the rest; design 28 says so.
3. **A cut line ran into the next report.** A report for a console opened anew, behind part of a line, would lend that part to its identity line. Resolved: a newline goes before the identity line on the console; design 28 says so.
4. **A process's state changes at every turn.** Design 28 reported section 14's state, which tells running from waiting, and wrote a report at each change of what it says. Resolved: `live` covers both, and since an app that spawns changes its slots as often as it likes, changes are said at most once in an interval; design 28 says so. The interval is the firmware's.
5. **Bytes after a header.** Design 28 called a unit present for its header alone, and foreign for "anything else". Resolved: erased flash follows the header; design 28 says so.
6. **A command could not go on after a reset amid its load.** Design 28 had `smlm` start over with begin, which only a loader of the same number answers: after the load mode's deadline, the watchdog's reset or an end that was carried out, each begin fell on deaf ears; and with one answer late, each later one answered an earlier try. The model `spec/tla/Loader.tla` shows both. Resolved: `smlm` starts over with the request, which every start answers, and a normal start drops a request of the command it has ended (`request_outcome`); design 28 says so.
7. **A result could go unheard.** After an end that was carried out, `smlm` could be waiting for another line while the board reports the result. The same model shows it. Resolved: the report with the command's number ends the command whatever `smlm` waits for; design 28 says so.
8. **The dropped, the damaged and the failed.** Design 28 did not say what becomes of a frame with another number or of one in a load mode without a number, answered a damaged frame in one place and dropped it in another, and named no state after a write that fails. Resolved: the first three are dropped without an answer, and a failed operation ends the transfer; design 28 says so.
9. **The identity line had no place for a number.** Design 28 kept the line's shape and also had it carry a number. Resolved: `opening` and `result` are lines of their own that end in its fields; design 28 says so.
10. **A refusal named the offset expected,** which `smlm` starts over without reading, and which does not exist before begin. Resolved: it names its rule alone; design 28 says so.
11. **Several reasons for one reset.** Design 28 sent a start after the watchdog's reset to the load mode and said nothing of one that the chip records beside another reason. Resolved: a loss of power and the reset pin come first, then the watchdog, then software alone; design 28 says so.
12. **A begin erased the whole image.** Design 28 had begin erase the image's units on a memory that needs it, up to 64 of them before its answer, which outlasts a watchdog on a memory that is slow to erase. Resolved: a data frame erases a unit just before its first bytes; design 28 says so.
13. **An answer that found no room was lost.** Design 28 repeated the opening line at an interval and said nothing of an answer due while that line goes out; dropped, as the model may do with any answer, it would cost the transfer about once in seventy frames at the slowest rate. Resolved: the last answer waits for the line before it; design 28 says so.
