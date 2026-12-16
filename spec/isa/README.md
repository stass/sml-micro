# spec/isa

The bring-up instruction table, the operand forms, the engine-loop constants, a decoder, a small executable semantics and the fuel-partition invariant. Run with `ruby -I tools/strata/lib spec/isa/test_isa.rb`.

## Relations and the design they come from

| Relation | Design | Content |
|---|---|---|
| `constant`, `bound` | 11 Engine loop, Scheduling | MAXSTEP 16, POLL 32, turn size 128, narrow slots 16, code unit bytes 2. `bound` holds exploration bounds (fuel 64). |
| `trailing`, `form` | 9 Bring-up slice | Operand forms: syntax, units (1 or 2), whether A and B are used, trailing unit `:none`, `:k` or `:s` (the rows of `trailing`). |
| `opcode` | 9 Bring-up slice, 11 Cost profile 1 | Mnemonic, number, form, fuel cost, `collection_point`, `test_only`. Unique by number and by mnemonic. The mnemonic is the first column, so a column typed `opcode` holds a mnemonic. |
| `wide_prefix` | 9 | The prefix byte FF, which must not be an opcode. |
| `family`, `family_of` | 9 Instruction families | Range 00-0F (bring-up) and 10-1F ... 70-7F; each opcode must be in one. |
| `role`, `program`, `unit` | 9 Golden test | A program as code units. Role `:test` or `:app` (the rows of `role`). |
| `start`, `prefix`, `opstart`, `head`, `instr`, `branch` | 9, 10 Verification | The decoder: branch-target starts (a WIDE prefix counts as the start of the instruction it prefixes), prefix nibbles, the opcode word with its prefix, decoded instruction (prefix nibbles are the high nibbles of A and B) with its signed or zero-extended immediate, branch targets. |
| `code_byte` | 9 Golden test | Little-endian bytes of the code units. |
| `flow`, `sem`, `sched`, `grant`, `mstate`, `mslot`, `ex`, `stop`, `outcome`, `trace` | 9, 11 Engine loop | Semantics of NOP, LI, MOV, ADD, SUB, JNZ, JMP, HALT, EQ, AND, OR, SHR, and a run as a sequence of grants. `sem` gives each mnemonic its control flow and whether it writes slot A; the write rules name the mnemonic of the step (`ex`). `trace` is the unpartitioned run. |

Constraints (`forbid`): cost above MAXSTEP, cost below 1, HALT not test-only, WIDE as opcode, opcode outside every range, overlapping families, POLL or turn below MAXSTEP, undefined opcode, truncated instruction, run off the end, branch target not an instruction start, nonzero reserved nibble, test-only instruction in an app, test-only opcode other than HALT outside 70-7F, SHR amount of 32 or more, branch between a prefix and its instruction, double prefix, redundant prefix (both nibbles zero), prefix with no instruction, gap in unit numbers, form unit counts (one label, two constraints), partition-dependent result or fuel. A branch past the last instruction is `branch_target_not_start`; a fall-through there is `runs_off_end`. Number and mnemonic uniqueness are `lone per` clauses. An unknown program role, form, trailing kind, family, flow or mnemonic is a reference to a missing row (`Dangling`), not a constraint.

## What generators should read

Read `trailing`, `form`, `opcode` (with `family_of`), `constant` and `wide_prefix` from the checked model: `model.rows(:opcode)`. They are plain facts of `isa.dl`; read columns by name (`opcode` declares the mnemonic first, its facts keep the design table's order). Everything from `program` on is verification and test material, not table data. `sem` is documentation of the model, not a generator input.

## Cases

Cases are facts files read as facts sources next to `isa.dl`. Four are valid programs, each one block under its `program` row: `golden`, `alu` (NOP, MOV, AND, OR, EQ true and false, SHR, in one program), `wide_ok` (a branch to a prefix) and `jump_forward_after_jmp`. Six add one or two rows to the opcode table: `dup_opcode`, `cost_17`, `cost_0`, `opcode_out_of_range`, `opcode_wide`, `test_only_misplaced`.

A rejected program is not a file. The test derives it from a valid case by one edit (`replace`, `without`, or `with(text:)`), and asserts the complete findings of the result, so each finding belongs to that edit alone:

| Test | Base | Edit | Finding |
|---|---|---|---|
| `test_branch_into_two_unit_instruction` | `golden` | JNZ delta -5 | `branch_target_not_start` |
| `test_branch_just_past_last_instruction` | `golden` | JNZ delta +1 | `branch_target_not_start` |
| `test_runs_off_end` | `golden` | without HALT | `runs_off_end` |
| `test_truncated` | `golden` | without HALT and the JNZ delta | `truncated_instruction`, `runs_off_end` |
| `test_unit_gap` | `golden` | a unit at 12 | `unit_gap` |
| `test_halt_in_app` | `golden` | role `:app` | `test_only_in_app` |
| `test_role_unknown` | `golden` | role `:lab` | `Dangling` (role) |
| `test_undefined_opcode` | `alu` | NOP becomes 0x1000 | `undefined_opcode` |
| `test_reserved_nibble`, `test_reserved_a_nibble` | `alu` | NOP with B = 1, with A = 1 | `reserved_b_nonzero`, `reserved_a_nonzero` |
| `test_shr_amount_below_32` | `alu` | SHR k = 32 | `shift_amount_not_below_32` |
| `test_branch_between_prefix_and_instruction` | `wide_ok` | JNZ delta +2 | `branch_between_prefix_and_instruction` |
| `test_double_prefix` | `wide_ok` | ADD becomes a prefix | `double_prefix` |
| `test_redundant_prefix` | `wide_ok` | prefix nibbles zero | `redundant_prefix` |
| `test_prefix_without_instruction` | `wide_ok` | without ADD and HALT | `prefix_without_instruction` |
| `test_unreachable_halt_after_jmp_decoded` | `jump_forward_after_jmp` | role `:app`, HALT appended | `test_only_in_app` |

Rows that `isa.dl` itself states cannot be removed by an edit, so broken variants of `isa.dl` are text patches in the test. They show that `halt_not_test_only`, `families_overlap`, the POLL and turn constraints, both form unit-count constraints and `partition_dependent_result` and `_fuel` fire, that a rule naming an unknown mnemonic, flow, trailing kind, role or family does not build, and that a `sem` row for an unknown mnemonic dangles. Every `forbid` label fires in some test.

## Strata features used

- **Closed domains.** `trailing`, `form`, `opcode` (by mnemonic), `family`, `role` and `flow` are stated only in `isa.dl`, so a constant in a rule that names none of their rows is a `ProgramError` when the program is built. `constant` and `bound` names, and the mnemonic in `halt_not_test_only` and `test_only_outside_70_7f`, stand in a domain's own first column and are not checked this way.
- **References in place of constraints.** `program.role` is typed by `role`; the former `forbid role_unknown` is now a `Dangling` finding (row `program(id:, role:)`, column `role`). `sem` is keyed by mnemonic and typed by `opcode`; its former `kind` column of lower-case stand-ins (`:li`, `:jmp`) is gone, and `ex` carries the mnemonic.
- **Shared label.** The two form unit-count constraints share the label `form_units_mismatch` (formerly `form_units_mismatch` and `form_units_mismatch_trailing`).
- **Blocks.** Program cases and the two stated grant schedules.
- **Facts sources and edits.** Cases are facts sources (a facts source may state rows of a relation a rules source states), and negatives are edits of valid cases.

## Findings

### Second review

1. **F01, instruction starts cut at terminators.** Starts are now one sequential pass over the code units (next start = start + length, terminators included), so a forward jump to a valid instruction after `JMP` is accepted (case `jump_forward_after_jmp`) and an unreachable `HALT` after `JMP` is decoded; in an `app` program it is reported as `test_only_in_app` (`test_unreachable_halt_after_jmp_decoded`). Fall-through off the end stays `runs_off_end` (`test_runs_off_end`).

### Resolved in design draft 0.4

1. **Golden test vs engine loop (grant of 1 to 16 against a minimum grant).** Decision: the golden test drives the interpreter directly, so the `interpret`-level model (an instruction runs if its cost fits the rest of the grant) is right. Design: "This test drives the interpreter directly. The engine's rule that a host grant below `MAXSTEP` is returned unused applies one level up (section 11)."
2. **Cost of each path.** Decision: one path, one cost; the single `cost` column is complete. Design: "Every instruction of this slice has a single path and so a single cost."
3. **HALT is test-only but sits outside 70-7F.** Decision: `test_only` is a column of any opcode; HALT is the one exception, so a test-only opcode outside the `poll_profile` family other than HALT is a constraint (`test_only_outside_70_7f`, case `test_only_misplaced`). Design: "`HALT` is the only test-only opcode outside the range 70-7F."
4. **WIDE and branches.** Decision: a branch to a prefixed instruction targets the prefix (`wide_ok`); a branch between prefix and instruction is rejected (`test_branch_between_prefix_and_instruction`); double prefixes and redundant prefixes are rejected; the position past the last instruction is not a target (`test_branch_just_past_last_instruction`). Design: "A branch to a prefixed instruction targets the prefix. Every branch target is the start of an instruction, and the position just past the last instruction is not one." and "Double prefixes, redundant prefixes and branches that land between a prefix and its instruction are rejected."
5. **EQ.** Decision: A is both source and destination: A becomes 1 if u32 A equals u32 B, else 0 (`alu`). Design: "A <- 1 if u32 A equals u32 B, otherwise 0".
6. **SHR k.** Decision: k is a trailing unit (form `:ak`) and must be below 32 (`shift_amount_not_below_32`, `test_shr_amount_below_32`). Design: "k is a trailing unit below 32."
7. **Slot numbering.** Decision: slots start at zero; `slot_index` starts at 0. Design: "Slots are numbered from zero." The unused-nibble rule is also stated there: "Unused nibbles and reserved bits must be zero."
8. **Branch to the end of the code.** Decision: rejected as `branch_target_not_start`; fall-through there is `runs_off_end`. Design: see 4.
9. **Executable semantics of NOP, MOV, AND, OR, EQ, SHR.** The model now has them, with one combined program (`alu`) that checks the state after each step and the partition invariance.

### Open

1. **Three kinds of point (section 11).** Only the collection point can be an opcode column; a step boundary lies between any two instructions and a stop poll is not per instruction. Choice: `collection_point` only, and since the slice has no RESERVE every value is 0 and the column is never exercised. A "resumable" flag is needed when ENTER-like or bulk instructions get steps.
2. **No semantics for YIELD, ENTER, LEAVE, GET8.** They have a decoder and a cost but no executable semantics. YIELD ends a grant independent of fuel, which the fuel-partition invariant does not cover.
3. **Redundant prefix.** The design does not define it. Choice: a prefix whose two nibbles are both zero. A prefix with a nonzero nibble for an operand the instruction does not use is caught by the reserved-nibble rule (the combined value is nonzero).
4. **WIDE operands in the executable model.** Prefixed instructions decode (A and B up to 255), but the executable model has 16 slots (`narrow_slots`) and does not run slots above 15. The prefix decoder is structural only.
5. **SHR k of 32 or more.** The design says k is below 32 but not whether the verifier rejects it or the interpreter faults. Choice: a decoder check (`shift_amount_not_below_32`).
6. **Uninitialized slots.** Not stated; the model starts all 16 slots at 0. The golden program loads before it reads.
7. **POLL bound.** Section 11 says the distance between polls is at most `POLL + MAXSTEP`. Since `interpret` only runs steps whose cost fits the quantum, it is at most `POLL`; the stated bound is correct but loose.
8. **Turn size.** 128 is named Q in the scheduling text, not in the engine loop; it is `turn_size`. POLL and turn must each be at least MAXSTEP for `run_turn` to progress; that is a constraint here, not stated in the design.
9. **Golden table wording.** The "State after first execution" column for HALT says "eventually returns 6", which is not a state; the trace asserts r1 = 6 before HALT. All the encoded words, 11 units, 22 bytes, cost 13, result 6 and stops 7, 8, 10 agree with the model.
10. **Strata limits.** Modulo 2^32 uses `mod` (no wrap operator). Unit values and records are typed by intervals, so a wrong width is a `Misfit` finding that skips dependent rules. Uniqueness uses `lone per`, so the duplicate case reports one `Duplicate`. A finding of `opcode` or `program` (`Duplicate`, `Dangling`) skips what depends on it. Recursion through `not` is not allowed, so `opstart` tests the high byte of the unit directly instead of "not a prefix". The step boundary inside a resumable instruction is not modeled.
11. **Instruction word layout.** The positions and widths of the opcode byte and the A and B nibbles (`(op << 8) | (A << 4) | B`, and the prefix `FF AB`) appear only as arithmetic in the decoder rules, not as facts, so the generator (`tools/gen`) cannot emit them and every encoder and decoder would restate them. `opcode.cost` is typed `integer`, so its generated C type is `int32_t` rather than the width of 1..MAXSTEP. Tracker `isa_word_layout_not_facts`.
