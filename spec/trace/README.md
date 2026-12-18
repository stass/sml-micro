# spec/trace

The replay trace, format version 1: the record header, the record kinds with their codes and roles, the fields of each payload at their widths, the codes of the enumerated fields, the offsets and lengths derived from them; and the reader of a trace or a schedule: its grammar, its limits, its refusals in the order it checks them, and the three readings (complete, partial, refused). Run with `ruby -I tools/strata/lib spec/trace/test_trace.rb`.

The program is `trace.dl` alone. Design section 17 keeps the contract (what each record holds, what the reader refuses, the readings); this specification is the one source of the layouts, the codes and the order of the checks, which the writer, the reader and the independent decoder of a trace share.

## Relations and the design they come from

Part 1, the format: section 17, "The recorder and the replay trace"; the members of `init` from section 14, "Types" (`struct smlm_config`, `struct smlm_port`'s `tick_hz`).

| Relation | Content |
|---|---|
| `constant` | The format version (1) and the header's size (16), which is checked against the size derived from its fields |
| `wrap` | The modulus of the sequence number, derived from its field's width |
| `scalar`, `scalar_max` | The unsigned little-endian widths and their largest values (derived) |
| `layout`, `field` | The header and each kind's payload: fields in the order they are written, each a scalar or, last, the `:bytes` a kind carries |
| `kind`, `role` | The 19 kinds of section 17's table, coded from 1 in its order, each an input, an output or the end |
| `open_layout` | A kind whose payload a gate has not yet stated (`load`, G8a) |
| `carry` | The bytes a kind carries, and the field of `init` that gives their length (`record`: `event_bytes`) |
| `enum_value` | The codes of `verdict.verdict`, `turn_end.cause` and `tranche.kind`, from 0 |
| `offset`, `fixed_bytes`, `max_payload`, `max_carry` | Derived: each field's offset, each layout's fixed size, the longest payload the length field holds, the most bytes a carrying kind may carry |

Part 2, the reader: section 17, "Reading a trace" and "Replaying".

| Relation | Content |
|---|---|
| `trace`, `mode` | One trace or schedule and which it is |
| `engine` | The replaying engine's cost profile and event record size; its format version is this specification's |
| `limit`, `limit_name` | The reader's limits on bytes, records, memory and total fuel, which the tool sets and the trace never does |
| `requires` | The memory `init`'s configuration requires, as `smlm_required` gives it on the reading host |
| `rec`, `value`, `trailing` | The decoded records (header, and the payload fields the rules read) and the bytes after the last whole record |
| `read_field`, `covers`, `read_value` | The payload fields the rules read, the fields a record's length holds whole, and the values the rules read, only through `read_value`: a case states a `value` for every read field its record holds and for no field it does not hold |
| `header_code` | `SMLM_OK` (0), which `init`'s result is compared with, as `include/smlmicro.h` gives it |
| `context`, `at`, `step`, `asked`, `host_call`, `decision`, `run_ctx`, `observes`, `may_return`, `call_ctx`, `call_from`, `call_to`, `init_to`, `may_end` | The grammar: the reader's state before each record, the records each state allows, and the states a reading may end in |
| `refusal_rule` | The refusals by name, ranked in the order the reader checks them |
| `fault`, `first_fault`, `refusal`, `reading` | Every rule a record or the end breaks; the refusal (the first record, by its sequence number, and its first rule); the reading |

A refusal is data, as in `spec/image`: a refused trace is a database with no finding, one `refusal` row and the reading `refused`. Bytes after the last whole record (`trailing`) count against the byte limit before they are refused as `truncated`. A finding always means a defect of the specification or of a case.

## What generators should read

`constant`, `scalar`, `layout`, `field`, `offset`, `fixed_bytes`, `max_carry`, `kind`, `carry`, `enum_value`, `open_layout`, `limit_name` and `refusal_rule` from the checked model; never `header_code`, whose values are the header's. `enum_value` gives the codes a writer writes in an enumerated field. A writer writes every field of a record at its offset, so every byte of a record is written (the C generator gives each layout a structure of its fields and an encoder that stores all of them); a reader checks a record's rules in `refusal_rule`'s order and stops at the first. Every symbol column of these relations is a closed set. A generator emits no reader or writer for a kind in `open_layout`, and the reader refuses such a record as `unknown_kind`. The header, `init`'s code 1 and `format_version` at `init`'s offset 0 stay the same in every format version, so any reader finds the version and refuses another as `unsupported_version` before it checks the length, when the length holds the version; an `init` whose length is shorter than the version field is refused as `wrong_length`, and the reader reads no byte past it. The independent decoder reads the specification by a path of its own, not through the generator that emits the writer, so that a generator bug shows as a difference. The grammar relations state what the reader accepts; the reader is written from them, and its tests are derived from the cases.

The generated writer asserts at compile time that each member of `init` it copies from the configuration has the width `field` gives, so `include/smlmicro.h` and this specification cannot drift apart silently.

## Grammar

A trace starts with `init`. In a trace, a host call (`init`, `load`, `start`, `stop_app`) is followed by its decisions and then its `result`; when `init`'s result is not `SMLM_OK` no record follows, because no engine exists to call (section 14: `*out` is unchanged). A `run` is followed by its entry observation (section 11: every run observes when it is entered), then observations and decisions, then its `return`; a `stop` is followed by nothing of its run but the `return`, because the poll that finds the flag set returns. An observation is `observe`, a `period` when it enters one, then for each queue with new records, in increasing order, its `admit` (one or more records) and that many `record` records of the same queue. `overflow` is valid after any record of a trace and ends it; as the first record it is refused as `missing_init`. A schedule has input records only: a call has no `result` or `return`, and a run ends at the next host call or at the end, wherever a trace's run could return; a schedule that ends after a `run` with no entry observation ends inside a call. A schedule records no result of `init`, so the reader cannot see a failed one; the replay stops at an `init` its engine refuses, whatever the trace records (section 17, "Replaying").

The state before each record is derived from the one before it; a record the state does not allow has no next state, so the reading stops there, as the reader does. The end of a reading is judged at the position after the last whole record, and a refusal there names the sequence number the next record would have.

## What is abstracted

- Bytes. A case gives records decoded, and only the payload fields the reader's rules read (`read_field`): each of them whenever the record's length holds it, and none it does not hold (`value_missing`, `value_beyond_length`); `requires` whenever `init` is whole (`requires_missing`). A missing fact is a finding, so no rule passes for want of it; the byte layout is checked here by its derivation and, at the build, by the independent decoder and byte fixtures (`trace_reader_and_decoder`). A kind is given by its name; a name with no `kind` row stands for a code with none.
- The comparison of a replay with its trace, and the replay's own refusal of an admission that does not fit its ring (section 17, "Replaying"): both need an engine.
- The text form of `smlm` and the limit on its line length: one tool reads and writes it.
- The wrap of the sequence number at 2^32 is stated (`sequence_gap` compares with the position modulo 2^32) but no case reaches it.
- Identifiers that no configuration bounds here: an app identifier (its form is G8a's), workers, sources, accounts.

## Cases

`base` (a complete trace, 20 records, 588 bytes: init, start, a run with two observations, the first entering a period and admitting two records of queue 0 and one of queue 1, then stop_app), `partial` (overflow inside an admit), `schedule` (two runs, input records only). The refusal cases are small edits of `base` or `schedule`, made by the test (`derived`), each asserting that the edit gives exactly one refusal and no finding. Each format constraint has a patched program that breaks it alone, and `no_reading` fires on a program without the rule for a trace that ends inside a call.

## Findings

1. **The payload of `load` is not stated.** Section 17 says it holds "the image's digest; the policy the app was loaded under, member by member", but `smlm_policy_t` and `smlm_image_t` are opaque until the admission gate (G8a), and no section gives the digest's form or width. The layout is open (`open_layout`), and no reader can be generated whole until G8a states both. Tracker `trace_reader_and_decoder`.
2. **The app identifier is one 32-bit field.** Before its widths moved here, section 17 made a field 32 bits unless it said otherwise; the specification keeps that reading for the fields no structure declares, here for the app of `stop_app`, `result` and `verdict`, while section 14 declares `smlm_app_id` as a structure whose members G8a states. This specification takes section 17's reading; G8a either keeps the identifier to 32 bits or revises these layouts. Until it does, the three app fields are provisional, though the layouts are closed: a generator emits them, and G8a's identifier, a slot with a generation for instance, may need more (the review of this specification rated it MEDIUM; G8a owns it, tracker `trace_reader_and_decoder`).
3. **The build identifier is 32 bits**, by the same reading; section 17 does not state its form, and section 10 calls it the build ID without a width. Taken as stated. The replay leaves it out of the comparison and reports it, so its width decides only how well it names a build.
4. **The set of arena classes** is one 32-bit field by the same reading; section 17 does not say how a set is encoded. The specification makes the choice explicit: bit c is set when the host supplied an arena of the memory class whose `SMLM_MEMORY_` code is c. The codes are the header's.
5. **Kind codes and enumerated codes** are not in the design. The specification codes the kinds from 1 in the order of section 17's table and the enumerated fields from 0 in the order the design lists their values.
6. **The grammar was implicit.** Section 17 listed "an input record of a kind the engine did not ask for" but not a `result` or `return` that closes no call, a decision outside a call, a second `init`, an empty trace, a nonzero zero byte or an `admit` of no records. Closed by section 17, which names each and states that the reader's order of checks is this specification's. Recorded decisions: only a run asks for inputs (section 11: the engine reads the clock at an observation, and observations and polls happen inside a run); a `period` belongs to its observation and comes right after `observe`; the other decisions come only inside a call. Section 11 also observes when a host endpoint's `post` is entered; the gate that adds routes adds that call's inputs to `asked`'s grammar.
7. **`result` has one layout for every call**: the code and the app identifier, zero for a call other than `load`. Section 17 says "for `load` also the app identifier"; a fixed length per kind (the reader refuses "a length that is not the kind's") and the retired G2 note ("with zero for an output it did not write") give this reading.
8. **The bytes of a `record` are the event record as the engine received it.** Section 17 writes every field field by field, but an event is whatever the host posted, so padding in `smlm_event_t` would copy uninitialized bytes into a trace. Section 17 states that the gate defining `smlm_event_t` gives it no padding (tracker `event_record_padding`).
9. **The retired G2 note counts 18 kinds**; section 17's table has 19 with `overflow`. The specification follows the table.
10. **The POSIX port's sink reserve** was a figure of its own (64 bytes). Closed: the port keeps exactly the `overflow` record's size, the header's `fixed_bytes` and an empty payload, from the generated header (`TRACE_RESERVE` in `runtime/ports/posix/port.c`).
11. **Codes of the interface** (`smlm_err`, `SMLM_RUN_`, `SMLM_MEMORY_`) are carried at their values in `include/smlmicro.h` and are not stated here, except `SMLM_OK`, which the reader's rules compare `init`'s result with and `header_code` gives for them alone, until the codes have one source; the evaluator that writes or reads `return` and `result` needs them from one source too (tracker `trace_spec_residuals`).
12. **A run's obligations were not in the grammar.** The reader accepted a run with no entry observation, a `run` then `return`, two stops in one run and an observation after a stop, which no engine produces and no replay can answer (section 11: an observation when `smlm_run` is entered; a poll that finds the flag set returns). Closed by section 17, which lists both among the records the grammar refuses (`out_of_place`) and a schedule that ends before a run's entry observation among those that end inside a call (`unfinished_call`).
13. **Calls after a failed `init` were accepted.** Section 14 leaves `*out` unchanged when `smlm_init` refuses, so a later call has no engine. Closed by section 17: the reader refuses any record after an `init` whose `result` is not `SMLM_OK` (`out_of_place`), and the replay stops at an actual refusal of its own `init`, whatever the trace records. A configuration `smlm_init` refuses, such as one with no app slot, is not a refusal of the reader: the reader does not copy `smlm_init`'s checks, which have one home, and the replay stops on them.
14. **A round's position had no bound.** `round.first` is a position of the app ring, so it is below `init`'s `apps` (`out_of_configuration`).
15. **A rule could pass for want of a decoded fact**, such as `requires`, a run's grant, `init`'s `event_bytes` or its version; the decoded model now states which facts the rules read, and a case without one is a finding (see "What is abstracted").
16. **What identifies a turn's owner and worker is unstated.** Section 17 gives `dispatch` an owner and a worker and `pass` a worker, and `spec/trace` bounds neither, nor the app of `verdict` or `stop_app` (only a queue, a count and `round.first` are checked against `init`). The engine writes an app's turn as the app's slot and the process slot within the app, which the configuration's one slot per app makes 0; a service turn's owner and source have no code, and no service source exists yet. Open: tracker `trace_tranche_records`, with the bound each identifier gets once G8a states an app's processes.
