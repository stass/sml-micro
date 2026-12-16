# G1 · Execution contract of the interpreter slice

This note settles gate G1 of the [implementation plan](../implementation-plan.md) (section 4), which comes before milestone M1. It gives every program of the bring-up instruction slice exactly one outcome under every way of handing it fuel, so that M1 can be built and tested from [design](../design/README.md) sections 9 to 11, `spec/isa` and this note. The rules are stated in the design. This note gives the reasons and the alternatives that were rejected, and lists what `spec/isa` and the M1 tests take from them.

M1 is the interpreter only: admission, the interpreter, the start of a process, an assembler and a disassembler, and their tests. Nothing in this note needs the engine, the scheduler or an image container.

Two other gates meet this one, and the note names them wherever a rule is theirs. [G2](../design/11-fuel-and-scheduling.md) owns the engine loop that hands the interpreter its quanta and reads its results (design section 11). [G3](g3-memory-abi-calls.md) owns the function table, the frame stack and the call family, and it changes what admission takes and which rules it has. This note states the interpreter's side of the first and builds on the second.

## Questions and evidence

Design section 20 and the tracker item `g1_execution_contract` list the questions. The findings behind them are cited by path and commit in the records repository: R2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, R3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`, G1R is the external review of this note, `records:reviews/2026-12-15-gpt-6.3-astra-g1.md@e8da783`, G1R2 is its second review, `records:reviews/2026-12-16-gpt-6.3-astra-g1-round2.md@2db4690`, and FS is the study of fuel accounting in other runtimes, `records:studies/2026-12-16-fuel-accounting.md@e6a4038`.

| Question | Source | Answered in |
|---|---|---|
| Host grants and resumed turns in exact terms | R2 section 4.1, row X06 | [Fuel: grant, credit, quantum](#fuel-grant-credit-quantum) |
| What the engine does with each result of a call | G1R findings H1 and H2 | G2, in design section 11; this note gives what the interpreter returns |
| `YIELD` | Design section 20, row G1 | [YIELD](#yield) |
| The complete prefix decoder | R2 findings F01 and T02 | [The prefix](#the-prefix) |
| An outcome for every program and schedule: halt, yield, fault, quantum too small, unsupported | R3 section 0 (verdict), section 3.1 (row G1), finding P1 and section 8 (change 1) | [Results](#results) |
| A run under a finite sequence of quanta | G1R finding M1 | [A finite run](#a-finite-run) |
| What admitted code is valid for, and for how long | G1R finding H3 | [Code, storage and frames](#code-storage-and-frames) |
| Who may touch the storage of a process between two calls, and where admitted code lives | G1R2 finding H1 | [Storage](#storage) |
| How a unit and a function word are read from the bytes of an image | G1R2 finding M6 | [What admitted code is](#what-admitted-code-is) |
| What a process starts with, which the saved state does not hold | G1R2 finding M1 | [The start of a process in M1](#the-start-of-a-process-in-m1) |
| Frame extent and initial slot values | R2 finding F01, "Other gaps"; R3 section 0 | [Frames and slots](#frames-and-slots), with G3 |
| Empty functions, unit numbering and operand spans | R3 section 6.2 | [Frames and slots](#frames-and-slots), with G3 |
| One refusal for an input that breaks several rules | G1R finding M4 | [Refusals that overlap](#refusals-that-overlap) |
| What a refusal points at when no instruction is at fault | G1R2 finding M2 | [What a refusal names](#what-a-refusal-names) |
| When an instruction and the admission rules it relies on land | G1R2 finding H3 | [When a rule lands](#when-a-rule-lands) |
| Execution rules for `YIELD`, `ENTER`, `LEAVE` and `GET8` | R2 finding F01, "Other gaps"; the tracker item | [The four instructions](#the-four-instructions) |
| What the owner lookup of `GET8` lets a process read | G1R finding M5 | [GET8](#get8) |
| One outcome for a read through a view that is longer than its owner | G1R2 finding H4 | [GET8](#get8), with G9 |
| Refusals that a test and a generator can read from the specification | G1R finding H4 | [Changes to spec/isa](#changes-to-specisa) |
| The keys and the coverage of the specification's run | G1R2 findings H2, M4 and M5 | [The run](#the-run) |

R3 section 6.2 gives three inputs that `spec/isa` accepts and should not, or decodes and cannot run. Each has an outcome below and becomes a case.

| Input | What `spec/isa` derives | Outcome under this note |
|---|---|---|
| An app with no code units | No finding, and an instruction start at PC 0 | With no function it is an image with nothing to run: it is admitted, and no process can be made from it. With a function it is refused as `functions_do_not_tile`, because every function has a code unit (G3). |
| A unit at PC −1, then `JMP +0` in units 0 and 1 | No finding, and a start at PC 2, where there is no unit | A position before zero cannot be stated: in C the code is a run of bytes read from its start, and in the specification a position is typed from zero. The two units that remain are refused: `branch_target_not_start` at PC 0. |
| `FF10 0700`, which is `HALT r16`, in a test program | Decodes; no result on any schedule | With a last slot of 15 or less, refused: `slot_out_of_frame` at PC 0. With 16 or more, halts with 0 after 1 fuel. |

## What exists

No interpreter, decoder or engine exists. The design names the sixteen instructions with their costs (section 9), the engine loop that hands a process its quanta (section 11), and the fuel needed that `smlm_run` reports when a grant was too small (section 14).

`spec/isa` holds the opcode table, a decoder and an executable model, and it is the only executable statement of the slice. The model runs twelve of the sixteen instructions, in a frame of sixteen slots, on a program that is one run of units with no function table. Its only result is the value and fuel of a `HALT`. A run that stops for any other reason derives nothing. It reports each broken admission rule as a finding, so a refused program has no model that a test or a generator could read. [Changes to spec/isa](#changes-to-specisa) lists what the specification takes from this note and from G3.

## The construction

Three statements carry the contract. Every answer below follows from them.

1. **Admission is the only way to runnable code, and runnable code is one value.** Admission turns a role, a function table and a code section either into admitted code or into one refusal, which names a rule and the place the rule is about. Admitted code holds the three together and borrows their storage, which does not change while it is used. The interpreter accepts admitted code and nothing else, and in C that is a matter of types: a call on unchecked code units does not compile. Everything a step relies on that does not depend on data is established there, once.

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

   A process is two things. What it **started with** is fixed when it is made and never changes: its admitted code, its entry function, the sizes of its stack and of its scratch reservation, the count of its region marks, and the bytes its views can reach. Its **saved state** is the PC, the slots, the region state and whether the process is ready or has ended, with its result if it has. The quantum is the only other input. There is no clock, no stop flag and no hidden counter.

3. **The state of a process is a function of what it started with and of the fuel it has spent.** A process has one sequence of steps, the one it runs when it is never interrupted. Under any sequence of quanta it runs a prefix of that sequence, in order, and two runs of one process that have spent the same fuel are in the same state.

The third statement is a consequence of the first two and of one loan. What a process started with does not change while it lives. Its storage is its own from the start to the discard, the time between two calls included, so the saved state that a call finds is the one that the last call left ([Storage](#storage)). A step runs only when its whole cost fits, every cost is fixed by the opcode table and is at least one, and nothing is carried from one call to the next except the saved state.

The statement is about one process. Two processes of the same code that started with different things are two runs: the same `GET8` reads different bytes when the two were given different objects under one owner word, and a seventeenth `ENTER` faults in a process of sixteen marks and commits in one of seventeen.

What disappears under this construction:

- "Quantum too small" as a case of its own. It is the out-of-fuel result of a call that spent nothing.
- "Unsupported" as a result. An opcode outside the table is refused at admission, and the interpreter has a step for every opcode inside it.
- "Unfinished" as an outcome. A run under a finite sequence of quanta is the results of its calls and the saved state after the last.
- A resume operation, and any record in the process of a turn, a grant or a quantum. Resuming is calling again.
- An interpreter mode that pauses at every step. It is the sequence of quanta in which each call gets exactly the fuel that the previous call reported as needed.
- Run-time checks of instruction boundaries, operand ranges and the end of the code. Admission did them.
- A frame size, a code length or a role as an argument of anything but admission. Whatever needs one reads it from the admitted code.
- A rule for a call made after the end. The end is part of the saved state, and the function returns it.
- An alignment and a byte order that the caller of admission must get right. The code section and the function table are bytes, and one load function reads a unit or a word from them.
- A PC in a refusal that has none. A refusal names the place its rule is about, and the rule fixes which kind of place that is.
- An instruction whose step exists before the admission rules it relies on. An instruction becomes executable in one change.
- Three rules about prefixes. A prefix after a prefix, a prefix at the end of the code and a branch to the word after a prefix are cases of rules that exist without prefixes.
- Two rules about a function as a whole. A function's word cannot state a frame that no function may have, and the functions tile the code, so none is empty (G3).

## Results

A program is first admitted or refused. An admitted program then gives one result for each call.

### Admission

| Program | Outcome |
|---|---|
| Breaks a rule of [admission](#admission-1) | Refused with one rule and the place it is about. It never runs, on any schedule. |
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

A call returns three things: the result, the fuel needed when the result is out of fuel, and `left`. None can be derived from the others, and the caller reads all three. The fuel needed is true for the state the call returns. In this slice the cost of the pending step of a ready process does not change until that step commits, so the engine can pay it in any later call. A later family may price a step by state that changes while the process waits (the messaging gate's `receive`); there a cost holds only for the state it was asked in, and the engine asks again before it pays (G2). The call family adds a fifth result, *returned* (G3), and the messaging gate adds a process that waits. Each keeps the rule of the listing: there is one pending step, and it runs only when its whole cost has been paid.

### A finite run

A schedule, for the interpreter, is a finite sequence of quanta q₁ … qₙ, and n may be zero. A run of a program under it is n calls on one process, in order. Its outcome is the result of each call, with the fuel each left, and the saved state after the last call. Nothing else is observable, and no run has an outcome of another kind.

| Statement | Holds for |
|---|---|
| The saved state after call i is the state of the uninterrupted run after the same fuel, which is the sum of qⱼ − leftⱼ over the calls so far | Every admitted program, every schedule and every i |
| A call whose quantum is below the cost of the pending step returns out of fuel with that cost, spends nothing and changes nothing | The same |
| A call whose quantum is at least the fuel needed runs at least one step and spends at least one fuel. Progress is fuel spent: the saved state after the step can equal the one before it, as in a `JMP` to itself. | The same. Quanta of `MAXSTEP` or more always make progress, and in the slice a quantum of 2 does. |
| If the uninterrupted run ends, at a `HALT` with value v or at a fault f at PC p, after F fuel, and the schedule offers each pending step its cost in some later call, then some call returns that end, and the total spent is F | The value, the fault, the PC and F are the same for every such schedule |
| Once a call has returned an end, every later call returns the same result and spends nothing | Every schedule |
| If the quanta run out before the process ends, the process is ready after the last call, and the last result is out of fuel or yielded | Every schedule, the empty one included: its outcome is no call and the initial state |

Five small programs show the rows. Units are in hex. Each row was produced by the model of [Changes to spec/isa](#changes-to-specisa).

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
| `0600 0000 0600 FFFE`: `JMP +0`, `JMP −2`, last slot 0 | 1, 1, 1 | Every call runs one `JMP` and is out of fuel (1 needed) with nothing left. Ready at PC 2 after each. The second and the third call spend one fuel each and leave every saved field as it was. Spent 3. |

### Decisions and reasons

**Out of fuel always reports the fuel needed, and it is exact.** The cost of the pending step is a fact of the opcode table and is known before the step runs. Three consumers need it: `smlm_run` reports a fuel needed to the host (design section 14), the engine tells a turn that has run out of credit from one that is only cut off (design section 11), and a harness steps a process one instruction at a time without a mode in the interpreter. *Rejected:* reporting `MAXSTEP` whenever a quantum is too small. It is correct as a bound and tells a caller with 2 fuel nothing about a step that costs 2. *Rejected:* a separate "quantum too small" result. The caller would have two results to handle for one rule, and the only difference between them is whether `left` equals the quantum, which the caller already has.

**A quantum of zero is allowed.** It returns the fuel needed and changes nothing. Forbidding it would add a precondition to check and remove the simplest way to ask what the next step costs.

**No fuel is kept between calls.** Unspent fuel goes back to the caller. *Rejected:* letting the process bank it, so that two quanta of one would run `ENTER`. The process would then hold a balance from call to call, a second fuel account beside its caller's, and `left ≤ quantum` would not hold. Design section 11 says that budgets cannot wrap into credit. This is finding P1 of R3: a uniform quantum of one never runs `ENTER 64`, and that is the specified outcome, not a defect.

**A fault is paid for.** The cost is taken before the step can fault (design section 11: the complete charge is taken before any observable effect). A fault is therefore never reported from a quantum that could not have run the step, and it falls at the same fuel count on every schedule. *Rejected:* a free fault. A quantum of 1 at a `GET8` would then report `Bounds` or "2 needed" depending on the data, and the fuel spent at the fault would not be a sum of step costs.

**An instruction that ends the process leaves the PC at itself.** That holds for a fault and for `HALT`. A report points at the instruction, a `HALT` at the end of the code has no next position, and no slot or region mark is written by a faulting step. An ended process is not at a step boundary: it has no next instruction. The stop invariant of design section 9, that the PC names the next instruction that has not committed, describes a ready process.

**The end is part of the state.** A process that halted or faulted returns that result to every later call. *Rejected:* making a call on an ended process a precondition violation. Every caller would then have to keep the calls in order, and a test that runs random schedules past the end would be undefined behavior in C.

**A run that is cut short has no result of its own.** When the quanta run out, the process is ready and the last call says why it stopped. *Rejected:* a result "unfinished". It would be a statement about the caller's schedule, and the interpreter does not know that a call is the last.

**"Unsupported" is a refusal, not a fifth result.** An opcode outside the table is refused at admission. An opcode inside the table that the interpreter cannot run does not exist: the interpreter gives every member of the generated enumeration a step. The build's `-Wswitch-enum` ([C style](../c-style.md), "Compiler warnings") makes a missing member an error whether or not a switch has a `default`, and the label table of a computed-goto dispatch is generated with one entry for each row. The interpreter has no default case because it would have nothing to do: admission lets no other opcode through. The verifier's decoder, the assembler and the disassembler are driven by the generated table, so a row reaches them without a step of their own; a check that belongs to one instruction, as the limit on the `SHR` amount does, is a rule of the specification with its forbidden sample. *Rejected:* a fifth result for a table that is ahead of the interpreter. The engine would have to handle a result that no release can produce, and the path would lose its only test when the interpreter caught up. The consequence is a rule about landing: an instruction becomes executable in one change, which holds its row, its step, and every admission rule that its step relies on, with the forbidden sample of each ([When a rule lands](#when-a-rule-lands)). A family is specified and reviewed first, at its gate, and its facts enter `spec/isa` in the change that implements it. The same rule applies inside M1: admission is built before the interpreter, and the first interpreter commit has all sixteen steps.

**Pausing at every step is a schedule.** The stress mode that the plan and design section 17 ask for is the sequence of quanta in which each call gets exactly the fuel needed. A call with a quantum of zero asks for the need at the start and after a `YIELD`, the two places where the previous call reported none. Such a call is a question and not a hand-out of fuel: it changes nothing, and the call that follows it is given the cost it reported. The schedule exists in every build, the release build included, and every interpreter suite runs under it. *Rejected:* a build option that makes the interpreter return after each step. It would return with fuel left that the pending step fits in, which is none of the four results, so the option would add a fifth result or break `needed > left`, and the build under test would not be the build that ships.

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

The two programs of G1R finding H1 and the yield loop of H2 are G2's to settle. Its sections "The transition system" and "Stop" give the transitions, its tests "Turn results" and "Poll on every path" (under "Tests M2 derives") state the expected outcomes of those programs, and its model configuration `Sched_yield.cfg` runs the yield loop. M1 tests drive `interpret` directly and need none of it.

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

**It is a value and not a place.** Admitted code is small: a role and two runs of bytes with their counts. Admission returns it, and it lives neither in the scratch memory nor in the image. The start of a process copies it into the storage of the process, so a process holds no address of a descriptor that its caller could reuse, and the loans of [Storage](#storage) are the only ones. An engine that keeps one copy for all processes of an app adds one loan, which is G2's and G8a's to state: the copy is not written and outlives every process that names it.

**The two sections are bytes.** The function table and the code section are runs of bytes, as an image holds them: little-endian, with a code unit in two bytes and a function word in four (design section 10, which decodes every field of an image with a load). Admission and the interpreter reach them through one load function for a unit and one for a word, and through nothing else. Three things follow.

- The storage needs no alignment. An image may start at any address, and a section offset that is a multiple of four says nothing about the address it ends up at.
- The host's byte order does not matter, so the result is the same on every host and on the target.
- A count of bytes that is not a whole number of units or words is an input like any other, and G3's rules refuse it. M1.1 builds those rules in full.

*Rejected:* taking the code as an array of 16-bit integers and the table as an array of 32-bit integers. The loader runs code from the image, whose bytes it receives through a pointer to bytes. Reading them through a pointer to a wider integer type needs an alignment that the image does not promise and gives the bytes a type they were not stored with; G1R2 finding M6 cites C11 6.3.2.3 paragraph 7 and 6.5 paragraphs 6 and 7 for both, which this note takes from the review and has not read at the source. An array interface would also need a second entry for images, or a copy. *Cost:* a load is two or four byte reads that the function combines. Whether the compiler makes one 16-bit load of it on the Cortex-M55 is measured, not assumed, with the dispatch loop of `fuel_check_fast_path_cost`.

**The role is the caller's.** It says how the code will be used, and it is an argument of admission. Nothing in the code or in an image states it, so an image cannot admit its own test-only instructions. In M1 the test gives it. Where host policy states it for a whole image is not settled here; see [Tracker items](#tracker-items).

**A record of verification is a record of admission as an app.** On a device the loader makes admitted code for an image because the firmware catalog lists it (design section 10), and the catalog records a length and a digest. A test image that holds `0700` has the same bytes and the same digest whether it was verified as a test or is presented as an app. So an entry of the catalog stands for admission in the app role and in no other: the build gives an image an entry only after it has verified the image as an app, and a verification in the test role gives none. This is part of the admission contract. How the build keeps to it, by making the catalog only from app-role verification or by recording the role in the entry and comparing it, is M2.4's and G8a's.

### Storage

Admission and the interpreter allocate nothing and copy nothing. They work on storage that the caller lends, and the contract of each loan is part of the interface.

| Storage | Lent for | Contract |
|---|---|---|
| The bytes of the function table and of the code section | From the call of admission until the last use of the admitted code and of every process made from it | Not written by anyone in that time. Admission and the interpreter only read it, through pointers to `const`. |
| The scratch memory of admission | One call of admission | Admission's alone during the call. It holds the instruction-start map, one bit for each code unit, and nothing of it is needed afterwards. |
| The storage of a process: its stack, and the storage of its saved state and its copy of the admitted code | From the successful start of the process until it is discarded, the time between two calls included | The process's alone. The start and the calls of the interpreter on that process write it, and nothing else does, in a call or between calls. Anything else only reads it: the functions that report the saved state, and a test that compares the storage byte for byte. |
| The bytes that a view of the process can reach | The life of the process | Not written by anyone in that time, and readable for the whole count that the process was given ([GET8](#get8)) |

Writable storage overlaps nothing else that is lent at the same time: the scratch memory during its call, and the storage of each process for the life of that process, are disjoint from each other, from the code, from the storage of every other process and from the bytes of every byte object. The read-only loans may overlap one another.

**The time between calls is part of the loan.** The interpreter relies on the saved PC, the frame, the region marks and the ended status without checking any of them again, because admission and its own steps are the only things that produced them. A caller that used the storage between two calls would break that. Take `0100 0007 0700`, which is `LI r0,7` and `HALT r0`: a call with one fuel stops at PC 2 with 7 in slot 0; if the caller clears slot 0 before the next call, the process halts with 0. A changed PC or mark depth is worse, since the interpreter then runs from a state that no admitted program reaches. The process is an opaque type outside the interpreter's module, so a caller has no field to assign and reads the saved state through functions; what it can still do, as owner of the memory, is overwrite it, and that is the obligation.

**Who can break a loan.** Only the caller: the test in M1, the host on a device. No admitted program can. A step writes slots of its own frame and the region state of its own process, both inside the storage of that process, which is disjoint from the code. The loans are therefore obligations of trusted code, like the arenas a host supplies (design section 14), and the trust model of design section 3 places the host inside the boundary. Nothing checks them. On a device the loader accepts execute-in-place storage only with integrity guarantees (design section 10). Which engine rule keeps an arena from overlapping an image, an image from being replaced while a process of it exists, and the storage of a process from being reused before the process is discarded, is G2's and G8a's.

*Rejected:* copying the code at admission. It would double the RAM of every image and give up execution in place, to defend against the one party that is trusted. *Rejected:* a test in admission that the scratch memory does not overlap the code. It catches one way of breaking one loan, at one moment, and says nothing about a write a moment later; comparing addresses of unrelated objects is also outside what C defines. *Rejected:* a second representation of code that the interpreter would run, built by admission in its own storage. It is the copy again, with a format to specify.

### Frames and slots

**Frame extent.** A function declares the number of its last slot, 0 to 255, in its word of the function table. Its frame is exactly those slots, numbered from zero, so a frame has 1 to 256 slots and no word can state another count (G3). Narrow forms reach slots 0 to 15 and `WIDE` reaches all 256. The interpreter never checks a slot index: admission refuses an operand outside the frame.

**Initial values.** The frame stack of a process is all zero when the process starts, outside its argument words (G3). The frame of the entry function therefore holds its arguments from slot 0 upward and zero in every other slot. A slot is a 32-bit word, and every instruction of the slice has an outcome for every value of the slots it reads, so zero needs no meaning beyond being a word. M1 starts a process with no arguments, and every slot is zero.

*Rejected:* leaving the slots as the memory held them. The outcome of a program that reads before it writes would depend on what the memory held before, which breaks statement 3 and can show one process the remains of another. *Rejected:* having the verifier prove that every slot is written before it is read. That is the dataflow analysis of the typed verifier (design section 18, later work), and hand-assembled tests would still need defined values.

**Unit numbering.** Code units are numbered consecutively from zero from the start of the code section. A PC is a count of code units and is never negative. In C the code is a run of bytes and their count, read two at a time from its start, so a gap or a negative position cannot be written.

**Functions.** The functions tile the code section: each has at least one unit, and its code runs to the entry of the next (G3). Admission is applied to each function with its own code and its own frame, so "the code" in the rules below is the code of one function. M1's programs are one function at entry 0, whose code is the whole code section.

**Operand spans.** An operand names the first slot of its value. A u32 operand spans one slot. The view operand of `GET8` spans three: owner, bit offset and bit length. Admission refuses an operand any of whose slots is outside the frame, as `slot_out_of_frame`. The number of slots each operand names is a fact of the opcode table. With 256 slots, the greatest base of a view is 253.

No rule forbids a destination inside a source's span. A destination is written only after all sources are read (design section 9), so `GET8 r1,r0,0` is well defined. No instruction of the slice moves a run of words; G3 defines such a move by its result.

### The start of a process in M1

G3 defines how a process starts: from an admitted class, with the PC at the entry of the entry function, on a stack that is zero outside the argument words. A class is admitted only if its entry frame holds its arguments and fits its stack. M1 has no class table and no descriptor, so it applies the rule where the process is made.

The start takes admitted code, the number of the entry function, the storage of the process, which is its stack of *W* words and storage for its saved state and its copy of the admitted code, the scratch size as a number, and at most one test byte object ([GET8](#get8)). It gives a ready process or one refusal.

**What a process starts with.** Those five arguments and the count of region marks are what the process starts with (statement 2 of [The construction](#the-construction)). The start copies or binds each into the process, and none changes afterwards. M1 has no engine configuration, so the count of marks is not an argument: every process of M1 has sixteen, the constant `region_marks` that `spec/isa` states and the generated header carries. The configuration value that takes its place is G2's.

| Refused when | Rule | The failure it prevents |
|---|---|---|
| The entry function is not a function of the code | `entry_function_missing` | A read past the function table. Code with no function has no process: it is admitted, and every start from it is refused by this rule. |
| The frame of the entry function has more slots than *W* | `entry_frame_exceeds_stack` (G3) | A slot outside the storage of the process |

The two rules are the start's own. They are not instruction rules: no instruction is at fault, and they name no place, because the request states the entry function and the stack itself ([What a refusal names](#what-a-refusal-names)). Until a class exists, the start and its test are their only readers, so they are a plain C enumeration and no row of the specification's `reason`. *Rejected:* `function_id_out_of_range` for the first, the name G3 gives the operand of a `CALL` that names no function. That rule enters the instruction rules with M4.2, so M1's start would report a reason from a domain that does not hold it yet, and a refusal of an instruction and a refusal of a start would share a name.

A process that has started has no region open, a bump offset of zero, a ceiling equal to the scratch size, and every word of its stack zero. The start clears the stack itself, because M1 has no engine to do it; where the engine does it is G2's and G6's (G3, "The work before the first instruction"). M1 gives the scratch size as a number and needs no memory behind it. The storage of a process is two loans: an array of *W* words for the stack, and storage for the saved state and the copy of the admitted code, whose size and alignment the interface fixes. Neither can be too small: the type of the second fixes its size, and *W* is the caller's statement of the length of the first, an obligation like the byte counts of the sections.

The test descriptor of M2.4 takes the place of these arguments. It is the first thing that can give a process argument words, so G3's second rule on the entry frame, `entry_arguments_exceed_frame`, lands with it ([When a rule lands](#when-a-rule-lands)). The wording of the first rule for a class is G8a's.

## Admission

Admission is a function from a role, a function table and a code section to admitted code or one refusal. The function table and the code section are each a run of bytes with its count ([What admitted code is](#what-admitted-code-is)); their layout and the three rules on their form are G3's (design section 10). Admission's only working memory is the instruction-start map, in the scratch memory that the caller passes. It leaves nothing behind when it refuses.

**An error of the call comes before any verdict.** Admission first compares the scratch memory with the map that the code section needs, one bit for each whole unit of its byte count, and it reads no byte of the input before that test has passed. With too little scratch the answer says nothing about the input. With enough, the verdict is a function of the input alone, and the caller can compute the need from the byte count before it calls.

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

These nine are the rules of the slice. No rule concerns a function as a whole: G3's function word and its tiling leave nothing for a rule on the slot count or on empty code to refuse. The call family adds two rules, in the change of M4.2 that makes its instructions executable: `word_count_out_of_range` before `slot_out_of_frame`, and `function_id_out_of_range` after `shift_amount_not_below_32`.

Bounds are checked by subtraction. A PC and a count of code units fit in 32 bits, and a branch target is computed in a wider signed type, so it cannot wrap.

What admitted code guarantees to the interpreter: the PC is always an instruction start; the instruction there is in the table; all its operand slots are in the frame; a `SHR` amount is below 32; after any instruction but `HALT` there is a next instruction of the same function.

**What M1 builds of G3's part.** Admission has G3's interface from the first commit: it takes the function table and the code section as bytes, applies G3's three rules on their form in full, and admits the functions in order. The three are `code_section_size` (an odd count of bytes, or more than 2²⁴ units), `function_table_size` (a count of bytes that is not a multiple of four, or more than 65,536 words) and `functions_do_not_tile`. *Rejected:* an admission for M1 that takes one function's units and a slot count. Runnable code would have a second constructor to remove later, and a table of two words would need a refusal that exists only until M4.

### What a refusal names

A refusal names a rule and the place the rule is about. The rule fixes which kind of place that is, so a refusal never carries a PC that it does not have, and PC 0 always means the instruction at PC 0.

| Rules | The place | Example |
|---|---|---|
| `code_section_size`, `function_table_size` | The section, which the rule itself names | A function table of five bytes |
| `functions_do_not_tile` | The first function whose entry breaks the tiling. None when there is code and no function. | Two equal entries: function 1. One word over no code: function 0. |
| The nine instruction rules, and the two of the call family | The function and the PC of the instruction, which is its prefix when it has one | `0310` with a last slot of 0: function 0, PC 0 |
| The start's two rules | None. The request states the entry function and the stack. | Entry function 1 of code with one function |

G3 owns the three rules on form and says that they name "the rule and, where there is one, the function". M1.1 needs one definition of that function, so that its vectors and every later decoder agree. This note proposes it and G3 states it: the entries are tested in the order of the table, entry 0 against zero, every later entry against the one before it, and each against the count of code units, and the function named is the first that fails. Entries 0, 5 and 3 over four units therefore name function 1, whose entry is not below the count.

The three kinds of rule are three closed sets. An instruction rule is a row of the specification's `reason`, with its pass and its place in the order. The rules on form are G3's and are rows of `spec/image` when that specification holds them. The start's rules are its own ([The start of a process in M1](#the-start-of-a-process-in-m1)). No value of one set can be reported where another is expected.

### When a rule lands

The interpreter trusts admission and repeats none of its checks. A step that exists in a tree where one of its admission rules does not is therefore a step that runs on unchecked input. With `CALL` executable and `function_id_out_of_range` missing, the one-function image `2000 0001 2200` (`CALL r0,1`, `RET 0,0`, in G3's proposed encoding) reads a function word past the table. With `word_count_out_of_range` missing, a `TAILCALL` that moves 14 words from slot 1 costs 3 + 14 = 17 fuel by G3's costs, above `MAXSTEP`, and the engine's progress argument fails.

So an instruction becomes executable in one change. That change holds its row in the opcode table, its step, every admission rule the step relies on with a forbidden sample for each, and through the generated table its decoding, assembly and disassembly. The same holds for anything else that widens what a process can be started with.

| What becomes possible | The rules that land in the same change | Plan item |
|---|---|---|
| Running the sixteen instructions | The nine instruction rules and G3's three rules on form. Admission is built first, and the interpreter accepts nothing else. | M1.1, then M1.2 |
| Starting a process on a stack of a given size | `entry_function_missing`, `entry_frame_exceeds_stack` | M1.2 |
| Starting a process with argument words | `entry_arguments_exceed_frame` | M2.4, with the test descriptor |
| Running `CALL`, `TAILCALL` and `RET` | `word_count_out_of_range`, `function_id_out_of_range` | M4.2 |
| Verifying a whole image from the command line, and from `smlmc` | None. No rule appears here for the first time. | M4.7 |

G3's plan wording already places the two rules of the entry frame with the test descriptor of M2.4. It gives M4.7 "the five rules of this note", the two of the call family among them, and the plan's M4.2 names no admission rule. That wording is G3's and the plan's to change; this note states the obligation and lists it under [Plan wording](#plan-wording).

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

The region state of a process is a bump offset, a ceiling and a stack of region marks. A process starts with no region open, a bump offset of zero and a ceiling equal to its scratch reservation. The number of marks is an engine configuration value, 16 in the RAM envelope of design section 16, and part of what a process starts with. M1 fixes it at 16 for every process ([The start of a process in M1](#the-start-of-a-process-in-m1)). The marks belong to the process and not to a frame (G3).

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

**The tests are of one load, not of the view.** Nothing in `GET8` asks whether the view as a whole lies inside its owner, or whether its length is a whole number of bytes. Two different statements are involved, and they have different owners.

| Statement | Who keeps it | For which programs |
|---|---|---|
| A view lies inside its owner, and a `bytes` value has an offset and a length that are multiples of eight | The compiler: every operation that makes a view keeps it (design section 7). A typed verifier would check it (design section 18, later work). | Compiled programs |
| Each load reads a byte that the owner lookup returned for this process | The interpreter, by the three tests | Every admitted program |

A hand-assembled program can break the first, and the second then decides each read by itself. Over the four bytes 11 22 33 44, a view of 40 bits at offset 0 reads byte 0 as 11 hex and byte 3 as 44 hex, and faults at byte 4. A view of 12 bits reads byte 0 and faults at byte 1, because 16 is more than 12: the length need not be a multiple of eight for the bytes it covers to be read.

Design section 7 ("Two bounds") and the G9 note say that a view which does not lie inside its owner faults with `Bounds`. Read as a rule on the view, that sentence gives byte 0 of the 40-bit view a second outcome, and an interpreter written from it would refuse a read that the vectors of this note require to succeed (G1R2 finding H4). The per-load rule is the one this gate fixes. G9 owns the text of section 7: it states the storage test as a test of each load, says that the fit of a view in its owner is the compiler's invariant, and names separately any operation that has to validate a whole view.

**What the lookup lets a process read.** The interpreter reaches the bytes of an owner only through one function. It takes the process and an owner word, and it gives the bytes that this process may read through that word, with their count, or nothing.

- It belongs to the process. An owner word has no meaning outside its process: the same word in two processes denotes two unrelated runs of bytes, or none. A lookup that only recognized a valid object anywhere in the engine would let one process read another's.
- What it gives is initialized, readable, and no more than the process was given. If a process is given part of a buffer, the lookup gives that part, and the third test is made against its count. A view cannot widen it by claiming a greater length.
- It gives nothing for null and for any other word that denotes no bytes of the process.
- The bytes do not change while the process can read them. Statement 3 rests on this.

The slice has no typed verifier, so a hand-assembled program can build any word in an owner slot: `LI` gives sixteen bits, `ADD` of a slot to itself shifts them left, and `OR` combines. Whatever the three slots hold, `GET8` reads a byte that the function returned or faults. The view of three zero slots has no byte, because its length is zero.

**What M1 builds behind that function.** There are no objects until G4 and M5. In M1 a test may give a process one byte object when it starts the process: a nonzero owner word of the test's choosing, its bytes and their count. The object is bound to that process for its whole life, and its bytes are readable for the whole count, are not written in that time and overlap no writable storage ([Storage](#storage)). The function returns those bytes for that word in that process, and nothing for any other word or any other process. This is a stopgap behind an interface the design owns. It promises what the M1 tests check: the bytes of the listed owner, nothing for any other word, no read outside the listed bytes, and nothing from another process's object.

What the lookup must do for real objects, for a buffer on loan and for bytes that a driver fills is not decided by this fixture. The obligations above go to G4, G7b and G9 with it; see [What other gates own](#what-other-gates-own).

**An offset that is not a multiple of eight.** `GET8` reads a byte view, and the instruction still needs an outcome for every input. Returning the byte at offset / 8 rounded down would be a wrong value presented as right, and reading eight bits across two bytes would fix a bit order that belongs to G9. *Decision:* such a view has no byte k, so `Bounds`.

### YIELD and HALT

`YIELD` is described [above](#yield). `HALT A` is charged, ends the process with the PC at the `HALT`, and the result carries the value of slot A. It is refused in code admitted for an app.

## Concurrency and failure

The interpreter, admission and the start are single-threaded functions of their arguments. Nothing in an interrupt handler or on another core reads or writes a process, and the stop flag belongs to the engine, which looks at it between calls.

| Failure | Result | What is left behind |
|---|---|---|
| The input breaks a rule | A refusal: the rule and its place | Nothing. No admitted code exists. |
| The scratch memory is smaller than the instruction-start map | An error that is not a verdict on the code, given before any byte of the input is read | Nothing |
| The entry function is missing, or its frame does not fit the stack | A refusal of the start | Nothing. No process exists. |
| A step cannot commit | The faulted result | The process has ended at the instruction, with the step's cost charged and no other change |
| A call on a process that has ended | The result of the end | Nothing changes and nothing is spent |

There is no other failure. The interpreter allocates nothing, calls nothing outside the process, and cannot be handed code that was not admitted. A caller that breaks a loan of [Storage](#storage) is outside the contract, and nothing here detects it.

## Costs

The contract fixes fuel, and fuel is counted. What a step costs in machine instructions is measured, not stated here.

| Operation | Cost | Counted by |
|---|---|---|
| A step that runs | Its cost in the opcode table, in fuel, taken before any effect. It checks nothing that admission established. | Single step, in [Tests M1 derives](#tests-m1-derives): the need that each call reports equals the table cost of the instruction at the saved PC, and the call spends exactly that |
| A call that runs nothing, because its quantum is below the pending cost | No fuel and no change to the process. It reads the pending instruction far enough to know its cost. | Nothing happens without fuel: the storage of the process is byte-identical. That shows no change. It does not show that nothing was stored, and the contract does not promise that. |
| Admission | One bit of scratch for each unit of the code | Scratch too small: one byte less than the map needs is the error, and exactly enough admits |

Neither the interpreter nor admission allocates, and neither copies code: the runtime is freestanding and has no allocator to call ([C style](../c-style.md)). The one copy is the start's, of the admitted-code value into the process. A code unit is read from its two bytes each time it is needed; what that costs in machine instructions is part of the measurement below.

**The cost of a step is a constant of the generated step.** The generator emits each step with its table cost compiled in, so the fuel check is a subtraction and a branch to one shared path that returns out of fuel, and the interpreter looks nothing up (FS section 8; tracker item `fuel_check_fast_path_cost`, which measures it with `bench/fuel_overhead` and the disassembly of the dispatch loop). The contract does not change: "the cost of the instruction at the PC" in the listing is that constant, and the fuel needed that a call reports is the same value. An implementation that charges several steps at once is conformant exactly when every row of [One call](#one-call) holds, which the tests check through fuel and state. The number of dispatches a call makes is not observable and is not part of the contract.

## Changes to spec/isa

One item, `isa_spec_lags_g1`, aligns `spec/isa` with this note and with what G3 changes in it, in one pass, once both notes are accepted. It changes `isa.dl`, the cases, the test file and the README. Relation and constraint names are proposals. The facts, the findings and the rows that tests and generators read are the requirement.

### What was built and run

The proposal exists as a complete rules file and was run with the Strata in `tools/strata`, on scratch copies outside the tree. It covers the table, admission function by function, all sixteen instructions and the schedules of [A finite run](#a-finite-run). Every vector of this note comes from it, and so does the last column of every table of this section. One check of fifteen processes of thirteen programs under twenty-seven schedules takes about one second.

The scratch files are not in the tree, and nothing below depends on them. This section states what the aligned specification must hold: the facts, the keys and the coverage of each relation, the findings of each broken variant, and the rows of each case. The alignment item reproduces every vector from the committed specification before M1 starts.

**Refusals are data.** A broken admission rule derives a row of `refusal`, and no constraint reports it. A refused program is then a database with no finding, so `check!` returns its model (Strata R54), and a test or a generator reads `refusal`, `first_refusal` and `admitted` from it as it reads any row. A finding always means a defect of the specification or of a case, and never an admission decision.

End to end, on the golden program cut after unit 8:

| Step | Result |
|---|---|
| `check` of the case with units 9 and 10 removed | No finding |
| `check!` | Returns the model |
| `refusal` rows of the program | `truncated_instruction`, first pass, PC 8; `runs_off_end`, second pass, PC 8 |
| `first_refusal` | `truncated_instruction` at PC 8, function 0 |
| `admitted`, and `point` and `call` for a process of the program | No row |
| The vector a generator writes from that row, the units and the function's entry and last slot, with C names of the prototype's choosing | `{ "golden_cut_8", SMLM_ROLE_TEST, { { 0, 2 } }, { 0x0100, 0x0003, 0x0110, 0x0000, 0x0120, 0x0001, 0x0310, 0x0402, 0x0500 }, SMLM_REFUSAL_TRUNCATED_INSTRUCTION, 8 },` |
| The seed: the program cut after unit 9 | One `refusal` row and the `first_refusal` `runs_off_end` at PC 8 |

*Rejected:* reporting each refusal through a constraint. `check!` raises `Rejected` for exactly the databases that the vectors come from (G1R finding H4). *Rejected:* keeping the constraint and reading `first_refusal` from the rows that its violation matched (Strata R48). The row would exist in two forms, a refused program whose first refusal failed to derive would report nothing, and every negative test would assert a finding where it means a decision.

**A malformed case reaches nothing.** A gap in the units is a finding, and a database with a finding has no model. No row of it, `admitted` included, can reach a test or a vector. That settles G1R finding M2 without a rule: the property that made refusals unreadable is the one that keeps malformed input out. The same discipline covers every other fact a case states: a process, a byte object and a schedule ([The run](#the-run), items 11 and 19).

**A rule for an instruction outside the table does not build.** `opcode` is a closed domain, so a rule in `isa.dl` that names `CALL` is a `ProgramError` until a rules source states the row (Strata R62). The rules of a family therefore enter with its rows, which is why the call family is not part of this pass ([What waits for M4.2](#what-waits-for-m42)).

### The table

1. **`sem` covers all sixteen instructions and is `one per mnemonic`.** Rows for `YIELD` (a flow of its own, `:yield`, no write), `ENTER` and `LEAVE` (`:seq`, no write) and `GET8` (`:seq`, writes A). An opcode row without a `sem` row is then a `Missing` finding, which is the specification's form of the interpreter having a step for every row. Each of the six table cases adds a `sem` row for every opcode row it adds, two in `test_only_misplaced`, and keeps its complete findings; `opcode_wide` keeps both of its two.
2. **What a flow does is two columns of `flow`.** `falls_through` says that the next instruction in the code can follow, and it is 0 for `:jump` and `:halt`. `continues` says that the call goes on after the step, and it is 0 for `:halt` and `:yield`. The relation `terminator`, which names 0x06 and 0x07, is deleted. The generators read `falls_through`, so the README's sentence that `sem` is no generator input changes. The call family adds flows as rows.
3. **The slots an operand names are columns of `form`.** `uses_a` and `uses_b`, which are 0 or 1, become `slots_a` and `slots_b`: 0 for no operand, 1 for a word, 3 for a view. `GET8` takes a form of its own. `unused_field_nonzero` and `slot_out_of_frame` read the same two columns, and no relation lists exceptions.
4. **Constants in place of literals.** `ADD` and `SUB` use `u32_modulus`, `code_byte` uses `code_unit_bytes`, and the decoder uses `narrow_slots` and `wide_prefix`. The `SHR` check names its instruction by mnemonic and compares with `slot_bits` (32). `region_marks` is 16. No constant states the greatest frame: the last slot is typed 0 to 255.
5. **Four closed domains.** `fault` holds `:bounds` and `:region_limit`. `reason` holds the nine rules of [the table above](#the-rules), each with its pass and its place in the order, and no other rule ([What a refusal names](#what-a-refusal-names)). `kind` holds the four results of a call, each with whether the process is ready afterwards. `status` holds what a process can be between calls: ready, halted or faulted. The generators emit them as C and OCaml enumerations, so each name is stated once.
6. **The instruction word as facts.** The positions and widths of the opcode byte and the two nibbles become facts that the decoder rules and the generators read (tracker item `isa_word_layout_not_facts`), in the same pass. This item and the six table cases were not part of the run described above.

### Programs and admission

7. **A program is its functions.** `function` gives each its number and its last slot, typed 0 to 255, and `code` gives each function its own units, numbered from zero. Entries, PCs and the range of each function are derived. A table that does not tile cannot be stated, a function with no unit is a `Missing` finding, and a position before zero is a `Misfit`. A gap in the units or in the function numbers is a constraint, as `unit_gap` is. The existing cases become one function each; `wide_ok` declares a last slot of 36, which its `ADD r19,r36` needs.
8. **The decoder works function by function and names an instruction by its start.** One relation gives the instruction word of the instruction that starts at a PC, with or without a prefix, and every later relation is keyed by that PC. The end of the code is the end of the function.
9. **Refusal is a relation.** `breach(prog, fn, pc, reason)` has one rule or two for each row of the rule table. `refusal` adds the pass and the place in the order from `reason`. `first_refusal` is `lone per prog` and takes the least refusal by four `min` folds in one rule: function, then pass, then PC, then place. `admitted(prog)` holds for a program with no refusal.
10. **The rules follow the design table.** `prefix_without_instruction` joins `truncated_instruction`. `double_prefix` goes, and `undefined_opcode` loses its exception for the prefix byte after a prefix. `branch_between_prefix_and_instruction` goes, and `branch_target_not_start` loses its exception for the word after a prefix. `reserved_a_nonzero` and `reserved_b_nonzero` share the reason `unused_field_nonzero`. `slot_out_of_frame` is added. There is no rule for a slot count or for empty code.

### The run

The run is built in two layers. The lower one derives the run of a process that is never interrupted, once, with no schedule in it. The upper one applies a schedule to that run, and is the listing of design section 9 over fuel counts. A state that depends on the schedule cannot be derived, because no state is derived under a schedule: statement 3 of [The construction](#the-construction) is how the model is built, and not a declaration that it checks.

11. **A case states its processes.** `process` gives a process its program, its entry function and its scratch size. Its entry is a function of its program by the declaration, so a process with no entry is a `Dangling` finding and not a run. A process has at most one `object`, with an owner word typed from 1 to 2³² − 1, and the object's bytes by index: one value for each index, each under its object, with no gap, which is a constraint as `unit_gap` is. The count of marks is the constant `region_marks`. Only a process of an admitted program runs; a process of a refused program has no row of the run and no finding.
12. **The run of a process is derived once.** A *point* is a fuel count at which the process has a state: zero, and the count after every paid step, a faulting one included. `point` gives the PC and the status at a point and is `lone per` process and fuel count. The status is `:ready`, `:halted` or `:faulted`, so two points with the same PC, slots and region state still differ when one is ready and the other has ended. A fault ends the run at a point of its own, one cost after the point it was paid at, with the PC at the instruction. The run stops at the fuel bound.
13. **One pending step for every ready point.** `step` is `one per` ready point: the PC, the instruction and its cost. A ready point with no instruction at its PC is a `Missing` finding.
14. **One outcome for every paid step.** `outcome` is `one per` paid step, with the values commit and fault. The rules for the two are written apart, because Strata has no negation inside a recursion, and the declaration is what says that exactly one applies.
15. **One value for every slot at every point.** `slot` is `one per` point and slot of the entry function's frame, each zero at the start and each unchanged by a fault. A destination that a rule fails to produce is then a `Missing` finding, whether or not the program reads it again. `slot_index` over `narrow_slots` is deleted.
16. **Region state at every point.** `region` gives the depth and the ceiling and is `one per` point, the point after a fault included. `mark` gives the ceiling that a mark saved and is `one per` point and live level, the levels from 1 to the depth. The bump offset is zero at every point of the slice and has no column; it gains one with the first instruction that allocates.
17. **One payload for every end.** `halt_value` is `one per` process that has a halted point, and `fault_name` is `one per` process that has a faulted point. A rule that fails to produce the value of a `HALT` is then a `Missing` finding.
18. **`GET8`** has the three tests, and the third is the presence of the byte in the object that this process holds under that owner word.
19. **A schedule is a finite sequence of quanta**, numbered from 1 with no gap and one size for each index, each size typed from zero. Two bounds are named: the sum of a schedule's quanta is at most the fuel bound, and their count is at most the call bound. No run can then pass either bound, and neither is a reason for anything: a run stops because its quanta ran out, or its process ended. The schedules are the empty one, the stated ones of [A finite run](#a-finite-run), one quantum of the whole fuel bound, and for each size g from 1 to 16 as many quanta of g as fit both bounds. A stated schedule above a bound, or with a gap, is a constraint.
20. **A call is the listing, applied to the run.** A call begins with exactly its quantum, at the point where the call before it stopped. An ended point returns its end. A pending step that costs more than what is left returns out of fuel. Otherwise the cost is taken and the call moves to the next point, where it ends if the step faulted, halted or yielded. `call(proc, sched, index, kind, left, needed, spent)` is `one per` run and quantum. Its `spent` names the saved state after the call, which is the point at that fuel count and is not copied into the row. `final` is `one per` run: the count of calls and the fuel spent after the last, which for the empty schedule is no call and zero. A run that stalls is a `Missing` finding. The relations `stop`, `mstate` and `mslot`, the `outcome` that holds one result for a schedule, and the pairwise constraints `partition_dependent_result` and `partition_dependent_fuel`, with the comparisons of every pair of schedules that they cost, are replaced by these.
21. **Fuel in a call.** `left` is typed from zero, so a negative remainder is a `Misfit`. One constraint, `spent_is_not_fuel_paid`, says that after every call the fuel the process has spent equals the sum, over the calls so far, of the quantum less the fuel left. It forbids keeping fuel between calls, paying a step with less than its cost, and starting a call anywhere but where the last one stopped. No constraint restates `needed > left`: the rule for out of fuel is that comparison.

What the aligned specification must keep, whatever the relations are called:

| Information | Key | Coverage |
|---|---|---|
| PC and status | Process and fuel spent | At most one; one at zero and one after every paid step |
| Pending step | Process and fuel spent | Exactly one for every ready point |
| Outcome of a paid step | Process and fuel before the step | Exactly one |
| Slot value | Process, fuel spent and slot | Exactly one for every point and every slot of the frame |
| Depth and ceiling | Process and fuel spent | Exactly one for every point |
| What a mark saved | Process, fuel spent and level | Exactly one for every point and every live level |
| Halt value; fault name | Process | Exactly one for every process that ends that way |
| Result of a call | Process, schedule and index | Exactly one for every quantum |
| State after the last call | Process and schedule | Exactly one for every run |

*Rejected:* running the listing under every schedule, with every slot and mark derived again for each, and declaring afterwards that the schedules agree. The declarations of that form need a key for every part of the state, a point for the fault, and a completeness check for each schedule before the schedules are merged, so that a row missing under one is not supplied by another (G1R2 finding H2). Deriving the run once needs none of them, derives 256 slots for each point once in place of once for each schedule, and leaves the schedules with integers only. What compares the interpreter under every schedule with the one run is the M1 test "Specification runs", on the C code, where a state that depends on the schedule can actually occur. *Rejected:* `left_above_quantum`, a constraint that a call leaves no more than its quantum. A defect that carries one fuel from a call into the next and still returns balances inside their quanta passes it (G1R2 finding M4).

### Broken variants

Each declaration and constraint of the run fires on at least one variant, and each variant's test asserts its complete findings by equality. Every variant below was run, and the last column is what the run reported. Strata does not evaluate a relation or a constraint that depends on a relation with a finding (R50), so a variant reports its own finding and not the ones that would follow from it downstream.

| Variant (a patch of `isa.dl`) | Program | Findings |
|---|---|---|
| The write rule of `MOV` removed | `LI r1,7`, `MOV r0,r1`, `HALT r1` | `Missing` on `slot`, for slot 0 at 2 and at 3 fuel, and nothing else. This is the unread destination of G1R finding M3. |
| The `sem` row of `LEAVE` removed | The table alone | `Missing` on `sem` |
| The fuel left by a call is added to the next quantum | `enter_first` | `spent_is_not_fuel_paid`, and nothing else |
| `ENTER` takes one fuel less than its cost from the fuel left | `enter_first` | `spent_is_not_fuel_paid`, and nothing else. Every fuel left is within its quantum. |
| A call starts one fuel past where the last one stopped | Three `NOP`s and a `HALT` | `Missing` on `call`: the run stalls at a fuel count with no point |
| A call with a quantum of zero has no result | `yield` | `Missing` on `call` |
| A step runs when it costs one more than what is left | `enter_first` | `Misfit` on `left`, with `Duplicate` on `call` |
| `LEAVE` with no region open also commits | `leave_unopened` | `Duplicate` on `outcome` and on `point` |
| A `JNZ` on a zero slot is also taken | `JNZ r0,+1`, `NOP`, `HALT r0` | `Duplicate` on `point`, with what follows from it in the same recursion |
| A taken `JNZ` lands one unit too far | `LI r0,1`, `JNZ r0,+0`, `LI r0,7`, `HALT r0` | `Missing` on `step` at 2 fuel, and nothing else |
| The region rule of `LEAVE` removed | `enter_first` | `Missing` on `region` at 4 and at 5 fuel, and nothing else |
| The mark at level 1 is not kept across a step | `ENTER 64`, `NOP`, `LEAVE`, `HALT r0` | `Missing` on `mark` at 3 fuel and level 1, and on `region` after the `LEAVE` |
| The rule for the halt value removed | `enter_first` | `Missing` on `halt_value`, and nothing else |
| The rule for the fault name removed | `leave_unopened` | `Missing` on `fault_name`, and nothing else |
| The slots of the point after a fault are not carried | `leave_unopened` | `Missing` on `slot` at 2 fuel, and nothing else. This is the point of a paid fault. |
| The rule for `final` under the empty schedule removed | `enter_first` | `Missing` on `final` for that schedule, and nothing else |

A malformed case is a finding and has no model. Each of these was run as an addition to the cases:

| Malformed input | Finding |
|---|---|
| An object with bytes at index 0 and 2 and none at 1 | `byte_gap` |
| Two objects for one process | `Duplicate` on `object` |
| A byte of a process that has no object | `Dangling` on the byte |
| An owner word of zero | `Misfit` on the owner |
| Two quanta of one schedule with the same index | `Duplicate` on `quantum` |
| A schedule of sixty-five quanta of zero | `schedule_above_call_bound` |
| A process whose entry is not a function of its program | `Dangling` on the process |

The existing test of the variant that starts a call in the wrong place uses `assert_includes`, and takes its complete list in this pass.

### Cases

Valid programs, each one function and one process from function 0 with no object unless said otherwise, each asserting its complete `call` rows for the schedules it names, its points with their PC and status, its end with the payload, and its slots and region state by fuel spent.

| Case | Units | Shows |
|---|---|---|
| `golden`, `alu`, `wide_ok`, `jump_forward_after_jmp` | Unchanged | `golden` halts with 6 after 13; `alu` with 7 after 10; `wide_ok` with 1 after 4. `jump_forward_after_jmp` never ends: every call is out of fuel with 1 needed and nothing left, and from 1 fuel on every point is ready at PC 2 with the same slots. |
| `enter_first` | `0900 0040 0A00 0700`, last slot 0 | The rows of [A finite run](#a-finite-run) |
| `yield` | `0100 0007 0800 0700`, last slot 0 | The six schedules of [A finite run](#a-finite-run). Under one quantum of the whole bound it yields with 62 left and is ready at PC 3. |
| `zero_view` | `0B01 0000 0700`, last slot 3 | `Bounds` at PC 0 after 2. The points are ready at 0 fuel and faulted at 2, both at PC 0, and the four slots are zero at both. |
| `regions` | `0900 0040 0900 0010 0900 0080 0A00 0A00 0A00 0700`, last slot 0, scratch 256 | Depth and ceiling after each step: (1, 64), (2, 16), (3, 16), (2, 16), (1, 64), (0, 256). After the third `ENTER` the marks at levels 1, 2 and 3 hold the ceilings 256, 64 and 16. Halts with 0 after 13. |
| `region_marks_full` | `0900 0001` seventeen times, then `0700` | `RegionLimit` at PC 32 after 34, with depth 16 and sixteen marks before it and at the faulted point. With sixteen `ENTER`s it halts with 0 after 33. |
| `leave_unopened` | `0A00 0700`, last slot 0 | `RegionLimit` at PC 0 after 2; under a quantum of 1, out of fuel with 2 needed |
| `get8` | `0110 0007 0120 0000 0130 0020 0B01 0000 0B41 0003 0304 0700`, last slot 4; owner word 7 with bytes 11 22 33 44 | `LI r1,7`, `LI r2,0`, `LI r3,32`, `GET8 r0,r1,0`, `GET8 r4,r1,3`, `ADD r0,r4`, `HALT r0`: halts with 55 hex after 9. Two more processes of the same program: one with the bytes 01 02 03 04 under the same owner word 7 halts with 5; one with no object faults with `Bounds` at PC 6 after 5. |
| `wide_frame` | `FFF0 01F0 0005 FFCF 028F FF1C 0308 FF10 0500 0001 0000 FF10 0700`, last slot 255 | `LI r255,5`, `MOV r200,r255`, `ADD r16,r200`, `JNZ r16,+1`, a `NOP` that is skipped, `HALT r16`: starts at 0, 3, 5, 7, 10 and 11; halts with 5 after 5 |
| `two` | Function 0, last slot 0: `0100 0009 0700`. Function 1, last slot 1: `0211 0600 FFFD`. | Function 1 is the units 3 to 5. Starts at 0, 2, 3 and 4. Two processes. The one from function 0 halts with 9 after 2. The one from function 1 never ends: its points alternate between PC 3 and PC 4 with both slots zero, and under one quantum of the whole bound it is out of fuel with 1 needed after 64. |

Edits of `get8`, each one or two units, each asserting its end:

| Edit | Outcome |
|---|---|
| Unit 9 becomes 4: byte 4 of a four-byte owner | `Bounds` at PC 8 after 7 |
| Unit 3 becomes 4: an offset of 4 bits | `Bounds` at PC 6 after 5 |
| Unit 1 becomes 8: an owner word that denotes nothing | `Bounds` at PC 6 after 5 |
| Unit 5 becomes 28 hex: a view of 40 bits | Halts with 55 hex after 9. With unit 9 also 4: `Bounds` at PC 8 after 7. |
| Unit 5 becomes 18 hex: a view of 24 bits | `Bounds` at PC 8 after 7 |
| Unit 3 becomes 8: the view starts at byte 1 | The first read gives 22 hex; the second is `Bounds` at PC 8 after 7 |
| Unit 5 becomes 8 and unit 9 becomes 0: a view of one byte | Halts with 22 hex after 9 |
| Unit 5 becomes 12 and unit 9 becomes 1: a view of 12 bits, which is not a whole number of bytes | The first read gives 11 hex; the second is `Bounds` at PC 8 after 7, because 16 is more than 12 |
| Unit 5 becomes 12 and unit 9 becomes 0 | Both reads give 11 hex. Halts with 22 hex after 9. |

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
| G3's vector of two functions with a last slot of 0: function 0 is `0000`, a `NOP` alone, and function 1 is `FE00` | None | `runs_off_end` at PC 0, in function 0. Its other refusal is `undefined_opcode` at PC 1, in function 1: the second pass of function 0 comes before the first pass of function 1. |
| The same | Function 0 becomes `0000 0700` | `undefined_opcode` at PC 2, in function 1 |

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
| `word_count_out_of_range`, `function_id_out_of_range` | | Their rows of `reason`, at their places, with their rules and forbidden samples, in the change that adds the three rows and steps ([When a rule lands](#when-a-rule-lands)) |
| `:stack_limit`; the result *returned* | | Rows of `fault` and of `kind` |
| A class, with the two rules of the entry frame; the frame base; the stack as words | A process, with its entry function. The slots are read and written through one relation, `slot`, so the stack can go under it. | The frame base and the stack as words. The class and its two rules are needed from M2.4, whose descriptor is the first to state a stack and argument words; where the specification states them is G3's and G8a's. |
| The frame constraint and the record constraint, with their broken variants; the golden test and the vectors of G3 | | All of it |

The rows of a family enter the opcode table in the change that implements its steps (design section 20, "Decisions recorded"), and a family lands with its specification facts in the commit that first emits it. Strata gives the same order: a rule cannot name an instruction before its row is stated.

### The README

The relation table and the case table follow the changes. Open findings 2 (no semantics for four instructions), 3 (redundant prefix), 4 (wide operands in the model) and 6 (uninitialized slots) move to a list of findings closed by this gate, each with the design sentence that closes it. Finding 8 closes in part: design section 11 states that `POLL` is at least `MAXSTEP`. Findings 5 and 7 are closed and leave the open list (tracker item `spec_readmes_keep_closed_questions`). Finding 1 stays open: the slice has no collection point and no resumable instruction. The row for `spec/isa` in the table of design section 18 is rewritten in the same commit.

## Tests M1 derives

Each test has a passing case and a seeded failure that shows the check ran. A seed is an edited input, or a deliberately wrong adapter that the test puts around `interpret`, so that the check is run against something that breaks the contract. None needs an option in the runtime's sources.

**What a test observes.** The result of a call, the fuel needed, the fuel left, and the saved state: the PC, the slots, the region state and whether the process has ended. It reads the saved state through the functions that report it and never writes the storage of a process ([Storage](#storage)). Every property below is stated in those terms. A test does not observe how many times the interpreter dispatched, or whether a call stored a value that was already there.

**Bounds of the harnesses.** Every randomized test and the fuzz target bound five things independently: the input bytes, the count of code units, the size of a quantum, the count of calls, and the total fuel. Fuel spent does not bound the calls, since a call can spend nothing.

### Admission, start, assembler and disassembler (M1.1, M1.3, M1.5)

| Test | Passes when | Seeded failure |
|---|---|---|
| Valid cases | Every valid case of `spec/isa` is admitted, and its instruction starts are the specification's `start` rows | `golden` with the `JNZ` delta −5: refused |
| One rule, one sample | For each of the nine rules, a valid case with one edit is refused with exactly that rule at that PC. The vectors are generated from the `first_refusal` rows of the `spec/isa` cases. | The base case itself is admitted, so the edit is what is refused |
| First refusal | Every row of [Refusals that overlap](#refusals-that-overlap) reports the rule in its third column: `golden` cut after unit 8 reports `truncated_instruction`, not `runs_off_end` | `golden` cut after unit 9, which breaks only the later rule, reports `runs_off_end` |
| Function table | A table of one word over the golden bytes is admitted, `two` is admitted function by function with the refusal of its edit in [Cases](#cases), and no byte of table over no byte of code is admitted as code with no function | Each of these is refused with `functions_do_not_tile` and the function of [What a refusal names](#what-a-refusal-names): one word over no code (function 0), a first entry of 1 (function 0), two equal entries (function 1), an entry at the count of units (that function), code and no word (no function). A code section of 23 bytes, and one of more than 2²⁴ units, are refused with `code_section_size`; a table of five bytes, and one of more than 65,536 words, with `function_table_size`. The vectors are G3's until `spec/image` holds the rules. |
| Order over functions | G3's vector, a `NOP` alone and then a function that begins with `FE00`, is refused with `runs_off_end` at PC 0 in function 0 | Function 0 as `0000 0700`: refused with `undefined_opcode` at PC 2 in function 1 |
| Bytes at any address | The golden bytes placed at an odd address inside a larger buffer of bytes are admitted and run to 6 after 13, as they do at an even address | The same bytes with the two bytes of unit 0 swapped, `01 00`: refused with `unused_field_nonzero` at PC 0 |
| One encoding | For every admitted unit sequence, disassembling and assembling returns the same units; for every normal form, assembling and decoding returns it. Operands 0, 15, 16 and 255 in every form whose operand is one slot; view bases 15, 253 and 254. | `FF00 0310 0700` is refused with `redundant_prefix`, where `0310 0700` is admitted |
| Every first unit | All 65,536 values as the first unit, alone and after `FF11`, against the outcome that the generator computes from the table rows, independently of the C decoder | An expected table with one opcode's form changed disagrees |
| Three review inputs | The inputs of R3 section 6.2 give the outcomes in the table at the top of this note | `FF10 0700` with a last slot of 16 is admitted and halts with 0 |
| The start | A stack of exactly the frame's slots starts a process whose slots are all zero. One word less is refused with `entry_frame_exceeds_stack`. An entry function beyond the table, and entry function 0 of admitted code with no function, are refused with `entry_function_missing`. Function 1 of `two` starts and runs as the specification's process from function 1 does. | The same code with a last slot one lower starts in the smaller stack |
| Scratch too small | Admission with one byte less scratch than the instruction-start map needs returns the error, and no verdict. It returns the same error for code that breaks a rule: `0310` alone with no scratch is the error and not `runs_off_end`. | With exactly enough scratch the golden code is admitted and `0310` is refused with `runs_off_end` |
| Unchecked code does not compile | A call of the interpreter or of the start on a run of code bytes, a construction of admitted code outside admission, and an assignment to a field of a process outside the interpreter's module each fail to compile with the expected diagnostic ([negative compile test](../style.md#negative-compile-tests)) | The same calls on admitted code compile, and so does a read of the saved PC through its function |
| Fuzz | The harness decodes every input, of any length from zero. Bit 0 of the first byte is the role, set for a test and clear for an app. The second byte, capped at 32, is the count of bytes of the function table. A header byte that the input does not have reads as zero. The table is the bytes that follow, cut to those present, and the code section is every byte after it, with an odd count left odd. At most 4,096 input bytes. No crash, and no read outside the input under ASan and UBSan. Admitted code is then started at function 0 on a stack of exactly its frame. Code with no function is refused by the start with `entry_function_missing`, and the harness is done with that input. Any other process runs under a schedule drawn from the input's hash, at most 256 calls of at most 64 fuel, with the code in read-only storage and the scratch memory and the process storage each an allocation of its own, so that a write to the code or an access from one into another is a trap or a sanitizer report. | The corpus holds an entry that is refused with each rule the harness can reach: the nine instruction rules, `functions_do_not_tile`, a code section of an odd count of bytes and a table of a count that is not a multiple of four. It also holds the inputs of no byte, of one byte and of two zero bytes, each admitted as code with no function and refused by the start. The two bounds on counts need more than 4,096 bytes and are the direct tests of "Function table". |

### Interpreter (M1.2, M1.4)

| Test | Passes when | Seeded failure |
|---|---|---|
| Golden trace | The trace equals the specification's, the bytes are little-endian, and for every quantum from 1 to 16 the result is halted with 6 after 13 fuel; with quanta 4, 4, 4, 1 the stops are at PC 7, 8 and 10, each needing 1 | `LI r2,1` changed to `LI r2,3`: halted with 3 after 7 |
| Specification runs | For every process of the `spec/isa` cases and every schedule of the specification, the calls equal the `call` rows, and the saved state after every call equals the specification's point at the fuel spent: the PC, the status, every slot, the depth, the ceiling and what every live mark saved. The count of calls and the fuel after the last equal `final`. This is the check of statement 3 on the C code. | The `regions` case with one `ENTER` constant changed |
| Finite schedules | The `yield` program under no quantum, 0, 1, 16, and 16 then 0 gives the rows of [A finite run](#a-finite-run), each with a ready process | Under 16 and 16 the second call halts |
| Nothing happens without fuel | `enter_first` with quanta of 0 and of 1, sixty-four times each: every call is out of fuel with 2 needed, `left` equals the quantum, and the saved state is byte-identical to the initial one | An adapter that adds the fuel left by one call to the next quantum: `ENTER` commits on the second call |
| Equal prefixes | Random straight-line and loop programs over all sixteen instructions, of at most 64 units, under at most 256 calls with random quanta from 0 to 40. After every call the saved state equals the reference state at the same fuel spent. The reference is the single-step run of the same program. No test waits for a program to end. | An adapter that reports one more fuel left than the call returned, around the golden program, whose state differs at every two neighboring fuel counts: the state does not match the reference at the fuel it claims |
| Single step | Giving each call exactly the fuel needed, and asking with a quantum of zero at the start and after a `YIELD`, runs exactly one step in every call that is given fuel. The need that a call reports equals the cost, in the generated table, of the instruction at the saved PC; the next call spends exactly that; and the saved state after it is the specification's next point. Progress is the fuel spent, not a change of the saved state. This is the counting test for the fuel column of the instruction table. | Quanta of the fuel needed minus one: no step, ever. A harness cost table with `ENTER` at 1 disagrees with the need. |
| A step that changes nothing | `jump_forward_after_jmp` under quanta of 1: every call spends 1 and is out of fuel with 1 needed, and from the second call on the storage of the process is byte-identical before and after the call | Under quanta of 0 the same process spends nothing |
| Large quanta | The golden program under one quantum of 2³² − 1 halts with 2³² − 14 left, and under 2³¹ with 2³¹ − 13. `enter_first` halts with 2³² − 6 left and with 2³¹ − 5. Only programs that end are run this way. | A quantum of 12 leaves the golden program ready at PC 10 |
| `YIELD` | The `yield` case with a quantum of 16: yielded with 14 left and the PC at 3; the next call halts. With a quantum of 0 at the `YIELD`: out of fuel with 1 needed, not yielded. | `YIELD` replaced by `NOP`: the first call halts |
| Faults | `GET8` past the view, the seventeenth `ENTER`, `LEAVE` with nothing open: faulted with the named fault, PC at the instruction, the cost spent, slots and marks as before. With a quantum below the cost the same step is out of fuel. | `GET8` with k one lower; sixteen `ENTER`s: no fault |
| `GET8` | The edits of `get8` in [Cases](#cases) give their outcomes: the view of 40 bits reads bytes 0 and 3 and faults at byte 4, and the view of 12 bits reads byte 0 and faults at byte 1 | The view of one byte reads its byte |
| Hostile owner | Arbitrary words in the three view slots, built with `LI`, `ADD` and `OR`, then `GET8`. The expected result is computed from the three tests on those words and the test object: the byte when all three hold, as for the listed owner with offset 0 and length 8, and `Bounds` otherwise. No read outside the test object under ASan. | An expected result that is always `Bounds` fails on the listed owner |
| One owner word, two processes | The three processes of `get8` in [Cases](#cases): two given a byte object under the owner word 7 with different bytes, and a third given none. The first two halt with 55 hex and with 5, and the third faults with `Bounds` | The two given the same bytes halt with the same value |
| After the end | A halted or faulted process returns the same result, with `left` equal to the quantum, for any further calls | The same calls on the `yield` case after its `YIELD`: the process is ready, and the next call spends fuel |
| Frame | A last slot of 255: slot 255 is written and read; unwritten slots read zero (`wide_frame`) | `HALT r16` with a last slot of 15 is refused |

Every interpreter suite runs under the single-step schedule as well as under its own quanta, with a bound on the count of calls. The suites run under ASan and UBSan, as M1.4 says.

## What other gates own

| Subject | Fixed here | Owner of the rest |
|---|---|---|
| The engine loop | What a call returns, and what each result guarantees | G2: the loop, the poll before every hand-out, which results end a turn and which suspend it (design section 11) |
| A grant too small for a step | The interpreter reports the exact need | G2: what the engine returns to the host, and when |
| Observation points, stop polls, service work | Nothing. The interpreter has no input but the quantum. | G2 |
| Pausing at every step in the engine | The interpreter has no mode. A call with a quantum of zero is a question, at the start and after a yield, and hands out nothing. | G2: its `Ask` is that question, inside the pass that then hands out the cost, so no pass of the engine only asks and every pass returns or commits a unit |
| What a yielding app makes the engine spend | A `YIELD` costs 1 and ends the call | G2: the work at the end of a turn is not charged and is not part of any instruction's cost. It is the stretch that design section 11 describes and that section 16 bounds as B. A loop of cheap yields incurs it once for each turn, so the measurements of stop latency and of the engine's total work include that workload. |
| Storage on a device | The loans of [Storage](#storage), the time between calls included | G2 and G8a: no arena overlaps an image; an image is neither written nor replaced while a process of it exists; the storage of a process is not reused before the process is discarded; where the admitted-code value of an app lives and how long. The loader's rule on execute-in-place storage is design section 10. |
| The function table, its layout and the three rules on its form | M1.1 builds the three rules in full, on bytes. A unit and a word are read by one load function each. | G3: the rules, and which function `functions_do_not_tile` names. The container reader of M2.4: where the two sections are in an image, with a test of an image at an odd address and of one held in an array of bytes. The layout as facts, `spec/image`. |
| When the call family's admission rules land | The obligation: with the rows and the steps, at M4.2 | G3 and the plan: their wording gives the two rules to M4.7 |
| A record of verification | An entry of the firmware catalog stands for admission as an app only | M2.4 and G8a: how the build keeps test verification out of the catalog. Design section 10 states the catalog and is theirs to edit. |
| The frame record, callers' frames, the frame base, stack capacity, what a frame made by a call holds | One frame, on a stack that is zero at the start | G3 |
| The start of a process | M1's start, with G3's rule for the entry frame and its own rule `entry_function_missing` | G3: the class. M2.4: the test descriptor, with `entry_arguments_exceed_frame`. G8a: the wording of the class rules, the missing entry function among them. G2 and G6: where the stack is cleared. G2: the count of marks as a configuration value. |
| Region marks across calls; the mark of a scoped call | Marks that are all regions | G3 |
| Arguments of a process's entry function | M1 has none | G3 for the layout, G6 for spawn |
| Byte objects, references, the owner function for real objects | The interface, and what any lookup must keep: it is relative to the process, and gives only initialized bytes that the process was given | G4 |
| Views of loaned buffers and of bytes a driver fills | The same obligations. Nothing about bytes that change while a process can read them follows from M1's fixture. | G7b and G9: extent, lifetime and authority of a loan; what statement 3 means for such bytes |
| Alignment of a view as a static property | `Bounds` at run time | G9 |
| A view that is longer than its owner | Each load is tested by itself: a byte that the length covers and the owner holds is read | G9: design section 7, "Two bounds", and the G9 note state the storage test as a test of each load and the fit of a view in its owner as the compiler's invariant, and name separately any operation that validates a whole view |
| Where host policy states the role of a whole image | The role is an argument of admission and no image states it | M2.4 and G8a |
| What the engine does with a fault | The result carries the fault, and the process holds the PC | Design section 12; G8b for the classes of engine fault |

## Answers to the external review

The review is `records:reviews/2026-12-15-gpt-6.3-astra-g1.md@e8da783`. Its verdict was that the note needed another draft and that the interpreter algorithm should be kept. Each finding is answered here with the change that settles it, the gate that settles it, or the reason it is declined.

| Finding | Answer |
|---|---|
| H1. `run_turn` discards the information needed to resume a turn | Settled at G2. The loop of design section 11 reads the result of every call, keeps the credit of a turn apart from the grant, and has a table of what ends a turn and what suspends it; the review's two programs are the test "Turn results" of the retired G2 note (`fdda6c8:docs/gates/g2-engine-ports-scheduling.md`). G1's part is that a call returns its result, the exact need and the fuel left as three things ([One call](#one-call)). This note states no property of the loop. |
| H2. The stop-poll bound does not follow from the engine loop | Settled at G2: a poll precedes every hand-out of fuel, and the review's yield loop is the test "Poll on every path" and the model configuration `Sched_yield.cfg` of the retired G2 note (`fdda6c8:docs/gates/g2-engine-ports-scheduling.md`). Nothing in the interpreter changes. |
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
| Security: what a yielding app makes the engine spend | G2: the work at the end of a turn is not charged. Design section 16 bounds it as B, apart from the cost floor of the charged paths. |
| Cut: keep the four results, the single-step schedule and the run-time region tests | Kept. |
| Cut: remove the duplicate prefix table | Done. |
| Cut: represent refusals as model data | Done. |
| Cut: remove micro-operation claims the tests cannot measure | Done. |
| Cut: keep gate acceptance apart from model completion | M1 starts when the gate is closed and `isa_spec_lags_g1` is done; the item serves the same criterion as the gate. |

Three things go beyond what the review asked, because each removes a case that the review exposed. The state as a function of the fuel spent is how the specification's run is built: the run of a process is derived once and a schedule is applied to it, so no pair of schedules is compared. A schedule's quanta sum to at most the fuel bound, so the bound is never a reason for an outcome. A program is stated as its functions, so the specification cannot state a table that G3 forbids.

## Answers to the external review, round 2

The review is `records:reviews/2026-12-16-gpt-6.3-astra-g1-round2.md@2db4690`. Its verdict is that the note is ready after the listed fixes, and that the interpreter algorithm and the admission architecture should be kept. Both are kept. Each finding was checked against the note, the design, the G2 and G3 notes and, for the specification, a run on `tools/strata`.

| Finding | Answer |
|---|---|
| H1. The process-storage loan has a gap between calls | Right, and fixed. The storage of a process is the process's alone from its start to its discard, the time between calls included; only the start and the interpreter's calls on that process write it, and everything else only reads. Writable storage overlaps nothing else that is lent. Admitted code is a value that the start copies into the process, so no descriptor is borrowed. The process is an opaque type, with a negative compile test. The review's example is in [Storage](#storage). These stay obligations of trusted callers, with no copy of the code and no overlap test, as the review says. |
| H2. The state-by-fuel declarations cannot express their invariant | Right about the note: "`lone per` program and fuel count" is the wrong key for a slot or a mark, a paid fault had no point, a point did not say whether the process had ended, and a `lone` payload could be absent. Fixed by the review's cut 6 and not by more declarations. The run of a process is derived once, without a schedule, and a schedule is applied to it. A state that depends on the schedule then cannot be derived, so the projections and their keys go, and with them the need for a completeness check for each schedule before a merge. What remains is stated in the review's form, as a table of keys and coverage under [The run](#the-run): a point after a paid fault with its slots and region state, a status at every point, a mark for every live level, and exactly one payload for every end. Each was run, with a broken variant for each. |
| H3. The delivery order lets instructions precede their admission checks | Right. The note said both M4.2 and M4.7. An instruction becomes executable in one change that holds its row, its step and every admission rule the step relies on with a forbidden sample ([When a rule lands](#when-a-rule-lands)). The two rules of the call family land at M4.2, `entry_arguments_exceed_frame` with the test descriptor of M2.4, and M4.7 is integration and the command line. The wording of G3's note and of the plan is theirs; the obligation is stated here and listed under [Plan wording](#plan-wording). |
| H4. Two outcomes for an overlong byte view | Right. The per-load rule is kept, with the table that separates the compiler's invariant from the interpreter's guarantee ([GET8](#get8)), and design section 9 says that the tests are of one load. Section 7 and the G9 note are G9's, and the obligation is handed to it. The case of a length that is not a whole number of bytes is added: a view of 12 bits reads byte 0 and faults at byte 1. |
| M1. The execution instance needs a definition | Right. A process is what it started with and its saved state; statement 3 is stated for one process; the count of marks is 16 in M1 and is not an argument. The specification states processes, each with its program, entry function, scratch size and object, and runs only those whose entry is a function of an admitted program. The process of `two` from function 1 and three processes of `get8` are cases, and code with no function is a test of the start. |
| M2. A refusal does not always have an instruction PC | Right. A refusal names a rule and the place the rule is about, and the rule fixes the kind of place ([What a refusal names](#what-a-refusal-names)). The three kinds of rule are three closed sets, and the start's missing entry function has a name of its own, `entry_function_missing`, in place of an instruction rule's. Which function `functions_do_not_tile` names is proposed here and is G3's to state. An error of the caller's storage comes before any verdict and before any byte of the input is read. |
| M3. Single-step progress cannot require a changed state | Right. Progress is fuel spent. The single-step test compares the fuel spent with the table cost and the state with the specification's next point, the self-loop is a test of its own, and the wrong adapter of the equal-prefix test runs around the golden program, whose neighboring states differ. |
| M4. The fuel invariant is weaker than its explanation | Right. `left_above_quantum` is replaced by one constraint: after every call the fuel spent equals the sum over the calls so far of the quantum less the fuel left. The banking variant and a discount variant, whose balances stay inside their quanta, each report it alone. |
| M5. Byte-object and schedule facts need the discipline of code | Right. At most one object for a process, an owner typed from 1, one value for each index with no gap, no byte without its object; quanta numbered from 1 with no gap and one size each, and a named bound on the count of calls beside the fuel bound. Each malformed input is a finding and was run. |
| M6. The array interface needs a C11 representation | Right, and the fix removes an obligation instead of adding a check. The two sections are bytes, read by one load function for a unit and one for a word, in admission and in the interpreter alike. No alignment and no host byte order is assumed, and M1.1 can then build G3's rules on byte counts in full. The C11 clauses are cited from the review and were not read at the source. What the load costs on the Cortex-M55 is a measurement. The container tests at an odd address and on an array of bytes are M2.4's; M1 has the same test on the golden bytes. |
| M7. The role must survive the handoff from the build verifier to the loader | Right. An entry of the firmware catalog stands for admission as an app and for no other role ([What admitted code is](#what-admitted-code-is), and design section 9). The interface is M2.4's and G8a's, and design section 10 is theirs to edit. |
| M8. The fuzz harness leaves legal boundary inputs without a path | Right. The decoding is total: a missing header byte reads as zero, the table is cut to the bytes present, and the code keeps an odd count. Code with no function ends at the start's refusal. The corpus states which rules it reaches, and the two bounds on counts are direct tests. |
| Low: the G2 sections "One run" and "Polls" do not exist | Right. The references name G2's sections "The transition system" and "Stop", its tests "Turn results" and "Poll on every path", and its model configuration. The note does not claim worked traces. |
| Low: both failures of the edited `two` are second-pass failures | Right. G3's vector replaces it, with its seed, and was run. |
| Low: byte-identical storage does not show that nothing was stored | Right. The claim is narrowed to an unchanged process. Counting accessors are not used: no consumer needs the count. |
| Low: a single-step hand-out after a yield is not zero | Right. A call with a quantum of zero is a question and not a hand-out; G2's `Ask` is inside the pass that then pays. The wording here, in design section 9 and in the tracker text follows G2. |
| Security: uncharged work at the end of a turn | Right. That work is the bound B of design section 16 and not part of the cost floor. The answer to the first review and [What other gates own](#what-other-gates-own) say so, and the measurements include a loop of cheap yields. |
| Vectors: spell out the large quanta of `enter_first` | Done: 2³² − 6 and 2³¹ − 5. |
| Tracker: the older body of `isa_spec_lags_g1` still asks for a constraint | Right. The update under [Tracker items](#tracker-items) replaces the body. |
| Cuts 1 to 5: keep the four results, the borrow, the nine ordered rules, single-stepping as a schedule, and the run-time region tests | Kept. The requirement that a funded step changes the state is removed. |
| Cut 6: derive the uninterrupted run once and apply schedules to it | Taken; it is the answer to H2. |
| Cut 7: remove duplicate status and decision records | The tracker updates below replace the bodies they supersede. G3's older wording is G3's. |

One thing is declined in part. The review's table of keys lists the bump offset beside the depth and the ceiling. The bump offset is zero at every point of the slice, so the specification gives it no column until an instruction allocates; the C test asserts that it is zero.

## Questions for the owner

None. No decision here changes the language, the scope of 0.1, a compatibility promise or a security commitment.

Nine decisions touch working rules or the work of another gate, and are listed so that the owner sees them. The first two are accepted and recorded in design section 20.

1. An instruction's row enters the opcode table in the change that implements its step. The same change holds the admission rules that the step relies on, each with its forbidden sample, which is the rule that already binds a new instruction family.
2. Pausing at every step is a sequence of quanta that every interpreter suite runs, not a build option.
3. The role of code is given by the caller of admission, and no image states it. An entry of the firmware catalog stands for admission as an app and for no other role. This narrows the choice left to `test_image_role_undeclared`.
4. M1.1 builds admission of a function table: G3's order over the functions and its three rules on form, in full. G3's plan wording places that with M4.7.
5. The facts of the call family enter `spec/isa` with M4.2, and its two admission rules land in that change. The pass before M1 takes what G3 changes in the slice.
6. The loans of [Storage](#storage) are obligations of the host and of tests, and they cover the storage of a process between calls. Nothing checks them.
7. The code section and the function table are read as bytes, through one load function for a unit and one for a word. An image needs no alignment, and what the load costs on the target is measured.
8. `spec/isa` derives the run of a process once and applies schedules to it. That the state is a function of the fuel spent is how the model is built; the M1 tests check it on the interpreter.
9. The start's refusal for a missing entry function is named `entry_function_missing` and is not an instruction rule.

Decisions 3 to 6 each hold the answer to a finding of the second review: 3 to M7, 4 to M6, 5 to H3 and 6 to H1. Decisions 7 to 9 follow from M6, H2 and M2.

## Tracker items

For the coordinator to file; tracker files are outside this note's change. Severities are those the items have.

1. `g1_execution_contract`, high, update: the note is revised after its second external review (`records:reviews/2026-12-16-gpt-6.3-astra-g1-round2.md@2db4690`, ready after the listed fixes) and waits for the owner's review. It has no question and nine decisions for the owner's eye. All findings are fixed in the note and in design section 9, or handed over: H3's wording to G3 and the plan, H4's section 7 to G9, M7's catalog to M2.4 and G8a. One part is declined: no column for the bump offset in the slice.
2. `isa_spec_lags_g1`, high, update: the body is the section [Changes to spec/isa](#changes-to-specisa), 21 items, and is the whole description of the pass; the item's sentence that reports refusals through a constraint goes. Beside what the item lists: a case states processes (program, entry function, scratch size, at most one byte object); the run of a process is derived once and a schedule is applied to it; the keys and coverage of the table under [The run](#the-run); a point after a paid fault; a status at every point; one payload for every end; the constraint `spent_is_not_fuel_paid` in place of `left_above_quantum`; a bound on the count of calls; the closed domain `status`; the sixteen broken variants and the seven malformed inputs. Idea `run_derived_once`, confirmed: deriving the run without a schedule removes the per-schedule state and its `lone` projections; evidence, [The run](#the-run) and [Broken variants](#broken-variants), one check of fifteen processes under twenty-seven schedules in about one second.
3. `image_spec_lags_g3`, medium, update: it precedes M1.1 for the function word as facts, which the load function of a word reads. The two sections are bytes, so M1.1 builds the byte-count halves of `code_section_size` and `function_table_size` as well. The function that `functions_do_not_tile` names is a fact of the rule.
4. `test_image_role_undeclared`, low, update: the role is never read from an image. An entry of the firmware catalog stands for admission as an app only: the build makes the catalog from app-role verification alone, or records the role in the entry and the loader compares it. `smlm_verify` takes the role as an argument or admits as an app only.
5. `m1_test_byte_object_stopgap`, low, update: the object is bound to one process at its start, is readable for its whole count, is not written while the process lives and overlaps no writable storage. What replaces it keeps the lookup relative to the process and gives only initialized bytes that the process was given.
6. `g2_engine_ports_scheduling`, update: in single-step mode a call with a quantum of zero is the question of G2's `Ask`, inside the pass that then hands out the cost; it is never a pass of its own. This replaces the item's line that a hand-out after a yield is zero. On a device: no arena overlaps an image, an image is neither written nor replaced while a process of it exists, and the storage of a process is not reused before the process is discarded. The count of region marks is a configuration value that a process starts with. The measurements of the bound B and of the engine's total work include a loop of cheap yields.
7. `g3_memory_abi_calls`, update: the two admission rules of the call family land in the change of M4.2 that adds the rows and the steps, not at M4.7. G3 states which function a `functions_do_not_tile` refusal names; proposed, the first in table order whose entry is not 0 for function 0, not above the entry before it, or not below the count of units. A refusal names a rule and its place, so the sentence of design section 10 that every refusal names a PC changes. The two sections are bytes, read by one load function each.
8. `plan_wording_after_g3`, low, update: M4.2 holds `word_count_out_of_range` and `function_id_out_of_range` with their forbidden samples; M4.7 is integration and the command line.
9. `g4_memory_abi_allocation`, update: the owner lookup is relative to the process and gives only initialized bytes that the process was given.
10. `g7b_asynchronous_ownership`, update: a view of a loaned buffer or of bytes a driver fills reads no more than the extent lent to the process. G1 claims nothing for bytes that change while a process can read them; what "the state is a function of the fuel spent" means for them is G7b's and G9's to state.
11. `g9_binary_data_writers`, update: the same as item 10, and G1R2 finding H4. Design section 7, "Two bounds", and the G9 note state the storage test as a test of each load, say that the fit of a view in its owner is the compiler's invariant, and name separately any operation that validates a whole view. Vectors over the four bytes 11 22 33 44: a view of 40 bits reads bytes 0 and 3 and faults at byte 4; one of 24 bits faults at byte 3; one of 12 bits reads byte 0 and faults at byte 1.
12. `g8a_admission_activation`, update: a class whose entry function is not a function of its code is refused, and M1's start names that refusal `entry_function_missing`. The catalog rule of item 4. Where the admitted-code value of an app lives, and that it outlives every process that names it.
13. `plan_wording_after_g1`, low, update: the edits of [Plan wording](#plan-wording).
14. `fuel_check_fast_path_cost`, update: idea `unit_load_is_one_instruction`, untested: a code unit read as two bytes and combined compiles to one 16-bit load in the dispatch loop on the Cortex-M55 at the build's flags; settled by the disassembly of the dispatch loop and by `bench/fuel_overhead` against a build that reads an aligned 16-bit unit.

Unchanged and open: `static_region_depth_in_verifier`, `spec_readmes_keep_closed_questions`, `counting_accessors_host_build`, which this note does not use.

## Plan wording

Edits to the implementation plan that follow from this note. The plan is not changed here.

- **G1.** "Every program and schedule" becomes every program and every finite sequence of quanta. The alignment of `spec/isa` is an item of its own between this note and M1, and M1 waits for both.
- **M0.5.** The generators also emit the refusal reasons with their pass and order, the fault names, the results of a call, the status of a process, the slots each operand names and whether an instruction falls through.
- **M1.1.** It takes a role and the bytes of a function table and of a code section, and returns admitted code or one refusal, a rule and the place it is about. It admits each function with its own units and its last slot, in the order of the table, and applies G3's three rules on the form of its input in full. Too little scratch is an error that comes before any verdict. A unit and a function word are read by one load function each. It needs the function word from `spec/image`.
- **M1.2.** It includes the start of a process from admitted code, with `entry_function_missing` and G3's `entry_frame_exceeds_stack`, sixteen region marks, and a process type that is opaque outside the interpreter. "`GET8` on the one test byte object" stays, with the object bound to the process at its start.
- **M1.4.** "Compared on equal committed prefixes by fuel spent and instructions committed" becomes compared by fuel spent. The finite schedules of this note, the bounds on calls, quanta and total fuel, the large quanta and the step that changes nothing are added.
- **M1.5.** The fuzz target takes a function table as well as code, both as bytes, with the total decoding and the bounds of this note.
- **M2.4.** The test descriptor is the first thing that gives a process argument words, so `entry_arguments_exceed_frame` lands with it, beside the `entry_frame_exceeds_stack` of M1.2 (G3's wording names both). The container tests include an image at an odd address and an image held in an array of bytes. The firmware catalog is made only from verification in the app role.
- **M4.2.** It adds `word_count_out_of_range` and `function_id_out_of_range`, each with its forbidden sample, in the change that adds the rows and the steps of `CALL`, `TAILCALL` and `RET`.
- **M4.7.** Every admission rule is built before it: the order over the functions and the rules on form by M1.1, the rules of the start and of the entry frame by M1.2 and M2.4, the rules of the call family by M4.2. M4.7 verifies a whole image, builds `smlm-verify` and has `smlmc` run it.
