# spec/codec

The message codec of design section 12: the wire form of every leaf type, the tag widths, the canonical form of a message type with its bound and the comparison that binds a route, and the admission rules on a descriptor's codec table: that it is its canonical form's preorder, that the slots a decode writes are exactly the slots admission checked, which constructor a decode writes as null and which as an image singleton, and which object owns each slot. Run with `ruby -I tools/strata/lib spec/codec/test_codec.rb`.

The program is `codec.dl` alone. The broken variants `broken_c1.dl`, `broken_h1.dl` and `broken_null.dl` are loaded after it by the test only.

## What is modeled

- **The wire table** (design 12, "One codec"; the retired G6 note, `669bcae:docs/gates/g6-messaging.md`, "Wire encoding"). `number` states each numeric leaf's width and how a decode extends it: by sign, by zero, or, for `f32` and `real`, not at all: the bit pattern, so a NaN's payload and a zero's sign survive. `part` states the address leaves (`pid`, `service`, `reply_to`) as numbers in a row; `counted` the leaves that create an object (`bytes`, `vector`) with the type of their count and their slots; `leaf` derives every leaf's fixed wire bytes and slot sequence. `tag_bytes` derives the tag width from a datatype's constructor count: none for one constructor, one byte up to 256, two above.
- **The canonical form** (design 12, "One codec", "Sendable types", "Routes between apps"). A form is a tree of `node` and `child` facts with its version and qualified name. `binding` gives each route its outcome: `address_on_route` when either form holds a `pid`, `service` or `reply_to` at any depth, `forms_differ` when the trees, versions or names differ, else `binds`. `f32` and `u32` are other leaves, so they do not bind.
- **A descriptor's table** (design 12, "One codec", "Send is atomic", Invariants; design 6, "Representation of datatypes", steps 4 to 6). The table is runs of entries; the root run is the message. A `datatype_entry` states its representation and its slot sequence (`layout`); every constructor has an `alternative`, which states how many slots the codec fills with zero after it; a constructor with a payload has a run (`run_of`) ending in an `end_mark`, which states whether the cursor stays in the same object (`inline`) or returns behind the reference of the object the run filled (`object`). `writes` is what the codec writes for each constructor in the owner of its datatype entry; `destination` is every entry's owner and offset.
- **Null and singleton alternatives** (design 12, "Send is atomic"; design 6, steps 5 and 6 and "Steps 5 and 6 give one rule for null"). A nullable or boxed entry names its `null_alternative`, and a boxed one its `singleton` alternatives, by constructor number. `null_ctor` derives the type's null constructor, its first nullary constructor, which need not be constructor 0.
- **Agreement with the canonical form** (design 12, "One codec": a descriptor is "its canonical form, its codec table and its figures"; retired G6 note, `schema_wire_differs`). `describes` names a descriptor's form; `matches` reads the form's tree in preorder against the table's runs: a leaf is one entry of its type and `unit` none, a tuple or record its components' entries in a row, a datatype one datatype entry with as many constructors whose alternatives' runs are the payloads, and a datatype of one constructor may also be its payload's entries alone (design 6, step 4: a flat datatype of one constructor is its payload), so a chain of one-constructor wrappers around a `u8` is the `u8`'s entry.
- **The receive destination** (design 12, Interfaces, "Virtual machine", and Verification). `span` is the root run's slots plus the words the form delivers: the origin, a tag and at most two words, for every form, and the outcome for the forms with a deadline. `slot_out_of_frame` refuses a receive whose span leaves the frame.

## Constraints

Form rules (design 12, "Sendable types" and "One codec"; retired G6 note, "The schema" and `schema_form_malformed`):

| Constraint | Design rule | Prevents |
|---|---|---|
| `form_too_large` | Design 12, "Sendable types": at most 4,096 nodes and 32 levels | A verifier stack that grows with the image |
| `children_count_differs` | The form's grammar: a tuple has at least two components, a record and a datatype at least one child, a constructor at most one payload, a vector one element, a leaf none | A reader that expects a child that is not there |
| `child_gap` | Children numbered from zero | A reader that stops at the gap |
| `leaf_type_unknown` | A leaf names a leaf type of the wire table | A leaf no codec can size |
| `vector_as_leaf` | A vector is a node with its element | A `u8 vector` and a `u16 vector` with one form |
| `constructor_misplaced` | A datatype holds constructors only, and a constructor sits only in a datatype | A constructor read as a type, a type as a constructor |
| `name_differs` | Leaves, datatypes and constructors carry a name, other nodes none | Two forms that differ only in a name no reader looks at |
| `label_differs` | A record field has a label, a child of anything else none | A field without a name; forms differing in an unread label |
| `labels_unordered` | Design 12, "One codec": a record's fields in label order | One record type with two forms; two fields of one label |

Table rules (retired G6 note, `schema_table_malformed`; design 12, "One codec"). Together they keep every walk inside the table and finite: with `lone per run` on `run_of`, every run reached from its root, and the root no alternative's run, the runs form a tree.

| Constraint | Design rule | Prevents |
|---|---|---|
| `entry_type_unknown` | An entry is a leaf of the wire table or a datatype | A walk meeting an entry it cannot size |
| `datatype_entry_differs` | A datatype entry, and only one, states a representation | A datatype with no alternatives; a representation no walk reads |
| `run_unreached` | Every entry sits in a run its descriptor reaches | An entry no walk visits and no rule checks |
| `entry_gap` | A run's entries numbered from zero | A walk that stops with the rest of the run unwritten |
| `datatype_without_constructor` | A datatype has a constructor | An entry no value decodes as |
| `one_constructor_entry` | Design 6, step 4: a flat datatype of one constructor is exactly its payload, with no tag; step 5: a scalar has two or more constructors | A decode writing a tag the wire never carries |
| `alternative_out_of_range` | An alternative names a constructor of its entry | A tag selecting past the alternatives |
| `alternative_missing` | Every constructor has an alternative | A tag selecting no action |
| `constructor_unknown` | A run or singleton belongs to a constructor with an alternative | A table part no tag selects |
| `end_mark_differs` | A run has an end mark exactly when it is an alternative's | A walk running past its payload |
| `empty_run` | Design 6, step 2: a constructor whose payload has no slots, as `of unit`, is nullary, so it has no run | A constructor a nullable entry decodes as the zero word, null, like its null constructor |
| `root_run_reused` | The root run is no alternative's run | A walk that opens objects forever and reads no byte |
| `table_too_wide` | Design 12, "Sendable types": the words a decode creates (`table_slots`, 128) | A layout, shape payload or run whose positions past the bound no check reads |

Slot, null, ownership and figure rules:

| Constraint | Design rule | Prevents |
|---|---|---|
| `alternative_slots_differ` | C1 (round 3 of the G6 review; `records:reviews/2026-12-18-gpt-6.3-astra-g6-simplicity.md@223e7be`, finding 1): every alternative writes exactly the representation's slot sequence, tag and unused slots included, a nullary one too; design 12, Invariants, "A receive never writes outside its room" | A descriptor that claims fewer slots than its decode writes, as a flat datatype of two nullary constructors claiming none |
| `alternative_unwritten` | C1: the rule is over every alternative, not over the actions the spec derives; design 12, "Send is atomic": no constructor is named twice | A constructor whose decode writes nothing, or two different things (named both null and a singleton) |
| `slot_kind_differs` | Design 6, step 4 and "Object layout"; design 12, Invariants: every reference a decode leaves is null or valid | A scalar in a slot the collector reads as a reference, a reference in a scalar slot, null or zero in a slot the type makes non-null |
| `shape_differs` | Retired G6 note, `schema_shape_differs`; design 12, Invariants, "A decoded object is whole" | An object with a word never written or a reference word holding a scalar |
| `null_constructor_differs` | Design 12, "Send is atomic": the null alternative is the type's null constructor, which need not be constructor 0; design 6, step 6 | A decode writing null for a constructor the receiver reads null as another; null in an entry no reference represents |
| `singleton_differs` | Design 12, "Send is atomic": a singleton is named only for another nullary constructor; design 6, step 6: only a boxed datatype has singletons | An object where the receiver tests for null; a singleton for a constructor whose payload the receiver reads |
| `nullable_ctors_differ` | Design 6, step 5: a nullable reference is two constructors, one nullary and one whose payload is the reference | Two constructors that decode to one reference, the tag lost |
| `nullable_payload_nullable` | Design 12, "Send is atomic": "a payload reference that a nullable representation reuses cannot itself be null"; design 6, step 5 | `NONE` and `SOME Empty` decoding alike |
| `schema_wire_differs` | Design 12, "One codec": every descriptor has a canonical form and its table; retired G6 note, `schema_wire_differs` | A decode reading the bytes of one type into the slots of another; a table nothing compares |
| `end_action_differs` | H1 (finding 2 of the same review): the admitted structure determines which object owns every destination and where that ownership ends; inline alternatives never change it | A decode that writes the slots after an inline alternative into the parent's destination, or the slots after a box into the box |
| `figure_differs` | Design 12, Invariants, "The engine relies on no figure an image chose" | A slot figure that is not the root run's length |
| `too_many_slots` | Design 12, "Sendable types": at most nine slots (owner decision of 18 December 2026, design 20) | A message wider than every receive form and `Reply.send` take |
| `destination_bound_differs` | Design 12, Interfaces: "up to thirteen slots in all" | A written-down bound that is not nine slots plus the largest set of delivered words |
| `reply_send_exceeds_call` | Design 12, Interfaces: the three address words and the message slots of `Reply.send` fit the twelve argument words of a call | A sendable limit `Reply.send` cannot take |
| `slot_out_of_frame` | Design 12, Verification: admission keeps the whole span inside the frame | A receive whose origin or outcome is written past the frame, or that starts at a negative slot |

Each constraint has a forbidden sample in the test, an accepted case with a few edits, and each sample asserts its complete findings list. A sample that edits a table so that no form describes it lists `schema_wire_differs` too, and one that leaves an alternative with no action or two lists `alternative_unwritten`. C1's sample is round 3's counterexample (`test_c1_zero_width`); H1's are an inline end mark that returns, a box's end mark that stays, and the end of a box inside a box that stays (`test_h1_forbidden`). `cases/boxes.dl` is H1's case of a box holding a flat alternative, another box and a trailing scalar, under each choice of constructors. `cases/nulls.dl` holds `reply = Data of u32 vector | Missing` (null is constructor 1), `Eof | Comma | Word of bytes * u32` (Eof null, Comma a singleton) and `packet option`, flat; its samples name constructor 0 as reply's null, give Eof a singleton, name Comma both null and singleton, and describe `packet option` as a nullable reference to `packet`. Three constraints also have a broken variant: `broken_c1.dl` lets a nullary flat constructor write nothing, `broken_h1.dl` lets every end mark inside an object return from it, and `broken_null.dl` reads a nullable entry's payload as nullable; the test shows that each constraint fires on an accepted case under its variant.

## What is abstracted away

- The verifier's order of rules and the one rule it reports: every finding is listed.
- The byte form of the table and of the canonical form: the spec states their content as relations.
- The bytes of an encoding and the walks over a value: the spec states what a walk writes for each constructor, not a value-level encoder or decoder. A float's bit pattern surviving a round trip is stated by its extension (`pattern`); the round trip of a NaN with a payload and of a negative zero belongs to the byte corpus of design 12, "Verification".
- A singleton's object: design 12 requires it to be an object of its constructor's shape in the image; the image's objects are not modeled here.

## Choices this specification makes

- **An end mark states where it leaves the cursor** (`inline` or `object`), and admission derives the same from the structure (`leaves`). The review offered this or a closing position saved with each boxed cursor; a stated action is one field checked once, and the codec's stack stays one entry per open object.
- **Every alternative states its unused slots**, a nullary one too (H1: a flat constructor with no run "needs immediate trailing-slot initialization despite having no end mark").
- **A datatype entry states its layout**, the slot sequence its representation takes in its owner; admission checks each alternative against it. The verifier checks a representation and does not derive one (design 12, Alternatives), so a layout other than `spec/layout`'s is admitted if every alternative writes it: a compiler defect the differential tests catch, never a write outside the span.
- **No width bound on a flat entry.** Design 6's three payload slots are the layout algorithm's; admission needs only that every alternative writes the layout exactly.
- **The null alternative is stated and checked**, not derived: the table names it, as design 12 says, and `null_ctor` derives the constructor it must be. A constructor named both null and a singleton has two actions, which `alternative_unwritten` refuses, so "no constructor is named twice" needs no rule of its own.
- **A shape belongs to one constructor** (`lone per shape` on `box`): a constructor shape states its tag (design 6, step 7), so two constructors naming one shape would decode alike. The shape's tag itself is not modeled.
- **Every owner is a run's name**: the message's slots are named by the root run, an opened object by its run. Descriptor and run names then never meet in `owner`, so no rule keeps them apart.
- **Label order is the byte order of the labels** (Findings 4).

## Findings

1. **The width of a `bytes` count on the wire.** Design 12 says a vector's length on the wire is a non-negative `int`, "as every count is (section 6)", and never states the count of `bytes`; the retired G6 note made it one byte while no message exceeded 256 bytes. This specification takes the design's words, an `i32` for both. Open until design 12 states it (tracker `message_codec_spec_rest`).
2. **The home of the codec's facts.** Design 12 ("One codec") says the entries a table may hold and the visit figures are `spec/image`'s, and design 18 and the tracker name `spec/layout` for a descriptor's figures. The codec's wire table, form and admission rules are one subject with no fact shared with either: they live here, and design 12's pointer should name `spec/codec` (tracker `message_codec_spec_rest`).
3. **H1 has no design text.** Design 12 states that a decoded object is whole and that a receive never writes outside its room, but not how a forward-only table tells the end of an inline alternative from the end of a boxed one; the round-3 review left the encoding to the specification. The choice is above ("An end mark states where it leaves the cursor"). Design 12, Invariants, should carry the H1 and C1 sentences (tracker `message_codec_spec_rest`).
4. **Label order is not defined.** Design 12 says a record's canonical form lists its fields "in label order" without saying which order; SML orders numeric labels by number. Both sides only need one order: this specification takes the byte order of the labels, so `10` sorts before `2`. Design 12 should state the order (tracker `message_codec_spec_rest`).

## Not yet stated

Recorded in tracker item `message_codec_spec_rest`: the descriptor's figures beyond its slots (w, objects, words, smallest encoding within the limit) with the bounds of eight objects and 128 words; the entry grammar and the visit figures per byte and per object (an entry of type `unit` is refused today only because no form matches it); a vector's element run, its agreement with the form's element, and its cases; the node codes and bytes of a form; the malformed records a decoder refuses; a `replyTo` descriptor entry agreeing across sides; and the byte corpus cases.
