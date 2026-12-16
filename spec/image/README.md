# spec/image

The image container version 1: header fields, directory record, section kinds, and the rules for one concrete image. Run with `ruby -I tools/strata/lib spec/image/test_image.rb`.

## Relations and the design they come from

All from section 10 "Container version 1".

| Relation | Content |
|---|---|
| `constant` | Alignment 4, at most 32 sections. |
| `layout` | `header` 32 bytes, `directory_record` 12 bytes. |
| `scalar` | Sizes of `u8`, `u16`, `u32`. |
| `field` | Fields of a layout: offset, size, type, meaning. The header table's rows with two fields are split (`major`, `minor` at 4 and 5; `section_count`, `cost_profile` at 20 and 22; `process_class_count`, `import_abi` at 24 and 26). |
| `section_kind` | The eight kinds (id, name, optional). |
| `image`, `image_header`, `record` | One concrete image: the header fields the rules need (header bytes, total bytes, directory offset, section count) and its directory records in order. |
| `dir_end`, `extent`, `expected_total` | Derived: end of the directory, end of the content, total rounded up to four bytes. |

Format constraints: fields of a layout have scalar sizes, start at 0, have no gap or overlap and total the layout size; kinds start at 1 and are contiguous; exactly one optional kind, and it is debug metadata; kinds and field names and offsets are unique (`lone per`). Image constraints: header bytes and directory offset are 32, at most 32 sections, header count equals record count, record indexes contiguous, one record per kind, every required kind (1 to 7) present, flags zero, four-byte aligned, outside the header and directory, ascending, disjoint, inside the total, no trailing data, total aligned. `header_bytes_not_header_size` and `total_unaligned` have cases.

## What generators should read

`field` (with `layout`), `layout`, `section_kind` and `constant` from the checked model. The `image`, `image_header` and `record` relations are test material.

## Cases

`valid` (all eight kinds, 224 bytes), `valid_empty` (kinds 1 to 7, all empty, 116 bytes), `valid_shuffled` (kinds listed in any order), `base` (a clean seven-kind image, directory 32..116, total 188), and the broken images. `missing_kind`, `directory_offset`, `record_index_negative` and `header_without_image` (a `Dangling` finding) are files. The others are derived in the test from `base` by one or two text edits (`derived` in `test_image.rb`): `header_bytes`, `total_unaligned`, `too_many_sections` (also a count mismatch), `count_mismatch`, `misaligned`, `not_ascending`, `overlap`, `in_directory`, `in_header`, `duplicate_kind` (also a missing kind), `trailing_data`, `section_past_end`, `nonzero_flags`, `unknown_kind`, `record_index_gap`, `header_missing` (a `Missing` finding). Format-level constraints are exercised by patching the text of `image.dl` in the test. Every `forbid` label fires in some test.

## Findings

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
5. **Header values not modeled.** Magic, versions, features, CRC32, cost profile, import ABI and the process class count (listed "in the quota section") need bytes or section contents.
6. **Count mismatch.** A header count different from the number of records is not stated but follows from "section count" and "at most 32"; modeled as `section_count_mismatch`. The too-many case reports two findings.
7. **Which section is last.** The design says "its last section"; with empty sections at the same offset the model takes the maximum end of any section or the directory. Any such order gives the same total.
8. **Strata.** A domain type (`kind: section_kind`) makes an unknown kind a `Dangling` finding, which skips the constraints that depend on `record`. Constraints on a layout are written once for the header and the directory record.
9. **Header values for generation.** The generator (`tools/gen`) emits the header and directory record layouts, but the magic bytes `SMLM` (only in a field's meaning), the version (major 1; no minor is named) and the little-endian byte order (only a comment) are not facts, so the loader, the fixtures and the emitter would each copy them. `section_kind.id` is typed `integer`, so the generated C lookup takes `int32_t` although the record stores a u16. Tracker `image_header_values_not_facts`.
