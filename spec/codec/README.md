# spec/codec

The message codec of design section 12: the wire form of every leaf type, the tag widths, the canonical form of a message type with its bound and the comparison that binds a route, and the admission rules on a descriptor's codec table that make the slots a decode writes exactly the slots admission checked, and say which object owns each of them. Run with `ruby -I tools/strata/lib spec/codec/test_codec.rb`.

The program is `codec.dl` alone. The broken variants `broken_c1.dl` and `broken_h1.dl` are loaded after it by the test only.

## What is modeled

- **The wire table** (design 12, "One codec"; the retired G6 note, `669bcae:docs/gates/g6-messaging.md`, "Wire encoding"). `number` states each numeric leaf's width and how a decode extends it: by sign, by zero, or, for `f32` and `real`, not at all: the bit pattern, so a NaN's payload and a zero's sign survive. `part` states the address leaves (`pid`, `service`, `reply_to`) as numbers in a row; `counted` the leaves that create an object (`bytes`, `vector`) with the type of their count and their slots; `leaf` derives every leaf's fixed wire bytes and slot sequence. `tag_bytes` derives the tag width from a datatype's constructor count: none for one constructor, one byte up to 256, two above.
- **The canonical form** (design 12, "One codec", "Sendable types", "Routes between apps"). A form is a tree of `node` and `child` facts with its version and qualified name. `form_too_large` refuses more than 4,096 nodes or 32 levels; `form_malformed` a node with a child count its kind does not allow, a leaf that is no leaf type, or a gap in the children. `binding` gives each route its outcome: `address_on_route` when either form holds a `pid`, `service` or `reply_to` at any depth, `forms_differ` when the trees, versions or names differ, else `binds`. `f32` and `u32` are other leaves, so they do not bind.
- **A descriptor's table** (design 12, "One codec", "Send is atomic", Invariants; design 6, "Representation of datatypes", steps 4 to 6). The table is runs of entries; the root run is the message. A `datatype_entry` states its representation and its slot sequence (`layout`); every constructor has an `alternative`, which states how many slots the codec fills with zero after it; a constructor with a payload has a run (`run_of`) ending in an `end_mark`, which states whether the cursor stays in the same object (`inline`) or returns behind the reference of the object the run filled (`object`). `writes` is what the codec writes for each constructor in the owner of its datatype entry; `destination` is every entry's owner and offset.
- **The receive destination** (design 12, Interfaces, "Virtual machine", and Verification). `span` is the root run's slots plus the words the form delivers: the origin, a tag and at most two words, for every form, and the outcome for the forms with a deadline. `slot_out_of_frame` refuses a receive whose span leaves the frame.

## Constraints

| Constraint | Design rule | Prevents |
|---|---|---|
| `alternative_slots_differ` | C1 (round 3 of the G6 review; `records:reviews/2026-12-18-gpt-6.3-astra-g6-simplicity.md@223e7be`, finding 1): every alternative writes exactly the representation's slot sequence, tag and unused slots included, a nullary one too; design 12, Invariants, "A receive never writes outside its room" | A descriptor that claims fewer slots than its decode writes, as a flat datatype of two nullary constructors claiming none |
| `alternative_unwritten` | C1: the rule is over every alternative, not over the actions the spec derives | A constructor whose decode writes nothing, or two different things, into its slots |
| `table_too_wide` | Design 12, "Sendable types": the words a decode creates (`table_slots`, 128) | A layout, shape payload or run whose positions past the bound no check reads |
| `slot_kind_differs` | Design 6, step 4 and "Object layout"; design 12, Invariants: every reference a decode leaves is null or valid | A scalar in a slot the collector reads as a reference, a reference in a scalar slot, null or zero in a slot the type makes non-null |
| `shape_differs` | Retired G6 note, `schema_shape_differs`; design 12, Invariants, "A decoded object is whole" | An object with a word never written or a reference word holding a scalar |
| `end_action_differs` | H1 (finding 2 of the same review): the admitted structure determines which object owns every destination and where that ownership ends; inline alternatives never change it | A decode that writes the slots after an inline alternative into the parent's destination, or the slots after a box into the box |
| `figure_differs` | Design 12, Invariants, "The engine relies on no figure an image chose" | A slot figure that is not the root run's length |
| `too_many_slots` | Design 12, "Sendable types": at most nine slots (owner decision of 18 December 2026, design 20) | A message wider than every receive form and `Reply.send` take |
| `table_malformed` | Retired G6 note, `schema_table_malformed` | A walk that reads outside the table or does not end: with `lone per run` on `run_of` and every run reached from its root, which is no alternative's run, the runs form a tree; `owner` is `lone per run` |
| `destination_bound_differs` | Design 12, Interfaces: "up to thirteen slots in all" | A written-down bound that is not nine slots plus the largest set of delivered words |
| `reply_send_exceeds_call` | Design 12, Interfaces: the three address words and the message slots of `Reply.send` fit the twelve argument words of a call | A sendable limit `Reply.send` cannot take |
| `slot_out_of_frame` | Design 12, Verification: admission keeps the whole span inside the frame | A receive whose origin or outcome is written past the frame |
| `form_too_large` | Design 12, "Sendable types"; retired G6 note, "The schema" | A verifier stack that grows with the image |
| `form_malformed` | Retired G6 note, `schema_form_malformed` | A reader that runs outside the form; a vector written as a leaf, which would make a `u8 vector` and a `u16 vector` one form; a record with two fields of one label. Label order is not checked yet |

Each constraint has a forbidden sample in the test, an accepted case with a few edits, and each sample asserts its complete findings list; most are refused by their constraint alone (the C1 sample also edits the slot figure so that only C1 is broken). `table_malformed` and `form_malformed` group several rules under one name, and not each rule has its own sample yet (tracker `message_codec_spec_rest`). C1's sample is round 3's counterexample (`test_c1_zero_width`); H1's are an inline end mark that returns and a box's end mark that stays (`test_h1_forbidden`). Each also has a broken variant: `broken_c1.dl` lets a nullary flat constructor write nothing, and `broken_h1.dl` lets every end mark inside an object return from it; the test shows that each constraint fires on an accepted case under its variant.

## What is abstracted away

- The verifier's order of rules and the one rule it reports: every finding is listed.
- The byte form of the table and of the canonical form: the spec states their content as relations.
- The bytes of an encoding and the walks over a value: the spec states what a walk writes for each constructor, not a value-level encoder or decoder. A float's bit pattern surviving a round trip is stated by its extension (`pattern`); the round trip of a NaN with a payload and of a negative zero belongs to the byte corpus of design 12, "Verification".

## Choices this specification makes

- **An end mark states where it leaves the cursor** (`inline` or `object`), and admission derives the same from the structure (`leaves`). The review offered this or a closing position saved with each boxed cursor; a stated action is one field checked once, and the codec's stack stays one entry per open object.
- **Every alternative states its unused slots**, a nullary one too (H1: a flat constructor with no run "needs immediate trailing-slot initialization despite having no end mark").
- **A datatype entry states its layout**, the slot sequence its representation takes in its owner; admission checks each alternative against it. The verifier checks a representation and does not derive one (design 12, Alternatives), so a layout other than `spec/layout`'s is admitted if every alternative writes it: a compiler defect the differential tests catch, never a write outside the span.
- **No width bound on a flat entry.** Design 6's three payload slots are the layout algorithm's; admission needs only that every alternative writes the layout exactly.

## Findings

1. **The width of a `bytes` count on the wire.** Design 12 says a vector's length on the wire is a non-negative `int`, "as every count is (section 6)", and never states the count of `bytes`; the retired G6 note made it one byte while no message exceeded 256 bytes. This specification takes the design's words, an `i32` for both. Open until design 12 states it (tracker `message_codec_spec_rest`).
2. **The home of the codec's facts.** Design 12 ("One codec") says the entries a table may hold and the visit figures are `spec/image`'s, and design 18 and the tracker name `spec/layout` for a descriptor's figures. The codec's wire table, form and admission rules are one subject with no fact shared with either: they live here, and design 12's pointer should name `spec/codec` (tracker `message_codec_spec_rest`).
3. **H1 has no design text.** Design 12 states that a decoded object is whole and that a receive never writes outside its room, but not how a forward-only table tells the end of an inline alternative from the end of a boxed one; the round-3 review left the encoding to the specification. The choice is above ("An end mark states where it leaves the cursor"). Design 12, Invariants, should carry the H1 and C1 sentences (tracker `message_codec_spec_rest`).

## Not yet stated

Recorded in tracker item `message_codec_spec_rest`: the descriptor's figures beyond its slots (w, objects, words, smallest encoding within the limit) with the bounds of eight objects and 128 words; the entry grammar and the visit figures per byte and per object; a vector's element run and its cases; the null and singleton alternatives (which constructor is null, that a nullable payload is not itself nullable, the `reply` and `Eof | Comma | Word` cases and their forbidden samples); the agreement of a table with its canonical form (`schema_wire_differs`); the node codes and bytes of a form; the malformed records a decoder refuses; and the byte corpus cases.
