# spec/isa

The instruction table (the bring-up slice and the integers on words), the instruction word, admission function by function, and the execution contract of design section 9: the run of a process and the result of every call of the interpreter under a finite sequence of quanta. Run with `ruby -I tools/strata/lib spec/isa/test_isa.rb`.

The program is [`code_unit.dl`](code_unit.dl), then `isa.dl`. `code_unit.dl` states the size of a code unit once for this specification and `spec/image`, which measures the code section and the range of a function ID in units; `isa.dl` derives its constant `code_unit_bytes` from it.

## Relations and the design they come from

| Relation | Design | Content |
|---|---|---|
| `constant`, `bound` | 9, 11 Engine loop, Scheduling | MAXSTEP 16, POLL 32, turn size 128, code unit bytes 2, slot bits 32, region marks 16, the WIDE prefix byte FF. `bound` holds the exploration bounds: fuel 64 and calls 64. |
| `word_field` | 9 Bring-up slice | The fields of a code unit: op (shift 8, width 8), A (4, 4), B (0, 4). The decoder and the generators read them. |
| `operand`, `trailing` | 9 Operands and prices | The role of an operand field: `reads` and `writes` (consecutive slots from the one it names: 0, 1 for a word, 3 for a view) and `immediate` (a number in the field). `:none` reads, writes and carries nothing, so its field must be zero. A fit reads its A and writes nothing (`:read`). The trailing unit `:none`, `:k` or `:s`, and whether it is a `unit` after the word. |
| `pricing` | 9 Runs and advances | How the price of a step is set: `:table` (the opcode's cost, the one fixed kind) is the only member; a family priced by its operands or by the state of the process adds its kind. |
| `opcode` | 9 Bring-up slice, Operands and prices, Integers, 11 Cost profile 1 | Mnemonic, number, `trailing`, the roles `a` and `b`, an immediate's range `low` to `high` (0 and 0 without one), `flow`, `faults` (whether a step can fault, so that the run states the opcode's own commit condition), fuel cost, `pricing`, `intake` (whether a step can take an intake), `collection_point`, `test_only`. Unique by number and by mnemonic. Every row states every fact that its step and the step's plainness (9 "Runs and advances") are derived from, so a row that leaves one out does not build. The mnemonic is the first column, so a column typed `opcode` holds a mnemonic. |
| `flow` | 9 Execution contract | `falls_through` (the next instruction can follow, so it cannot end a function) and `continues` (the call goes on after it). `:seq`, `:cond` (JNZ), `:jump` (JMP), `:end` (HALT), `:pause` (YIELD). |
| `family`, `family_range`, `family_of` | 9 Instruction families | Each family and its ranges: 00-0F (bring-up), the integers in 10-1F and C0-DF, then 20-2F ... 70-7F; each opcode must be in one range. |
| `reason`, `fault`, `result`, `status` | 9 Admission, Execution contract | The closed sets of the contract: the nine admission rules with their pass and their place in the order (`rank`); the faults `:bounds`, `:region_limit`, `:overflow` and `:divide_by_zero`; the four results of a call and whether the process is ready after each; the status of a process: ready, halted or faulted. |
| `role`, `program`, `function`, `code` | 9 Admission | A program is its functions, each with its last slot (0 to 255) and its own code units numbered from zero. Role `:test` or `:app`. |
| `function_size`, `span`, `unit`, `code_byte` | 9 Admission, Golden test | Derived: each function's range in the code section, every unit at its PC, the little-endian bytes. |
| `unit_field`, `start`, `prefix`, `word`, `head`, `instr`, `branch` | 9 Admission, Encoding | The decoder, function by function: every field of every unit, the instruction starts of one sequential pass, prefixes, the instruction word of the instruction that starts at a PC (its prefix when it has one), the decoded instruction with its signed or zero-extended immediate, branch targets. |
| `operand_at`, `breach`, `refusal`, `first_refusal`, `admitted` | 9 Admission, Operands and prices | Each operand field of a decoded instruction with its role; every rule broken at every instruction that decodes, a span being the longer of the slots a role reads and writes; with its pass and rank; the least by function, pass, PC and rank (`lone per` program); a program with no refusal. |
| `process`, `object`, `object_byte` | 9 Execution contract, Regions and views | What a process starts with: its program, entry function and scratch size, and at most one byte object under a nonzero owner word, with its bytes by index. |
| `sched`, `quantum` | 9 Execution contract | Schedules: the empty one, the stated ones of the cases `enter_first` and `yield`, one quantum of the fuel bound (`whole`), and quanta of g for g from 1 to MAXSTEP (`u1` ... `u16`), each as many as fit both bounds. |
| `point`, `step`, `ex`, `outcome`, `slot`, `region`, `mark`, `halt_value`, `fault_name`, `trace` | 9 Execution contract | The run of a process, derived once with no schedule: the PC and status at every fuel count reached (`lone`), the pending step of every ready point (`one`), the outcome of every paid step (`one`), every slot of the frame, the region depth and ceiling, the ceiling every live mark saved, and the payload of each end (`one` each). |
| `word_bits`, `read_slot`, `signed`, `operands`, `wraps`, `checked`, `sar`, `fit` | 9 Integers, 4 | The run of the integers: the width, modulus and half of a word; every slot a paid step reads, also read signed; the u32 and signed words of a step whose B is a slot; a result taken modulo 2^32 (`wraps`: MUL, REM, MOD, DIVU, REMU) or exact and checked against the signed range (`checked`: ADDO, SUBO, MULO, QUOT, DIV, with Overflow outside it); an arithmetic shift with its count (a count in a slot at or above the width shifts as the width does); a fit with the range it tests. Each faulting opcode states its commit: a division or checked step when it has a result, a fit when its value lies in its range. |
| `at`, `paid`, `call`, `final` | 9 Execution contract (the listing) | A schedule applied to the run: one result for every quantum (`one per` process, schedule and index), with the fuel left, the fuel needed and the fuel spent, which names the saved state; and the state after the last call. |

The keys and coverage of the run, each state of a process by the fuel it has spent and each call by its schedule and index, are the `lone` and `one` clauses of `point`, `step`, `outcome`, `slot`, `region`, `mark`, `halt_value`, `fault_name`, `call` and `final`; a missing row is a `Missing` finding and a second one a `Duplicate`.

Constraints (`forbid`): an immediate whose range reaches the width of a word (`immediate_reaches_width`), cost above MAXSTEP, cost below 1, HALT not test-only, WIDE as opcode, opcode outside every range, overlapping families, test-only opcode other than HALT outside 70-7F, POLL or turn below MAXSTEP, a word field outside the code unit, two word fields that share a bit, gaps in function numbers, code units, object bytes and quanta, a schedule above the fuel bound or the call bound, `spent_is_not_fuel_paid`, and `result_contradicts_status` (a result's `ready` column, which the generators emit, agrees with the status of the point the call leaves). An unknown role, operand role, trailing kind, family, flow, mnemonic, process or program, and a process whose entry is no function of its program, are references to a missing row (`Dangling`), not constraints.

**Refusals are data.** An admission rule derives a row of `breach`; no constraint reports it. A refused program is a database with no finding, so `check!` returns its model and a test or a generator reads `refusal`, `first_refusal` and `admitted` from it. A finding always means a defect of the specification or of a case. A process of a refused program has no run and no finding.

**The run is derived once.** No state is derived under a schedule, so no state can depend on one; a schedule only walks the points of the one run. What compares the C interpreter under every schedule with that run is M1's test.

## What generators should read

`tools/gen` reads, from the checked model of `code_unit.dl` and `isa.dl`: `constant`, and as enumerations `word_field`, `trailing`, `operand`, `flow`, `pricing`, `opcode`, `reason` (keyed by `rank`, so the C value is the place in the order), `fault`, `result`, `status` and `role`. Read columns by name. Everything from `program` on is verification and test material, and `bound` is an exploration bound, not a design constant.

`tools/gen/vectors.rb` reads the program cases and the refused programs of `samples.rb`, and writes each program with its function words, its bytes and the verdict the model derives for it (`first_refusal`, or `instr` for an admitted one) as a vector of the runtime's admission test. The runtime's decoder is tested against these rows and against no verdict of its own.

## Cases

Cases are facts files read as facts sources next to `isa.dl`. Program cases hold a program and its processes; each test loads the cases it needs.

| Case | Content |
|---|---|
| `golden`, `alu`, `immediates`, `wide_ok`, `jump_forward_after_jmp` | Design 9's golden program (halts with 6 after 13); NOP, MOV, AND, OR, EQ both ways and SHR (halts with 7 after 11); SHR at the top of its range, 15 without a prefix and 31 with one (halts with 1 after 5); a branch to a prefix, last slot 36 (halts with 1 after 4); a forward jump after JMP and a jump to itself, which never ends. |
| `enter_first`, `yield`, `zero_view`, `leave_unopened` | Programs under finite schedules: ENTER 64, LEAVE, HALT; LI, YIELD, HALT; GET8 over three zero slots (Bounds after 2); LEAVE with no region open (RegionLimit after 2). |
| `regions`, `region_marks_full` | Nested regions with a scratch size of 256; seventeen ENTERs, the last of which faults with RegionLimit at PC 32 after 34. |
| `get8` | One program, three processes: two with an object under owner word 7 (bytes 11 22 33 44 and 01 02 03 04), one with none. |
| `division`, `division_edges`, `checked`, `shifts`, `widths` | Design 9 "Integers" vectors, a process for each function: every division of 7 and -7 by 2 and -2; the minimum by -1 and a zero divisor under the minimum (an Overflow or DivideByZero process each); checked sums, differences and products at the signed edges (an Overflow process each), the modular product, less-than both ways and exclusive or; shifts by an immediate 0 to 31 (SHR by 31 of a word with bit 31 set), by a count in a slot of 0, 31, 32 and 2^32 - 1, and narrow right shifts after their extension; extensions at both edges, a load of a high half, fits that pass and one Overflow per failing fit. |
| `wide_frame`, `two` | A frame of 256 slots with prefixed LI, MOV, ADD and JNZ; two functions, a process from each. |
| `refusals` | Inputs that break several rules, one program each, and G3's vector of two functions. |
| `dup_opcode`, `cost_17`, `cost_0`, `opcode_out_of_range`, `opcode_wide`, `test_only_misplaced` | One or two rows added to the opcode table. |

A refused program is mostly not a file. [`samples.rb`](samples.rb) names each one as a valid case and one edit (`recode`, `cut`, `reslot`, `rerole`, or facts text), and lists the program cases; the test asserts that the database has no finding, and asserts its complete refusal rows and its first refusal: the golden program cut after unit 8 or 9, with its JNZ delta changed, as an app, with last slot 1, with the two bytes of unit 0 swapped; four programs that each break two rules at one instruction (HALT with B nonzero beside a slot out of the frame or in an app, HALT r16 in a frame of 16 slots in an app, the golden program without its HALT and with a branch inside LI); `alu` with an undefined opcode, a nonzero unused field; `immediates` with SHR 32 (`immediate_out_of_range`), and SHR 32 whose A is also past the frame (both rules, the immediate's first); SHL, SAR, SEXT, ZEXT, FITS and FITU each one above the top of its range, and SEXT and ZEXT from 0 bits; `wide_ok` with last slot 35, a branch to the word after the prefix, a prefix after the prefix, a zero prefix, the code cut after the prefix, as an app; an unreachable HALT after a JMP in an app; a branch from function 1 of `two` to a start of function 0.

Rows that `isa.dl` itself states cannot be removed by an edit, so broken variants of `isa.dl` are text patches in the test (`patched`, `without_rule`). They show that each table constraint fires, that an opcode row that leaves out a fact of its step does not build, that a rule naming an unknown member of a closed domain does not build, and sixteen variants of the run, each asserting its complete findings: in full where they are few, and as the list of kinds of finding with their relation or label where they run to one per call of every schedule. Malformed processes, byte objects and schedules, a quantum gap and a schedule above the fuel bound are findings, each asserted as its complete list. Every `forbid` label fires in some test.

## Strata features used

- **Closed domains.** `trailing`, `operand`, `opcode` (by mnemonic), `family`, `role`, `flow`, `pricing`, `word_field`, `reason`, `fault`, `result`, `status` and `effect` are stated only in `isa.dl`, so a constant in a rule that names none of their rows is a `ProgramError` when the program is built (Strata R62). A constant in a relation's own first column is not checked this way, so the decoder names a field through `unit_field.field`, which is typed by `word_field`.
- **Coverage clauses.** `one per` with a parent (`in pending(proc, spent)`) states "exactly one for every ready point"; a rule that fails to derive the row is a `Missing` finding even when nothing reads it.
- **Parents and blocks.** A program's functions and code, an object's bytes and a schedule's quanta are blocks.
- **Skipping (R50).** A relation downstream of one with a finding is not evaluated, so a broken variant reports its own finding and not those that would follow from it.
- **Facts sources and edits.** Cases are facts sources, and refused programs are edits of valid cases.

## Findings

### Closed by the G1 gate

1. **No semantics for YIELD, ENTER, LEAVE, GET8.** All sixteen have steps. Design 9: "Every call returns one of four results", and the table states each instruction's contract.
2. **Redundant prefix.** Design 9: "Every instruction has exactly one encoding: it carries a prefix exactly when one of its operands is above 15", and "A prefix whose nibbles are both zero is redundant."
3. **WIDE operands in the executable model.** The run has every slot of the entry function's frame, up to 256 (`wide_frame`). Design 9: "so an operand is an index from 0 to 255."
4. **Uninitialized slots.** Design 9 states the start of a process: every word of the stack is zero outside the argument words. `slot` is `one per` point and slot, zero at fuel 0.
5. **POLL and turn below MAXSTEP** (in part). Design 11 states that `POLL` is at least `MAXSTEP`; the turn's bound stays a constraint of this specification.
6. **Instruction word layout.** The fields are `word_field` facts that the decoder and the generators read (tracker `isa_word_layout_not_facts`).
7. **Golden table wording.** The HALT row of design 9's golden table gave no state. It now reads "reached once, with r0 = 0 and r1 = 6; returns 6", which `test_golden_trace` asserts.

### Found in this alignment

8. **`u32_modulus` and `narrow_slots` are derived, not stated.** G1's list of changes to this specification named both as constants. Each restates another fact: the modulus is 2 to the power `slot_bits`, and a narrow operand has the width of its `word_field`. The specification derives them, so neither can disagree with its source, and the generators do not emit a modeling device as a design constant.
9. **Interval bounds are literals.** Strata types a column by an interval of two integer literals, so `opcode.cost` is `integer` with two constraints rather than `1..MAXSTEP` (its generated C field is `int32_t`), and the u32 range of slots, owner words and fuel left is written `0..4294967295` beside `slot_bits`. Tracker `strata_interval_bounds_name_constants`.
10. **Names of the closed sets.** G1's `kind` is `result`, and the flows of HALT and YIELD are `:end` and `:pause`: the OCaml generator prefixes every constructor of two enumerations that share a constructor name, so a flow named `:halt` or `:yield` would have renamed every opcode constructor (`Isa.Add` to `Isa.Opcode_add`).
11. **What the variants report.** G1's broken variant "A step runs when it costs one more than what is left" reports `Misfit` on `left` in `at`, `call` and `paid`, with `Duplicate` on `call`. A stated schedule with a gap reports `quantum_gap` and `Missing` on the call after the gap.
12. **`sem` apart from `opcode`.** G1 kept `sem` as a relation `one per` mnemonic, with the variant "the `sem` row of LEAVE removed", and the generator joined its columns to each opcode's info. `flow` and `writes` are columns of `opcode`, so every opcode has them by construction: the join, the `one` clause and the second row of each table case are gone, and a row without them does not build (tracker `isa_sem_into_opcode`).
13. **`result` in OCaml.** The generated type `Isa.result` shadows `Stdlib.result` in a module that opens `Isa`, which is a compile error, not a silent one; no module opens it.

### Found in the reviews at the M1 exit

14. **Plainness from two of its four facts.** Design 9 calls a step plain when its price is fixed, its flow is sequential and it takes no intake (and no collection point is plain), and deferred the facts of a fixed price and an intake to the families that first need them. A later row could then be plain by its flow and collection point alone, and summed into an advance. Design 9 has every row state all of them: `pricing` and `intake` are columns of `opcode` (tracker `plain_fails_open_for_later_families`). `pricing` is a closed set rather than a flag, because design 9 also calls a price fixed when the operands give it, which the table's `cost` cannot state: an author of such a row adds a kind, and the runtime counts only `:table` as fixed until it learns the new kind.
15. **`form.syntax`.** The column spelled the operand syntax that `smlmc`'s instruction module derives from the form, and nothing read it. It is gone.
16. **`role` written twice.** The runtime wrote its own enumeration of the two roles beside this specification's; `role` is one of the generated enumerations (tracker `isa_role_generated`).

### Found in the operand model (M4.1a)

17. **Forms could not state a role.** A form gave each field a count of slots and the opcode a flag for writing slot A, so a field could not be an immediate, a step could not read more slots than it writes, and SHR's count rode in the trailing unit under a rule of its own (`shift_amount_not_below_32`). Each opcode row now gives each field a role and its immediate a range, and `immediate_out_of_range` is the one rule for every immediate (tracker `isa_integer_family_spec`). A form's unit count restated its trailing kind; the trailing kind now says whether it is a unit, and `form_units_mismatch` is gone with the form.
18. **Commits by exception.** A step committed by default and ENTER, LEAVE and GET8 were named as exceptions. The row's `faults` column says whether the opcode states its own commit condition; one rule commits every step of an opcode that cannot fault, naming none.
19. **Only A is a destination.** The run keeps every slot outside the slots A's role writes. A row whose B wrote would give those slots two values, a `Duplicate` finding, so the model refuses it loudly rather than keeping a stale value.

### Found in the integers (M4.1a)

20. **A family over two ranges.** Design 9 gives the integers 10-1F and C0-DF; `family` held one range per name. A family now has its ranges in `family_range`, and the overlap rule compares ranges.
21. **Overflow of quot and div is not a case of its own.** The minimum quot or div -1 is the maximum plus 1, which the checked range test refuses, so both are `checked` results with no rule naming the minimum; rem and mod of it are 0, which the truncating `mod` of Strata gives.

### Open

1. **Three kinds of point (section 11).** Only the collection point can be an opcode column; a step boundary lies between any two instructions and a stop poll is not per instruction. Choice: `collection_point` only, and since the slice has no RESERVE every value is 0 and the column is never exercised. A "resumable" flag is needed when bulk or resumable instructions get steps.
2. **Strata limits.** Modulo 2^32 uses `mod` (no wrap operator). Recursion through `not` is not allowed, so a paid step's two outcomes are derived by separate rules and the `one` clause on `outcome` says exactly one applies. Uniqueness uses `lone per`, so a duplicate case reports one `Duplicate`. The step boundary inside a resumable instruction is not modeled.
