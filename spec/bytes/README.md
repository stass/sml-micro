# spec/bytes

Byte-level fixtures (plan item M0.6) that decoders test against: the container loader of M2.4 and the bit syntax of M7. This is not a Strata specification. `test_bytes.rb` checks every fixture against a source that does not read it and runs with the specifications (`make spec`, or `make check C=spec/bytes`).

## Form

Text, ASCII, one form per fixture and no binary copy: a binary file with a hex listing beside it would be two copies of one fact. Text diffs and reviews line by line, and a C, OCaml or Ruby test reads it in a few lines. `#` starts a comment that runs to the end of the line; blank lines are ignored. A byte is two hex digits; bytes are separated by spaces and listed in file order.

## Files

| File | Content | Checked against |
|---|---|---|
| `telemetry.txt` | The five wire vectors of the telemetry frame as `fdda6c8:docs/design/07-binary-data.md` states them in "Worked example · telemetry frame", with their `parse` results, and the split points of the first. | The parse rules of section 7, "Parsing a prefix", read for this one layout (`parse` in the test). |
| `empty_image.hex` | The 116-byte container of image `empty` in `spec/image/cases/valid_empty.dl`: the header and seven empty sections at offset 116. | `spec/image` evaluated by Strata: field offsets, sizes and types, the header values it models and the directory records. CRC-32 by Ruby's Zlib. |
| `trace_base.hex` | The replay trace of `spec/trace/cases/base.dl`, 20 records, 644 bytes: each record's 16-byte header, then its payload, the fields the case does not state zero. Written once by `tools/gen/trace_vectors.rb`'s encoder; the runtime's trace reader reads it (`runtime/test/test_trace_reader.c`). | A decoder in `test_bytes.rb` written from design section 17's header (kind, zero, length, sequence, fuel, little-endian) and `spec/trace`'s kind codes and field types alone, summing the offsets itself: every record and every value the case states. |
| `trace_load.hex` | The replay trace of `spec/trace/cases/load.dl`, 13 records, 644 bytes: a load of two entries with their list elements, storage observations and the left-out entry, in the form of `trace_base.hex`. Written once from the case's facts by an encoder of the same form. | The decoder of `trace_base.hex`, over the load's kinds: every record and every value the case states. |
| `constants_every.hex` | The 120-byte constant section of sample `every_constant` in `spec/image/samples.rb`: ten objects, one of every shape a constant may have, each its header word and then its payload. | `spec/image` evaluated by Strata over the sample: the section's size, every word the sample states (the rest zero), the starts and the objects (offset, size, shape), and that admission admits it. A decoder in `test_bytes.rb` written from the object header alone (size in the low 16 bits, shape in the 15 above, top bit clear) walks the headers from word 0 and must end at the end of the section. |
| `schemas_every.hex` | The 312-byte image of every word that the table of a message descriptor may have (`spec/image`, part 10): four shapes, a singleton, two descriptors, and a quota section that states the message limit alone. Written by `compiler/test/test_schema_section.ml`. | `schema_decoder.rb`, a decoder that reads field positions and ids from `spec/image`'s facts and shares no code with the writer: the facts it finds are those the test states, and `spec/codec` admits them, figures included, under the limit that the test reads from the first word of the quota section. |
| `devices_every.hex` | The 292-byte image of the needs of two classes, a pin and a bus of one and a pin of the other under the same field name, and of the two calls that name them (`spec/image`, part 8; `spec/isa`, DEVICE). `test_bytes.rb` reads it by the layouts alone. |
| `root_maps_every.hex` | The 48-byte root-map table of sample `every_window` in `spec/image/samples.rb`: six entries, each a key word and a bitmap word, covering the first, second and last windows of a 256-slot frame, a PC past the code and the largest key. | `spec/image` evaluated by Strata over the sample: the table's size and the slots `root_map_slot` finds at each PC; the test decodes the bytes knowing only the entry's two words and the key's split. |

### telemetry.txt

`frame HEX... = RESULT` gives `parse` of exactly these bytes. `RESULT` is `need BITS`, `bad REASON BIT` (reason `literal` or `length`, bit offset of the error) or `done BITS NAME VALUE...`, with the fields the design states: `version`, `flags`, `length`, `temperature`, and `body_at`, the bit where the payload starts. Numbers are signed decimal with no leading zero. The results are the design's table; `done 48` of the fourth frame leaves `EE` unread.

`boundaries B...` gives the split points of the first frame. The design asks for "the first row split at every bit position". Read here: for every k from 0 to 71, the first k bits of the frame are a prefix, and `parse` of that prefix gives `need b - k`, where b is the least boundary above k. A decoder that takes fragmented input (section 7, "Fragmented input") also checks that resuming with the remaining 72 - k bits gives the first frame's result; this directory's test has no such decoder. The boundaries are the ends of the fields (magic 8, version 11, flags 16, length 32, temperature 48, body 72), from "A fixed field reports a deficit to its end before its literal is tested" and "`Need` gives the deficit in bits to the next boundary the parser can know about".

### empty_image.hex

Values and their sources. From `spec/image` (case `valid_empty`): header bytes 32, total bytes 116, directory offset 32, section count 7, and the records (kinds 1 to 7, flags 0, offset 116, bytes 0). From design section 10: magic `SMLM`, major 1 ("Container version 1"); required features 0 (no feature bit is defined, and an unknown set bit rejects the image); process class count 0 (no process class; the quota section is empty, so this is a container that is read and no image that a load admits, which would state a message limit). From `spec/image` alone (Findings 1): the minor version of `instruction_set`, the cost profile, import ABI 1. The CRC32 field, stored little-endian, is the IEEE reflected CRC-32 of the 116 bytes with the CRC field zero.

### trace_base.hex

The bytes of every field the case states come from `spec/trace/cases/base.dl`; the event bytes of its `record` records and the fields it does not state are zero, which the reader does not check.

### constants_every.hex

Written once from the sample's facts (`constant_word`, `constant_object`) with the objects as comment lines; the test checks it against the same facts, so a change of the sample shows as a failing test, not a silent drift. The runtime admits sections of this form (`runtime/test/test_admission.c`, `runtime/test/test_object.c`), but no runtime test reads this file.

### root_maps_every.hex

Written once from the sample's entries with each entry's PC, window and slots as comment lines; the test checks it against the facts, so a change of the sample shows as a failing test. The runtime admits tables of this form and looks maps up in them (`runtime/test/test_admission.c`, `runtime/test/fuzz_shapes.c`), but no runtime test reads this file.

## Findings

1. **Header values the design does not state.** The minor version and the import ABI number of version 1 were not given; the fixture chose them. Closed: `spec/image` states both, and the minor version changes with the instruction set and with a layout that a load reads.
2. **Header values not in spec/image.** `test_bytes.rb` stated the magic, versions, features, cost profile, process class count and import ABI itself. The values version 1 fixes are constants of `spec/image`, which the test reads; it states only the required features and the process class count, which depend on the image, each with its design source.
3. **Need inside a field.** The design does not give the `Need` of a prefix that ends inside the fixed part. Three readings:
   - Per field (chosen): the deficit to the end of the field the prefix ends in, so 8 bits need 3 (the end of the version). Support: "A fixed field reports a deficit to its end before its literal is tested", and adjacent fixed-width checks are combined only "when diagnostics and the staged `Need` behavior are preserved", which makes the staging per field.
   - Per byte: the deficit to the next byte boundary, so 8 bits need 8. Suggested by "checks the magic after byte 1, the version after byte 2 and the length after byte 4", which counts bytes; read here as describing byte-granular input arriving, where byte 2 is the first byte at which the version is complete.
   - Per known extent: the deficit to the end of everything known, "it can grow once a length field arrives", so 8 bits need 40 (the end of the temperature) and 32 bits need 40 (the end of the body).

   Gate G9 (tracker item `g9_binary_data_writers`) settles the bit positions reported; the boundaries line changes with its answer.
