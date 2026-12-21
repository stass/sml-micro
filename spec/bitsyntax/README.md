# spec/bitsyntax

The bit syntax of design section 7: which term each format takes in a pattern and in a builder and the verdict on every other pairing, the rules on names, pins, binders and sizes, which checks are static and what each check reads, the order rule of `parse` with its results, the three phases of a build, the appends and close of a writer, the reassembly bound of a transport, and the match check's reading of bit patterns. The vectors are run by the rules themselves: each states the result the design gives it, and a constraint fires where the rules give another.

The program is `bitsyntax.dl` alone. The telemetry frame's wire vectors stay in `spec/bytes/telemetry.txt`, their one home; `test_bitsyntax.rb` reads its `frame` lines and parses each under the telemetry layout of `cases/telemetry.dl`.

## What is modeled

| Rule | Relations | Design 7 |
|---|---|---|
| Legal segment pairs and the verdict on every other pair, with the diagnostic it names | `legal`, `refusal`, `segment_refused`, `pair_unjudged`, `pair_judged_twice` | "Syntax" |
| The terms the grammar can write: integer, word, real and character literals, with a word literal legal on an unsigned field only | `term`, `literal_term`, `field_literal` | "Syntax" |
| Integer widths, little-endian width, the unsized field of a pattern last, a literal outside its field | `width_out_of_range`, `little_endian_width`, `unsized_not_last`, `literal_out_of_field` | "Syntax" |
| Binders distinct; pins (in scope, of the field's type, never an own binder); the binder of an integer field that reuses an integer variable's name, with the same type or another | `binder_repeated`, `pin_*`, `binder_shadows_integer_variable`, `binder_reuses_other_integer_type` | "Binders and pins" |
| Names in sizes: an earlier binder or a constant in a pattern, an integer type in both forms; a builder term of the field's type | `size_forward_reference`, `size_names_enclosing_variable`, `size_names_non_integer`, `term_type_differs` | "Sizes", "Syntax" |
| A `bytes` field needs a `bytes` subject | `bytes_field_over_bits_subject` | "Bytes and bits" |
| The checks of a field, what each reads, its due field | `has_check`, `reads`, `due` | "Checks and what each reads", "The order rule" |
| Static checks and their compile errors | `phase`, `static_size_invalid`, `static_misaligned`, `static_end_beyond_int`, `static_not_whole` | "Static checks" |
| Sizes computed in `int`, `div` and `mod` floored, valid or not; a literal in a size or a `max` fits `int`; a `max` is a constant | `nval`, `nfail`, `exact`, `size_ok`, `size_out`, `size_literal_out_of_int`, `max_constant`, `max_value`, `max_not_constant` | "Sizes" |
| `parse`: presence, content, the checks due at each field, the first failure, the known extent | `failure`, `first_failure`, `placed`, `known_extent`, `parsed` | "Parsing a prefix" |
| Views: a value is its bits, wherever it lies in its owner | `view`, `bit`, `significant`, `prefix_value` | "Where a value lies in its owner cannot be observed" |
| A build: evaluate, check, write; the bits written | `fault_at`, `build_fault`, `one_bit`, `out_byte` | "Construction" |
| Appends, truncation, the close of a writer's scope | `acted`, `count_before`, `closed_as` | "Writers" |
| Reassembly compared on totals after every `Need` | `waits` | "Fragmented input" |
| The match check over bit patterns: the lengths a clause admits (from a constant up, or one), its free tests, coverage at each clause and at the end | `match`, `unit_of`, `at_least`, `exactly`, `free_test`, `blocked`, `covering`, `covered`, `reaches_none`, `clause_redundant`, `match_not_exhaustive` | "Matching a complete value" |

A vector constraint (`parse_differs`, `binding_differs`, `build_differs`, `writer_differs`, `reassembly_differs`) compares a stated result with the derived one. The shape constraints (`segment_incomplete`, `node_undefined`, `owner_not_hex`, `view_outside_owner`, `input_not_bytes`, `input_of_builder`, `build_of_pattern`, `action_unknown`) keep a case's facts well formed.

## What is abstracted away

- The kind of a literal in a size or a `max`: a size literal is stated by its value as an `int` literal. A word, real or character literal there is a type error that the compiler's typing tests hold.
- Expressions. A builder's parenthesized term is stated by the value it computes, and an operand's own effects and faults are not modeled; the first phase faults only in sizes. An append whose operand appends to the same writer is stated as two appends, the inner one first.
- Types beyond what a rule reads: a variable's type, the type a field binds. `int` is `i32`, one type, written `:i32`. Inference of an open subject type is not modeled; a vector states its input's type and a match its subject's.
- Destinations: the limit of a byte or bit string and the room of a region, the heap or a writer at the write phase belong to section 6 and `spec/layout`; vectors at those limits are left to them. A writer's outcomes are a function of its capacity, its count and the length of a value.
- The callback's result is its disposition word, zero exactly for `Ok ()`; which representation gives which word is `spec/layout`'s.
- Fuel, chunks, windows and loads: what a step costs is `spec/isa`'s and the counting tests'. Hand-assembled images with forged views are not modeled: every view here lies inside its owner.

## Cases

| File | Content |
|---|---|
| `competition.dl` | Layouts R, S, T, U and W of the retired G9 note, every row |
| `prefix.dl` | Operand order, remainders, the empty layout, large sizes, `div` and `mod`, pad skipped unread, the zero check `0:uN`, pins (match, mismatch, sizes not static, values outside their fields), static verdicts made at run time, a `max` that names a top-level constant, the least `int` as a size literal, a word literal tested |
| `views.dl` | Views off a byte boundary, padded with zeros and with ones; layout H |
| `builds.dl` | The builder table, an unsized operand in the middle, a size name beyond `int`, an end beyond `int`, the telemetry frame, a word literal written |
| `writers.dl` | The writer table, the nested append, truncations, dispositions and a region left open; the reassembly table |
| `refused.dl` | One layout for each refusal, each breaking only it |
| `forms.dl` | Accepted forms (the binder rule's accepted cases, `_` in a pattern, `pad` in a builder, an `int` variable pinned on and written to a field that binds `i32`) and matches: the loops over `bytes` and `bits`, a wildcard after a loop, heads of two widths in both orders, one lengths below an open clause, a counted field (leftover input after it, sizes that differ), a pin, one lengths and floors that are not whole bytes, a clause no length reaches, repeated and distinct content tests, coverage that needs a field's value |
| `telemetry.dl` | The telemetry layout, run over the frames of `spec/bytes` |

`ZEROSn` in a case stands for n zero bytes; the test expands it.

## Findings

1. **The loop of "Matching a complete value" was not exhaustive under the match check's reading.** The design read every check that is not static as able to pass and to fail on any subject, so `case b of <<x:u8, rest:bytes>> => ... | <<>> => ...`, the example the section costs, needed a last clause. Closed by design change (design 7, "Matching a complete value"; tracker `bit_match_check_length_coverage`): the match check reads the subject's length exactly. Presence at a static end and no leftover input after a static last end are facts about the length, over the lengths the subject's type admits (any number of bits for `bits`, whole bytes for `bytes`, no upper bound); every other check that is not static is free. One reading serves exhaustiveness and redundancy, so case `loop` is exhaustive and the `_` of `loop_any` is redundant.
2. **When two clauses make the same test was not stated.** Closed by design 7, which states it as the spec has it: two checks are the same test when they are the same kind of check of a field and the two clauses agree on the formats and sizes of every segment up to and including that field, a size that reads a binder agreeing when it reads the binder of the same field, and, for a literal or a pin, on the literal or the pinned name; the names of binders do not matter. Only free tests need it: a clause is redundant when every length it admits is admitted by earlier clauses whose free tests are all among its own.
3. **The retired note checked padding.** It had a content check for `pad` with the reason `Padding`. Design 7 skips `pad` unread and has the reasons `Literal`, `Length` and `Alignment`; the vectors follow the design: `02 F3` under layout R gives `Bad (Alignment, 12)`, not `Bad (Padding, 8)`, and pads with a set bit give `Done`.
4. **The retired note's writer close and object limits are superseded.** It accepted only the dispositions 0 and 1 and refused a boxed error; design 7 discards on every word but zero, accepts every representation, and faults with `RegionLimit` when the scope's mark is not innermost. Its heap limit of 1,020 bytes against 262,136 in a region contradicts design 7's one limit for every location; those rows are not carried over.
5. **The telemetry fixture's `boundaries` line lags the rule for `Need`.** `spec/bytes` Finding 3 and tracker `telemetry_need_per_extent`; the frames themselves agree with this spec.
6. **A pin may name a constant**, a top-level `val` of an integer type. Design 7 says "a variable or a constant in scope"; the spec gives constants a type, so the pin's type test applies to them as to variables.
7. **The spec typed `int` apart from `i32`.** Design 4 says they are the same signed 32-bit type, so a pin of an `int` variable on a field that binds `i32`, or an `int` variable written to such a builder field, was refused here and accepted by the compiler, and the binder of such a field reusing an `int` variable's name drew the advice to convert and pin instead of "write ^x". Closed by recorded decision (design 20, "`int` in bit syntax"): the spec has one type, `:i32`, and cases `int_pin`, `int_term` and `int_binder` state the three pairings.
8. **A `max` that is not a constant had no rule.** Design 7 says a `max` is a constant, and the spec stated a `max` by its value, which cannot be anything else. Closed by design change (design 7, "Sizes", which says it of both forms; design 20, "A `max` is a constant"): a `max` is a node, and `max_not_constant` refuses a binder of the pattern, a variable of the builder or an expression.
9. **A literal in a size had no range.** The spec gave a size literal its value, so `bits(4294967296 - 4294967295)` was a valid size of 1. Closed by design change (design 7, "Sizes"; design 20, "Literals in sizes"): a literal in a size or a `max` is an `int` literal that must fit `int`, static or not; `size_literal_out_of_int` refuses it, and an out-of-range literal gives no value to the arithmetic.
10. **The term set left out literals the grammar can write.** Design 7 said a literal term is an integer literal, and the spec had no word, real or character literal. Closed by the owner's decision (design 20, "Word literals in bit syntax"): a word literal is a term of an unsigned field, and the term set holds every term the grammar can write, a word literal on a signed field and a real or character literal on any integer field each with its own diagnostic.
11. **A `max` that names a constant whose value is outside `int` is not stated.** Design 7 computes a size in `int` and refuses a literal outside it, but says nothing of a top-level `val` of a wider type named as a `max`; the spec takes its value as written, so `bytes(2 max big)` with `big` a `u32` of 3000000000 bounds nothing. Open: tracker `bitsyntax_compiler_gaps`.
