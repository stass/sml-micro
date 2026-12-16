# G1 · Execution contract of the interpreter slice

This note settles gate G1 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M1. It gives every program of the bring-up instruction slice exactly one outcome under every way of handing it fuel, so that M1 can be built and tested from [design](../design.md) sections 9 to 11, `spec/isa` and this note. The rules are stated in the design. This note gives the reasons and the alternatives that were rejected, and lists what `spec/isa` and the M1 tests take from them.

M1 is the interpreter only: admission, the interpreter, the start of a process, an assembler and a disassembler, and their tests. Nothing in this note needs the engine, the scheduler or an image container.

Two other gates meet this one, and the note names them wherever a rule is theirs. [G2](g2-engine-ports-scheduling.md) owns the engine loop that hands the interpreter its quanta and reads its results (design section 11). [G3](g3-memory-abi-calls.md) owns the function table, the frame stack and the call family, and it changes what admission takes and which rules it has. This note states the interpreter's side of the first and builds on the second.

## Questions and evidence

Design section 20 and the tracker item `g1_execution_contract` list the questions. The findings behind them are cited by path and commit in the records repository: R2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, R3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`, G1R is the external review of this note, `records:reviews/2026-12-15-gpt-6.3-astra-g1.md@e8da783`, and FS is the study of fuel accounting in other runtimes, `records:studies/2026-12-16-fuel-accounting.md@e6a4038`.

| Question | Source | Answered in |
|---|---|---|
| Host grants and resumed turns in exact terms | R2 section 4.1, row X06 | [Fuel: grant, credit, quantum](#fuel-grant-credit-quantum) |
| What the engine does with each result of a call | G1R findings H1 and H2 | G2, in design section 11; this note gives what the interpreter returns |
| `YIELD` | Design section 20, row G1 | [YIELD](#yield) |
| The complete prefix decoder | R2 findings F01 and T02 | [The prefix](#the-prefix) |
| An outcome for every program and schedule: halt, yield, fault, quantum too small, unsupported | R3 section 0 (verdict), section 3.1 (row G1), finding P1 and section 8 (change 1) | [Results](#results) |
| A run under a finite sequence of quanta | G1R finding M1 | [A finite run](#a-finite-run) |
| What admitted code is valid for, and for how long | G1R finding H3 | [Code, storage and frames](#code-storage-and-frames) |
| Frame extent and initial slot values | R2 finding F01, "Other gaps"; R3 section 0 | [Frames and slots](#frames-and-slots), with G3 |
| Empty functions, unit numbering and operand spans | R3 section 6.2 | [Frames and slots](#frames-and-slots), with G3 |
| One refusal for an input that breaks several rules | G1R finding M4 | [Refusals that overlap](#refusals-that-overlap) |
| Execution rules for `YIELD`, `ENTER`, `LEAVE` and `GET8` | R2 finding F01, "Other gaps"; the tracker item | [The four instructions](#the-four-instructions) |
| What the owner lookup of `GET8` lets a process read | G1R finding M5 | [GET8](#get8) |
| Refusals that a test and a generator can read from the specification | G1R finding H4 | [Changes to spec/isa](#changes-to-specisa) |

R3 section 6.2 gives three inputs that `spec/isa` accepts and should not, or decodes and cannot run. Each has an outcome below and becomes a case.

| Input | What `spec/isa` derives | Outcome under this note |
|---|---|---|
| An app with no code units | No finding, and an instruction start at PC 0 | With no function it is an image with nothing to run: it is admitted, and no process can be made from it. With a function it is refused as `functions_do_not_tile`, because every function has a code unit (G3). |
| A unit at PC −1, then `JMP +0` in units 0 and 1 | No finding, and a start at PC 2, where there is no unit | A position before zero cannot be stated: in C the code is an array, and in the specification a position is typed from zero. The two units that remain are refused: `branch_target_not_start` at PC 0. |
| `FF10 0700`, which is `HALT r16`, in a test program | Decodes; no result on any schedule | With a last slot of 15 or less, refused: `slot_out_of_frame` at PC 0. With 16 or more, halts with 0 after 1 fuel. |

## What exists

No interpreter, decoder or engine exists. The design names the sixteen instructions with their costs (section 9), the engine loop that hands a process its quanta (section 11), and the fuel needed that `smlm_run` reports when a grant was too small (section 14).

`spec/isa` holds the opcode table, a decoder and an executable model, and it is the only executable statement of the slice. The model runs twelve of the sixteen instructions, in a frame of sixteen slots, on a program that is one run of units with no function table. Its only result is the value and fuel of a `HALT`. A run that stops for any other reason derives nothing. It reports each broken admission rule as a finding, so a refused program has no model that a test or a generator could read. [Changes to spec/isa](#changes-to-specisa) lists what the specification takes from this note and from G3.

## The construction

Three statements carry the contract. Every answer below follows from them.

1. **Admission is the only way to runnable code, and runnable code is one value.** Admission turns a role, a function table and a code section either into admitted code or into one refusal, which names a rule and a PC. Admitted code holds the three together and borrows their storage, which does not change while it is used. The interpreter accepts admitted code and nothing else, and in C that is a matter of types: a call on unchecked code units does not compile. Everything a step relies on that does not depend on data is established there, once.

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

The third statement is a consequence of the first two. The code and the bytes a process can read do not change while it runs. A step runs only when its whole cost fits, every cost is fixed by the opcode table and is at least one, and nothing is carried from one call to the next except the saved state.

What disappears under this construction:

- "Quantum too small" as a case of its own. It is the out-of-fuel result of a call that spent nothing.
- "Unsupported" as a result. An opcode outside the table is refused at admission, and the interpreter has a step for every opcode inside it.
- "Unfinished" as an outcome. A run under a finite sequence of quanta is the results of its calls and the saved state after the last.
- A resume operation, and any record in the process of a turn, a grant or a quantum. Resuming is calling again.
- An interpreter mode that pauses at every step. It is the sequence of quanta in which each call gets exactly the fuel that the previous call reported as needed.
- Run-time checks of instruction boundaries, operand ranges and the end of the code. Admission did them.
- A frame size, a code length or a role as an argument of anything but admission. Whatever needs one reads it from the admitted code.
- A rule for a call made after the end. The end is part of the saved state, and the function returns it.
- Three rules about prefixes. A prefix after a prefix, a prefix at the end of the code and a branch to the word after a prefix are cases of rules that exist without prefixes.
- Two rules about a function as a whole. A function's word cannot state a frame that no function may have, and the functions tile the code, so none is empty (G3).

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

In every row `quantum − left` is the sum of the costs of the steps that the state has advanced by, the faulting step included. The fuel a process has spent is the sum over its calls and nothing else.

A call returns three things: the result, the fuel needed when the result is out of fuel, and `left`. None can be derived from the others, and the caller reads all three. The call family adds a fifth result, *returned* (G3), and the messaging gate adds a process that waits. Each keeps the rule of the listing: there is one pending step, and it runs only when its whole cost has been paid.

### A finite run

A schedule, for the interpreter, is a finite sequence of quanta q₁ … qₙ, and n may be zero. A run of a program under it is n calls on one process, in order. Its outcome is the result of each call, with the fuel each left, and the saved state after the last call. Nothing else is observable, and no run has an outcome of another kind.

| Statement | Holds for |
|---|---|
| The saved state after call i is the state of the uninterrupted run after the same fuel, which is the sum of qⱼ − leftⱼ over the calls so far | Every admitted program, every schedule and every i |
| A call whose quantum is below the cost of the pending step returns out of fuel with that cost, spends nothing and changes nothing | The same |
| A call whose quantum is at least the fuel needed runs at least one step | The same. Quanta of `MAXSTEP` or more always make progress, and in the slice a quantum of 2 does. |
| If the uninterrupted run ends, at a `HALT` with value v or at a fault f at PC p, after F fuel, and the schedule offers each pending step its cost in some later call, then some call returns that end, and the total spent is F | The value, the fault, the PC and F are the same for every such schedule |
| Once a call has returned an end, every later call returns the same result and spends nothing | Every schedule |
| If the quanta run out before the process ends, the process is ready after the last call, and the last result is out of fuel or yielded | Every schedule, the empty one included: its outcome is no call and the initial state |

Four small programs show the rows. Units are in hex. Each row was produced by the model of [Changes to spec/isa](#changes-to-specisa).

| Program | Quanta | Calls, and the process after the last |
|---|---|---|
| Golden program of design section 9 | 4, 4, 4, 1 | Out of fuel (1 needed) at PC 7, at PC 8 and at PC 10; then halted with 6. Spent 13. |
| `0900 0040 0A00 0700`: `ENTER 64`, `LEAVE`, `HALT r0`, last slot 0 | 1, 1, 1, … | Every call: out of fuel, 2 needed, 1 left. Ready at PC 0, nothing spent. |
| The same | 2, 2, 2 | `ENTER`, then out of fuel (2 needed); `LEAVE`, then out of fuel (1 needed); halted with 0, 1 left. Spent 5. |
| The same | 0, 2, 2, 1 | Out of fuel (2 needed), nothing spent; then one step per call; halted with 0, nothing left |
| `0100 0007 0800 0700`: `LI r0,7`, `YIELD`, `HALT r0`, last slot 0 | none | No call. Ready at PC 0, nothing spent. |
| The same | 0 | Out of fuel (1 needed). Ready at PC 0. |
| The same | 1 | `LI`, then out of fuel (1 needed). Ready at PC 2, 1 spent. |
| The same | 16 | Yielded with 14 left. Ready at PC 3, 2 spent. |
| The same | 16, 0 | Yielded with 14 left; then out of fuel (1 needed). Ready at PC 3, 2 spent. |
| The same | 16, 16 | Yielded with 14 left; halted with 7, 15 left. Spent 3. |
| `0B01 0000 0700`: `GET8 r0,r1,0`, `HALT r0`, last slot 3 | 1, 2 | Out of fuel (2 needed); then faulted `Bounds` at PC 0, nothing left. Spent 2. |

### Decisions and reasons

**Out of fuel always reports the fuel needed, and it is exact.** The cost of the pending step is a fact of the opcode table and is known before the step runs. Three consumers need it: `smlm_run` reports a fuel needed to the host (design section 14), the engine tells a turn that has run out of credit from one that is only cut off (design section 11), and a harness steps a process one instruction at a time without a mode in the interpreter. *Rejected:* reporting `MAXSTEP` whenever a quantum is too small. It is correct as a bound and tells a caller with 2 fuel nothing about a step that costs 2. *Rejected:* a separate "quantum too small" result. The caller would have two results to handle for one rule, and the only difference between them is whether `left` equals the quantum, which the caller already has.

**A quantum of zero is allowed.** It returns the fuel needed and changes nothing. Forbidding it would add a precondition to check and remove the simplest way to ask what the next step costs.

**No fuel is kept between calls.** Unspent fuel goes back to the caller. *Rejected:* letting the process bank it, so that two quanta of one would run `ENTER`. The process would then hold a balance from call to call, a second fuel account beside its caller's, and `left ≤ quantum` would not hold. Design section 11 says that budgets cannot wrap into credit. This is finding P1 of R3: a uniform quantum of one never runs `ENTER 64`, and that is the specified outcome, not a defect.

**A fault is paid for.** The cost is taken before the step can fault (design section 11: the complete charge is taken before any observable effect). A fault is therefore never reported from a quantum that could not have run the step, and it falls at the same fuel count on every schedule. *Rejected:* a free fault. A quantum of 1 at a `GET8` would then report `Bounds` or "2 needed" depending on the data, and the fuel spent at the fault would not be a sum of step costs.

**An instruction that ends the process leaves the PC at itself.** That holds for a fault and for `HALT`. A report points at the instruction, a `HALT` at the end of the code has no next position, and no slot or region mark is written by a faulting step. An ended process is not at a step boundary: it has no next instruction. The stop invariant of design section 9, that the PC names the next instruction that has not committed, describes a ready process.

**The end is part of the state.** A process that halted or faulted returns that result to every later call. *Rejected:* making a call on an ended process a precondition violation. Every caller would then have to keep the calls in order, and a test that runs random schedules past the end would be undefined behavior in C.

**A run that is cut short has no result of its own.** When the quanta run out, the process is ready and the last call says why it stopped. *Rejected:* a result "unfinished". It would be a statement about the caller's schedule, and the interpreter does not know that a call is the last.

**"Unsupported" is a refusal, not a fifth result.** An opcode outside the table is refused at admission. An opcode inside the table that the interpreter cannot run does not exist: the interpreter gives every member of the generated enumeration a step. The build's `-Wswitch-enum` ([C style](../c-style.md), "Compiler warnings") makes a missing member an error whether or not a switch has a `default`, and the label table of a computed-goto dispatch is generated with one entry for each row. The interpreter has no default case because it would have nothing to do: admission lets no other opcode through. The verifier's decoder, the assembler and the disassembler are driven by the generated table, so a row reaches them without a step of their own; a check that belongs to one instruction, as the limit on the `SHR` amount does, is a rule of the specification with its forbidden sample. *Rejected:* a fifth result for a table that is ahead of the interpreter. The engine would have to handle a result that no release can produce, and the path would lose its only test when the interpreter caught up. The consequence is a rule about landing: a row and its step land in one change. A family is specified and reviewed first, at its gate, and its facts enter `spec/isa` in the change that implements it. The same rule applies inside M1: the first interpreter commit has all sixteen steps.

**Pausing at every step is a schedule.** The stress mode that the plan and design section 17 ask for is the sequence of quanta in which each call gets exactly the fuel needed. A call with a quantum of zero asks for the need at the start and after a `YIELD`, the two places where the previous call reported none. The schedule exists in every build, the release build included, and every interpreter suite runs under it. *Rejected:* a build option that makes the interpreter return after each step. It would return with fuel left that the pending step fits in, which is none of the four results, so the option would add a fifth result or break `needed > left`, and the build under test would not be the build that ships.

## Fuel: grant, credit, quantum

X06 asked for exact behavior at entry, for a residual host grant and for a resumed turn. The interpreter has one input of fuel, and the other two amounts belong to its callers.

| Amount | Who gives it | To what |
|---|---|---|
| Grant | The host | `smlm_run` |
| Credit | The scheduler | A turn |
| Quantum | The engine loop | One call of `interpret` |

The exact contract, for every call:

1. **Entry.** Any process, ready or ended, and any quantum from 0 to 2³² − 1.
2. **Charge.** A step runs only if its cost is at most the fuel left in this call. The cost is subtracted before the step has any effect.
3. **Return.** One of the four results, with `0 ≤ left ≤ quantum`. If the result is out of fuel, `needed > left`.
4. **A residual grant.** A quantum smaller than the pending step returns at once with nothing spent and the state unchanged. The caller decides what to do with the fuel needed.
5. **A resumed turn.** The next call on the same process, with whatever quantum the caller has. The process cannot tell a resumed turn from a new one, or a call after a host cutoff from a call after a stop poll.

**What the engine does with a result is G2's**, and design section 11 states it: the loop, the poll before every hand-out of fuel, and the table of which results end a turn and which suspend it. This note states no property of that loop. The interpreter's side is what each result guarantees to whoever reads it.

| Result of `interpret` | A worker's answer in section 11 | What the caller can rely on |
|---|---|---|
| Out of fuel, needing n | Out of fuel | n is the cost of the pending step, exactly. The process is ready, and `quantum − left` was spent. Whether the turn ends, is suspended or goes on follows from n, the credit and what the run has left, by the table of section 11. |
| Yielded | Yielded | The `YIELD` committed and was charged, and the PC is past it |
| Halted, faulted, and from M4.2 returned | Ended | The process never runs again. Every later call returns the same result and spends nothing. |

The two programs of G1R finding H1 and the yield loop of H2 are worked in the G2 note, under "One run" and "Polls". M1 tests drive `interpret` directly and need none of it.

## YIELD

`YIELD` costs 1. It is charged like any step, the PC advances past it, and the call returns yielded with the fuel that is left. The process stays ready, and the next call continues at the next instruction.

- A `YIELD` whose cost does not fit has not happened: the call returns out of fuel with 1 needed, and the `YIELD` is still pending.
- `YIELD` always ends the call in which it commits, whatever fuel is left. The engine ends the turn there and returns the unspent credit to the app, as the instruction table says.
- A loop of `YIELD` and `JMP` is legal and makes progress: each call that can pay for a step runs one.
- Statement 3 holds with yields. Where the calls end depends on the program as well as on the quanta, and the state after f fuel does not.

*Rejected:* a `YIELD` that ends the call before it is charged or before the PC advances. The process would return to the same `YIELD` forever.

What a turn that ends early means for the round, the deficit and the rotation is G2's.

## Code, storage and frames

### What admitted code is

Admitted code is one value with three parts: the role it was admitted in, the function table with its count of words, and the code section with its count of units. Only admission makes one. Whatever depends on the code reads it from this value, so the checks of admission and the things they were made for cannot be separated.

| Part | Its reader | The failure that keeping it in the value prevents |
|---|---|---|
| The code units and their count | The interpreter | A step that trusts a length other than the one admission checked |
| The function words and their count | The start of a process, for the frame size; `CALL`, from M4.2 | A frame that is smaller than the one the operands were checked against |
| The role | The loader, when it installs code as an app (M2.4) | Code admitted for a test, with `HALT` in it, installed as an app |

**The role is the caller's.** It says how the code will be used, and it is an argument of admission. Nothing in the code or in an image states it, so an image cannot admit its own test-only instructions. In M1 the test gives it. Where host policy states it for a whole image is not settled here; see [Tracker items](#tracker-items).

### Storage

Admission and the interpreter allocate nothing and copy nothing. They work on storage that the caller lends, and the contract of each loan is part of the interface.

| Storage | Lent for | Contract |
|---|---|---|
| The function words and the code units | From the call of admission until the last use of the admitted code and of every process made from it | Not written by anyone in that time. Admission and the interpreter only read it, through pointers to `const`. |
| The scratch memory of admission | One call of admission | Admission's alone during the call. It holds the instruction-start map, one bit for each code unit, and nothing of it is needed afterwards. |
| The storage of a process | From the start of the process until it is discarded | Written by the interpreter on behalf of that process, and by nothing else while a call runs |
| The bytes that a view of the process can reach | The life of the process | Not written by anyone in that time ([GET8](#get8)) |

The code, the scratch memory and the storage of each process are disjoint.

**Who can break a loan.** Only the caller: the test in M1, the host on a device. No admitted program can. A step writes slots of its own frame and the region state of its own process, both inside the storage of that process, which is disjoint from the code. The loans are therefore obligations of trusted code, like the arenas a host supplies (design section 14), and the trust model of design section 3 places the host inside the boundary. On a device the loader accepts execute-in-place storage only with integrity guarantees (design section 10). Which engine rule keeps an arena from overlapping an image, and an image from being replaced while a process of it exists, is G2's and G8a's.

*Rejected:* copying the code at admission. It would double the RAM of every image and give up execution in place, to defend against the one party that is trusted. *Rejected:* a test in admission that the scratch memory does not overlap the code. It catches one way of breaking one loan, at one moment, and says nothing about a write a moment later; comparing addresses of unrelated objects is also outside what C defines. *Rejected:* a second representation of code that the interpreter would run, built by admission in its own storage. It is the copy again, with a format to specify.

### Frames and slots

**Frame extent.** A function declares the number of its last slot, 0 to 255, in its word of the function table. Its frame is exactly those slots, numbered from zero, so a frame has 1 to 256 slots and no word can state another count (G3). Narrow forms reach slots 0 to 15 and `WIDE` reaches all 256. The interpreter never checks a slot index: admission refuses an operand outside the frame.

**Initial values.** The frame stack of a process is all zero when the process starts, outside its argument words (G3). The frame of the entry function therefore holds its arguments from slot 0 upward and zero in every other slot. A slot is a 32-bit word, and every instruction of the slice has an outcome for every value of the slots it reads, so zero needs no meaning beyond being a word. M1 starts a process with no arguments, and every slot is zero.

*Rejected:* leaving the slots as the memory held them. The outcome of a program that reads before it writes would depend on what the memory held before, which breaks statement 3 and can show one process the remains of another. *Rejected:* having the verifier prove that every slot is written before it is read. That is the dataflow analysis of the typed verifier (design section 18, later work), and hand-assembled tests would still need defined values.

**Unit numbering.** Code units are numbered consecutively from zero from the start of the code section. A PC is a count of code units and is never negative. In C the code is an array and a count, so a gap or a negative position cannot be written.

**Functions.** The functions tile the code section: each has at least one unit, and its code runs to the entry of the next (G3). Admission is applied to each function with its own code and its own frame, so "the code" in the rules below is the code of one function. M1's programs are one function at entry 0, whose code is the whole code section.

**Operand spans.** An operand names the first slot of its value. A u32 operand spans one slot. The view operand of `GET8` spans three: owner, bit offset and bit length. Admission refuses an operand any of whose slots is outside the frame, as `slot_out_of_frame`. The number of slots each operand names is a fact of the opcode table. With 256 slots, the greatest base of a view is 253.

No rule forbids a destination inside a source's span. A destination is written only after all sources are read (design section 9), so `GET8 r1,r0,0` is well defined. No instruction of the slice moves a run of words; G3 defines such a move by its result.

### The start of a process in M1

G3 defines how a process starts: from an admitted class, with the PC at the entry of the entry function, on a stack that is zero outside the argument words. A class is admitted only if its entry frame holds its arguments and fits its stack. M1 has no class table and no descriptor, so it applies the rule where the process is made.

The start takes admitted code, the number of the entry function, the storage of the process with the count *W* of its stack words, the scratch size as a number, and at most one test byte object ([GET8](#get8)). It gives a ready process or one refusal.

| Refused when | Rule | The failure it prevents |
|---|---|---|
| The entry function is not a function of the code | `function_id_out_of_range`, the name G3 gives this failure for the operand of a `CALL` | A read past the function table. Code with no function has no process. |
| The frame of the entry function has more slots than *W* | `entry_frame_exceeds_stack` (G3) | A slot outside the storage of the process |

A process that has started has no region open, a bump offset of zero, a ceiling equal to the scratch size, and every word of its stack zero. The start clears the stack itself, because M1 has no engine to do it; where the engine does it is G2's and G6's (G3, "The work before the first instruction"). M1 gives the scratch size as a number and needs no memory behind it. Storage that is too small for *W* words and the saved state is an error of the call and not a refusal, as it is for the scratch memory of admission.

The test descriptor of M2.4 takes the place of these arguments, and the wording of the first rule for a class is G8a's.

## Admission

Admission is a function from a role, a function table and a code section to admitted code or one refusal. The function table is an array of 32-bit words and the code section an array of 16-bit units, each with its count; their layout and the three rules on their form are G3's (design section 10). Admission's only working memory is the instruction-start map, in the scratch memory that the caller passes. It leaves nothing behind when it refuses.

For each function, in the order of the table, it makes two passes over that function's units. The first walks the units in order, ignoring control flow, and decodes one instruction after another; the positions it visits are the instruction starts. The second checks every branch, including those of code that cannot be reached, and the end of the code. This is the correction of F01.

Each instruction decodes to one normal form: opcode, A from 0 to 255, B from 0 to 255, an immediate, and a length in units.

### The prefix

`WIDE` is the only prefix. It is the unit `FF AB`. Two statements settle every use of it.

1. **A prefix and the instruction word after it are one instruction and one step.** The instruction starts at the prefix, its length counts the prefix, its cost is the instruction's, a branch to it targets the prefix, and its own branch delta is measured from its end.
2. **Every instruction has exactly one encoding.** It carries a prefix exactly when one of its operands is above 15.

With a prefix `FFab` before the word `opAB`, operand A is 16a + A and operand B is 16b + B, and a trailing unit follows the instruction word. A prefix with one nibble zero is not redundant when the other operand is above 15. A trailing unit may hold any value, `FFxx` included; the first pass never reads it as a prefix. The assembler has no syntax for the prefix: it emits one when an operand is above 15.

No rule is about a prefix alone. The word after a prefix is an instruction word, and the byte FF is not an opcode, so a prefix after a prefix is `undefined_opcode`. Code that ends after a prefix ends inside an instruction, which is `truncated_instruction`. A branch to the word after a prefix lands inside an instruction, which is `branch_target_not_start`. A prefix nibble for an operand that the instruction does not have is `unused_field_nonzero`. The one rule that names the prefix, `redundant_prefix`, is statement 2.

*Rejected:* admitting a redundant prefix. An instruction would have two encodings, the assembler and disassembler would not round-trip, and every tool that compares code would need to normalize first. *Rejected:* treating the prefix as an instruction of its own. There would be a step boundary between the prefix and its instruction, and the process would have to save the pending nibbles. *Rejected:* rules of their own for a prefix after a prefix, a prefix at the end of the code and a branch to the word after a prefix. Each is a case of a rule that is needed anyway, and to report it under another name the decoder would have to tell the word after a prefix from every other position that is not a start.

### The rules

An input is refused for the first rule that fails, in one order (G3): the three rules on the form of the code section and the function table; then the functions, in the order of the table; within a function the first pass before the second; within a pass the lowest PC; and at one PC the order of the table below. The PC reported is that of the instruction, which is its prefix when it has one, counted from the start of the code section. The order is the order in which a decoder learns things, and stating it makes the refusal of a given input the same in the C decoder, in the specification and in any later decoder. This order is the authority for every example in this note.

| When | Rule | Refused when | The failure it prevents |
|---|---|---|---|
| Pass 1 | `undefined_opcode` | The opcode of an instruction word is not in the table | The interpreter meets a unit it has no step for |
| Pass 1 | `truncated_instruction` | The code of the function ends inside an instruction: after its prefix, or before its trailing unit | A read past the end of the code, or into the next function |
| Pass 1 | `redundant_prefix` | Both nibbles of a prefix are zero | Two encodings of one instruction |
| Pass 1 | `unused_field_nonzero` | An operand field that the instruction does not use is not zero, the prefix nibble included | Two encodings of one instruction |
| Pass 1 | `slot_out_of_frame` | A slot of an operand is outside the frame | A read or write outside the frame |
| Pass 1 | `shift_amount_not_below_32` | `SHR` has a k of 32 or more | A shift by 32 or more, which C leaves undefined, or a test of k in every `SHR` step |
| Pass 1 | `test_only_in_app` | A test-only instruction, which in the slice is `HALT`, appears in code admitted for an app | An installed app that ends a process by a test instruction |
| Pass 2 | `branch_target_not_start` | A branch lands anywhere but on an instruction start of its function: inside an instruction, before the function's first unit, or at or past its end | Execution in the middle of an instruction, or outside the function |
| Pass 2 | `runs_off_end` | The last instruction of the function can fall through. In the slice only `JMP` and `HALT` cannot. | Execution past the last unit |

These nine are the rules of the slice. No rule concerns a function as a whole: G3's function word and its tiling leave nothing for a rule on the slot count or on empty code to refuse. The call family adds two rules, at M4.2: `word_count_out_of_range` before `slot_out_of_frame`, and `function_id_out_of_range` after `shift_amount_not_below_32`.

Bounds are checked by subtraction. A PC and a count of code units fit in 32 bits, and a branch target is computed in a wider signed type, so it cannot wrap.

What admitted code guarantees to the interpreter: the PC is always an instruction start; the instruction there is in the table; all its operand slots are in the frame; a `SHR` amount is below 32; after any instruction but `HALT` there is a next instruction of the same function.

**What M1 builds of G3's part.** Admission has G3's interface from the first commit: it takes the function table, checks the form of its input as far as two arrays can break it, and admits the functions in order. For arrays that is a count of units above 2²⁴ (`code_section_size`), a count of words above 65,536 (`function_table_size`), and entries that do not tile (`functions_do_not_tile`). A size in bytes that is not a whole number of units or words cannot be stated by an array, and comes with the container reader of M2.4. *Rejected:* an admission for M1 that takes one function's units and a slot count. Runnable code would have a second constructor to remove later, and a table of two words would need a refusal that exists only until M4.

### Refusals that overlap

An input can break several rules. The specification derives every rule broken at every instruction that can be decoded, and the decoder reports the first of them by the order above. Each row is one function, and was produced by the model of [Changes to spec/isa](#changes-to-specisa).

| Units | Last slot | Reported | Also broken |
|---|---|---|---|
| `0310 0700`: `ADD r1,r0`, `HALT r0` | 1 | Admitted | |
| `0310` | 1 | `runs_off_end` at PC 0 | |
| `FF00 0310 0700` | 1 | `redundant_prefix` at PC 0 | |
| `FF00 0310` | 1 | `redundant_prefix` at PC 0 | `runs_off_end` at PC 0, in the second pass |
| `FF00 FF12` | 1 | `undefined_opcode` at PC 0 | `redundant_prefix` |
| `FF00 0100` | 1 | `truncated_instruction` at PC 0 | `redundant_prefix`; `runs_off_end` |
| `FF12` | 0 | `truncated_instruction` at PC 0 | |
| `0600 0000`: `JMP +0` | 0 | `branch_target_not_start` at PC 0 | |
| `FF10 0700`: `HALT r16` | 15 | `slot_out_of_frame` at PC 0 | |
| The same | 16 | Admitted; halts with 0 after 1 fuel | |
| `FF0F 0B0D 0000 0700`: `GET8 r0,r253,0`, `HALT r0` | 255 | Admitted | |
| `FF0F 0B0E 0000 0700`: `GET8 r0,r254,0`, `HALT r0` | 255 | `slot_out_of_frame` at PC 0 | |
| `0B0F 0000 0700`: `GET8 r0,r15,0`, `HALT r0` | 17 | Admitted; the view is slots 15 to 17 | |
| The same | 16 | `slot_out_of_frame` at PC 0 | |
| Golden program, cut after unit 8 | 2 | `truncated_instruction` at PC 8 | `runs_off_end` at PC 8, in the second pass |
| Golden program, cut after unit 9 | 2 | `runs_off_end` at PC 8 | |
| Golden program | 1 | `slot_out_of_frame` at PC 4 | The same rule at PC 7 |

## The four instructions

### ENTER and LEAVE

The region state of a process is a bump offset, a ceiling and a stack of region marks. A process starts with no region open, a bump offset of zero and a ceiling equal to its scratch reservation. The number of marks is an engine configuration value, 16 in the RAM envelope of design section 16. The marks belong to the process and not to a frame (G3).

- `ENTER k` takes a mark, saves the bump offset and the ceiling in it, and sets the ceiling to the smaller of the old ceiling and the bump offset plus k. k is the trailing unit, a count of bytes from 0 to 65,535. If every mark is in use it faults with `RegionLimit`.
- `LEAVE` restores the bump offset and the ceiling from the innermost mark and frees the mark. It faults with `RegionLimit` if the innermost mark is not that of a region: the process has no mark, or a scoped call made the innermost one (G3). In the slice every mark is a region's, so the fault is that of a process with no mark.

The ceiling is never below the bump offset, so the new ceiling is the bump offset plus the smaller of k and the room that is left, and no sum can wrap. No instruction of the slice allocates, so the bump offset stays at zero and the ceiling is observable only in the saved state. The depth is observable through the two faults.

**`LEAVE` with no region open.** Compiled code never executes one, because `region` blocks nest. Hand-assembled code can, and the structural verifier does not track region depth. *Decision:* a fault, with the same name as the other end of the mark stack. *Rejected:* a fault name of its own. The language's fault table (design section 4) would gain a fault that no program in the language can raise. *Rejected:* a verifier rule that computes the region depth at every instruction start and refuses a mismatch. It removes the run-time test, which is one comparison, at the price of a dataflow pass over every edge and a depth for every instruction start in the verifier's scratch. No consumer in the slice needs the property, and the design places that kind of analysis in the typed verifier. It is the tracker idea `static_region_depth_in_verifier`.

### GET8

`GET8 A,B,k` reads slots B, B+1 and B+2 as a view: owner, bit offset, bit length (design section 6). The view has a byte k when all three hold:

1. the bit offset is a multiple of eight;
2. 8k + 8 is at most the bit length;
3. the owner holds a byte at index offset / 8 + k.

If so, slot A becomes that byte, zero-extended. If not, the step faults with `Bounds`. The order of the three tests cannot be observed, since each failure is the same fault. None of the sums can wrap in 32 bits: 8k + 8 is at most 524,288, and offset / 8 + k is below 2²⁹ + 2¹⁶.

The second and the third test are separate, and neither stands for the other. A view that declares 40 bits over an owner of four bytes reads bytes 0 and 3, and byte 4 faults on what the owner holds. A view of 24 bits over the same owner faults at byte 3 on its own length.

**What the lookup lets a process read.** The interpreter reaches the bytes of an owner only through one function. It takes the process and an owner word, and it gives the bytes that this process may read through that word, with their count, or nothing.

- It belongs to the process. An owner word has no meaning outside its process: the same word in two processes denotes two unrelated runs of bytes, or none. A lookup that only recognized a valid object anywhere in the engine would let one process read another's.
- What it gives is initialized, readable, and no more than the process was given. If a process is given part of a buffer, the lookup gives that part, and the third test is made against its count. A view cannot widen it by claiming a greater length.
- It gives nothing for null and for any other word that denotes no bytes of the process.
- The bytes do not change while the process can read them. Statement 3 rests on this.

The slice has no typed verifier, so a hand-assembled program can build any word in an owner slot: `LI` gives sixteen bits, `ADD` of a slot to itself shifts them left, and `OR` combines. Whatever the three slots hold, `GET8` reads a byte that the function returned or faults. The view of three zero slots has no byte, because its length is zero.

**What M1 builds behind that function.** There are no objects until G4 and M5. In M1 a test may give a process one byte object when it starts the process: a nonzero owner word of the test's choosing, its bytes and their count. The object is bound to that process for its whole life and its bytes are not written in that time. The function returns those bytes for that word in that process, and nothing for any other word or any other process. This is a stopgap behind an interface the design owns. It promises what the M1 tests check: the bytes of the listed owner, nothing for any other word, no read outside the listed bytes, and nothing from another process's object.

What the lookup must do for real objects, for a buffer on loan and for bytes that a driver fills is not decided by this fixture. The obligations above go to G4, G7b and G9 with it; see [What other gates own](#what-other-gates-own).

**An offset that is not a multiple of eight.** `GET8` reads a byte view, and the instruction still needs an outcome for every input. Returning the byte at offset / 8 rounded down would be a wrong value presented as right, and reading eight bits across two bytes would fix a bit order that belongs to G9. *Decision:* such a view has no byte k, so `Bounds`.

### YIELD and HALT

`YIELD` is described [above](#yield). `HALT A` is charged, ends the process with the PC at the `HALT`, and the result carries the value of slot A. It is refused in code admitted for an app.

## Concurrency and failure

The interpreter, admission and the start are single-threaded functions of their arguments. Nothing in an interrupt handler or on another core reads or writes a process, and the stop flag belongs to the engine, which looks at it between calls.

| Failure | Result | What is left behind |
|---|---|---|
| The input breaks a rule | A refusal: the rule and the PC | Nothing. No admitted code exists. |
| The scratch memory is smaller than the instruction-start map | An error that is not a verdict on the code | Nothing |
| The entry function is missing, or its frame does not fit the stack | A refusal of the start | Nothing. No process exists. |
| The storage of a process is smaller than its stack and saved state | An error that is not a refusal | Nothing |
| A step cannot commit | The faulted result | The process has ended at the instruction, with the step's cost charged and no other change |
| A call on a process that has ended | The result of the end | Nothing changes and nothing is spent |

There is no other failure. The interpreter allocates nothing, calls nothing outside the process, and cannot be handed code that was not admitted. A caller that breaks a loan of [Storage](#storage) is outside the contract, and nothing here detects it.

## Costs

The contract fixes fuel, and fuel is counted. What a step costs in machine instructions is measured, not stated here.

| Operation | Cost | Counted by |
|---|---|---|
| A step that runs | Its cost in the opcode table, in fuel, taken before any effect. It checks nothing that admission established. | Single step, in [Tests M1 derives](#tests-m1-derives): the need that each call reports equals the table cost of the instruction at the saved PC, and the call spends exactly that |
| A call that runs nothing, because its quantum is below the pending cost | No fuel and no write to the process. It reads the pending instruction far enough to know its cost. | Nothing happens without fuel: the saved state is byte-identical |
| Admission | One bit of scratch for each unit of the code | Scratch too small: one byte less than the map needs is the error, and exactly enough admits |

Neither the interpreter nor admission allocates or copies: the runtime is freestanding and has no allocator to call ([C style](../c-style.md)).

**The cost of a step is a constant of the generated step.** The generator emits each step with its table cost compiled in, so the fuel check is a subtraction and a branch to one shared path that returns out of fuel, and the interpreter looks nothing up (FS section 8; tracker item `fuel_check_fast_path_cost`, which measures it with `bench/fuel_overhead` and the disassembly of the dispatch loop). The contract does not change: "the cost of the instruction at the PC" in the listing is that constant, and the fuel needed that a call reports is the same value. An implementation that charges several steps at once is conformant exactly when every row of [One call](#one-call) holds, which the tests check through fuel and state. The number of dispatches a call makes is not observable and is not part of the contract.

## Changes to spec/isa

One item, `isa_spec_lags_g1`, aligns `spec/isa` with this note and with what G3 changes in it, in one pass, once both notes are accepted. It changes `isa.dl`, the cases, the test file and the README. Relation and constraint names are proposals. The facts, the findings and the rows that tests and generators read are the requirement.

### What was built and run

The proposal was written out as a complete rules file with thirteen programs and run with the Strata in `tools/strata`, on scratch copies outside the tree. It covers the table, admission function by function, all sixteen instructions and the schedules of [A finite run](#a-finite-run). Every vector of this note comes from it. One check of nine programs under twenty-seven schedules takes a few seconds.

**Refusals are data.** A broken admission rule derives a row of `refusal`, and no constraint reports it. A refused program is then a database with no finding, so `check!` returns its model (Strata R54), and a test or a generator reads `refusal`, `first_refusal` and `admitted` from it as it reads any row. A finding always means a defect of the specification or of a case, and never an admission decision.

End to end, on the golden program cut after unit 8:

| Step | Result |
|---|---|
| `check` of the case with units 9 and 10 removed | No finding |
| `check!` | Returns the model |
| `refusal` rows of the program | `truncated_instruction`, first pass, PC 8; `runs_off_end`, second pass, PC 8 |
| `first_refusal` | `truncated_instruction` at PC 8, function 0 |
| `admitted`, `run`, `call` | No row |
| The vector a generator writes from that row, the units and the function's entry and last slot, with C names of the prototype's choosing | `{ "golden_cut_8", SMLM_ROLE_TEST, { { 0, 2 } }, { 0x0100, 0x0003, 0x0110, 0x0000, 0x0120, 0x0001, 0x0310, 0x0402, 0x0500 }, SMLM_REFUSAL_TRUNCATED_INSTRUCTION, 8 },` |
| The seed: the program cut after unit 9 | One `refusal` row and the `first_refusal` `runs_off_end` at PC 8 |

*Rejected:* reporting each refusal through a constraint. `check!` raises `Rejected` for exactly the databases that the vectors come from (G1R finding H4). *Rejected:* keeping the constraint and reading `first_refusal` from the rows that its violation matched (Strata R48). The row would exist in two forms, a refused program whose first refusal failed to derive would report nothing, and every negative test would assert a finding where it means a decision.

**A malformed case reaches nothing.** A gap in the units is a finding, and a database with a finding has no model. No row of it, `admitted` included, can reach a test or a vector. That settles G1R finding M2 without a rule: the property that made refusals unreadable is the one that keeps malformed input out.

**A rule for an instruction outside the table does not build.** `opcode` is a closed domain, so a rule in `isa.dl` that names `CALL` is a `ProgramError` until a rules source states the row (Strata R62). The rules of a family therefore enter with its rows, which is why the call family is not part of this pass ([What waits for M4.2](#what-waits-for-m42)).

### The table

1. **`sem` covers all sixteen instructions and is `one per mnemonic`.** Rows for `YIELD` (a flow of its own, `:yield`, no write), `ENTER` and `LEAVE` (`:seq`, no write) and `GET8` (`:seq`, writes A). An opcode row without a `sem` row is then a `Missing` finding, which is the specification's form of the interpreter having a step for every row. Each of the six table cases adds a `sem` row for every opcode row it adds, two in `test_only_misplaced`, and keeps its complete findings; `opcode_wide` keeps both of its two.
2. **What a flow does is two columns of `flow`.** `falls_through` says that the next instruction in the code can follow, and it is 0 for `:jump` and `:halt`. `continues` says that the call goes on after the step, and it is 0 for `:halt` and `:yield`. The relation `terminator`, which names 0x06 and 0x07, is deleted. The generators read `falls_through`, so the README's sentence that `sem` is no generator input changes. The call family adds flows as rows.
3. **The slots an operand names are columns of `form`.** `uses_a` and `uses_b`, which are 0 or 1, become `slots_a` and `slots_b`: 0 for no operand, 1 for a word, 3 for a view. `GET8` takes a form of its own. `unused_field_nonzero` and `slot_out_of_frame` read the same two columns, and no relation lists exceptions.
4. **Constants in place of literals.** `ADD` and `SUB` use `u32_modulus`, `code_byte` uses `code_unit_bytes`, and the decoder uses `narrow_slots` and `wide_prefix`. The `SHR` check names its instruction by mnemonic and compares with `slot_bits` (32). `region_marks` is 16. No constant states the greatest frame: the last slot is typed 0 to 255.
5. **Three closed domains.** `fault` holds `:bounds` and `:region_limit`. `reason` holds the nine rules of [the table above](#the-rules), each with its pass and its place in the order. `kind` holds the four results, each with whether the process is ready afterwards. The generators emit them as C and OCaml enumerations, so each name is stated once.
6. **The instruction word as facts.** The positions and widths of the opcode byte and the two nibbles become facts that the decoder rules and the generators read (tracker item `isa_word_layout_not_facts`), in the same pass. This item and the six table cases were not part of the run described above.

### Programs and admission

7. **A program is its functions.** `function` gives each its number and its last slot, typed 0 to 255, and `code` gives each function its own units, numbered from zero. Entries, PCs and the range of each function are derived. A table that does not tile cannot be stated, a function with no unit is a `Missing` finding, and a position before zero is a `Misfit`. A gap in the units or in the function numbers is a constraint, as `unit_gap` is. The existing cases become one function each; `wide_ok` declares a last slot of 36, which its `ADD r19,r36` needs.
8. **The decoder works function by function and names an instruction by its start.** One relation gives the instruction word of the instruction that starts at a PC, with or without a prefix, and every later relation is keyed by that PC. The end of the code is the end of the function.
9. **Refusal is a relation.** `breach(prog, fn, pc, reason)` has one rule or two for each row of the rule table. `refusal` adds the pass and the place in the order from `reason`. `first_refusal` is `lone per prog` and takes the least refusal by four `min` folds in one rule: function, then pass, then PC, then place. `admitted(prog)` holds for a program with no refusal.
10. **The rules follow the design table.** `prefix_without_instruction` joins `truncated_instruction`. `double_prefix` goes, and `undefined_opcode` loses its exception for the prefix byte after a prefix. `branch_between_prefix_and_instruction` goes, and `branch_target_not_start` loses its exception for the word after a prefix. `reserved_a_nonzero` and `reserved_b_nonzero` share the reason `unused_field_nonzero`. `slot_out_of_frame` is added. There is no rule for a slot count or for empty code.

### The run

11. **Only an admitted program runs**, from function 0. A refused case has no `run` row.
12. **A schedule is a finite sequence of quanta whose sum is at most the fuel bound.** No run can then pass the bound, and the bound is not a reason for anything: a run stops because its quanta ran out, or its process ended. The schedules are the empty one, the stated ones of [A finite run](#a-finite-run), one quantum of the whole bound, and for each size g from 1 to 16 as many quanta of g as fit the bound. A constraint refuses a stated schedule above the bound.
13. **One result for every call.** `call(prog, sched, index, kind, left, needed, spent, pc)` is `one per` run and quantum: the result, the fuel left, the fuel needed, and the saved state after the call as the fuel spent and the PC. A call on an ended process repeats the result with the whole quantum left. `final` is `one per` run: the count of calls and the state after the last, which for the empty schedule is the initial state. A run that stalls is a `Missing` finding. `stop` and `outcome` are replaced by these.
14. **One value for every slot at every point.** A point is a fuel count at which the process has a state: zero, and the count after each committed step. `slot` is `one per` point and slot of the frame, each zero at the start. A destination that a rule fails to produce is then a `Missing` finding, whether or not the program reads it again. `slot_index` over `narrow_slots` is deleted.
15. **Region state**, keyed by point: the depth and the ceiling, `one per` point, and the ceiling that each mark saved. The scratch size is a fact of the program. Rules for `ENTER` and `LEAVE`.
16. **The byte object**: facts giving, for a program, an owner word typed from 1 and its bytes by index. The rule for `GET8` has the three tests, and the third is the presence of the byte.
17. **One outcome for every paid attempt.** `outcome` is `one per` paid step, with the values commit and fault. The rules for the two are written apart, because Strata has no negation inside a recursion, and the declaration is what says that exactly one applies.
18. **`YIELD` and `HALT`** commit and end the call. A fault is charged and ends the process with the state of the point before it.
19. **The state as a function of the fuel spent is a declaration.** `state` (the PC), `slot_at`, `region_at` and `step` gather their rows from every schedule and are `lone per` program and fuel count. `ending` (the result, the PC and the fuel), `halt_value` and `fault_name` are `lone per` program. A state that depends on the schedule is then a `Duplicate` finding. The pairwise constraints `partition_dependent_result` and `partition_dependent_fuel` are deleted, with the comparisons of every pair of schedules that they cost.
20. **Fuel in a call.** `left` is typed from zero, so a negative remainder is a `Misfit`. One constraint, `left_above_quantum`, says that a call never has more fuel left than its quantum, which is what forbids keeping fuel between calls. No constraint restates `needed > left`: the rule for out of fuel is that comparison.

### Broken variants

Each declaration and constraint of the run fires on at least one variant, and each variant's test asserts its complete findings by equality. Every variant below was run, and the last column is what the run reported.

| Variant (a patch of `isa.dl`) | Program | Findings |
|---|---|---|
| The write rule of `MOV` removed | `LI r1,7`, `MOV r0,r1`, `HALT r1` | `Missing` on `slot`, for slot 0 at the points after the `MOV`, and nothing else. This is the unread destination of G1R finding M3. |
| The `sem` row of `LEAVE` removed | The table alone | `Missing` on `sem` |
| The fuel left by a call is added to the next quantum | `enter_first` | `left_above_quantum`, four times, and nothing else |
| A `YIELD` paid with the last fuel of its quantum does not advance | `yield` | `Duplicate` on `state` at 2 and 3 fuel, on `step` at 2 and 3, and on `ending` |
| `LEAVE` faults for whatever fuel is left instead of being out of fuel | `leave_unopened` | `Duplicate` on `step` at 0 fuel and on `ending` |
| `LEAVE` with no region open also commits | `leave_unopened` | `Duplicate` on `outcome`, with what follows from it in the same recursion |
| A step runs when it costs one more than what is left | `enter_first` | `Misfit` on `left`, with what follows from it |
| After a stop the process resumes one unit too far | Three `NOP`s and a `HALT` | `Missing` on `call`: the run stalls |

The existing test of the last variant uses `assert_includes`, and takes its complete list in this pass.

### Cases

Valid programs, each one function unless said otherwise, each asserting its complete `call` rows for the schedules it names, its `ending` and its states by fuel spent.

| Case | Units | Shows |
|---|---|---|
| `golden`, `alu`, `wide_ok`, `jump_forward_after_jmp` | Unchanged | `golden` halts with 6 after 13; `alu` with 7 after 10; `wide_ok` with 1 after 4. `jump_forward_after_jmp` never ends: every call is out of fuel with 1 needed and nothing left. |
| `enter_first` | `0900 0040 0A00 0700`, last slot 0 | The rows of [A finite run](#a-finite-run) |
| `yield` | `0100 0007 0800 0700`, last slot 0 | The six schedules of [A finite run](#a-finite-run). Under one quantum of the whole bound it yields with 62 left and is ready at PC 3. |
| `zero_view` | `0B01 0000 0700`, last slot 3 | `Bounds` at PC 0 after 2 |
| `regions` | `0900 0040 0900 0010 0900 0080 0A00 0A00 0A00 0700`, last slot 0, scratch 256 | Depth and ceiling after each step: (1, 64), (2, 16), (3, 16), (2, 16), (1, 64), (0, 256). Halts with 0 after 13. |
| `region_marks_full` | `0900 0001` seventeen times, then `0700` | `RegionLimit` at PC 32 after 34, with depth 16 before it. With sixteen `ENTER`s it halts with 0 after 33. |
| `leave_unopened` | `0A00 0700`, last slot 0 | `RegionLimit` at PC 0 after 2; under a quantum of 1, out of fuel with 2 needed |
| `get8` | `0110 0007 0120 0000 0130 0020 0B01 0000 0B41 0003 0304 0700`, last slot 4; owner word 7 with bytes 11 22 33 44 | `LI r1,7`, `LI r2,0`, `LI r3,32`, `GET8 r0,r1,0`, `GET8 r4,r1,3`, `ADD r0,r4`, `HALT r0`: halts with 55 hex after 9 |
| `wide_frame` | `FFF0 01F0 0005 FFCF 028F FF1C 0308 FF10 0500 0001 0000 FF10 0700`, last slot 255 | `LI r255,5`, `MOV r200,r255`, `ADD r16,r200`, `JNZ r16,+1`, a `NOP` that is skipped, `HALT r16`: starts at 0, 3, 5, 7, 10 and 11; halts with 5 after 5 |
| `two` | Function 0, last slot 0: `0100 0009 0700`. Function 1, last slot 1: `0211 0600 FFFD`. | Function 1 is the units 3 to 5. Starts at 0, 2, 3 and 4. The run from function 0 halts with 9 after 2. |

Edits of `get8`, each one unit, each asserting its `ending`:

| Edit | Outcome |
|---|---|
| Unit 9 becomes 4: byte 4 of a four-byte owner | `Bounds` at PC 8 after 7 |
| Unit 3 becomes 4: an offset of 4 bits | `Bounds` at PC 6 after 5 |
| Unit 1 becomes 8: an owner word that denotes nothing | `Bounds` at PC 6 after 5 |
| Unit 5 becomes 28 hex: a view of 40 bits | Halts with 55 hex after 9. With unit 9 also 4: `Bounds` at PC 8 after 7. |
| Unit 5 becomes 18 hex: a view of 24 bits | `Bounds` at PC 8 after 7 |
| Unit 3 becomes 8: the view starts at byte 1 | The first read gives 22 hex; the second is `Bounds` at PC 8 after 7 |
| Unit 5 becomes 8 and unit 9 becomes 0: a view of one byte | Halts with 22 hex after 9 |

Refused programs, each one edit of a valid case, each asserting no finding, its complete `refusal` rows and its `first_refusal`. The rows of [Refusals that overlap](#refusals-that-overlap) are cases, and so are these:

| Base | Edit | `first_refusal` |
|---|---|---|
| `wide_ok` | Last slot 35 | `slot_out_of_frame` at PC 5 |
| `wide_ok` | The `JNZ` delta +2 | `branch_target_not_start` at PC 2 |
| `wide_ok` | The `ADD` word becomes `FF34` | `undefined_opcode` at PC 5, the PC of the first prefix |
| `wide_ok` | Role `:app` | `test_only_in_app` at PC 7 |
| `alu` | The `NOP` becomes `0001` | `unused_field_nonzero` at PC 11 |
| `alu` | The `SHR` amount becomes 32 | `shift_amount_not_below_32` at PC 9 |
| `two` | The delta of function 1's `JMP` becomes −4, which is PC 2 | `branch_target_not_start` at PC 4, in function 1: PC 2 is a start of function 0 only |
| `two`, with that edit | Function 0's `HALT` becomes a `NOP` | `runs_off_end` at PC 2: the second pass of function 0 comes before the first pass of function 1 |

The existing negative tests keep their edits and assert the refusal rows. Those whose rule is merged or renamed assert the rule it became. A unit at a position before zero, a function with no unit and a gap stay findings, each asserted as its complete list.

### What waits for M4.2

G3 lists what `spec/isa` gains for the call family. This pass takes the part that changes what G1 states, so that M4.2 adds rows and rules and rewrites none.

| G3's item | In this pass | With M4.2 |
|---|---|---|
| A program has functions, each with an entry and a last slot; admission and the slot check for each function; the first refusal by function, pass, PC and order | All of it | |
| No `slot_count_out_of_range` and no `empty_code` | Yes | |
| Fall-through from the flow | The column | The flows of a call, a return and a tail call |
| The slots an operand names | The two columns | An operand that is a count; a span that is the value of another operand |
| Rows for `CALL`, `TAILCALL` and `RET`, with their costs | | All of it |
| `word_count_out_of_range`, `function_id_out_of_range` | | Their rows of `reason`, at their places |
| `:stack_limit`; the result *returned* | | Rows of `fault` and of `kind` |
| A class, with the two rules of the entry frame; the frame base; the stack as words | The slots are read and written through one relation, `slot`, so the stack can go under it | All of it |
| The frame constraint and the record constraint, with their broken variants; the golden test and the vectors of G3 | | All of it |

The rows of a family enter the opcode table in the change that implements its steps (design section 20, "Decisions recorded"), and a family lands with its specification facts in the commit that first emits it. Strata gives the same order: a rule cannot name an instruction before its row is stated.

### The README

The relation table and the case table follow the changes. Open findings 2 (no semantics for four instructions), 3 (redundant prefix), 4 (wide operands in the model) and 6 (uninitialized slots) move to a list of findings closed by this gate, each with the design sentence that closes it. Finding 8 closes in part: design section 11 states that `POLL` is at least `MAXSTEP`. Findings 5 and 7 are closed and leave the open list (tracker item `spec_readmes_keep_closed_questions`). Finding 1 stays open: the slice has no collection point and no resumable instruction. The row for `spec/isa` in the table of design section 18 is rewritten in the same commit.

## Tests M1 derives

Each test has a passing case and a seeded failure that shows the check ran. A seed is an edited input, or a deliberately wrong adapter that the test puts around `interpret`, so that the check is run against something that breaks the contract. None needs an option in the runtime's sources.

**What a test observes.** The result of a call, the fuel needed, the fuel left, and the saved state: the PC, the slots, the region state and whether the process has ended. Every property below is stated in those terms. A test does not observe how many times the interpreter dispatched.

**Bounds of the harnesses.** Every randomized test and the fuzz target bound five things independently: the input bytes, the count of code units, the size of a quantum, the count of calls, and the total fuel. Fuel spent does not bound the calls, since a call can spend nothing.

### Admission, start, assembler and disassembler (M1.1, M1.3, M1.5)

| Test | Passes when | Seeded failure |
|---|---|---|
| Valid cases | Every valid case of `spec/isa` is admitted, and its instruction starts are the specification's `start` rows | `golden` with the `JNZ` delta −5: refused |
| One rule, one sample | For each of the nine rules, a valid case with one edit is refused with exactly that rule at that PC. The vectors are generated from the `first_refusal` rows of the `spec/isa` cases. | The base case itself is admitted, so the edit is what is refused |
| First refusal | Every row of [Refusals that overlap](#refusals-that-overlap) reports the rule in its third column: `golden` cut after unit 8 reports `truncated_instruction`, not `runs_off_end` | `golden` cut after unit 9, which breaks only the later rule, reports `runs_off_end` |
| Function table | A table of one word over the golden units is admitted, `two` is admitted function by function with the two refusals of its edits in [Cases](#cases), and no word over no unit is admitted as code with no function | Each of these is refused with `functions_do_not_tile`: one word over no unit, a first entry of 1, two equal entries, an entry at the count of units, units and no word. A count of units above 2²⁴ is refused with `code_section_size` and a count of words above 65,536 with `function_table_size`, each before a unit is read. The vectors are G3's until `spec/image` holds the rules. |
| One encoding | For every admitted unit sequence, disassembling and assembling returns the same units; for every normal form, assembling and decoding returns it. Operands 0, 15, 16 and 255 in every form whose operand is one slot; view bases 15, 253 and 254. | `FF00 0310 0700` is refused with `redundant_prefix`, where `0310 0700` is admitted |
| Every first unit | All 65,536 values as the first unit, alone and after `FF11`, against the outcome that the generator computes from the table rows, independently of the C decoder | An expected table with one opcode's form changed disagrees |
| Three review inputs | The inputs of R3 section 6.2 give the outcomes in the table at the top of this note | `FF10 0700` with a last slot of 16 is admitted and halts with 0 |
| The start | A stack of exactly the frame's slots starts a process whose slots are all zero. One word less is refused with `entry_frame_exceeds_stack`. An entry function beyond the table, and any entry function of code with no function, is refused with `function_id_out_of_range`. Function 1 of `two` starts and runs. | The same code with a last slot one lower starts in the smaller stack |
| Scratch too small | Admission with one byte less scratch than the instruction-start map needs returns the error, and no verdict | With exactly enough scratch the same code is admitted |
| Unchecked code does not compile | A call of the interpreter or of the start on an array of code units, and a construction of admitted code outside admission, each fail to compile with the expected diagnostic ([negative compile test](../style.md#negative-compile-tests)) | The same calls on admitted code compile |
| Fuzz | The harness decodes its input: bit 0 of the first byte is the role, the second byte capped at 8 is the count of function words, then that many little-endian words, then code units as little-endian pairs; a trailing odd byte is dropped, and a count is cut to the words present. At most 4,096 input bytes. No crash, and no read outside the input under ASan and UBSan. Whatever is admitted then runs from function 0 under a schedule drawn from the input's hash, at most 256 calls of at most 64 fuel, with the code in read-only storage and the scratch memory and the process storage each an allocation of its own, so that a write to the code or an access from one into another is a trap or a sanitizer report. | A corpus entry for each rule is refused with it |

### Interpreter (M1.2, M1.4)

| Test | Passes when | Seeded failure |
|---|---|---|
| Golden trace | The trace equals the specification's, the bytes are little-endian, and for every quantum from 1 to 16 the result is halted with 6 after 13 fuel; with quanta 4, 4, 4, 1 the stops are at PC 7, 8 and 10, each needing 1 | `LI r2,1` changed to `LI r2,3`: halted with 3 after 7 |
| Specification runs | For every valid `spec/isa` case and every schedule of the specification, the calls equal the `call` rows, the state after the last call equals `final`, and the states by fuel spent equal `state`, `slot_at` and `region_at` | The `regions` case with one `ENTER` constant changed |
| Finite schedules | The `yield` program under no quantum, 0, 1, 16, and 16 then 0 gives the rows of [A finite run](#a-finite-run), each with a ready process | Under 16 and 16 the second call halts |
| Nothing happens without fuel | `enter_first` with quanta of 0 and of 1, sixty-four times each: every call is out of fuel with 2 needed, `left` equals the quantum, and the saved state is byte-identical to the initial one | An adapter that adds the fuel left by one call to the next quantum: `ENTER` commits on the second call |
| Equal prefixes | Random straight-line and loop programs over all sixteen instructions, of at most 64 units, under at most 256 calls with random quanta from 0 to 40. After every call the saved state equals the reference state at the same fuel spent. The reference is the single-step run of the same program. No test waits for a program to end. | An adapter that reports one more fuel left than the call returned: the state does not match the reference at the fuel it claims |
| Single step | Giving each call exactly the fuel needed, and none after a `YIELD` and at the start, runs at most one step per call. The need that a call reports equals the cost, in the generated table, of the instruction at the saved PC, and the next call spends exactly that. A call with a quantum of at least the fuel needed changes the state. This is the counting test for the fuel column of the instruction table. | Quanta of the fuel needed minus one: no step, ever. A harness cost table with `ENTER` at 1 disagrees with the need. |
| Large quanta | The golden program under one quantum of 2³² − 1 halts with 2³² − 14 left, and under 2³¹ with 2³¹ − 13; `enter_first` likewise. Only programs that end are run this way. | A quantum of 12 leaves the golden program ready at PC 10 |
| `YIELD` | The `yield` case with a quantum of 16: yielded with 14 left and the PC at 3; the next call halts. With a quantum of 0 at the `YIELD`: out of fuel with 1 needed, not yielded. | `YIELD` replaced by `NOP`: the first call halts |
| Faults | `GET8` past the view, the seventeenth `ENTER`, `LEAVE` with nothing open: faulted with the named fault, PC at the instruction, the cost spent, slots and marks as before. With a quantum below the cost the same step is out of fuel. | `GET8` with k one lower; sixteen `ENTER`s: no fault |
| `GET8` | The edits of `get8` in [Cases](#cases) give their outcomes: the view of 40 bits reads bytes 0 and 3 and faults at byte 4 | The view of one byte reads its byte |
| Hostile owner | Arbitrary words in the three view slots, built with `LI`, `ADD` and `OR`, then `GET8`. The expected result is computed from the three tests on those words and the test object: the byte when all three hold, as for the listed owner with offset 0 and length 8, and `Bounds` otherwise. No read outside the test object under ASan. | An expected result that is always `Bounds` fails on the listed owner |
| One owner word, two processes | Two processes of the same code, each given a byte object under the owner word 7 with different bytes, and a third given none: each of the first two reads its own byte, and the third faults with `Bounds` | The two given the same bytes read the same byte |
| After the end | A halted or faulted process returns the same result, with `left` equal to the quantum, for any further calls | The same calls on the `yield` case after its `YIELD`: the process is ready, and the next call spends fuel |
| Frame | A last slot of 255: slot 255 is written and read; unwritten slots read zero (`wide_frame`) | `HALT r16` with a last slot of 15 is refused |

Every interpreter suite runs under the single-step schedule as well as under its own quanta, with a bound on the count of calls. The suites run under ASan and UBSan, as M1.4 says.

## What other gates own

| Subject | Fixed here | Owner of the rest |
|---|---|---|
| The engine loop | What a call returns, and what each result guarantees | G2: the loop, the poll before every hand-out, which results end a turn and which suspend it (design section 11) |
| A grant too small for a step | The interpreter reports the exact need | G2: what the engine returns to the host, and when |
| Observation points, stop polls, service work | Nothing. The interpreter has no input but the quantum. | G2 |
| Pausing at every step in the engine | The interpreter has no mode; a call after a yield, like a first call, is given no fuel and asks | G2: the quantum of a hand-out in single-step mode |
| What a yielding app makes the engine spend | A `YIELD` costs 1 and ends the call | G2: the work at the end of a turn, which the cost floor counts |
| Storage on a device | The loans of [Storage](#storage) | G2 and G8a: no arena overlaps an image; an image is neither written nor replaced while a process of it exists. The loader's rule on execute-in-place storage is design section 10. |
| The function table, its layout and the three rules on its form | M1.1 builds them for arrays | G3; the byte sizes, the container reader of M2.4; the layout as facts, `spec/image` |
| The frame record, callers' frames, the frame base, stack capacity, what a frame made by a call holds | One frame, on a stack that is zero at the start | G3 |
| The start of a process | M1's start, with G3's rule for the entry frame | G3: the class. M2.4: the test descriptor. G8a: the wording of the class rules. G2 and G6: where the stack is cleared. |
| Region marks across calls; the mark of a scoped call | Marks that are all regions | G3 |
| Arguments of a process's entry function | M1 has none | G3 for the layout, G6 for spawn |
| Byte objects, references, the owner function for real objects | The interface, and what any lookup must keep: it is relative to the process, and gives only initialized bytes that the process was given | G4 |
| Views of loaned buffers and of bytes a driver fills | The same obligations. Nothing about bytes that change while a process can read them follows from M1's fixture. | G7b and G9: extent, lifetime and authority of a loan; what statement 3 means for such bytes |
| Alignment of a view as a static property | `Bounds` at run time | G9 |
| Where host policy states the role of a whole image | The role is an argument of admission and no image states it | M2.4 and G8a |
| What the engine does with a fault | The result carries the fault, and the process holds the PC | Design section 12; G8b for the classes of engine fault |

## Answers to the external review

The review is `records:reviews/2026-12-15-gpt-6.3-astra-g1.md@e8da783`. Its verdict was that the note needed another draft and that the interpreter algorithm should be kept. Each finding is answered here with the change that settles it, the gate that settles it, or the reason it is declined.

| Finding | Answer |
|---|---|
| H1. `run_turn` discards the information needed to resume a turn | Settled at G2. The loop of design section 11 reads the result of every call, keeps the credit of a turn apart from the grant, and has a table of what ends a turn and what suspends it; the review's two programs are worked in the G2 note. G1's part is that a call returns its result, the exact need and the fuel left as three things ([One call](#one-call)). This note states no property of the loop. |
| H2. The stop-poll bound does not follow from the engine loop | Settled at G2: a poll precedes every hand-out of fuel, and the review's yield loop is worked in the G2 note. Nothing in the interpreter changes. |
| H3. Admission establishes validity without its lifetime | Accepted. Admitted code is one value that holds the role, the function table and the code; it borrows storage that is not written while it is used; code, scratch and process storage are disjoint; the start reads the frame size from the admitted function table ([Code, storage and frames](#code-storage-and-frames), and design section 9). It is a trusted loan, with no copy and no second representation, as the review recommends. |
| H4. The proposed generator cannot read negative cases | Accepted, with the review's first fix: refusals are rows, and no constraint reports them. It was run end to end on the golden program cut after unit 8, with the generated vector ([What was built and run](#what-was-built-and-run)). The second fix is rejected there, with reasons. |
| M1. The whole-run table omits finite schedules | Accepted. A run is defined for a finite sequence of quanta as its call results and the state after the last ([A finite run](#a-finite-run)). The model records one result for every call, the last included, and one final state for every run. The exploration bound is not kept as a second reason: schedules are bounded so that no run reaches it. The schedules of no quantum, 0, 1, 16, and 16 then 0 are cases. |
| M2. The admission relation can run a malformed set of unit facts | Settled by the answer to H4, with no rule added. A gap is a finding, and a database with a finding has no model, so no row of a malformed program is read. A program is also stated as its functions with their own units, so a table that does not tile cannot be stated. |
| M3. One result per run does not establish complete semantics | Accepted. Every slot has exactly one value at every point, every paid attempt has exactly one outcome, and the fuel left is typed from zero ([The run](#the-run)). The variant that loses an unread destination was run and reports only the missing slot. |
| M4. The admission examples contradict the ordered rules | Accepted. The order of [The rules](#the-rules) is the authority. The outcome table of the prefix is removed, and [Refusals that overlap](#refusals-that-overlap) gives the review's inputs with what the model reports. The one-encoding seed has `0700` on both sides. Every refusal is keyed by the start of its instruction. The review's row for zero or 257 slots has no input under G3. |
| M5. `GET8` needs an authority and stability contract | Accepted. The lookup is relative to the process, gives only initialized bytes that the process was given, and its bytes do not change while the process can read them; M1's object is bound at the start ([GET8](#get8), and design section 9). The hostile-owner test computes its expected result, and one owner word in two processes is a test. The obligations for real objects and loans go to G4, G7b and G9. |
| M6. The tests cannot observe some properties they claim to count | Accepted, by stating less. Tests observe results, fuel and saved state, and the equal-prefix test compares states at equal fuel. The count of committed steps is removed. The need of each step is checked against the generated table under the single-step schedule. [Costs](#costs) separates a step that runs from a call that runs nothing, and leaves machine costs to the measurement of `fuel_check_fast_path_cost`. No observation point is added to the interpreter. |
| M7. The budgets do not bound the number of calls | Accepted. Five bounds, the fuzz input's decoding, and large quanta on programs that end ([Tests M1 derives](#tests-m1-derives)). |
| Low: the six table cases do not all have one finding | Accepted. Each case keeps its complete findings and adds a `sem` row for every opcode row it adds. |
| Low: `LI` alone cannot load an arbitrary word | Accepted. `LI`, `ADD` and `OR` build one. |
| Low: B = 255 cannot be an admitted `GET8` source | Accepted. View bases 15, 253 and 254 are tested. |
| Low: a `default` and `-Wswitch-enum` | Accepted. The reason is corrected under [Decisions and reasons](#decisions-and-reasons). |
| Low: the stop invariant and a committed `HALT` | Accepted. An ended process is not at a step boundary; design section 9, "Execution contract", says so. |
| Low: "None is filed" | Accepted. [Tracker items](#tracker-items) lists updates and additions for the coordinator. |
| Vectors: a view of 40 bits over four bytes | Added as an edit of `get8`, with its opposite, a view of 24 bits. |
| Vectors: `wide_frame` and the `GET8` cases are outlines | Each has complete units and was run. |
| Security: process and app isolation | The lookup is relative to the process, and the test with one owner word in two processes is added. |
| Security: the test role must come from trusted policy | Accepted. The role is an argument of admission and no image states it (design section 9). Where host policy states it for an image goes to `test_image_role_undeclared`. |
| Security: wire bytes and device data | Nothing is claimed for them. The obligations are in [What other gates own](#what-other-gates-own). |
| Security: what a yielding app makes the engine spend | G2: the uncharged work at the end of a turn is part of the cost floor. |
| Cut: keep the four results, the single-step schedule and the run-time region tests | Kept. |
| Cut: remove the duplicate prefix table | Done. |
| Cut: represent refusals as model data | Done. |
| Cut: remove micro-operation claims the tests cannot measure | Done. |
| Cut: keep gate acceptance apart from model completion | M1 starts when the gate is closed and `isa_spec_lags_g1` is done; the item serves the same criterion as the gate. |

Three things go beyond what the review asked, because each removes a case that the review exposed. The state as a function of the fuel spent is a declaration of the specification, so a state that depends on the schedule is a finding without a comparison of pairs. A schedule's quanta sum to at most the fuel bound, so the bound is never a reason for an outcome. A program is stated as its functions, so the specification cannot state a table that G3 forbids.

## Questions for the owner

None. No decision here changes the language, the scope of 0.1, a compatibility promise or a security commitment.

Six decisions touch working rules or the work of another gate, and are listed so that the owner sees them. The first two are accepted and recorded in design section 20.

1. An instruction's row enters the opcode table in the change that implements its step.
2. Pausing at every step is a sequence of quanta that every interpreter suite runs, not a build option.
3. The role of code is given by the caller of admission, and no image states it. This narrows the choice left to `test_image_role_undeclared`.
4. M1.1 builds admission of a function table: G3's order over the functions and its rule on tiling. G3's plan wording places that with M4.7.
5. The facts of the call family enter `spec/isa` with M4.2. The pass before M1 takes what G3 changes in the slice.
6. The loans of [Storage](#storage) are obligations of the host and of tests. Nothing checks them.

## Tracker items

For the coordinator to file; tracker files are outside this note's change.

1. `g1_execution_contract`, update: the note is revised after the external review and waits for the owner's review. H1 and H2 are settled at G2. H3: admitted code is one value that borrows unchanging storage. H4: refusals are rows, proved on the truncated golden program. Nine rules; admission takes a function table; the start applies G3's rule for the entry frame.
2. `isa_spec_lags_g1`, update: the pass is the section [Changes to spec/isa](#changes-to-specisa). Refusals as rows with no constraint; the first refusal by four `min` folds; a program stated as functions with their own units; `call` one per quantum and `final` one per run; schedules bounded by the fuel bound; one value per slot and point; one outcome per paid attempt; the state by fuel as `lone` declarations in place of the pairwise constraints. The call family's rows and rules enter with M4.2, not in this pass. It includes `isa_word_layout_not_facts`. It serves the criterion "gates before M1". Idea `refusals_as_rows`, confirmed: a refused program has no finding and is read through `check!`; evidence, the run described under [What was built and run](#what-was-built-and-run).
3. `image_spec_lags_g3`, update: the function word as a layout is needed by M1.1, which unpacks it, so that part comes before M1. M1.1 also builds `functions_do_not_tile` and the two bounds on counts.
4. `test_image_role_undeclared`, update: the role is never read from an image. It is host policy, given to admission; `smlm_verify` needs it as an argument or admits as an app only.
5. `m1_test_byte_object_stopgap`, update: the object is bound to one process at its start and is not written while the process lives. What replaces it keeps the lookup relative to the process and gives only initialized bytes that the process was given.
6. `g2_engine_ports_scheduling`, update: in single-step mode a hand-out after a yield is zero, because the previous call reported no need (design section 9 states the interpreter's side). On a device, no arena overlaps an image, and an image is neither written nor replaced while a process of it exists.
7. `g4_memory_abi_allocation`, update: the owner lookup is relative to the process and gives only initialized bytes that the process was given.
8. `g7b_asynchronous_ownership` and `g9_binary_data_writers`, update: a view of a loaned buffer or of bytes a driver fills reads no more than the extent lent to the process. G1 claims nothing for bytes that change while a process can read them; what "the state is a function of the fuel spent" means for them is theirs to state.
9. `g8a_admission_activation`, update: a class whose entry function is not a function of its code is refused; M1's start uses the name `function_id_out_of_range`.
10. New, `plan_wording_after_g1`, area `project`, low: the edits of [Plan wording](#plan-wording).

Unchanged and open: `static_region_depth_in_verifier`, `fuel_check_fast_path_cost`, `spec_readmes_keep_closed_questions`.

## Plan wording

Edits to the implementation plan that follow from this note. The plan is not changed here.

- **G1.** "Every program and schedule" becomes every program and every finite sequence of quanta. The alignment of `spec/isa` is an item of its own between this note and M1, and M1 waits for both.
- **M0.5.** The generators also emit the refusal reasons with their pass and order, the fault names, the results of a call, the slots each operand names and whether an instruction falls through.
- **M1.1.** It takes a role, a function table and a code section, and returns admitted code or one refusal, a rule and a PC. It admits each function with its own units and its last slot, in the order of the table, and applies G3's three rules on the form of its input as far as arrays can break them. It needs the function word from `spec/image`.
- **M1.2.** It includes the start of a process from admitted code, with G3's rule for the entry frame. "`GET8` on the one test byte object" stays, with the object bound to the process at its start.
- **M1.4.** "Compared on equal committed prefixes by fuel spent and instructions committed" becomes compared by fuel spent. The finite schedules of this note, the bounds on calls, quanta and total fuel, and the large quanta are added.
- **M1.5.** The fuzz target takes a function table as well as code, with the decoding and the bounds of this note.
- **M4.7.** The order over the functions and the rule on tiling are built by M1.1. M4.7 adds the two rules of the call family and the two rules of the entry frame for a class.
