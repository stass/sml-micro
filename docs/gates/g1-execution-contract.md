# G1 · Execution contract of the interpreter slice

This note settles gate G1 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M1. It gives every program of the bring-up instruction slice, under every way of handing it fuel, exactly one outcome, so that M1 can be built and tested from [design](../design.md) sections 9 to 11 and `spec/isa` alone. The rules are stated in the design; this note explains them, gives the reasons and the alternatives that were rejected, and lists what `spec/isa` and the M1 tests take from them.

M1 is the interpreter only. Nothing in this note needs the engine, the scheduler, an image container or a second function.

## Questions

Design section 20 and the tracker item `g1_execution_contract` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository.

| Question | Source | Answered in |
|---|---|---|
| Host grants and resumed turns in exact terms | X06 (`records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, section 4.1, row X06) | [Fuel: grant, credit, quantum](#fuel-grant-credit-quantum) |
| `YIELD` | Design section 20, row G1 | [YIELD](#yield) |
| The complete prefix decoder | T02 and F01 (same file, sections T02 and F01) | [The prefix decoder](#the-prefix-decoder) |
| An outcome for every program and schedule: halt, yield, fault, quantum too small, unsupported | F01 "Required change"; P1 (section 5) and section 6.2 of `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88` | [Outcomes](#outcomes) |
| Frame extent and initial slot values | F01 "Other gaps"; the verdict of the third review (section 0) | [The frame](#the-frame) |
| Empty functions, unit numbering and operand spans | Section 6.2 of the third review | [Code and operands](#code-and-operands) |
| Execution rules for `YIELD`, `ENTER`, `LEAVE` and `GET8` | F01 "Other gaps"; tracker item | [The four instructions](#the-four-instructions) |

The third review's section 6.2 gives three inputs that `spec/isa` accepts and should not, or decodes and cannot run. Each is answered below and becomes a case.

| Input | What `spec/isa` derives | Outcome under this note |
|---|---|---|
| An app with no code units | Clean, with an instruction start at PC 0 | Refused: `empty_code` |
| A unit at PC −1, then `JMP +0` in units 0 and 1 | Clean, with a start at PC 2, where there is no unit | The fact at PC −1 is a finding of the specification, and the program is refused: `branch_target_not_start` |
| `FF10 0700`, which is `HALT r16`, in a test program | Decodes; no result on any schedule | With 16 slots or fewer, refused: `slot_out_of_frame`. With 17 or more, halts with 0 after 1 fuel. |

## What exists

No interpreter, decoder or engine exists. The design names the sixteen instructions with their costs (section 9), the engine loop that calls `interpret` (section 11), and the fuel needed that `smlm_run` reports when a grant was too small (section 14).

`spec/isa` holds the opcode table, a decoder and an executable model, and it is the only executable statement of the slice. Where it differs from this note is listed under [Changes to spec/isa](#changes-to-specisa). The differences that matter most: the model runs twelve of the sixteen instructions, in a frame of sixteen slots; its only result is the value and fuel of a `HALT`; and a run that stops for any other reason derives nothing, which its two partition constraints cannot see, because they compare pairs of results.

Besides the questions above, the contract has to supply three things that the engine and the tools depend on. The design carries each one.

- The engine loop must end a turn at `YIELD`. It can do so only if `interpret` returns more than the fuel left, because a process that yielded is still runnable.
- "The engine then returns the amount it needs" requires something below the engine that reports a need.
- An admitted program has an outcome only if the opcode table never lists an instruction that the interpreter cannot run. The table and its consumers therefore move together.

## The construction

Three statements carry the contract. Every answer below follows from them.

1. **Admission is the only way to runnable code.** A decoder turns a role, a slot count and a sequence of code units either into admitted code or into one refusal, which names a rule and a PC. The interpreter accepts admitted code and nothing else. Everything a step relies on that does not depend on data is established there, once.

2. **A run is one function applied again and again to one saved state.** The listing is the one in design section 9.

   ```text
   interpret(process, quantum) -> (result, left)      // 0 <= left <= quantum
       left = quantum
       if the process has ended: return (its result, left)
       loop:
           c = cost of the instruction at the PC      // the pending step; from the opcode table
           if c > left: return (out of fuel, needed = c, left)
           left -= c
           run the instruction:
               it faults with f  -> the process ends;  return (faulted f, left)
               HALT A            -> the process ends;  return (halted with slot A, left)
               YIELD             -> the PC advances;   return (yielded, left)
               any other         -> it commits, and the PC advances or branches
   ```

   The saved state is the PC, the slots, the region marks and whether the process is ready or has ended. The quantum is the only other input. There is no clock, no stop flag and no hidden counter.

3. **The state is a function of the fuel spent.** A process has one sequence of steps, the one it runs when it is never interrupted. Under any sequence of quanta it runs a prefix of that sequence, in order, and two runs that have spent the same fuel are in the same state.

The third statement is a consequence of the second, not a separate rule: a step runs only when its whole cost fits, the cost is fixed by the opcode table, and nothing is carried from one call to the next except the saved state.

What disappears under this construction:

- "Quantum too small" as a case of its own. It is the out-of-fuel result of a call that spent nothing.
- A resume operation, and any record in the process of a turn, a grant or a quantum. Resuming is calling again.
- An interpreter mode that pauses at every step. That is the sequence of quanta in which each call gets exactly the fuel the previous call reported as needed.
- Run-time checks of instruction boundaries, operand ranges and the end of the code. Admission did them.
- A separate rule for a call made after the end. The end is part of the saved state, and the function returns it.
- The rules for double, redundant and misplaced prefixes as a list. They are one statement: every instruction has exactly one encoding.

## Outcomes

There are two levels. A program is first admitted or refused. An admitted program then gives one result for each call.

### Admission

| Program | Outcome |
|---|---|
| Breaks a rule of the [decoder](#the-decoder) | Refused with the first such rule and its PC. It never runs, on any schedule. |
| Uses an opcode that the table does not define, including every opcode of the reserved ranges 10 to 7F and 80 to FE | Refused with `undefined_opcode`. This is the outcome "unsupported". |
| Anything else | Admitted |

### One call

| Result | When | Fuel | The process afterwards |
|---|---|---|---|
| Out of fuel, with the fuel needed | The pending step costs more than the fuel left | The committed steps of this call | Ready, exactly as the last committed step left it |
| Yielded | A `YIELD` committed | Those steps and the `YIELD` | Ready, PC after the `YIELD` |
| Halted, with a value | A `HALT` committed | Those steps and the `HALT` | Ended |
| Faulted, with `Bounds` or `RegionLimit` | The pending step was paid for and could not commit | Those steps and the faulting one | Ended. PC at the faulting instruction; slots and regions as before it. |

"Quantum too small" is the first row with `left` equal to the quantum. The fuel needed is the cost of the pending step, between 1 and `MAXSTEP`, and in this slice 1 or 2.

In every row `quantum − left` is the sum of the costs of the steps the call ran, so the fuel a process has spent is the sum over its calls and nothing else.

### A whole run

A schedule, for the interpreter, is a sequence of quanta. The table gives the outcome for every admitted program and every such sequence.

| The program's uninterrupted run | Sequence of quanta | Outcome |
|---|---|---|
| Ends at a `HALT` with value v after F fuel | Any in which each pending step is at some later call offered its cost | Calls return out of fuel or yielded until one returns halted with v. Total spent is F. Both v and F are the same for every such sequence. |
| Ends at a fault f at PC p after F fuel, the faulting step included | The same | As above, ending in faulted f at p |
| Never ends | Any | Every call returns out of fuel or yielded. After f fuel the state is that of the uninterrupted run after f fuel. |
| Any, at a pending step of cost c | From some call on, every quantum is below c | Each of those calls returns out of fuel with c needed, spends nothing and changes nothing |
| Any that has ended | Any further quanta | Each call returns the same end result and spends nothing |

A quantum of at least the fuel needed always runs a step, so quanta of `MAXSTEP` or more always make progress. In the slice a quantum of 2 does.

Four small programs show the rows. Units are in hex.

| Program | Quanta | Calls |
|---|---|---|
| Golden program of design section 9 | 4, 4, 4, 1 | Out of fuel (1 needed) at PC 7, at PC 8 and at PC 10; then halted with 6. Spent 13. |
| `0900 0040 0A00 0700`: `ENTER 64`, `LEAVE`, `HALT r0`, one slot | 1, 1, 1, … | Every call: out of fuel, 2 needed, nothing spent, PC 0 |
| The same | 2, 2, 2 | `ENTER`, then out of fuel (2 needed); `LEAVE`, then out of fuel (1 needed); halted with 0, 1 left. Spent 5. |
| The same | 0, 2, 2, 1 | Out of fuel (2 needed), nothing spent; then one step per call; halted with 0, nothing left |
| `0100 0007 0800 0700`: `LI r0,7`, `YIELD`, `HALT r0` | 16, 16 | Yielded with 14 left, PC 3; halted with 7, 15 left. Spent 3. |
| `0B01 0000`: `GET8 r0,r1,0`, four zero slots | 1, then 2 | Out of fuel (2 needed); then faulted `Bounds` at PC 0, nothing left. Spent 2. |

### Decisions and reasons

**Out of fuel always reports the fuel needed, and it is exact.** The cost of the pending step is in the opcode table and is read before the step runs. *Rejected:* reporting `MAXSTEP` whenever a quantum is too small. It is correct as a bound and tells a caller with 2 fuel nothing about a step that costs 2. *Rejected:* a separate "quantum too small" result. The caller would have two results to handle for one rule, and the only difference between them is whether `left` equals the quantum, which the caller already has.

**A quantum of zero is allowed.** It returns the fuel needed and changes nothing. Forbidding it would add a precondition to check and remove the simplest way to ask what the next step costs.

**No fuel is kept between calls.** Unspent fuel goes back to the caller. *Rejected:* letting the process bank it, so that two quanta of one would run `ENTER`. The state would then depend on how the fuel was divided, which is exactly what statement 3 excludes, and design section 11 already says that budgets cannot wrap into credit. This is finding P1 of the third review: a uniform quantum of one never runs `ENTER 64`, and that is the specified outcome, not a defect.

**A fault is paid for.** The cost is taken before the step can fault (design section 11: the complete charge is taken before any observable effect). A fault is therefore never reported from a quantum that could not have run the step, and it falls at the same fuel count on every schedule. *Rejected:* a free fault. A quantum of 1 at a `GET8` would then report `Bounds` or "2 needed" depending on the data, and the fuel spent at the fault would not be a prefix sum of step costs.

**A faulting step changes nothing but the end.** The PC stays at the instruction, which is where a report must point, and no slot or region mark is written.

**The end is part of the state.** A process that halted or faulted returns that result to every later call. *Rejected:* making a call on an ended process a precondition violation. Every caller would then have to keep the calls in order, and a test that runs random schedules past the end would be undefined behavior in C.

**"Unsupported" is a refusal, not a fifth result.** An unsupported instruction could mean two things. An opcode outside the table is refused at admission. An opcode inside the table that the interpreter does not implement cannot exist: the interpreter, the verifier's decoder, the assembler and the disassembler are each exhaustive over the enumeration generated from the table, and a build in which one of them lacks an instruction fails. *Rejected:* a fifth result for a table that is ahead of the interpreter. Each of the four consumers would need the same escape, the engine would have to handle a result that no release can produce, the path would have no test once the interpreter caught up, and the OCaml consumers cannot be behind the table in any case, because their matches are exhaustive. The price is a rule about landing: a family enters the table in the change that implements it, specification first, and not earlier (design section 9, "A slot machine"). The working agreement already asks for a family to land with its specification facts, verifier rules and tools together. While a family is being designed at its gate, its rows can live in a case file, as the rows of `cost_17` and the other table cases do.

## Fuel: grant, credit, quantum

X06 asked for exact behavior at entry, for a residual host grant and for a resumed turn. The answer is that the interpreter has one input of fuel, and the other two amounts belong to its callers.

| Amount | Who gives it | To what |
|---|---|---|
| Grant | The host | `smlm_run` |
| Credit | The scheduler | A turn |
| Quantum | `run_turn` | One call of `interpret` |

A quantum is never more than the credit, `POLL`, or what remains of the grant. (The base quantum Q of section 11 is a different thing: it sizes a turn.)

The exact contract, for every call:

1. **Entry.** Any process, ready or ended, and any quantum from 0 to 2³² − 1.
2. **Charge.** A step runs only if its cost is at most the fuel left in this call. The cost is subtracted before the step has any effect.
3. **Return.** One of the four results, with `0 ≤ left ≤ quantum`. If the result is out of fuel, `needed > left`.
4. **A residual grant.** A quantum smaller than the pending step returns at once with nothing spent and the state unchanged. The caller decides what to do with the fuel needed: end the turn, return to the host, or come back with more.
5. **A resumed turn.** The next call on the same process, with whatever quantum the caller has. The process cannot tell a resumed turn from a new one, or a call after a host cutoff from a call after a stop poll.

Design section 11 depends on this contract in two places, and in no other. The engine loop reads the result as well as the fuel left: a turn ends on any result but out of fuel, and on out of fuel when the fuel needed exceeds the credit. Comparing the need with the credit ends the turn in the call that found the step too large; comparing `left` with the quantum would take one more call to learn the same thing. The amount the engine returns to a host whose grant was too small starts from the interpreter's figure.

Everything else about grants is G2's: when a turn is dispatched, what the engine does when the grant, and not the credit, is what is short, how service work is funded, where observations happen, and what `smlm_run` returns. M1 tests drive `interpret` directly and need none of it.

## YIELD

`YIELD` costs 1. It is charged like any step, the PC advances past it, and the call returns yielded with the fuel that is left. The process stays ready, and the next call continues at the next instruction.

- A `YIELD` whose cost does not fit has not happened: the call returns out of fuel with 1 needed, and the `YIELD` is still pending.
- `YIELD` always ends the call in which it commits, whatever fuel is left. The engine ends the turn there and returns the unspent credit to the app, as the instruction table says.
- A loop of `YIELD` and `JMP` is legal and makes progress: each call that can pay for a step runs one.
- Statement 3 holds with yields. Where the calls end depends on the program as well as on the quanta, and the state after f fuel does not.

*Rejected:* a `YIELD` that ends the call before it is charged or before the PC advances. The process would return to the same `YIELD` forever.

What a turn that ends early means for the round, the deficit and the rotation is G2's.

## The frame

**Extent.** A function declares 1 to 256 slots. Its frame is exactly those slots, numbered from zero. Narrow forms reach slots 0 to 15 and `WIDE` reaches all 256. The interpreter never checks a slot index: admission refuses an operand outside the frame.

**Initial values.** When a process starts, the frame of its entry function holds the argument words from slot 0 upward and zero in every other slot. Zero is a value of every slot type the slice has: the integer zero, the null reference, and over three slots an empty view.

*Rejected:* leaving the other slots as they were. The outcome of a program that reads before it writes would depend on what the memory held before, which breaks statement 3 and can show one process the remains of another. *Rejected:* having the verifier prove that every slot is written before it is read. That is the dataflow analysis of the typed verifier (design section 18, later work), not a structural check, and M1 would still need defined values for hand-assembled tests.

**What M1 needs and what G3 owns.** M1 has one function and one frame per process. The frame record, the frames of callers, stack capacity and the contents of a frame created by `CALL` are G3's. One point is flagged for it under [Tracker items](#tracker-items): zero-filling up to 256 slots does not fit in a call step of at most `MAXSTEP` fuel.

## Code and operands

**Unit numbering.** Code units are numbered consecutively from zero. A PC is a count of code units and is never negative. In C a function's code is an array and a count, so a gap or a negative position cannot be written. In `spec/isa`, where units are facts, both are findings.

**Empty functions.** A function has at least one code unit and its entry is an instruction start. A function with no code is refused as `empty_code`. An empty code *section* is still legal in an image that has no function; that is the empty container of M0.6. *Rejected:* admitting an empty function and letting it end at once. It has no instruction to say how it ends, and the rule that the last instruction cannot fall through already excludes it; the name only makes the refusal plain.

**Operand spans.** An operand names the first slot of its value. A u32 operand spans one slot. The view operand of `GET8` spans three: owner, bit offset and bit length. Admission refuses an operand any of whose slots is outside the frame, as `slot_out_of_frame`. The span of each operand is a fact of the opcode table.

No rule forbids a destination inside a source's span. A destination is written only after all sources are read (design section 9), so `GET8 r1,r0,0` is well defined.

**Function ranges.** In M1 a function's code is the whole code. How the function table of an image delimits the code of each function, and the rule that a branch stays inside its function, come with the function table: the loader of M2.4 and gate G3.

## The decoder

The decoder is a function from a role (test or app), a slot count and a sequence of code units to admitted code or one refusal. It allocates nothing but its instruction-start map and leaves nothing behind when it refuses.

It makes two passes. The first walks the units in order, ignoring control flow, and decodes one instruction after another; the positions it visits are the instruction starts. The second checks every branch and every fall-through, including those of code that cannot be reached. This is the correction of F01, and the plan's M1.1 already describes it.

Each instruction decodes to one normal form: opcode, A from 0 to 255, B from 0 to 255, an immediate, and a length in units.

### The prefix decoder

`WIDE` is the only prefix. It is the unit `FF AB`. A prefix and the instruction word after it are one instruction and one step: the instruction starts at the prefix, its length counts the prefix, its cost is the instruction's, a branch to it targets the prefix, and its own branch delta is measured from its end.

**Every instruction has exactly one encoding.** It carries a prefix exactly when one of its operands is above 15. That one statement gives every case.

| Units at an instruction start | Outcome |
|---|---|
| `FFab`, and the code ends | `prefix_without_instruction` |
| `FFab FFcd` | `double_prefix` |
| `FF00`, then any instruction word | `redundant_prefix`: the same instruction has a narrow encoding |
| `FFab`, then a word whose opcode is not in the table | `undefined_opcode` |
| `FFab opAB`, with a ≠ 0 and no A operand, or b ≠ 0 and no B operand | `reserved_a_nonzero` or `reserved_b_nonzero`: the combined field is not zero |
| `FFab opAB`, anything else | The instruction `op` with operand A = 16a + A and operand B = 16b + B. A trailing unit, if the form has one, follows the instruction word. |
| `opAB` with op from 00 to FE, not in the table | `undefined_opcode` |
| `opAB` with op in the table | The instruction, with operands A and B |

A prefix with one nibble zero is not redundant when the other operand is above 15. A trailing unit may hold any value, `FFxx` included; the sequential pass never reads it as a prefix. The opcode lookup never sees the byte FF.

*Rejected:* admitting a redundant prefix. An instruction would have two encodings, the assembler and disassembler would not round-trip, and every tool that compares code would need to normalize first. *Rejected:* treating the prefix as an instruction of its own. There would be a step boundary between the prefix and its instruction, and the process would have to save the pending nibbles.

### Rules, in the order they are checked

Code is refused for the first rule that fails: at the lowest PC of the first pass, in the order below, or else at the lowest PC of the second pass. The PC reported is that of the instruction, which is its prefix when it has one. A fixed order makes the diagnostic for a given input the same on every host.

| Pass | Rule | Refused when |
|---|---|---|
| Before | `slot_count_out_of_range` | The function declares no slot, or more than 256 |
| Before | `empty_code` | There is no code unit |
| 1 | `prefix_without_instruction` | A prefix is the last unit |
| 1 | `double_prefix` | A prefix follows a prefix |
| 1 | `redundant_prefix` | Both nibbles of a prefix are zero |
| 1 | `undefined_opcode` | The opcode is not in the table |
| 1 | `reserved_a_nonzero`, `reserved_b_nonzero` | An operand field the instruction does not use is not zero |
| 1 | `truncated_instruction` | The trailing unit is missing |
| 1 | `slot_out_of_frame` | A slot of an operand is outside the frame |
| 1 | `shift_amount_not_below_32` | `SHR` has a k of 32 or more |
| 1 | `test_only_in_app` | A test-only instruction, which in the slice is `HALT`, appears in an app |
| 2 | `branch_between_prefix_and_instruction` | A branch lands on the instruction word after a prefix |
| 2 | `branch_target_not_start` | A branch lands anywhere else that is not an instruction start: inside an instruction, before unit 0, or at or past the end |
| 2 | `runs_off_end` | The last instruction can fall through. Only `JMP` and `HALT` cannot. |

Bounds are checked by subtraction, and a branch target is computed in a type wide enough that it cannot wrap.

What admitted code guarantees to the interpreter: the PC is always an instruction start; the instruction there is in the table; all its operand slots are in the frame; a `SHR` amount is below 32; after any instruction but `HALT` there is a next instruction.

**The role.** In M1 the role is an argument of the decoder, given by the test. Where an image says that it is a test image is not settled here; see [Tracker items](#tracker-items).

## The four instructions

### ENTER and LEAVE

The region state of a process is a bump offset, a ceiling and a stack of region marks. A process starts with no region open, a bump offset of zero and a ceiling equal to its scratch reservation. The number of marks is an engine configuration value, 16 in 0.1 (design section 5).

- `ENTER k` takes a mark, saves the bump offset and the ceiling in it, and sets the ceiling to the smaller of the old ceiling and the bump offset plus k. k is the trailing unit, a count of bytes from 0 to 65,535. If every mark is in use it faults with `RegionLimit`.
- `LEAVE` restores the bump offset and the ceiling from the innermost mark and frees the mark. If the function has no region open it faults with `RegionLimit`.

No instruction of the slice allocates, so the bump offset stays at zero and the ceiling is observable only in the saved state. The depth is observable through the two faults. M1 can run with a scratch reservation of zero bytes.

**`LEAVE` with no region open.** Compiled code never executes one, because `region` blocks nest. Hand-assembled code can, and the structural verifier does not track region depth. *Decision:* a fault, with the same name as the other end of the mark stack. *Rejected:* a new fault name. The language's fault table (design section 4) would gain a fault that no program in the language can raise. *Rejected:* a verifier rule that computes the region depth at every instruction start and refuses a mismatch. It is the right long-term shape and it removes the run-time test, but it is a dataflow pass over every edge, which the design places in the typed verifier, and it depends on the frame states that G3 defines. It is recorded as an idea under [Tracker items](#tracker-items).

### GET8

`GET8 A,B,k` reads slots B, B+1 and B+2 as a view: owner, bit offset, bit length (design section 6). The view has a byte k when all three hold:

1. the bit offset is a multiple of eight;
2. 8k + 8 is at most the bit length;
3. the owner holds a byte at index offset / 8 + k.

If so, slot A becomes that byte, zero-extended. If not, the step faults with `Bounds`. The order of the three tests cannot be observed, since each failure is the same fault.

The interpreter reaches the bytes of an owner through one function, which returns the bytes and their count, or nothing for a word that is not a reference to a byte object. The third test uses only what that function returns. No value of the three slots can therefore make `GET8` read outside an object: the slice has no typed verifier, so a hand-assembled program can load any word into an owner slot with `LI`, and the outcome is `Bounds`. The view of three zero slots has no byte, because its length is zero.

**What M1 builds behind that function.** There are no objects until G4 and M5. In M1 a test gives the process a small table of byte objects, each an owner word of the test's choosing with its bytes, and the function looks the owner up in it. That table is a stopgap behind the interface the design owns. It promises what the M1 tests check: the bytes of a listed owner, nothing for any other word, and no read outside a listed object.

**An offset that is not a multiple of eight.** Compiled code checks alignment before it uses a byte read (design section 7). The instruction still needs an outcome for every input, and returning some byte would be a wrong value presented as right. *Decision:* such a view has no byte k, so `Bounds`.

### YIELD and HALT

`YIELD` is described [above](#yield). `HALT A` is charged, ends the process, and the result carries the value of slot A. It is refused in an app.

## Changes to spec/isa

One item aligns `spec/isa` with this note after the note is reviewed. It changes `isa.dl`, the cases, the test file and the README as listed. Relation and constraint names are proposals; the facts and the findings are the requirement.

### The table

1. **`sem` covers all sixteen instructions and is `one per mnemonic`.** Rows for `YIELD` (a new flow, `:yield`, no write), `ENTER` and `LEAVE` (`:seq`, no write) and `GET8` (`:seq`, writes A). An opcode row without a `sem` row is then a `Missing` finding, which is the specification's form of the exhaustive switch. The six cases that add opcode rows (`dup_opcode`, `cost_17`, `cost_0`, `opcode_out_of_range`, `opcode_wide`, `test_only_misplaced`) each add a `sem` row for their opcode and keep their single finding.
2. **Terminators come from `sem`.** An instruction does not fall through when its flow is `:jump` or `:halt`. The relation `terminator`, which names 0x06 and 0x07, is deleted, and `runs_off_end` joins through the mnemonic.
3. **Operand spans.** A relation gives the slots an operand occupies where that is not one: `GET8`, operand B, 3. The constant is named (`view_slots`).
4. **Constants in place of literals.** `ADD` and `SUB` use `u32_modulus`. `code_byte` uses `code_unit_bytes`. The `SHR` check names its instruction by mnemonic and compares with a new constant `slot_bits` (32). New constants: `frame_slots` (256), `region_marks` (16).
5. **Faults.** A closed domain `fault` with `:bounds` and `:region_limit`.

### Programs and the decoder

6. **`program` gains `slots: 1..256`.** A count outside the range is a `Misfit`.
7. **A unit before zero is a finding.** `forbid unit_before_zero`, beside `unit_gap`.
8. **A start is always a unit.** `start` at 0 needs a unit at 0, and the next start needs a unit at that position. `runs_off_end` tests for the missing unit after an instruction that falls through. The decoder no longer uses the count of units, which is what let a unit at −1 move the end.
9. **Refusal is a relation.** A closed domain `reason` holds the rules of the table above from `empty_code` to `runs_off_end`. The bodies of the program-level constraints derive `refusal(prog, pc, reason)`, and one constraint reports every row. `admitted(prog)` holds for a program with no refusal. The generators read `reason` for the C and OCaml enumerations, so the names are stated once.
10. **New reasons.** `empty_code`: no unit at PC 0. `slot_out_of_frame`: an operand's first slot plus its span exceeds the program's slots.

### The run

11. **Only admitted programs run.** The initial state exists for admitted programs. A negative case therefore has its refusal as its complete findings.
12. **Slots.** A program has the slots 0 to `slots` − 1. Each starts at zero unless an `arg(prog, slot, value)` fact gives its value. `slot_index` over `narrow_slots` is deleted.
13. **Region state**, keyed by fuel spent like the slots: the depth and the ceiling of each open level, with the scratch size a fact of the program. Rules for `ENTER` (push, ceiling by minimum) and `LEAVE` (pop).
14. **Byte objects**: facts giving, for a program, an owner word, its byte count and its bytes. Rule for `GET8` with the three tests.
15. **Faults.** A step that faults is charged and derives a fault row instead of a next state.
16. **`YIELD`** commits and ends the grant: the next state is at the next grant, with that grant's size.
17. **`stop` carries the fuel needed**, which is the cost of the pending step.
18. **`result` is `one per` run of an admitted program**, with a closed domain of kinds: `:halted` with value and fuel; `:faulted` with fault, PC and fuel; `:unfinished` with PC and fuel, when the schedule has no further grant or the next step would pass the fuel bound. `outcome` is replaced by it. A run with no result is a `Missing` finding. Out of fuel and yielded are results of a call and appear as `stop` rows and as the grant change of rule 16.

### Constraints and broken variants

19. `partition_dependent_state`: two states of one program with the same fuel spent differ in PC, in a slot or in the region state, in the same schedule or in two. It replaces `partition_dependent_fuel`.
20. `partition_dependent_result`: two results of one program, neither `:unfinished`, differ.
21. `left_above_grant`: a state has more fuel left than the size of its grant. This is `left <= quantum`, and it is what forbids keeping fuel between calls.
22. Each constraint and each `one per` declaration fires on at least one broken variant, and each variant's test asserts its complete findings by equality:

| Variant (a patch of `isa.dl`) | Shows that this fires |
|---|---|
| Resume one unit too far after a stop (the existing test, which uses `assert_includes`) | `partition_dependent_state`, with the rest of its complete list |
| The fuel left at a stop is added to the next grant | `left_above_grant` |
| A fault is reported from a grant that cannot pay for the step | `partition_dependent_result`, on a case that faults, under grants of 1 |
| The `sem` row of `LEAVE` removed, on the table alone | `Missing` on `sem` |
| The third test of the `GET8` rule removed, on a case whose view is longer than its owner | `Missing` on `result` |

### Cases

Valid programs, each asserting its complete `result` rows, one per schedule:

| Case | Shows |
|---|---|
| `enter_first` | `ENTER 64`, `LEAVE`, `HALT r0`. Under grants of 1 it is `:unfinished` at PC 0 with nothing spent, and every stop needs 2. Under 2 to 16 and the whole grant it halts with 0 after 5. |
| `regions` | Nested `ENTER 64`, `ENTER 16`, `ENTER 128`: ceilings 64, 16, 16; `LEAVE` restores each. |
| `region_marks_full` | Seventeen `ENTER`s: `RegionLimit` at the seventeenth, after 34 fuel |
| `leave_unopened` | `LEAVE` first: `RegionLimit` at PC 0 after 2 fuel |
| `get8` | A view over a four-byte object given by `arg` facts: reads bytes 0 and 3; byte 4 is `Bounds`. Variants by edit: an offset of 4 bits, an owner that is no object, a view longer than its owner, three zero slots. Each is `Bounds`. |
| `yield` | `LI r0,7`, `YIELD`, `HALT r0`: under every uniform grant the result is halted with 7 after 3, and the grant ends at the `YIELD`. Under the whole grant, which is one grant, it is `:unfinished` at PC 3 after 2. |
| `wide_frame` | 256 slots; `LI`, `MOV`, `ADD` and `JNZ` on slots 16, 200 and 255; `HALT r16` |

Refused programs, each one edit of a valid case:

| Base | Edit | Findings |
|---|---|---|
| A program row with no units, role `:app` | none | `empty_code` |
| `jump_forward_after_jmp` cut to its first `JMP` | a unit at PC −1 | `unit_before_zero`, and `branch_target_not_start` for target 2 |
| `wide_frame` cut to `HALT r16` | `slots: 16` | `slot_out_of_frame` |
| `get8` | B moved so that B + 2 is the first slot outside the frame | `slot_out_of_frame` |
| `golden` | `slots: 2` | `slot_out_of_frame` at PC 4 and at PC 7, the two instructions that name slot 2 |
| `golden` | `slots: 0`, `slots: 257` | `Misfit` |

The existing negative tests keep their edits and assert the reason in the refusal row.

### The README

The relation table and the case table follow the changes. Open findings 2 (no semantics for four instructions), 3 (redundant prefix), 4 (wide operands in the model) and 6 (uninitialized slots) move to a list of findings closed by this gate, each with the design sentence that closes it. Findings 5 and 7 are closed already and leave the open list (tracker item `spec_readmes_keep_closed_questions`). Finding 1 stays open: the slice still has no collection point and no resumable instruction. The row for `spec/isa` in the table of design section 18 is rewritten in the same commit.

## Tests M1 derives

Each test has a passing case and a seeded failure that shows the check ran. A seed is an edited input, or a deliberately wrong adapter that the test puts around `interpret`. None needs an option in the runtime's sources.

### Decoder (M1.1, M1.5)

| Test | Passes when | Seeded failure |
|---|---|---|
| Valid cases | Every valid case of `spec/isa` is admitted, and its instruction starts are the specification's `start` rows | `golden` with the `JNZ` delta −5: refused |
| One rule, one sample | For each rule of the decoder table, a valid case with one edit is refused with exactly that rule at that PC. The vectors are generated from the `spec/isa` cases. | The base case itself is admitted, so the edit is what is refused |
| One encoding | For every admitted unit sequence, disassembling and assembling returns the same units; for every normal form, assembling and decoding returns it. Operands 0, 15, 16 and 255 in every form. | `FF00 0310` decodes to the form of `0310` and is refused, not admitted |
| Every first unit | All 65,536 values as the first unit, alone and after `FF11`, against the outcome computed from the generated table | A table copy with one opcode's form changed disagrees |
| Three review inputs | The three inputs of section 6.2 give the outcomes in the table at the top of this note | `FF10 0700` with 17 slots is admitted and halts with 0 |
| Order of rules | An input that breaks two rules reports the earlier one: `golden` cut after unit 8 reports `truncated_instruction`, not `runs_off_end` | `golden` cut after unit 9, which breaks only the later rule, reports `runs_off_end` |
| Fuzz | Arbitrary bytes, slot counts and roles: no crash, no read outside the input under ASan and UBSan. Whatever is admitted then runs under a random schedule with no sanitizer report. | A corpus entry for each rule is refused with it |

### Interpreter (M1.2, M1.4)

| Test | Passes when | Seeded failure |
|---|---|---|
| Golden trace | The trace equals the specification's, the bytes are little-endian, and for every quantum from 1 to 16 the result is halted with 6 after 13 fuel; with quanta 4, 4, 4, 1 the stops are at PC 7, 8 and 10, each needing 1 | `LI r2,1` changed to `LI r2,3`: halted with 3 after 7 |
| Specification traces | For every valid `spec/isa` case, states by fuel spent and results equal the specification's rows | The `regions` case with one `ENTER` constant changed |
| Nothing happens without fuel | `enter_first` with quanta of 0 and of 1, sixty-four times each: every call is out of fuel with 2 needed, `left` equals the quantum, and the saved state is byte-identical to the initial one | An adapter that adds the fuel left by one call to the next quantum: `ENTER` commits on the second call |
| Equal prefixes | Random straight-line and loop programs over all sixteen instructions, random quanta from 0 to 40, a bounded total of fuel. After every call the state equals the reference state at the same fuel spent, and the count of committed steps equals the reference count. The reference is the single-step run. No test waits for a program to end. | An adapter that advances the PC by one unit after an out-of-fuel result |
| Progress | A call with a quantum of at least the fuel needed runs at least one step. Giving each call exactly the fuel needed runs exactly one step per call and visits every state of the reference. | Quanta of the fuel needed minus one: no step, ever |
| Conservation | For every call, `quantum − left` is the sum of the table costs of the steps it ran. This is the counting test for the fuel column of the instruction table. | A harness cost table with `ENTER` at 1 |
| `YIELD` | The `yield` case with a quantum of 16: yielded with 14 left and the PC at 3; the next call halts. With a quantum of 0 at the `YIELD`: out of fuel with 1 needed, not yielded. | `YIELD` replaced by `NOP`: the first call halts |
| Faults | `GET8` past the view, the seventeenth `ENTER`, `LEAVE` with nothing open: faulted with the named fault, PC at the instruction, the cost spent, slots and marks as before. With a quantum below the cost the same step is out of fuel. | `GET8` with k one lower; sixteen `ENTER`s: no fault |
| Hostile owner | `LI` of arbitrary words into the three view slots, then `GET8`: `Bounds`, and no read outside the test objects under ASan | A listed owner with an in-range view reads its byte |
| After the end | A halted or faulted process returns the same result, with `left` equal to the quantum, for any further calls | The same calls on the `yield` case after its `YIELD`: the process is ready, and the next call spends fuel |
| Frame | 256 slots: slot 255 is written and read; unwritten slots read zero; arguments appear from slot 0 | `HALT r16` with 16 slots is refused |

The suites run under ASan and UBSan, as M1.4 says.

**Costs.** A step costs one dispatch, one comparison of its cost with the fuel left and one subtraction. Nothing is decoded twice and nothing is checked at run time that admission established. A call loads and stores the PC and the fuel once. Nothing is allocated or copied. The conservation test counts the fuel; the equal-prefix test counts the steps.

## What other gates own

| Subject | Minimum fixed here | Owner of the rest |
|---|---|---|
| The engine loop | It reads the interpreter's result; a turn ends at `YIELD` and at the end of the process | G2 |
| A grant too small for a step | The interpreter reports the exact need | G2: what the engine returns to the host, and when |
| Observation points, stop polls, service work | Nothing. The interpreter has no input but the quantum. | G2 |
| The frame record, callers' frames, frames made by `CALL`, stack capacity | One frame, with arguments from slot 0 and zero elsewhere | G3 |
| Function ranges in the code section | One function whose code is the whole code | G3, and the loader of M2.4 |
| Region depth across calls | The function's own regions | G3 |
| Byte objects, references, the owner function for real objects | The interface: bytes and a count, or nothing | G4 |
| Alignment of a view as a static property | `Bounds` at run time | G9 |
| What the engine does with a fault | The result carries the fault and the PC | Design section 12; G8b for the classes of engine fault |

## Questions for the owner

None. No decision here changes the language, the scope of 0.1, a compatibility promise or a security commitment. Two decisions concern the working method more than the machine, and the owner may want to look at them first: a family enters the opcode table in the change that implements it ([Outcomes](#decisions-and-reasons)), and pausing at every step is a sequence of quanta, not a build option ([The construction](#the-construction)).

## Tracker items

Found while writing this note and not settled by it. None is filed yet.

1. **`spec/isa` lags this note.** The alignment item of [Changes to spec/isa](#changes-to-specisa). Area `spec`. It closes the three refactoring leftovers named in `g1_execution_contract`.
2. **A frame created by `CALL`: what its slots hold outside the arguments.** Zero-filling up to 256 slots does not fit in a call step of at most `MAXSTEP` fuel, and the cost profile charges a call 3 plus the words copied. Options for G3: fill in charged chunks, or leave the slots and rely on the compiler writing before reading, with the consequence for determinism stated. The same question applies to the charge for the entry frame at start and spawn. Add to `g3_memory_abi_calls`.
3. **Function ranges.** The function table gives an entry offset and no end. The verifier needs each function's range to check slots against the right frame and to keep branches inside a function. Add to `g3_memory_abi_calls`, or to the loader item M2.4.
4. **`spec/sched` has no turn that ends at `YIELD`.** A turn can end with `MAXSTEP` or more of credit left while its process stays ready. The G2 model and `spec/sched` need the case. Add to `g2_engine_ports_scheduling`.
5. **Where a test image says that it is one.** `smlm_verify` takes no role, so nothing at image level can admit `HALT`. M1 passes the role to the decoder directly. M2.4's test descriptor, or G8a, decides. Low.
6. **The test byte objects behind `GET8` are a stopgap.** Replace them with real byte objects when G4 and M5 define them. Area `runtime`, status stopgap.
7. **Idea: a static region depth in the verifier.** Claim: computing the region depth at every instruction start and refusing a mismatch removes the run-time test in `LEAVE` and makes the greatest depth of a function a static fact. Settled by writing the rule in `spec/isa` with the frame states of G3 and counting what it adds to the verifier. Verdict untested. Tag `simplify`.
8. **Plan wording.** M1.2 asks for a "pause-at-every-step build option". Under this contract the pause is a schedule that the harness produces, and M1.2 has nothing to build for it. M1.2 is also size L and is split before work starts; the split cannot be by subsets of the sixteen instructions, because the interpreter is exhaustive over the table. M0.5's generator list gains the refusal reasons and the fault names of the slice. A plan edit.
9. **`GET8` on a view whose offset is not a multiple of eight faults with `Bounds`.** If G9 or the binary family makes byte alignment a property the verifier can check, the run-time test goes. Low.
