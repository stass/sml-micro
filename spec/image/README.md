# spec/image

The image container version 1: header fields, directory record, section kinds, and the rules for one concrete image; and the form of the code section and the function table: the function word, the bounds of the two sections, and the three rules on their form with their order and the place each refusal names. Run with `ruby -I tools/strata/lib spec/image/test_image.rb`.

The program is [`spec/isa/code_unit.dl`](../isa/code_unit.dl), then `image.dl`. The size of a code unit and the width of a PC are facts of both this specification and `spec/isa`, and that file states them once for both.

## Relations and the design they come from

All from section 10 "Container version 1". Part 3 also from the G3 note, "Functions and the code section", and section 9 "Execution contract" for the place a refusal names.

| Relation | Content |
|---|---|
| `constant` | Alignment 4, at most 32 sections; the values of a version 1 header: the magic (ASCII `SMLM` as the little-endian u32 0x4D4C4D53), major 1, minor 0, cost profile 1, import ABI 1. Derived: `max_code_units` (2^24, the code units a PC of `code_unit.dl`'s `pc` numbers) `max_functions` (65,536, the range of a function ID in one code unit) and `max_frame_slots` (256, from the width of the last slot field: the frame bound slot assignment refuses above). |
| `layout` | `header` 32 bytes, `directory_record` 12 bytes. |
| `scalar` | Sizes of `u8`, `u16`, `u32`. |
| `field` | Fields of a layout: offset, size, type, meaning. The header table's rows with two fields are split (`major`, `minor` at 4 and 5; `section_count`, `cost_profile` at 20 and 22; `process_class_count`, `import_abi` at 24 and 26). |
| `section_kind` | The eight kinds (id, name, optional). |
| `image`, `image_header`, `record` | One concrete image: the header fields the rules need (header bytes, total bytes, directory offset, section count) and its directory records in order. |
| `dir_end`, `extent`, `expected_total` | Derived: end of the directory, end of the content, total rounded up to four bytes. |
| `word`, `word_field` | A word of bytes split into bit fields (shift, width, meaning). The function word: 4 bytes, `entry` in bits 0 to 23, `last_slot` in bits 24 to 31. A field is named first, so a column typed `word_field` names a field. |
| `place` | What a refusal names besides its rule: `:section` (the section the rule names) or `:function` (a function, or none where there is none: code and no function). A `breach_at` counts as a breach only for a rule whose place is `:function`. |
| `form_rule` | `code_section_size`, `function_table_size`, `functions_do_not_tile`, each with its `rank` (the order they are tried in) and its `place`. |
| `function_word` | One concrete image's function table: its words in table order, keyed by function ID (0 to 65,535). |
| `code_section`, `function_table`, `code_units`, `function_count`, `function_field`, `entry_before` | Derived: the two sections' sizes in bytes from the directory, their counts of whole entries, every field of every function word, and the entry of the function before each. |
| `breach`, `breach_at`, `refusal`, `first_refusal`, `first_refusal_function`, `well_formed` | Admission of the form: each rule an image breaks, and for the tiling rule each function that breaks it; the first rule by rank and, for a rule whose place is a function, the least such function; an image that breaks none. |

Format constraints: fields of a layout have scalar sizes, start at 0, have no gap or overlap and total the layout size; kinds start at 1 and are contiguous; exactly one optional kind, and it is debug metadata; kinds and field names and offsets are unique (`lone per`); a word field lies inside its word (`word_field_outside_word`), no two share a bit (`word_fields_overlap`), and every bit of a word belongs to a field (`word_bits_not_covered`: a bit no field holds is read by no rule, so one function would have two words). The entry of a function word holds every PC (`entry_cannot_hold_pc`). Image constraints: header bytes and directory offset are 32, at most 32 sections, header count equals record count, record indexes contiguous, one record per kind, every required kind (1 to 7) present, flags zero, four-byte aligned, outside the header and directory, ascending, disjoint, inside the total, no trailing data, total aligned. `header_bytes_not_header_size` and `total_unaligned` have cases. Two constraints keep a case's words in step with its table's bytes, so the tiling it is judged by is the one its bytes hold: no word past the end of the table (`function_word_outside_table`) and, when `function_table_size` admits the table, a word for each of its words (`function_words_not_stated`).

The form rules are not constraints. As in `spec/isa`, a refusal is data: a refused image is a database with no finding and rows in `breach`, and a finding always means a defect of the specification or of a case. An image is refused for the first rule by rank; the functions are admitted after it (by `spec/isa`, function by function), so the whole order is the image's rules, then the functions.

## What generators should read

`field` (with `layout`), `layout`, `section_kind`, `word`, `word_field`, `place`, `form_rule` (keyed by rank) and `constant` from the checked model. The `image`, `image_header`, `record` and `function_word` relations are test material.

## Cases

`valid` (all eight kinds, 224 bytes), `valid_empty` (kinds 1 to 7, all empty, 116 bytes), `valid_shuffled` (kinds listed in any order), `base` (a clean seven-kind image, directory 32..116, total 188), and the broken images. `missing_kind`, `directory_offset`, `record_index_negative` and `header_without_image` (a `Dangling` finding) are files. The others are derived in the test from `base` by one or two text edits (`derived` in `test_image.rb`): `header_bytes`, `total_unaligned`, `too_many_sections` (also a count mismatch), `count_mismatch`, `misaligned`, `not_ascending`, `overlap`, `in_directory`, `in_header`, `duplicate_kind` (also a missing kind), `trailing_data`, `section_past_end`, `nonzero_flags`, `unknown_kind`, `record_index_gap`, `header_missing` (a `Missing` finding). Format-level constraints are exercised by patching the text of `image.dl` in the test. Every `forbid` label fires in some test.

The images of the form rules are built from [`samples.rb`](samples.rb) (`form_image`, and `FORMS`, which names every image below but the four at the bounds; `tools/gen/vectors.rb` writes those with the verdict the model derives as vectors of the runtime's admission test): kinds 3 to 7 empty, then the function table and the code section last, so that sections of any size break no container rule. Each asserts that the image has no finding, the first refusal with its function, and every rule and function broken. Admitted: one function with entry 0, no function and no code, entries up to 2^24 - 1 in 2^24 units, and 65,536 functions. Refused: an odd code section, one unit past 2^24, a table of five bytes, one word past 65,536, a first entry not 0, two equal entries (function 1), entries 0, 5, 3 over four units (function 1, with function 2 also broken), one word over no code (function 0), code and no function (no function), and two images that each break two rules, refused for the lower rank. The case of 65,536 functions is most of the test's time.

## Findings

### The code section and the function table (G3, G1)

1. **Which function `functions_do_not_tile` names.** G3 says the three rules on form "name the rule and, where there is one, the function", and does not say which function. G1 proposed a definition and left it to G3 to state. Choice: G1's proposal. The entries are tested in table order, entry 0 against zero, every later entry against the one before it, and each against the count of code units, and the function named is the least that fails; code with no function names none. Entries 0, 5, 3 over four units name function 1. Open until G3 states it (tracker `g3_memory_abi_calls`); design section 10 does not say it either.
2. **The code unit is a fact of two specifications.** `code_section_size` refuses an odd count of bytes, which is the size of a code unit, and the bound of 65,536 functions is the range of an ID in one code unit; `spec/isa` already states that size. The two specifications are separate programs, so the fact moved to `spec/isa/code_unit.dl`, which both load first; `spec/isa` derives its `code_unit_bytes` from it. G3 ("What the specifications must gain") does not name the dependency.
3. **The function word is a `word`, not a `layout`.** G3 proposes the function word "as layouts" with a field that is a run of bits. A layout here is a record of byte fields, so the word is stated as `spec/isa` states its instruction word: rows of `word_field` with a shift and a width, here with the word they belong to and a meaning. The bound of 2^24 code units is derived from the width of the entry rather than stated beside it. The two specifications now each have a `word_field` relation, of different shapes, and only this one checks that every bit belongs to a field (tracker `word_fields_stated_twice`). The ranges of `function_word` (an ID to 65,535, a value to 2^32 - 1) are literals beside the derived bounds (tracker `strata_interval_bounds_name_constants`).
4. **"There is code"** is read as at least one whole code unit. A code section of one byte is refused first by `code_section_size`, so the reading changes no refusal.
5. **A refused table's words.** The tiling breaches are derived from the words a case states. A table refused by `function_table_size` need state none (one of 65,537 words states none), so its tiling breaches may be incomplete; they are never reported, because `function_table_size` comes first.
6. **A refusal and its PC.** Section 9, "Execution contract", says that the rule fixes the kind of place and that the rules on form name the section or a function, and section 10, "Verification", says the same. `place` states that reading. Closed by the design.
7. **Strata.** A value computed in a rule body (`g = f - 1`) is bound only after every atom of the rule, so a join on it is a scan, and the check grows with the square of the count of functions; with the key in the head it grows linearly. `entry_before` carries the computed key in its head instead (tracker `strata_computed_keys_join_late`).

### Second review

1. **F02, header and index.** `lone per image` allowed an image with no header; `image_header` is now `one per image`, so a declared image with no header is a `Missing` finding (case `header_missing`; the constraint `header_missing` is gone). `record_index_negative` makes record indexes nonnegative (case `record_index_negative`).

### Strata features used

- `image_header ... one per image` replaces the constraint `header_missing`: the finding is now `Missing` (relation `image_header`, key `image`) instead of a `Violation`.
- Blocks: `layout(...) { field(...). }` and `image(id: ...) { image_header(...). record(...). }` leave out the repeated first column.
- Broken images are text edits of `cases/base.dl` loaded with `database(text:)`, not copied files. Not used: `with`/`replace`, because the findings name the image and the edits keep each image's own name; a parent clause from `record` to `image_header`, because records of a header-less image would then also dangle.

### Resolved in design draft 0.4

1. **Offsets.** Decision: record offsets count from the start of the image (not the section). Design: "Offsets count bytes from the start of the image."
2. **Order.** Decision: records are in ascending offset order; the kinds may be listed in any order (`valid_shuffled`). Design: "Sections are four-byte aligned, disjoint, in ascending order of offset ... The records may list the kinds in any order".
3. **Empty sections.** Decision: allowed (a zero-length section cannot overlap; equal offsets are not descending). Design: "a section may be empty".
4. **Padding and "no trailing data".** Decision: total = end of the last section (or of the directory) rounded up to four, and the header says exactly that. Design: "The image ends at the end of its last section rounded up to four bytes, and the total size in the header says exactly that, so there is no trailing data." A total below that is either `section_past_end` or, if unaligned, `total_unaligned` (see the comment in `image.dl`), so `total_unaligned` is not redundant and fires alone in `total_unaligned`.
5. **Required kinds.** Decision: kinds 1 to 7 must have a record, kind 8 may be absent; `missing_required_kind` and case `missing_kind`. `valid_empty` now has seven zero-size records. Design: "Kinds 1 to 7 are always present, with a zero count in an empty table. Kind 8 is optional."
6. **Constraints with no case.** `header_bytes_not_header_size` (case `header_bytes`) and `total_unaligned` (case `total_unaligned`) now fire. `header_without_image` could never fire: the typed `image` column makes an undeclared image a `Dangling` finding first, so the constraint is removed and the case asserts the `Dangling`.

### Open

1. **Header table rows with two fields** (offsets 4, 20, 24) give one offset for two fields. Choice: split (`major`, `minor` at 4 and 5; 20 and 22; 24 and 26); the total of 32 then holds with no gap.
2. **Zero padding.** "With zero padding" cannot be checked: the model has no image bytes, only the directory.
3. **Unknown kinds.** Not stated whether a kind 9 or above is rejected by the container check or ignored. Choice: a `Dangling` finding, which also hides the `missing_required_kind` check for that image (it depends on `record`).
4. **Checked by subtraction.** Not expressible: Strata integers are exact, so a C overflow is not modeled.
5. **Header values not checked against an image.** The values version 1 fixes (magic, versions, cost profile, import ABI) are `constant` facts; an image here has no bytes, so required features, the CRC32 and the process class count (listed "in the quota section") are not modeled, and `spec/bytes` checks a fixture's header bytes against the constants.
6. **Count mismatch.** A header count different from the number of records is not stated but follows from "section count" and "at most 32"; modeled as `section_count_mismatch`. The too-many case reports two findings.
7. **Which section is last.** The design says "its last section"; with empty sections at the same offset the model takes the maximum end of any section or the directory. Any such order gives the same total.
8. **Strata.** A domain type (`kind: section_kind`) makes an unknown kind a `Dangling` finding, which skips the constraints that depend on `record`. Constraints on a layout are written once for the header and the directory record.
9. **Header values for generation.** The magic, the version, the cost profile and the import ABI are stated by design 10 and are `constant` rows the generator emits, so the loader, the fixtures and the writer read them rather than copy them. `section_kind.id` is typed 0..65535, the u16 of the directory record, so the generated C lookup takes a `uint16_t`. Byte order stays a comment: every reader has one little-endian load and no table could drive it.
