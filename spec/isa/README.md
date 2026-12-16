# spec/isa

The bring-up instruction table, the instruction word, admission function by function, and the execution contract of design section 9: the run of a process and the result of every call of the interpreter under a finite sequence of quanta. The gate note is [docs/gates/g1-execution-contract.md](../../docs/gates/g1-execution-contract.md). Run with `ruby -I tools/strata/lib spec/isa/test_isa.rb`.

The program is [`code_unit.dl`](code_unit.dl), then `isa.dl`. `code_unit.dl` states the size of a code unit once for this specification and `spec/image`, which measures the code section and the range of a function ID in units; `isa.dl` derives its constant `code_unit_bytes` from it.

## Relations and the design they come from

| Relation | Design | Content |
|---|---|---|
| `constant`, `bound` | 9, 11 Engine loop, Scheduling | MAXSTEP 16, POLL 32, turn size 128, code unit bytes 2, slot bits 32, region marks 16, the WIDE prefix byte FF. `bound` holds the exploration bounds: fuel 64 and calls 64. |
| `word_field` | 9 Bring-up slice | The fields of a code unit: op (shift 8, width 8), A (4, 4), B (0, 4). The decoder and the generators read them. |
| `trailing`, `form` | 9 Bring-up slice | Operand forms: syntax, units (1 or 2), `slots_a` and `slots_b` (how many consecutive slots an operand names: 0, 1 for a word, 3 for a view), trailing unit `:none`, `:k` or `:s`. `GET8` has the form `:avk` of its own. |
| `opcode` | 9 Bring-up slice, 11 Cost profile 1 | Mnemonic, number, form, fuel cost, `collection_point`, `test_only`. Unique by number and by mnemonic. The mnemonic is the first column, so a column typed `opcode` holds a mnemonic. |
| `flow`, `sem` | 9 Execution contract | `flow`: `falls_through` (the next instruction can follow, so it cannot end a function) and `continues` (the call goes on after it). `:seq`, `:cond` (JNZ), `:jump` (JMP), `:end` (HALT), `:pause` (YIELD). `sem` is `one per` mnemonic: every opcode's flow and whether it writes slot A. |
| `family`, `family_of` | 9 Instruction families | Range 00-0F (bring-up) and 10-1F ... 70-7F; each opcode must be in one. |
| `reason`, `fault`, `result`, `status` | 9 Admission, Execution contract | The closed sets of the contract: the nine admission rules with their pass and their place in the order (`rank`); the faults `:bounds` and `:region_limit`; the four results of a call and whether the process is ready after each; the status of a process: ready, halted or faulted. |
| `role`, `program`, `function`, `code` | 9 Admission | A program is its functions, each with its last slot (0 to 255) and its own code units numbered from zero. Role `:test` or `:app`. |
| `function_size`, `span`, `unit`, `code_byte` | 9 Admission, Golden test | Derived: each function's range in the code section, every unit at its PC, the little-endian bytes. |
| `unit_field`, `start`, `prefix`, `word`, `head`, `instr`, `branch` | 9 Admission, Encoding | The decoder, function by function: every field of every unit, the instruction starts of one sequential pass, prefixes, the instruction word of the instruction that starts at a PC (its prefix when it has one), the decoded instruction with its signed or zero-extended immediate, branch targets. |
| `breach`, `refusal`, `first_refusal`, `admitted` | 9 Admission | Every rule broken at every instruction that decodes; with its pass and rank; the least by function, pass, PC and rank (`lone per` program); a program with no refusal. |
| `process`, `object`, `object_byte` | 9 Execution contract, Regions and views | What a process starts with: its program, entry function and scratch size, and at most one byte object under a nonzero owner word, with its bytes by index. |
| `sched`, `quantum` | G1 note, A finite run | Schedules: the empty one, the note's stated ones, one quantum of the fuel bound (`whole`), and quanta of g for g from 1 to MAXSTEP (`u1` ... `u16`), each as many as fit both bounds. |
| `point`, `step`, `ex`, `outcome`, `slot`, `region`, `mark`, `halt_value`, `fault_name`, `trace` | 9 Execution contract | The run of a process, derived once with no schedule: the PC and status at every fuel count reached (`lone`), the pending step of every ready point (`one`), the outcome of every paid step (`one`), every slot of the frame, the region depth and ceiling, the ceiling every live mark saved, and the payload of each end (`one` each). |
| `at`, `paid`, `call`, `final` | 9 Execution contract (the listing) | A schedule applied to the run: one result for every quantum (`one per` process, schedule and index), with the fuel left, the fuel needed and the fuel spent, which names the saved state; and the state after the last call. |

The keys and coverage of the G1 note's table under "The run" are the `lone` and `one` clauses of `point`, `step`, `outcome`, `slot`, `region`, `mark`, `halt_value`, `fault_name`, `call` and `final`; a missing row is a `Missing` finding and a second one a `Duplicate`.

Constraints (`forbid`): cost above MAXSTEP, cost below 1, HALT not test-only, WIDE as opcode, opcode outside every range, overlapping families, test-only opcode other than HALT outside 70-7F, POLL or turn below MAXSTEP, form unit counts (one label, two constraints), a word field outside the code unit, two word fields that share a bit, gaps in function numbers, code units, object bytes and quanta, a schedule above the fuel bound or the call bound, `spent_is_not_fuel_paid`, and `result_contradicts_status` (a result's `ready` column, which the generators emit, agrees with the status of the point the call leaves). An unknown role, form, trailing kind, family, flow, mnemonic, process or program, and a process whose entry is no function of its program, are references to a missing row (`Dangling`), not constraints.

**Refusals are data.** An admission rule derives a row of `breach`; no constraint reports it. A refused program is a database with no finding, so `check!` returns its model and a test or a generator reads `refusal`, `first_refusal` and `admitted` from it. A finding always means a defect of the specification or of a case. A process of a refused program has no run and no finding.

**The run is derived once.** No state is derived under a schedule, so no state can depend on one; a schedule only walks the points of the one run. What compares the C interpreter under every schedule with that run is M1's test.

## What generators should read

`tools/gen` reads, from the checked model of `code_unit.dl` and `isa.dl`: `constant`, and as enumerations `word_field`, `trailing`, `form`, `flow`, `opcode` (with the columns of `sem` joined to each opcode's info), `reason` (keyed by `rank`, so the C value is the place in the order), `fault`, `result` and `status`. Read columns by name. Everything from `role` on, apart from those four closed sets, is verification and test material, and `bound` is an exploration bound, not a design constant.

`tools/gen/vectors.rb` reads the program cases and the refused programs of `samples.rb`, and writes each program with its function words, its bytes and the verdict the model derives for it (`first_refusal`, or `instr` for an admitted one) as a vector of the runtime's admission test. The runtime's decoder is tested against these rows and against no verdict of its own.

## Cases

Cases are facts files read as facts sources next to `isa.dl`. Program cases hold a program and its processes; each test loads the cases it needs.

| Case | Content |
|---|---|
| `golden`, `alu`, `wide_ok`, `jump_forward_after_jmp` | Design 9's golden program (halts with 6 after 13); NOP, MOV, AND, OR, EQ both ways and SHR (halts with 7 after 10); a branch to a prefix, last slot 36 (halts with 1 after 4); a forward jump after JMP and a jump to itself, which never ends. |
| `enter_first`, `yield`, `zero_view`, `leave_unopened` | The programs of the G1 note's "A finite run": ENTER 64, LEAVE, HALT; LI, YIELD, HALT; GET8 over three zero slots (Bounds after 2); LEAVE with no region open (RegionLimit after 2). |
| `regions`, `region_marks_full` | Nested regions with a scratch size of 256; seventeen ENTERs, the last of which faults with RegionLimit at PC 32 after 34. |
| `get8` | One program, three processes: two with an object under owner word 7 (bytes 11 22 33 44 and 01 02 03 04), one with none. |
| `wide_frame`, `two` | A frame of 256 slots with prefixed LI, MOV, ADD and JNZ; two functions, a process from each. |
| `refusals` | The rows of the note's "Refusals that overlap", one program each, and G3's vector of two functions. |
| `dup_opcode`, `cost_17`, `cost_0`, `opcode_out_of_range`, `opcode_wide`, `test_only_misplaced` | One or two rows added to the opcode table, each with its `sem` row. |

A refused program is mostly not a file. [`samples.rb`](samples.rb) names each one as a valid case and one edit (`recode`, `cut`, `reslot`, `rerole`, or facts text), and lists the program cases; the test asserts that the database has no finding, and asserts its complete refusal rows and its first refusal: the golden program cut after unit 8 or 9, with its JNZ delta changed, as an app, with last slot 1, with the two bytes of unit 0 swapped; four programs that each break two rules at one instruction (HALT with B nonzero beside a slot out of the frame or in an app, HALT r16 in a frame of 16 slots in an app, the golden program without its HALT and with a branch inside LI); `alu` with an undefined opcode, a nonzero unused field, SHR 32; `wide_ok` with last slot 35, a branch to the word after the prefix, a prefix after the prefix, a zero prefix, the code cut after the prefix, as an app; an unreachable HALT after a JMP in an app; a branch from function 1 of `two` to a start of function 0.

Rows that `isa.dl` itself states cannot be removed by an edit, so broken variants of `isa.dl` are text patches in the test (`patched`, `without_rule`). They show that each table constraint fires, that a rule naming an unknown member of a closed domain does not build, and the sixteen variants of the G1 note's table "Broken variants", each asserting its complete findings: in full where they are few, and as the list of kinds of finding with their relation or label where they run to one per call of every schedule. The malformed inputs of the note, a quantum gap and a schedule above the fuel bound are findings, each asserted as its complete list. Every `forbid` label fires in some test.

## Strata features used

- **Closed domains.** `trailing`, `form`, `opcode` (by mnemonic), `family`, `role`, `flow`, `word_field`, `reason`, `fault`, `result`, `status` and `effect` are stated only in `isa.dl`, so a constant in a rule that names none of their rows is a `ProgramError` when the program is built (Strata R62). A constant in a relation's own first column is not checked this way, so the decoder names a field through `unit_field.field`, which is typed by `word_field`.
- **Coverage clauses.** `one per` with a parent (`in pending(proc, spent)`) states "exactly one for every ready point"; a rule that fails to derive the row is a `Missing` finding even when nothing reads it.
- **Parents and blocks.** A program's functions and code, an object's bytes and a schedule's quanta are blocks.
- **Skipping (R50).** A relation downstream of one with a finding is not evaluated, so a broken variant reports its own finding and not those that would follow from it.
- **Facts sources and edits.** Cases are facts sources, and refused programs are edits of valid cases.

## Findings

### Closed by the G1 gate

1. **No semantics for YIELD, ENTER, LEAVE, GET8.** All sixteen have steps. Design 9: "Every call returns one of four results", and the table states each instruction's contract.
2. **Redundant prefix.** Design 9: "Every instruction has exactly one encoding: it carries a prefix exactly when one of its operands is above 15", and "A prefix whose nibbles are both zero is redundant."
3. **WIDE operands in the executable model.** The run has every slot of the entry function's frame, up to 256 (`wide_frame`). Design 9: "so an operand is an index from 0 to 255."
4. **Uninitialized slots.** Design 9 states the start of a process; the G1 note: "each zero at the start". `slot` is `one per` point and slot, zero at fuel 0.
5. **POLL and turn below MAXSTEP** (in part). Design 11 states that `POLL` is at least `MAXSTEP`; the turn's bound stays a constraint of this specification.
6. **Instruction word layout.** The fields are `word_field` facts that the decoder and the generators read (tracker `isa_word_layout_not_facts`).
7. **Golden table wording.** The HALT row of design 9's golden table gave no state. It now reads "reached once, with r0 = 0 and r1 = 6; returns 6", which `test_golden_trace` asserts.

### Found in this alignment

8. **`u32_modulus` and `narrow_slots` are derived, not stated.** The G1 note (item 4 of "Changes to spec/isa") names both as constants. Each restates another fact: the modulus is 2 to the power `slot_bits`, and a narrow operand has the width of its `word_field`. The specification derives them, so neither can disagree with its source, and the generators do not emit a modeling device as a design constant.
9. **Interval bounds are literals.** Strata types a column by an interval of two integer literals, so `opcode.cost` is `integer` with two constraints rather than `1..MAXSTEP` (its generated C field is `int32_t`), and the u32 range of slots, owner words and fuel left is written `0..4294967295` beside `slot_bits`. Tracker `strata_interval_bounds_name_constants`.
10. **Names of the closed sets.** The note's `kind` is `result`, and the flows of HALT and YIELD are `:end` and `:pause`: the OCaml generator prefixes every constructor of two enumerations that share a constructor name, so a flow named `:halt` or `:yield` would have renamed every opcode constructor (`Isa.Add` to `Isa.Opcode_add`).
11. **What the variants report.** The note's row "A step runs when it costs one more than what is left" reports `Misfit` on `left` in `at`, `call` and `paid`, with `Duplicate` on `call`. A stated schedule with a gap reports `quantum_gap` and `Missing` on the call after the gap.
12. **`sem` apart from `opcode`.** The note keeps `sem` as a relation `one per` mnemonic, with the variant "the `sem` row of LEAVE removed". Were `flow` and `writes` columns of `opcode`, every opcode would have them by construction, and the generator's `details` join, the `one` clause and the second row of each table case would go. A question for the gate note, not changed here.
13. **`result` in OCaml.** The generated type `Isa.result` shadows `Stdlib.result` in a module that opens `Isa`, which is a compile error, not a silent one; no module opens it.

### Open

1. **Three kinds of point (section 11).** Only the collection point can be an opcode column; a step boundary lies between any two instructions and a stop poll is not per instruction. Choice: `collection_point` only, and since the slice has no RESERVE every value is 0 and the column is never exercised. A "resumable" flag is needed when bulk or resumable instructions get steps.
2. **Strata limits.** Modulo 2^32 uses `mod` (no wrap operator). Recursion through `not` is not allowed, so a paid step's two outcomes are derived by separate rules and the `one` clause on `outcome` says exactly one applies. Uniqueness uses `lone per`, so a duplicate case reports one `Duplicate`. The step boundary inside a resumable instruction is not modeled.
