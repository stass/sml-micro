# spec/run

The console lines of a board run, shared by the RP2040's, the nRF54L15's and the Alif DevKit's runners and their test firmware: the line kinds with their tags, who writes each and where it stands, the fields of each line with their forms, the checksums and what each covers, the reader's bounds; and the reading the runner takes from the bytes that follow its start line, a result or the reason there is none. Run with `ruby -I tools/strata/lib spec/run/test_run.rb`.

The program is `run.dl`; the cases are `cases/readings.dl`. Designs 23, 24 and 25 keep the contract (what each line is for, when the runner sends its lines, what it reports); this specification is the one source of the lines' shapes, the checksum's parameters, the bounds and the order in which the reader's reasons are found. `tools/gen/gen.rb` renders the format's tables into `smlm_run.h` for the port's C; `tools/board/run_format.rb` reads the checked model when it loads, for the runners' Ruby, so neither side restates a tag, a width or a bound.

## Relations and the design they come from

Part 1, the format: section 23, "Starting a run" and "What `make board` does on the RP2040"; section 24, "Console", "The result block" and "Starting a run"; section 25, "Console" and "One board".

| Relation | Content |
|---|---|
| `constant` | The reader's bounds (`line_bytes`, `block_bytes`, `run_bytes`), the longest progress point, CRC-32's parameters and check value, and, derived, `runner_line_bytes`, the one length of the runner's lines, and `record_bytes`, the most bytes of a trace record one line carries |
| `form`, `hex_digit` | The forms of a field: hex of an exact count of lower-case digits (64-bit identifiers, 32-bit words), a flag, a result's or refusal's word, a progress point's name, printable text to the line's end, a trace record's bytes in hex |
| `result`, `refusal` | The end line's results, with whether the status is the firmware's own; the firmware's reasons to refuse the runner's line |
| `direction`, `place`, `line_kind` | Each line's tag, who writes it, and where it stands: a boot's own line, the line that opens or closes a block, a line of a block's body, a line the runner sends |
| `field`, `line_field` | Each line's fields in order with their forms; `line_field` names each for the C tables |
| `checksum` | The lines with a CRC-32 and what it covers: the runner's lines their own bytes, the end line the block's |
| `fixed_bytes` | Derived: the length of each line whose fields are all of fixed width |

Rules: `tag_reads_as_hex` and `tag_not_letters` (a tag is lower-case letters with one past `f`, so no trace record reads as a tagged line); `field_gap`; `variable_not_last` (text and a record run to the line's end); `checksum_not_last`, `checksum_without_field`; `untagged_not_record`, `record_tagged` (only the trace record is untagged); `sent_line_variable`, `sent_lengths_differ`, `sent_line_unchecked`, `sent_line_placed` (the firmware takes the runner's line by one receive of a fixed length, and checks it); `block_frame_differs` (one opening and one closing line, both naming the execution, the closing one with the result and the block's checksum); `line_bound_short`, `bounds_disordered`.

Part 2, the reading: section 23, "Capture" and invariant 7; section 24, "What the runner reports" and invariant 2.

| Relation | Content |
|---|---|
| `reason` | The reasons there is no result, ranked for the reasons found at one line |
| `run`, `limit`, `got`, `value`, `damaged`, `garbled`, `partial` | A case: the build loaded and the execution sent, bounds lowered for it, and the lines that arrived: lines of the format with their values, an end line whose checksum does not match, lines of no kind, the bytes after the last newline |
| `arrived`, `opened`, `closed`, `taken`, `inside`, `within`, `event` | Derived: each line's bytes, the block's first begin line and the first end line after it, the lines the reader takes (none after that end line), and the reasons found at each line |
| `reading` | Derived: the reason at the first line with one, by rank; else the end line's result; else `interrupted` inside a block or `no_block` |
| `earned` | What a result rests on, stated apart from the reading's rules |

Rules: `reading_differs` (a case's expected reading); `result_unearned` (a result only from a block that opens with the run's build and execution, closes with its execution and a matching checksum, and holds no ready line); `reason_is_result`; and a case's own form: `value_missing`, `value_extra`, `line_twice`, `damaged_unchecked`, `ord_gap`, `run_misfit`, `value_misfit`, `status_misfit`.

The tests check each rule on a sample that breaks it alone (or with the rules the same edit breaks, listed), every reason and result reached by a case, and two seeded faults of the reading, each a rule of `run.dl` taken out: without the execution's comparison the stale block and the end line of another execution give a result, and without the checksum the damaged block does, which `result_unearned` refuses.

## What is abstracted

The checksum's value: a case says only whether an end line's checksum is the block's (`damaged`); `tools/board/run_vectors.rb` computes it when it writes the case as bytes, and the reader's tests read those bytes. A garbled line is its length alone; the bytes it holds are the vector writer's. Time is not modeled: the runner's deadline ends a run as the end of its bytes does. The runner's flow before the start line (the ready line it waits for, the nRF54L15's reset line and acknowledgment, the checks on the reported reset reasons) is the runners' own; this specification gives those lines' shapes, and the reading starts after the start line.

## Choices this specification makes

- **One line shape for every board.** The ready line and the block's begin line carry the reset reasons as a 32-bit word and, on the ready line, whether a watchdog was found running; the nRF54L15's runner acts on them, the RP2040's reports them.
- **Every ready line carries a load token,** 16 hex digits, last. A board whose runner loads no token (the RP2040, the nRF54L15) writes `token_placeholder` there, the value a built image holds in the token's field, so a ready line has one shape on every board and a runner that loads tokens never draws one a firmware could write unloaded. The reading compares no token: after the start line any ready line is a `restart`. Before it, which ready line starts a test is the runner's own flow.
- **No byte count.** A block's bytes are bounded by `block_bytes`, and its checksum catches a dropped or inserted byte as it catches a changed one, so a count adds nothing the reader uses.
- **The build identifier is a 32-bit word,** the width of the build identifier a trace's `init` record carries, so a run and its trace name a build alike.
- **The first block decides.** The reader reads the first block after the start line, and a block of another build or execution is a reason there is no result, not a block to skip: a stale block before the right one gives no result, never a pass.
- **Lines before the block are evidence.** A fault record written before the start line was taken, a damaged line, or a stale end line, before the begin line, starts nothing; a ready line or a refusal there ends the run.

## Findings

1. **Design 23 named no checksum.** Its result block closed with an end line and the reader checked the identifiers alone; design 24's end line carries a CRC-32 over the block. Resolved by one format: the RP2040's block carries the same checksum, and design 23 says so.
2. **The start line's length.** Design 23 bounded the start line's length; design 24 receives the runner's line at the run format's fixed length, with a CRC-32. Resolved: the runner's lines are of one fixed length (`runner_line_bytes`) and carry a CRC-32 of their own bytes on both boards; design 23 says so.
3. **The ready line's fields.** Design 23's ready line named the build alone; design 24's also reports the reset reasons and whether a watchdog is running. Resolved: one ready line with all three; the RP2040 fills them from its own reset and watchdog state and its runner reports them without acting on them, as design 23 now says.
4. **The fault block before the start line.** Design 24's fault handler writes a fault block that "ends with the execution identifier" only after a start line, so before it there is no end line. Resolved: before the start line the fault record is lines of the body's kinds outside any block, which the reader keeps as evidence; after it, the record is in the block and the end line says `faulted`.
5. **Which block counts.** Design 24 reads "the first block after the start line" and lists "a stale block before the right one" among the runner's cases without saying its reading. Resolved: the first block decides, and a stale one gives no result (`other_execution`).
6. **Widths.** Neither design gives the identifiers' widths or encodings. Chosen here: lower-case hex, 16 digits for an execution identifier and a reset value, 8 for the build identifier, reset reasons, a status and a checksum.
7. **A trace record past the line's bound.** Design 24 makes a trace record of the scripted mode a line of hex digits within the block, and the format bounds every line by `line_bytes`, so a record past 127 bytes has no line; neither design said what such a record is. Resolved: `record_bytes` states the most a line carries, a firmware's build refuses an engine whose longest record (spec/trace's `fixed_record_bytes`, and an event record with its event) passes it, and a record line past the bound is read as any line past it (`long_record`).
8. **The load token had no field.** Design 25 has every ready line carry the 64-bit load token that the runner writes into the image it loads, and the runner start a test only on a ready line with this load's token; the format had no field for it, and designs 23 and 24 load none. Resolved: a ready line's last field is the token, `token_placeholder` is the built value, which the RP2040's and the nRF54L15's firmware write; designs 23 and 24 say so. Which ready line starts a test stays the runners' flow, and after the start line every ready line is a `restart`, whatever its token.
