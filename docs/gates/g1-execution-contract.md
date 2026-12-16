# G1 · Execution contract of the interpreter slice

This note settles gate G1 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M1. It gives every program of the bring-up instruction slice exactly one outcome under every way of handing it fuel, so that M1 can be built and tested from [design](../design.md) sections 9 to 11, `spec/isa` and this note. The rules are stated in the design. This note gives the reasons and the alternatives that were rejected, and lists what `spec/isa` and the M1 tests take from them.

M1 is the interpreter only: a decoder, the interpreter, an assembler and a disassembler, and their tests. Nothing in this note needs the engine, the scheduler, an image container or a second function.

## Questions and evidence

Design section 20 and the tracker item `g1_execution_contract` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository: R2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88` and R3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`.

| Question | Source | Answered in |
|---|---|---|
| Host grants and resumed turns in exact terms | R2 section 4.1, row X06 | [Fuel: grant, credit, quantum](#fuel-grant-credit-quantum) |
| `YIELD` | Design section 20, row G1 | [YIELD](#yield) |
| The complete prefix decoder | R2 findings F01 and T02 | [The prefix](#the-prefix) |
| An outcome for every program and schedule: halt, yield, fault, quantum too small, unsupported | R3 section 0 (verdict), section 3.1 (row G1), finding P1 and section 8 (change 1) | [Results](#results) |
| Frame extent and initial slot values | R2 finding F01, "Other gaps"; R3 section 0 | [Frame, code and operands](#frame-code-and-operands) |
| Empty functions, unit numbering and operand spans | R3 section 6.2 | [Frame, code and operands](#frame-code-and-operands) |
| Execution rules for `YIELD`, `ENTER`, `LEAVE` and `GET8` | R2 finding F01, "Other gaps"; the tracker item | [The four instructions](#the-four-instructions) |

R3 section 6.2 gives three inputs that `spec/isa` accepts and should not, or decodes and cannot run. Each has an outcome below and becomes a case.

| Input | What `spec/isa` derives | Outcome under this note |
|---|---|---|
| An app with no code units | No finding, and an instruction start at PC 0 | Refused: `empty_code` |
| A unit at PC −1, then `JMP +0` in units 0 and 1 | No finding, and a start at PC 2, where there is no unit | A position before zero cannot be stated: in C the code is an array, and in the specification the PC is typed from zero. The two units that remain are refused: `branch_target_not_start`. |
| `FF10 0700`, which is `HALT r16`, in a test program | Decodes; no result on any schedule | With 16 slots or fewer, refused: `slot_out_of_frame`. With 17 or more, halts with 0 after 1 fuel. |

## What exists

No interpreter, decoder or engine exists. The design names the sixteen instructions with their costs (section 9), the engine loop that calls `interpret` (section 11), and the fuel needed that `smlm_run` reports when a grant was too small (section 14).

`spec/isa` holds the opcode table, a decoder and an executable model, and it is the only executable statement of the slice. The model runs twelve of the sixteen instructions, in a frame of sixteen slots. Its only result is the value and fuel of a `HALT`. A run that stops for any other reason derives nothing, and the two partition constraints cannot see that, because they compare pairs of results. [Changes to spec/isa](#changes-to-specisa) lists what the specification takes from this note.

## The construction

Three statements carry the contract. Every answer below follows from them.

1. **Admission is the only way to runnable code.** Admission turns a role, a slot count and a sequence of code units either into admitted code or into one refusal, which names a rule and a PC. The interpreter accepts admitted code and nothing else, and in C that is a matter of types: a call on unchecked code units does not compile. Everything a step relies on that does not depend on data is established there, once.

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

   The saved state is the PC, the slots, the region state and whether the process is ready or has ended, with its result if it has. The quantum is the only other input. There is no clock, no stop flag and no hidden counter.

3. **The state is a function of the fuel spent.** A process has one sequence of steps, the one it runs when it is never interrupted. Under any sequence of quanta it runs a prefix of that sequence, in order, and two runs that have spent the same fuel are in the same state.

The third statement is a consequence of the second: a step runs only when its whole cost fits, every cost is fixed by the opcode table and is at least one, and nothing is carried from one call to the next except the saved state.

What disappears under this construction:

- "Quantum too small" as a case of its own. It is the out-of-fuel result of a call that spent nothing.
- "Unsupported" as a result. An opcode outside the table is refused at admission, and the interpreter has a step for every opcode inside it.
- A resume operation, and any record in the process of a turn, a grant or a quantum. Resuming is calling again.
- An interpreter mode that pauses at every step. It is the sequence of quanta in which each call gets exactly the fuel that the previous call reported as needed.
- Run-time checks of instruction boundaries, operand ranges and the end of the code. Admission did them.
- A rule for a call made after the end. The end is part of the saved state, and the function returns it.
- Three rules about prefixes. A prefix after a prefix, a prefix at the end of the code and a branch to the word after a prefix are cases of rules that exist without prefixes.

## Results

A program is first admitted or refused. An admitted program then gives one result for each call.

### Admission

| Program | Outcome |
|---|---|
| Breaks a rule of [admission](#admission-1) | Refused with one rule and its PC. It never runs, on any schedule. |
| Uses an opcode that the table does not define, including every opcode of the reserved ranges 10 to 7F and 80 to FE | Refused with `undefined_opcode`. This is the outcome "unsupported". |
| Anything else | Admitted |

### One call

| Result | When | Fuel spent by the call | The process afterwards |
|---|---|---|---|
| Out of fuel, with the fuel needed | The pending step costs more than the fuel left | The steps it committed | Ready, exactly as the last committed step left it |
| Yielded | A `YIELD` committed | Those steps and the `YIELD` | Ready, PC after the `YIELD` |
| Halted, with a value | A `HALT` committed | Those steps and the `HALT` | Ended. PC at the `HALT`. |
| Faulted, with `Bounds` or `RegionLimit` | The pending step was paid for and could not commit | Those steps and the faulting one | Ended. PC at the faulting instruction; slots and region state as before it. |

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
| `0B01 0000 0700`: `GET8 r0,r1,0`, `HALT r0`, four slots | 1, then 2 | Out of fuel (2 needed); then faulted `Bounds` at PC 0, nothing left. Spent 2. |

### Decisions and reasons

**Out of fuel always reports the fuel needed, and it is exact.** The cost of the pending step is in the opcode table and is read before the step runs. Three consumers need it: `smlm_run` reports a fuel needed to the host (design section 14), the engine loop ends a turn in the call that found the step too large, and a harness steps a process one instruction at a time without a mode in the interpreter. *Rejected:* reporting `MAXSTEP` whenever a quantum is too small. It is correct as a bound and tells a caller with 2 fuel nothing about a step that costs 2. *Rejected:* a separate "quantum too small" result. The caller would have two results to handle for one rule, and the only difference between them is whether `left` equals the quantum, which the caller already has.

**A quantum of zero is allowed.** It returns the fuel needed and changes nothing. Forbidding it would add a precondition to check and remove the simplest way to ask what the next step costs.

**No fuel is kept between calls.** Unspent fuel goes back to the caller. *Rejected:* letting the process bank it, so that two quanta of one would run `ENTER`. The process would then hold a balance from call to call, a second fuel account beside its caller's, and `left ≤ quantum` would no longer hold. Design section 11 already says that budgets cannot wrap into credit. This is finding P1 of R3: a uniform quantum of one never runs `ENTER 64`, and that is the specified outcome, not a defect.

**A fault is paid for.** The cost is taken before the step can fault (design section 11: the complete charge is taken before any observable effect). A fault is therefore never reported from a quantum that could not have run the step, and it falls at the same fuel count on every schedule. *Rejected:* a free fault. A quantum of 1 at a `GET8` would then report `Bounds` or "2 needed" depending on the data, and the fuel spent at the fault would not be a sum of step costs.

**An instruction that ends the process leaves the PC at itself.** That holds for a fault and for `HALT`. A report points at the instruction, a `HALT` at the end of the code has no next position, and no slot or region mark is written by a faulting step.

**The end is part of the state.** A process that halted or faulted returns that result to every later call. *Rejected:* making a call on an ended process a precondition violation. Every caller would then have to keep the calls in order, and a test that runs random schedules past the end would be undefined behavior in C.

**"Unsupported" is a refusal, not a fifth result.** An opcode outside the table is refused at admission. An opcode inside the table that the interpreter cannot run does not exist: the interpreter gives every member of the generated enumeration a step and has no default case, so such a table does not build. The verifier's decoder, the assembler and the disassembler are driven by the generated table, so a new row reaches them without a step of their own; a check that belongs to one instruction, as the limit on the `SHR` amount does, is a rule of the specification with its forbidden sample. *Rejected:* a fifth result for a table that is ahead of the interpreter. The engine would have to handle a result that no release can produce, the path would lose its only test when the interpreter caught up, and a default case would switch off the check that keeps the two in step. The consequence is a rule about landing: a row and its step land in one change. A family is still specified and reviewed first, at its gate; until its implementation lands, its rows are in a case file, as the rows of `cost_17` and the other table cases are. The same rule applies inside M1: the first interpreter commit has all sixteen steps.

**Pausing at every step is a schedule.** The stress mode that the plan and design section 17 ask for is the sequence of quanta in which each call gets exactly the fuel needed. A call with a quantum of zero asks for the need at the start and after a `YIELD`. The schedule exists in every build, the release build included, and every interpreter suite runs under it. *Rejected:* a build option that makes the interpreter return after each step. It would return with fuel left that the pending step fits in, which is none of the four results, so the option would add a fifth result or break `needed > left`, and the build under test would not be the build that ships.

## Fuel: grant, credit, quantum

X06 asked for exact behavior at entry, for a residual host grant and for a resumed turn. The interpreter has one input of fuel, and the other two amounts belong to its callers.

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

Design section 11 depends on this contract in two places. The engine loop reads the result as well as the fuel left: it ends on any result but out of fuel, and on out of fuel when the fuel needed exceeds the credit. Because `POLL` is at least `MAXSTEP`, a step that fits the credit fits the next quantum, so every pass of the loop runs a step or is the last. The amount the engine returns to a host whose grant was too small includes the interpreter's figure.

Everything else about grants is G2's: when a turn is dispatched, what the engine does when the grant, and not the credit, is what is short, how service work is funded, where observations happen, and what `smlm_run` returns. M1 tests drive `interpret` directly and need none of it.

## YIELD

`YIELD` costs 1. It is charged like any step, the PC advances past it, and the call returns yielded with the fuel that is left. The process stays ready, and the next call continues at the next instruction.

- A `YIELD` whose cost does not fit has not happened: the call returns out of fuel with 1 needed, and the `YIELD` is still pending.
- `YIELD` always ends the call in which it commits, whatever fuel is left. The engine ends the turn there and returns the unspent credit to the app, as the instruction table says.
- A loop of `YIELD` and `JMP` is legal and makes progress: each call that can pay for a step runs one.
- Statement 3 holds with yields. Where the calls end depends on the program as well as on the quanta, and the state after f fuel does not.

*Rejected:* a `YIELD` that ends the call before it is charged or before the PC advances. The process would return to the same `YIELD` forever.

What a turn that ends early means for the round, the deficit and the rotation is G2's.

## Frame, code and operands

**Frame extent.** A function declares 1 to 256 slots. Its frame is exactly those slots, numbered from zero. Narrow forms reach slots 0 to 15 and `WIDE` reaches all 256. The interpreter never checks a slot index: admission refuses an operand outside the frame.

**Initial values.** When a process starts, the frame of its entry function holds its argument words from slot 0 upward and zero in every other slot. A slot is a 32-bit word, and every instruction of the slice has an outcome for every value of the slots it reads, so zero needs no meaning beyond being a word. M1 starts a process with no arguments, and every slot is zero.

*Rejected:* leaving the slots as they were. The outcome of a program that reads before it writes would depend on what the memory held before, which breaks statement 3 and can show one process the remains of another. *Rejected:* having the verifier prove that every slot is written before it is read. That is the dataflow analysis of the typed verifier (design section 18, later work), and hand-assembled tests would still need defined values.

**Unit numbering.** Code units are numbered consecutively from zero. A PC is a count of code units and is never negative. In C the code is an array and a count, so a gap or a negative position cannot be written. In `spec/isa`, where units are facts, a gap is a finding and the PC is typed from zero.

**Empty functions.** A function has at least one code unit and its entry is an instruction start. A function with no code is refused as `empty_code`. An empty code *section* is still legal in an image that has no function; that is the empty container of M0.6. *Rejected:* admitting an empty function and letting it end at once. It has no instruction to say how it ends.

**Operand spans.** An operand names the first slot of its value. A u32 operand spans one slot. The view operand of `GET8` spans three: owner, bit offset and bit length. Admission refuses an operand any of whose slots is outside the frame, as `slot_out_of_frame`. The number of slots each operand names is a fact of the opcode table.

No rule forbids a destination inside a source's span. A destination is written only after all sources are read (design section 9), so `GET8 r1,r0,0` is well defined.

**What G3 owns.** M1 has one function, whose code is the whole code, and one frame per process. The frame record, the frames of callers, stack capacity, the contents of a frame created by `CALL`, and where the code of one function ends and the next begins are G3's. Two points are recorded for it under [Tracker items](#tracker-items).

## Admission

Admission is a function from a role (test or app), a slot count and a sequence of code units to admitted code or one refusal. Its only working memory is the instruction-start map, one bit for each code unit, in scratch memory that the caller passes. It leaves nothing behind when it refuses.

It makes two passes. The first walks the units in order, ignoring control flow, and decodes one instruction after another; the positions it visits are the instruction starts. The second checks every branch, including those of code that cannot be reached, and the end of the code. This is the correction of F01, and the plan's M1.1 describes it.

Each instruction decodes to one normal form: opcode, A from 0 to 255, B from 0 to 255, an immediate, and a length in units.

### The prefix

`WIDE` is the only prefix. It is the unit `FF AB`. Two statements settle every use of it.

1. **A prefix and the instruction word after it are one instruction and one step.** The instruction starts at the prefix, its length counts the prefix, its cost is the instruction's, a branch to it targets the prefix, and its own branch delta is measured from its end.
2. **Every instruction has exactly one encoding.** It carries a prefix exactly when one of its operands is above 15.

| Units at an instruction start | Outcome | Why |
|---|---|---|
| `opAB`, with op in the table | The instruction, with operands A and B | |
| `opAB`, with op from 00 to FE and not in the table | `undefined_opcode` | |
| `FFab opAB`, with op in the table | The instruction `op` with operand A = 16a + A and operand B = 16b + B. A trailing unit, if the form has one, follows the instruction word. | Statement 1 |
| `FFab`, and the code ends | `truncated_instruction` | The code ends inside an instruction |
| `FFab FFcd` | `undefined_opcode` | The second unit is an instruction word, and the byte FF is not an opcode |
| `FFab`, then a word whose opcode is not in the table | `undefined_opcode` | |
| `FF00`, then any instruction word | `redundant_prefix` | Statement 2: the instruction has a narrow encoding |
| `FFab opAB`, with a ≠ 0 and no A operand, or b ≠ 0 and no B operand | `unused_field_nonzero` | The field of an operand that the instruction does not have is the prefix nibble with the word's nibble, and it is not zero |
| A branch whose target is the word after a prefix | `branch_target_not_start` | The target is inside an instruction |

A prefix with one nibble zero is not redundant when the other operand is above 15. A trailing unit may hold any value, `FFxx` included; the first pass never reads it as a prefix. The assembler has no syntax for the prefix: it emits one when an operand is above 15.

*Rejected:* admitting a redundant prefix. An instruction would have two encodings, the assembler and disassembler would not round-trip, and every tool that compares code would need to normalize first. *Rejected:* treating the prefix as an instruction of its own. There would be a step boundary between the prefix and its instruction, and the process would have to save the pending nibbles. *Rejected:* rules of their own for a prefix after a prefix, a prefix at the end of the code and a branch to the word after a prefix. Each is a case of a rule that is needed anyway, and to report it under another name the decoder would have to tell the word after a prefix from every other position that is not a start.

### The rules

Code is refused for the first rule that fails. The two rules of the function are checked before the code is read. The first pass stops at the lowest PC that breaks one of its rules and reports the first it breaks, in the order below. The second pass does the same. The PC reported is that of the instruction, which is its prefix when it has one, and PC 0 for the two rules of the function. The order is the order in which a decoder learns things, and stating it makes the refusal of a given input the same in the C decoder, in the specification and in any later decoder.

| When | Rule | Refused when | The failure it prevents |
|---|---|---|---|
| Before | `slot_count_out_of_range` | The function declares no slot, or more than 256 | A frame that no function may declare: one with no slot, or with more slots than an operand can name |
| Before | `empty_code` | There is no code unit | A process with no instruction at its entry |
| Pass 1 | `undefined_opcode` | The opcode of an instruction word is not in the table | The interpreter meets a unit it has no step for |
| Pass 1 | `truncated_instruction` | The code ends inside an instruction: after its prefix, or before its trailing unit | A read past the end of the code |
| Pass 1 | `redundant_prefix` | Both nibbles of a prefix are zero | Two encodings of one instruction |
| Pass 1 | `unused_field_nonzero` | An operand field that the instruction does not use is not zero, the prefix nibble included | Two encodings of one instruction |
| Pass 1 | `slot_out_of_frame` | A slot of an operand is outside the frame | A read or write outside the frame |
| Pass 1 | `shift_amount_not_below_32` | `SHR` has a k of 32 or more | A shift by 32 or more, which C leaves undefined, or a test of k in every `SHR` step |
| Pass 1 | `test_only_in_app` | A test-only instruction, which in the slice is `HALT`, appears in an app | An installed app that ends a process by a test instruction |
| Pass 2 | `branch_target_not_start` | A branch lands anywhere but on an instruction start: inside an instruction, before unit 0, or at or past the end | Execution in the middle of an instruction, or outside the code |
| Pass 2 | `runs_off_end` | The last instruction can fall through. Only `JMP` and `HALT` cannot. | Execution past the last unit |

Bounds are checked by subtraction. A PC and a count of code units fit in 32 bits, and a branch target is computed in a wider signed type, so it cannot wrap.

What admitted code guarantees to the interpreter: the PC is always an instruction start; the instruction there is in the table; all its operand slots are in the frame; a `SHR` amount is below 32; after any instruction but `HALT` there is a next instruction.

**The role.** In M1 the role is an argument of admission, given by the test. Where an image says that it is a test image is not settled here; see [Tracker items](#tracker-items).

## The four instructions

### ENTER and LEAVE

The region state of a process is a bump offset, a ceiling and a stack of region marks. A process starts with no region open, a bump offset of zero and a ceiling equal to its scratch reservation. The number of marks is an engine configuration value, 16 in 0.1 (design section 5).

- `ENTER k` takes a mark, saves the bump offset and the ceiling in it, and sets the ceiling to the smaller of the old ceiling and the bump offset plus k. k is the trailing unit, a count of bytes from 0 to 65,535. If every mark is in use it faults with `RegionLimit`.
- `LEAVE` restores the bump offset and the ceiling from the innermost mark and frees the mark. If the function has no region open it faults with `RegionLimit`.

No instruction of the slice allocates, so the bump offset stays at zero and the ceiling is observable only in the saved state. The depth is observable through the two faults. M1 gives a process a scratch size as a number and needs no memory behind it.

**`LEAVE` with no region open.** Compiled code never executes one, because `region` blocks nest. Hand-assembled code can, and the structural verifier does not track region depth. *Decision:* a fault, with the same name as the other end of the mark stack. *Rejected:* a new fault name. The language's fault table (design section 4) would gain a fault that no program in the language can raise. *Rejected:* a verifier rule that computes the region depth at every instruction start and refuses a mismatch. It removes the run-time test, which is one comparison, at the price of a dataflow pass over every edge and a depth for every instruction start in the verifier's scratch. The design places that kind of analysis in the typed verifier, and it depends on the frame states that G3 defines. It is recorded as an idea under [Tracker items](#tracker-items).

### GET8

`GET8 A,B,k` reads slots B, B+1 and B+2 as a view: owner, bit offset, bit length (design section 6). The view has a byte k when all three hold:

1. the bit offset is a multiple of eight;
2. 8k + 8 is at most the bit length;
3. the owner holds a byte at index offset / 8 + k.

If so, slot A becomes that byte, zero-extended. If not, the step faults with `Bounds`. The order of the three tests cannot be observed, since each failure is the same fault. None of the sums can wrap in 32 bits: k is below 2¹⁶ and offset / 8 is below 2²⁹.

The interpreter reaches the bytes of an owner only through one function, which maps an owner word to its bytes and their count, and gives nothing for null and for any other word that denotes no bytes. The third test uses only what that function returns. The slice has no typed verifier, so a hand-assembled program can load any word into an owner slot with `LI`; whatever the three slots hold, `GET8` reads a byte that the function returned or faults. The view of three zero slots has no byte, because its length is zero.

**What M1 builds behind that function.** There are no objects until G4 and M5. In M1 a test may give a process one byte object: a nonzero owner word of the test's choosing and its bytes. The function returns those bytes for that word and nothing for any other. This is a stopgap behind an interface the design owns. It promises what the M1 tests check: the bytes of the listed owner, nothing for any other word, and no read outside the listed bytes.

**An offset that is not a multiple of eight.** `GET8` reads a byte view, and the instruction still needs an outcome for every input. Returning the byte at offset / 8 rounded down would be a wrong value presented as right, and reading eight bits across two bytes would fix a bit order that belongs to G9. *Decision:* such a view has no byte k, so `Bounds`.

### YIELD and HALT

`YIELD` is described [above](#yield). `HALT A` is charged, ends the process with the PC at the `HALT`, and the result carries the value of slot A. It is refused in an app.

## Concurrency and failure

The interpreter and admission are single-threaded functions of their arguments. Nothing in an interrupt handler or on another core reads or writes a process, and the stop flag belongs to the engine, which looks at it between calls.

| Failure | Result | What is left behind |
|---|---|---|
| Code breaks a rule | A refusal: the rule and the PC | Nothing. No admitted code exists. |
| The scratch memory is smaller than the instruction-start map | An error that is not a verdict on the code | Nothing |
| A step cannot commit | The faulted result | The process has ended at the instruction, with the step's cost charged and no other change |
| A call on a process that has ended | The result of the end | Nothing changes and nothing is spent |

There is no other failure. The interpreter allocates nothing, calls nothing outside the process, and cannot be handed code that was not admitted.

## Changes to spec/isa

One item aligns `spec/isa` with this note after the note is reviewed. It changes `isa.dl`, the cases, the test file and the README. Relation and constraint names are proposals; the facts and the findings are the requirement. The shapes that the proposals rest on were built and checked with the Strata in `tools/strata`: a derived `refusal` typed by a closed domain and reported by one constraint, `admitted` by negation, `result` declared `one per (prog, sched)` under a derived parent, a `min` fold, and intervals for the PC.

### The table

1. **`sem` covers all sixteen instructions and is `one per mnemonic`.** Rows for `YIELD` (a new flow, `:yield`, no write), `ENTER` and `LEAVE` (`:seq`, no write) and `GET8` (`:seq`, writes A). An opcode row without a `sem` row is then a `Missing` finding, which is the specification's form of the interpreter having no default case. The six cases that add opcode rows each add a `sem` row for their opcode and keep their single finding.
2. **Fall-through comes from `sem`.** An instruction does not fall through when its flow is `:jump` or `:halt`. The relation `terminator`, which names 0x06 and 0x07, is deleted. The generators read the flow, so the README's sentence that `sem` is no generator input changes.
3. **The slots an operand names are columns of `form`.** `uses_a` and `uses_b`, which are 0 or 1, become counts of slots: 0 for no operand, 1 for a word, 3 for a view. `GET8` takes a form of its own. `unused_field_nonzero` and `slot_out_of_frame` read the same two columns, and no relation lists exceptions.
4. **Constants in place of literals.** `ADD` and `SUB` use `u32_modulus`. `code_byte` uses `code_unit_bytes`. The `SHR` check names its instruction by mnemonic and compares with a new constant `slot_bits` (32). New constants: `frame_slots` (256), `region_marks` (16).
5. **Two closed domains.** `fault` holds `:bounds` and `:region_limit`. `reason` holds the eleven rules of [the table above](#the-rules), each with its pass and its place in the order. The generators emit both as C and OCaml enumerations, so each name is stated once.

### Programs and admission

6. **`program` gains `slots`.** A count outside 1 to `frame_slots` derives the refusal `slot_count_out_of_range`.
7. **The PC of a unit is typed from zero**, up to the last unit a code section can hold. A unit before zero is then a `Misfit`, as a wrong unit value is, and no constraint is needed. `unit_gap` stays.
8. **A start is always a unit.** `start` at 0 needs a unit at 0, and the next start needs a unit at that position. `runs_off_end` tests for the missing unit after an instruction that falls through. The decoder does not use the count of units, which is what let a unit at −1 move the end.
9. **Refusal is a relation.** The bodies of the program-level constraints derive `refusal(prog, pc, reason)`, and one constraint reports every row. `first_refusal` is the least row by pass, PC and order, which is what a decoder reports; the C test vectors are generated from it. `admitted(prog)` holds for a program with no refusal.
10. **The rules follow the design table.** `prefix_without_instruction` joins `truncated_instruction`. `double_prefix` goes, and `undefined_opcode` loses its exception for the prefix byte after a prefix. `branch_between_prefix_and_instruction` goes, and `branch_target_not_start` loses its exception for the word after a prefix. `reserved_a_nonzero` and `reserved_b_nonzero` share the reason `unused_field_nonzero`. New: `empty_code` (no unit at PC 0), `slot_out_of_frame` (an operand's first slot plus its count of slots exceeds the program's slots).

### The run

11. **Only admitted programs run.** `run(prog, sched)` exists for admitted programs, and the initial state for each run. A refused case therefore has its refusals as its complete findings.
12. **A schedule is a sequence of quanta**, and the relations say quantum where they say grant. `whole` repeats a quantum of the fuel bound, so that a `YIELD` ends a call and not the run.
13. **Slots.** A program has the slots 0 to `slots` − 1, each zero at the start. `slot_index` over `narrow_slots` is deleted.
14. **Region state**, keyed by fuel spent like the slots: the depth and the ceiling of each open level, with the scratch size a fact of the program. Rules for `ENTER` (push, ceiling by minimum) and `LEAVE` (pop).
15. **The byte object**: facts giving, for a program, an owner word, its byte count and its bytes. Rule for `GET8` with the three tests.
16. **Faults.** A step that faults is charged and derives a fault row instead of a next state.
17. **`YIELD`** commits and ends the call: the next state is at the next quantum.
18. **`stop` carries the fuel needed**, which is the cost of the pending step.
19. **`result` is `one per` run**, with a closed domain of kinds: `:halted` with value and fuel; `:faulted` with fault, PC and fuel; `:unfinished` with PC and fuel, when the schedule has no further quantum or the next step would pass the fuel bound. `outcome` is replaced by it. A run with no result is a `Missing` finding, which is what the pairwise constraints could not see. Out of fuel and yielded are results of a call and appear as `stop` rows and as the change of quantum of rule 17.

### Constraints and broken variants

20. `partition_dependent_state`: two states of one program with the same fuel spent differ in PC, in a slot or in the region state. It replaces `partition_dependent_fuel`.
21. `partition_dependent_result`: two results of one program, neither `:unfinished`, differ.
22. `left_above_quantum`: a state has more fuel left than the size of its quantum. This is `left <= quantum`, and it is what forbids keeping fuel between calls.
23. Each constraint and each `one per` declaration fires on at least one broken variant, and each variant's test asserts its complete findings by equality:

| Variant (a patch of `isa.dl`) | Shows that this fires |
|---|---|
| Resume one unit too far after a stop (the existing test, which uses `assert_includes`) | `partition_dependent_state`, with the rest of its complete list |
| The fuel left at a stop is added to the next quantum | `left_above_quantum` |
| A fault is reported from a quantum that cannot pay for the step | `partition_dependent_result`, on a case that faults, under quanta of 1 |
| The `sem` row of `LEAVE` removed, on the table alone | `Missing` on `sem` |
| The third test of the `GET8` rule removed, on a case whose view is longer than its owner | `Missing` on `result` |

### Cases

Valid programs, each asserting its complete `result` rows, one per schedule. Each ends in a `HALT`, and each builds its operands with `LI`.

| Case | Shows |
|---|---|
| `enter_first` | `ENTER 64`, `LEAVE`, `HALT r0`. Under quanta of 1 it is `:unfinished` at PC 0 with nothing spent, and every stop needs 2. Under 2 to 16 and `whole` it halts with 0 after 5. |
| `regions` | Nested `ENTER 64`, `ENTER 16`, `ENTER 128` with a scratch size of 256: ceilings 64, 16, 16; `LEAVE` restores each. |
| `region_marks_full` | Seventeen `ENTER`s: `RegionLimit` at the seventeenth, after 34 fuel |
| `leave_unopened` | `LEAVE` first: `RegionLimit` at PC 0 after 2 fuel |
| `get8` | A view over a four-byte object: reads bytes 0 and 3; byte 4 is `Bounds`. Variants by edit: an offset of 4 bits, an owner that is no object, a view longer than its owner, three zero slots. Each is `Bounds`. |
| `yield` | `LI r0,7`, `YIELD`, `HALT r0`: under every schedule the result is halted with 7 after 3, and a call ends at the `YIELD` |
| `wide_frame` | 256 slots; `LI`, `MOV`, `ADD` and `JNZ` on slots 16, 200 and 255; `HALT r16` |

Refused programs, each one edit of a valid case:

| Base | Edit | Findings |
|---|---|---|
| A program row with no units, role `:app` | none | `empty_code` |
| `jump_forward_after_jmp` cut to its first `JMP` | none | `branch_target_not_start` for target 2 |
| The same | a unit at PC −1 | `Misfit` on the PC |
| `wide_frame` cut to `HALT r16` | `slots: 16` | `slot_out_of_frame` |
| `get8` | B moved so that B + 2 is the first slot outside the frame | `slot_out_of_frame` |
| `golden` | `slots: 2` | `slot_out_of_frame` at PC 4 and at PC 7, the two instructions that name slot 2; `first_refusal` is the one at PC 4 |
| `golden` | `slots: 257` | `slot_count_out_of_range` |
| `jump_forward_after_jmp`, which names no slot | `slots: 0` | `slot_count_out_of_range` |
| `golden` | cut after unit 8 | `truncated_instruction` and `runs_off_end`, both at PC 8; `first_refusal` is the first |

The existing negative tests keep their edits and assert the reason in the refusal row. Those whose rule is merged or renamed assert the rule it became.

### The README

The relation table and the case table follow the changes. Open findings 2 (no semantics for four instructions), 3 (redundant prefix), 4 (wide operands in the model) and 6 (uninitialized slots) move to a list of findings closed by this gate, each with the design sentence that closes it. Finding 8 closes in part: design section 11 states that `POLL` is at least `MAXSTEP`. Findings 5 and 7 are closed already and leave the open list (tracker item `spec_readmes_keep_closed_questions`). Finding 1 stays open: the slice still has no collection point and no resumable instruction. The row for `spec/isa` in the table of design section 18 is rewritten in the same commit.

## Tests M1 derives

Each test has a passing case and a seeded failure that shows the check ran. A seed is an edited input, or a deliberately wrong adapter that the test puts around `interpret`, so that the check is run against something that breaks the contract. None needs an option in the runtime's sources.

### Admission, assembler and disassembler (M1.1, M1.3, M1.5)

| Test | Passes when | Seeded failure |
|---|---|---|
| Valid cases | Every valid case of `spec/isa` is admitted, and its instruction starts are the specification's `start` rows | `golden` with the `JNZ` delta −5: refused |
| One rule, one sample | For each of the eleven rules, a valid case with one edit is refused with exactly that rule at that PC. The vectors are generated from the `first_refusal` rows of the `spec/isa` cases. | The base case itself is admitted, so the edit is what is refused |
| First refusal | An input that breaks two rules reports the earlier one: `golden` cut after unit 8 reports `truncated_instruction`, not `runs_off_end` | `golden` cut after unit 9, which breaks only the later rule, reports `runs_off_end` |
| One encoding | For every admitted unit sequence, disassembling and assembling returns the same units; for every normal form, assembling and decoding returns it. Operands 0, 15, 16 and 255 in every form. | `FF00 0310` is refused, where `0310` is admitted |
| Every first unit | All 65,536 values as the first unit, alone and after `FF11`, against the outcome that the generator computes from the table rows, independently of the C decoder | An expected table with one opcode's form changed disagrees |
| Three review inputs | The first and third inputs of R3 section 6.2, and the two units that remain of the second, give the outcomes in the table at the top of this note | `FF10 0700` with 17 slots is admitted and halts with 0 |
| Scratch too small | Admission with one byte less scratch than the instruction-start map needs returns the error, and no verdict | With exactly enough scratch the same code is admitted |
| Unchecked code does not compile | A call of the interpreter on an array of code units fails to compile with the expected diagnostic ([negative compile test](../style.md#negative-compile-tests)) | The same call on admitted code compiles |
| Fuzz | Arbitrary bytes, slot counts and roles: no crash, no read outside the input under ASan and UBSan. Whatever is admitted then runs under a random schedule with no sanitizer report. | A corpus entry for each rule is refused with it |

### Interpreter (M1.2, M1.4)

| Test | Passes when | Seeded failure |
|---|---|---|
| Golden trace | The trace equals the specification's, the bytes are little-endian, and for every quantum from 1 to 16 the result is halted with 6 after 13 fuel; with quanta 4, 4, 4, 1 the stops are at PC 7, 8 and 10, each needing 1 | `LI r2,1` changed to `LI r2,3`: halted with 3 after 7 |
| Specification traces | For every valid `spec/isa` case, states by fuel spent and results equal the specification's rows | The `regions` case with one `ENTER` constant changed |
| Nothing happens without fuel | `enter_first` with quanta of 0 and of 1, sixty-four times each: every call is out of fuel with 2 needed, `left` equals the quantum, and the saved state is byte-identical to the initial one | An adapter that adds the fuel left by one call to the next quantum: `ENTER` commits on the second call |
| Equal prefixes | Random straight-line and loop programs over all sixteen instructions, random quanta from 0 to 40, a bounded total of fuel. After every call the state equals the reference state at the same fuel spent, and the count of committed steps equals the reference count. The reference is the single-step run. No test waits for a program to end. | An adapter that reports one more fuel left than the call returned: the state no longer matches the reference at the fuel it claims |
| Single step | Giving each call exactly the fuel needed runs exactly one step per call and visits every state of the reference. A call with a quantum of at least the fuel needed runs at least one step. | Quanta of the fuel needed minus one: no step, ever |
| Conservation | For every call, `quantum − left` is the sum of the table costs of the steps it ran. This is the counting test for the fuel column of the instruction table. | A harness cost table with `ENTER` at 1 |
| `YIELD` | The `yield` case with a quantum of 16: yielded with 14 left and the PC at 3; the next call halts. With a quantum of 0 at the `YIELD`: out of fuel with 1 needed, not yielded. | `YIELD` replaced by `NOP`: the first call halts |
| Faults | `GET8` past the view, the seventeenth `ENTER`, `LEAVE` with nothing open: faulted with the named fault, PC at the instruction, the cost spent, slots and marks as before. With a quantum below the cost the same step is out of fuel. | `GET8` with k one lower; sixteen `ENTER`s: no fault |
| Hostile owner | Arbitrary words in the three view slots, built with `LI` and `ADD`, then `GET8`: `Bounds`, and no read outside the test object under ASan | The listed owner with an in-range view reads its byte |
| After the end | A halted or faulted process returns the same result, with `left` equal to the quantum, for any further calls | The same calls on the `yield` case after its `YIELD`: the process is ready, and the next call spends fuel |
| Frame | 256 slots: slot 255 is written and read; unwritten slots read zero | `HALT r16` with 16 slots is refused |

Every interpreter suite runs under the single-step schedule as well as under its own quanta. The suites run under ASan and UBSan, as M1.4 says.

**Costs.** A step costs one dispatch, one comparison of its cost with the fuel left and one subtraction. Nothing is decoded twice and nothing is checked at run time that admission established. A call loads and stores the PC and the fuel once. Nothing is allocated or copied. Admission reads each unit a bounded number of times in two passes and keeps one bit for each. The conservation test counts the fuel; the equal-prefix test counts the steps.

## What other gates own

| Subject | Minimum fixed here | Owner of the rest |
|---|---|---|
| The engine loop | It reads the interpreter's result; `run_turn` returns at `YIELD` and at the end of the process | G2 |
| A grant too small for a step | The interpreter reports the exact need | G2: what the engine returns to the host, and when |
| Observation points, stop polls, service work | Nothing. The interpreter has no input but the quantum. | G2 |
| Pausing at every step in the debug profile of an engine | The interpreter has no mode; its caller chooses the quanta | G2: how the engine loop chooses them in that profile |
| The frame record, callers' frames, frames made by `CALL`, stack capacity | One frame, zero outside its arguments | G3 |
| Function ranges in the code section | One function whose code is the whole code | G3, and the loader of M2.4 |
| Region depth across calls | The function's own regions | G3 |
| Arguments of a process's entry function | They occupy the frame from slot 0; M1 has none | G3 for the layout, G6 for spawn |
| Byte objects, references, the owner function for real objects | The interface: bytes and a count, or nothing | G4 |
| Alignment of a view as a static property | `Bounds` at run time | G9 |
| What the engine does with a fault | The result carries the fault, and the process holds the PC | Design section 12; G8b for the classes of engine fault |

## Questions for the owner

None. No decision here changes the language, the scope of 0.1, a compatibility promise or a security commitment.

Two decisions touch working rules, and are listed so that the owner sees them. Both are argued under [Decisions and reasons](#decisions-and-reasons).

1. An instruction's row enters the opcode table in the change that implements its step (design section 9, "A slot machine"). A family is specified and reviewed before it is built, as plan principle 3 requires; between its gate and its implementation its rows are in a case file, not in the table that the generators read.
2. Pausing at every step is a sequence of quanta that every interpreter suite runs, not a build option. Plan principle 8 and item M1.2 say "build option"; [Plan wording](#plan-wording) lists the edit.

## Tracker items

Found while writing this note and not settled by it. None is filed.

1. **`spec/isa` lags this note.** The alignment item of [Changes to spec/isa](#changes-to-specisa). Area `spec`, high: the M1 tests are derived from it. It closes the three refactoring leftovers named in `g1_execution_contract`.
2. **A frame created by `CALL`: what its slots hold outside the arguments.** Zero-filling up to 256 slots does not fit in a call step of at most `MAXSTEP` fuel, and the cost profile charges a call 3 plus the words copied. Options for G3: fill in charged chunks; leave the slots as the frame stack holds them, which keeps statement 3 if the stack is zero when the process starts, since the stack is private and its contents are then a function of the fuel spent; or have the verifier prove that a slot is written before it is read. The same question applies to the charge for the entry frame at start and spawn. Add to `g3_memory_abi_calls`.
3. **Function ranges.** The function table gives an entry offset and no end. The verifier needs each function's range to check slots against the right frame and to keep branches inside a function. It is needed by the first image with two functions; the one-function images of M2.4 use the whole code section. Add to `g3_memory_abi_calls`, medium.
4. **`spec/sched` has no turn that ends at `YIELD`.** A turn can end with `MAXSTEP` or more of credit left while its process stays ready. The G2 model and `spec/sched` need the case, and G2 says how the engine loop chooses quanta when the debug profile pauses at every step. Add to `g2_engine_ports_scheduling`.
5. **Where a test image says that it is one.** `smlm_verify` takes no role, so nothing at image level can admit `HALT`. M1 passes the role to admission directly. M2.4's test descriptor, or G8a, decides. Low.
6. **The test byte object behind `GET8` is a stopgap.** Replace it with real byte objects when G4 and M5 define them. Area `runtime`, low, status stopgap.
7. **Idea: a static region depth in the verifier.** Claim: computing the region depth at every instruction start and refusing a mismatch removes the run-time test in `LEAVE` and makes the greatest depth of a function a static fact. Settled by writing the rule in `spec/isa` with the frame states of G3 and counting what it adds to the verifier. Verdict untested. Tag `simplify`. Until then the `RegionLimit` row of design section 4 does not mention a `LEAVE` with no region open, which no program in the language can execute.
8. **Idea: a function table that cannot state a bad slot count.** Claim: storing the slot count minus one in one byte makes a count outside 1 to 256 impossible to write and removes `slot_count_out_of_range`. Settled when the layout of the function table is written (M2.4, G3). Verdict untested. Tag `simplify`.
9. **`GET8` on a view whose offset is not a multiple of eight faults with `Bounds`.** If G9 or the binary family makes byte alignment a property the verifier can check, the run-time test goes. Add to `g9_binary_data_writers`, low.

## Plan wording

Edits to the implementation plan that follow from this note. The plan is not changed here.

- **Principle 8 and M1.2.** "Pause-at-every-step build option" becomes the single-step schedule that every interpreter suite runs. M1.2 has nothing to build for it.
- **M1.2 is size L** and is split before work starts. The split cannot be by subsets of the sixteen instructions, because the interpreter has a step for every row of the table.
- **M1.2**, "`GET8` on a test view": on the one test byte object.
- **M1.1** returns admitted code or one refusal, a rule and a PC, and takes the slot count and the role.
- **M0.5.** The generators also emit the refusal reasons, the fault names, the slots each operand names and whether an instruction falls through.
- **G1.** The alignment of `spec/isa` is an item of its own between this note and M1.
