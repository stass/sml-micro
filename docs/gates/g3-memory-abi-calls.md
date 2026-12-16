# G3 · Memory ABI for calls and frames

This note settles gate G3 of the [implementation plan](../implementation-plan.md) (section 4), which comes before items M4.2 and M4.5. It fixes what a frame is, what a call, a return and a tail call do to the frame stack, how a process gets its first frame, how the collector finds and reads the frames, where the cleanup of a scoped call lives and what each step of a scoped call can do, and how the code section divides into functions, so that M4 can be built from [design](../design.md) sections 6, 9 and 10 and this note. The rules are stated in the design. This note gives the reasons and the alternatives that were rejected, and lists what the specifications and the M4 tests take from them.

It builds on the [G1 note](g1-execution-contract.md). Where it changes something G1 states, [Changes to what G1 states](#changes-to-what-g1-states) says so.

## Questions and evidence

Design section 20 and the tracker item `g3_memory_abi_calls` list the questions. The findings are in the external reviews, cited by path and commit in the records repository: R2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, R3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`, and the review of this note is `records:reviews/2026-12-16-gpt-6.3-astra-g3.md@da4099d`.

| Question | Source | Answered in |
|---|---|---|
| The frame record and the frame states | R2 section 1.2, row G3; R3 section 3.1, row G3 ("metadata widths, continuation convention and call-boundary root state") | [The frame record](#the-frame-record), [Frame states](#frame-states) |
| Root-map keys | R2 finding N06; R3 finding B4 | [What the collector sees](#what-the-collector-sees) |
| The environment slot | R2 finding N06, second part ("the authoritative copy must be specified and restored after collection, return and tail-call replacement") | [Closures](#closures) |
| Tail-call replacement | R2 finding N25; R3 section 3.1, row G3 | [Call, tail call, return](#call-tail-call-return) |
| The activation that carries cleanup records, and the boundary that protects it | R2 finding N25; R3 findings B4 and E7 | [Scoped calls](#scoped-calls) |
| What a frame made by a call holds outside its arguments, and the charge for the entry frame | G1 note, tracker item 2 | [What a new frame holds](#what-a-new-frame-holds) |
| The argument slots of the entry frame, and the width of a message in slots | G6 note, "What other gates own" | [The start of a process](#the-start-of-a-process) |
| Function code ranges | G1 note, tracker item 3 | [Functions and the code section](#functions-and-the-code-section) |
| Region depth across calls | G1 note, "What other gates own" | [Regions belong to the process](#regions-belong-to-the-process) |
| A function table that cannot state a bad slot count | Tracker item `function_table_slot_count_encoding` | [Functions and the code section](#functions-and-the-code-section) |
| The edges of the construction for an image that no compiler produced: the entry frame, the closure call, one layout for one function, every outcome of a scoped call | The review of this note | [For every admitted image](#for-every-admitted-image), [Answers to the external review](#answers-to-the-external-review) |

Design section 20 also lists R2 finding N08 against this gate. Its two points, non-regular datatypes and arrays of elements that occupy no slot, are answered in design section 6. What it leaves for calls is that a value with no slot passes no word, so a call with no argument word and a return with no result word are ordinary cases here.

## What exists

`spec/isa` holds the sixteen instructions of the bring-up slice, none of which creates a frame, and its model runs one function in one frame. `spec/image` names the Functions section and gives it no layout. No specification states a frame record, and the G1 note fixes one frame per process, zero outside its arguments.

## The construction

Three statements carry the ABI. Every answer below follows from them.

1. **A frame is a window on the frame stack, and a call slides the window.** The frame stack of a process is an array of 32-bit words. Slot *i* of the running function is the word at the frame base plus *i*. The caller puts the arguments in consecutive slots of its own frame, above one slot that it leaves free. The call writes one word, the frame record, into that slot, and the callee's frame begins at the next. Nothing is copied. Results come back in the same place.

2. **Everything that describes a frame is derived from the stack, and nothing else records it.** The process holds a PC and a frame base. The function of a frame is the one whose code holds its PC. The state of a frame is its position: the top frame is running, and every frame below it is suspended at a call, at the PC that the record above it holds. No field names a function, a state, a result place or a frame size, so none can disagree with the stack.

3. **A frame holds values and its record holds a return address. Neither holds an obligation.** Regions, and the scopes of loans and writers, are on the region marks of the process (design section 5). A call, a return and a tail call do not touch the marks. A scoped call is three consecutive instructions around an ordinary call, and its cleanup is on its mark. The teardown of a process removes its marks from the innermost outward and discards its frame stack as memory.

What disappears under this construction:

- The copy of the arguments into a fresh frame, the copy of the results back, and the result base in the record.
- The question of what a fresh frame holds. There is no fresh frame: the callee's slots are words of the stack, which hold what the process last wrote there.
- A current-function field in the process, a caller-function field in the record, and their restoration on return.
- A frame-state field, and a root-map key that includes one.
- The environment as a hidden slot, a process register and a cache to reload. A closure is the first parameter word of its function.
- A second calling convention for a function that is both called by name and passed as a value. A function has one list of parameter words.
- The marked frame record of a scoped call, the entry trampoline, and the rule that a callback's last call is not a tail call.
- A branch operand and a second continuation for a scoped operation that the host declines. The three instructions have one continuation and one result place.
- Staging of overlapping argument moves in a tail call.
- An end offset for each function, and with it gaps and overlaps between functions.
- Unwinding. No path walks the frames to end a process.
- Two admission rules of G1, `slot_count_out_of_range` and `empty_code`.

### For every admitted image

An image is untrusted input, whoever produced it. The three properties below hold for every image that admission accepts, and each is argued in the section it names.

| Property | It rests on |
|---|---|
| No call, tail call or return reads or writes a word outside the running frame. The one exception is the ABI itself: a return reads its own record, the word below the frame. | [The frame invariant](#the-frame-invariant): one inequality that every step keeps, and the admission rule `slot_out_of_frame` |
| The collector reads as a root only a slot that the map of its own frame, PC and state lists. No map lists a record, a slot of another frame or a slot that a callee owns. | [What the collector sees](#what-the-collector-sees): keys derived from the stack, and the placement rule |
| The resource of a scope is resolved exactly once, by its own closing instruction or by the teardown of its process. | [Scoped calls](#scoped-calls): three instructions that admission keeps together, two tests of a mark, and one rule for removing a mark |

One property is not on this list: whether a slot that a map lists holds a reference. It is a property of the values a program computes, it does not depend on calls, and for a compiled program it follows from the layout rule of [What a map does not establish](#what-a-map-does-not-establish). What a wrong word in such a slot can do in any other image is bounded where a reference is followed, which is an obligation this note places on the allocation gate.

## The frame stack

The frame stack is the part of a process's memory block that design section 16 budgets as "frame stack". It holds *W* words, where *W* is the reservation of the process class divided by four. A position in it is a word index from 0 to *W* − 1.

**Process state.** The call family adds one word to the saved state of G1: the **frame base**, the index of slot 0 of the running function. The whole frame stack, every word of it, is part of the saved state as well.

### The start of a process

**A process starts in one way.** Its class has been admitted with an entry function, a stack of *W* words and a count *n* of argument words. The start sets the PC to the entry of the entry function and the frame base to 0, with the *n* argument words in words 0 to *n* − 1 of a stack that is zero everywhere else. The entry frame has no caller, so it has no record: a frame base of 0 is what says so.

**A class is admitted only if its first frame holds its arguments and fits its stack.** With *F* the frame size of the entry function, which is its last slot plus one, that is *n* ≤ *F* ≤ *W*.

| Rule | Refused when | The failure it prevents |
|---|---|---|
| `entry_frame_exceeds_stack` | *F* is above *W* | A process whose first frame is not inside its stack |
| `entry_arguments_exceed_frame` | *n* is above *F* | An argument word written outside the entry frame, or outside the stack |

A process is made only from an admitted class, so no start can fail and none writes outside the entry frame. The count *n* is not declared for this check. It is derived from the validated description of the class's argument: the slot words of the argument type, as its schema gives them, and those of the mailbox parameter. What admission compares is therefore what the start writes.

The class is a class of the manifest from M8 on. Before that it is the test descriptor of M2.4, which names the entry function, *W* and the argument words, and it is admitted by the same two rules. A test harness has no other way to start a process.

| Start | Who writes the argument words | Charged to |
|---|---|---|
| By a test | The start, from the descriptor | Nobody |
| At admission of the app, or a restart | The start: the argument is `unit`, so there are only the words of the mailbox parameter, if it has any | Nobody |
| By `spawn` | The start step of the messaging gate, which decodes the argument record (G6 note, "Spawn") | The new process, as a message step |

In each case exactly *n* words are written, at words 0 to *n* − 1.

**The entry function is a function like any other.** Design section 9 limits a function to 12 argument words, so the compiler rejects a class whose argument and mailbox together need more, with the diagnostic of every such function. A tuple of 256 `u8` values is sendable under the two limits of the G6 note and is rejected here as the argument of a class. The two rules above do not rest on the compiler: they refuse the image that a compiler defect or a hand produces.

*Rejected:* checking only that the entry frame fits the stack. A class with a one-word stack, a one-slot entry function `RET 0,0` and an argument of type `u32 * u32` passes that check and every check of the G6 note, and its start step writes word 1 of a one-word stack. *Rejected:* a count of argument words stated in the class. It is a second statement of what the schema says, and the two could disagree.

### What a new frame holds

**The frame stack of a process is all zero when the process starts**, outside its argument words. From then on, a slot holds the last value the process wrote to that word. A callee's frame therefore holds its arguments where the caller put them and, in every other slot, whatever the stack holds there: zero if the process has not used the word, and otherwise the remains of an earlier frame of the same process.

This keeps what G1 requires. The entry frame holds its arguments and zero in every other slot, as the G1 note states, and that is a consequence here and not an action. The content of every word is a function of what the process started with and of the fuel it has spent, so the third statement of the G1 note (the state is a function of the fuel spent) holds for the whole stack, dead words included. A process never sees a word that another process wrote, or that an earlier process in the same block wrote.

The compiler never emits a read of a slot that it has not written on every path, so a compiled program cannot observe what a slot held before. A slot that has not been written is dead, and no root map lists a dead slot, so the collector never reads it as a reference.

*Rejected:* zero-filling the callee's slots at the call. A frame has up to 256 slots and a step costs at most `MAXSTEP` = 16, so the fill would have to run in charged chunks, and a call would stop being one atomic step with two observable states (design section 9, "Stop invariant"). It is also work that no compiled program needs. *Rejected:* a verifier proof that every slot is written before it is read. The G1 note rejected it for the entry frame, and the reason stands: it is the dataflow analysis of the typed verifier, which is later work (design section 18).

**The work before the first instruction.** Making the entry frame is no work: it has no record, and nothing is filled. Two pieces of work come before the first instruction, and each is charged where its owner says. Writing the argument words is the row of the table above. Making the stack zero is *W* word stores, 384 in the envelope of design section 16, and this note fixes the requirement and not where the work is done: **every word of the stack is zero, outside the argument words, when the first instruction of the entry function runs.** No process runs an instruction on a stack that is not yet clear.

The choice of where belongs to the scheduling gate and the messaging gate. It has to keep one thing: the clearing that an app can cause is bounded for each period and is charged to that app. A class with one slot can spawn a child that returns at once, again and again, and the count of processes that exist does not bound how often one block is cleared. Two places meet the requirement differently.

- *When the process is torn down*, as mandatory service work. A slot is then not free for a spawn until its stack is clear. The work is paid from the host's grant ahead of every turn (design section 11), so the scheduling gate must bound it by the rate of the app's spawns and restarts and not by its count of processes.
- *When the process starts*, in the new process's own turns before its start step and its first instruction, as a collecting process spends its turns on the collector. The work is then paid from the fuel of the app that spawned, and its share bounds it with no rule added. This is the recommendation.

Either way the work may stop at the highest word that the previous process in the block could have written. By the frame invariant below that is the greatest value that the frame base plus the last slot took, over the entry frame and every frame that a `CALL` or a `TAILCALL` made, and it covers the argument words because *n* ≤ *F*. See [Tracker items](#tracker-items).

### The frame invariant

For the running frame, with the frame base *b* and the frame size *F* of the function whose code holds the PC:

```text
b + F <= W
```

Admission gives the other half: every slot that an operand of an instruction names is below *F* (`slot_out_of_frame`). Together they place every word that a step reads or writes at an index from *b* to *b* + *F* − 1, inside the stack. The one access below *b* is the record that a `RET` reads at *b* − 1, which exists because *b* is not 0.

| Step | Why the inequality holds afterwards |
|---|---|
| The start | *b* is 0 and *F* ≤ *W*, by class admission |
| `CALL A,k` | The record is written at *b* + A, and A is below *F*. The new frame has the base *b* + A + 1 and the size of function k, and the step commits only if that frame ends inside the stack. |
| `TAILCALL A,B,k` | The words move inside the old frame, because A + B ≤ *F*. The new frame has the same base and the size of function k, and the step commits only if it ends inside the stack. |
| `RET A,B` | The words move inside the returning frame. The frame it resumes held the inequality when it made the call, and neither side has changed: the base comes from the record, which nothing has written since the call, and the function is the caller's, because the continuation PC is the instruction after a call and a call is never the last instruction of its function (`runs_off_end`). |
| Any other instruction | It changes neither the frame base nor the function |

**Moved words can lie beyond the frame that receives them, and never beyond the frame that moves them.** A `RET` leaves B words in the caller's slots above its record, and a `TAILCALL` leaves B words in slots 0 upward of the new function. The receiving function may declare fewer slots than that. The words are inside the frame that moved them, hence inside the stack, and the receiving function cannot name the ones beyond its own frame. That a receiver's frame covers the words it uses is the layout rule ([What a map does not establish](#what-a-map-does-not-establish)), which is a fact about the compiler and not about memory.

**Arithmetic.** Every comparison with *W* is made by subtraction, as in G1. The frame of a callee with last slot *l* fits above a record in slot A when *W* − *b* is above A + 1 + *l*, and *W* − *b* is never negative, because *b* + *F* ≤ *W*. A slot number plus a count of slots is at most 255 + 255, and it is formed in a type wider than a byte. The record is packed in unsigned 32-bit arithmetic.

## The frame record

A frame record is one word. It lies in the slot directly below slot 0 of the callee, which is a slot of the caller's frame.

| Bits | Field | Meaning |
|---|---|---|
| 23…0 | Continuation PC | The PC of the caller's instruction after the call |
| 31…24 | Record slot | The number A of the caller's slot that holds this word. The caller's frame base is the callee's frame base − 1 − A. |

That is all a return needs: where the caller continues and where its frame is. The widths are those of the facts. A slot number is 0 to 255. A PC is below 2²⁴ because a code section holds at most 2²⁴ code units (32 MiB), which is a bound of the image format (design section 10). A continuation is below that bound as well, because a call is never the last instruction of its function.

**Nothing can write a live record but the call that makes it.** Slots are numbered upward from the frame base, so the callee and every frame above it cannot name the word. The frame that can name it, the caller, is suspended until the return that reads the record. A tail call replaces slots and not the record. The collector writes reference slots that a root map lists, and a map of a suspended call lists only slots below the record slot ([What the collector sees](#what-the-collector-sees)). After the return the word is a dead slot of the caller like any other.

*Rejected:* four words (caller frame offset, continuation PC, caller function with result metadata, saved region depth). The caller's function is derived from the PC. The result place is the argument place. The region depth has no reader ([Regions belong to the process](#regions-belong-to-the-process)). The frame offset fits beside the PC. With a frame stack of 384 words, three more words for every call are a large share of the depth a process can reach. *Rejected:* two words, a full PC and a full frame base. It buys a code section above 32 MiB, which no target has flash for. *Rejected:* a separate stack of records. It needs a second limit and a second high-water mark, and it gives a record nothing that the slot below the callee does not.

## Call, tail call, return

The three instructions are in the range 20–2F. Opcode numbers are proposed here and enter `spec/isa` with M4.2. Costs are those of cost profile 1 (design section 11): 3, plus the words moved.

| Op | Mnemonic | Contract | Fuel |
|---|---|---|---:|
| 20 | CALL A,k | Write the frame record into slot A. Continue at the entry of function k, whose frame begins at slot A + 1. `StackLimit` fault if that frame does not fit the stack. | 3 |
| 21 | TAILCALL A,B,k | Move B words from slot A to slot 0. Continue at the entry of function k, in the same place. `StackLimit` fault if the frame of function k does not fit the stack. | 3 when A is 0, otherwise 3 + B |
| 22 | RET A,B | Move B words from slot A to slot 0. Then resume the caller after its call. In the entry frame, end the process instead. | 3 when A is 0, otherwise 3 + B |

**Operands.** A is a slot and B is a count of words from 0 to 13. k is a trailing unit, a function ID. The A of `CALL` names one slot. The A of `RET` and `TAILCALL` names B slots. When B is 0 it names none: the instruction has no source, A is a field that it does not use, and A must be 0 under the existing rule `unused_field_nonzero`. So `RET 0,0` is the one encoding of a return with no result word, and no instruction forms the address of an empty run of slots.

Each instruction is one atomic step, and each has one cost, known from its operands before it runs.

**CALL A,k**, with the frame base *b*, the function word of k giving entry *e* and last slot *l*, and *n* the PC of the next instruction:

1. Charge 3.
2. If the frame of k at base *b* + A + 1 does not end inside the stack, that is if *W* − *b* is not above A + 1 + *l*, fault with `StackLimit`. Nothing has been written.
3. Write (A « 24) | *n* to word *b* + A.
4. Set the frame base to *b* + A + 1 and the PC to *e*.

The caller prepares a call by placing the argument words in slots A + 1, A + 2 and so on. Slot A must hold nothing it needs. From the call to the return, the caller's slots from A upward are not the caller's: slot A holds the record, and the callee's frame covers the rest. A value that the caller needs after the call is in a slot below A. A `CALL` moves no word, so the interpreter has no limit on the argument words of a call.

**RET A,B**, with the frame base *b*:

1. Charge 3, or 3 + B when A is not 0.
2. When A is not 0, move words *b* + A … *b* + A + B − 1 to *b* … *b* + B − 1.
3. If *b* is 0, the process ends with the result *returned* and the count B. Its result words are words 0 to B − 1 of the stack. The PC stays at the `RET`. No record is read.
4. Otherwise read the record *r* at word *b* − 1. Set the PC to bits 23…0 of *r* and the frame base to *b* − 1 − (*r* » 24).

The caller finds the result words in slots A′ + 1 upward of its own frame, where A′ is the record slot of its call: the place where it had put the arguments. A function whose result is already in slot 0 returns with `RET 0,B`, moves nothing and pays 3.

**TAILCALL A,B,k**, with the frame base *b*, entry *e* and last slot *l* of function k:

1. Charge 3, or 3 + B when A is not 0.
2. If the frame of k at base *b* does not end inside the stack, that is if *W* − *b* is not above *l*, fault with `StackLimit`. Nothing has been written.
3. When A is not 0, move words *b* + A … *b* + A + B − 1 to *b* … *b* + B − 1.
4. Set the PC to *e*.

The frame base does not change and the record below the frame is neither read nor written. The callee returns to the caller of the function that made the tail call, through the same record. The frame of the callee may be larger or smaller than the one it replaces, and its argument layout may differ in every way: the instruction states how many words to move, and the callee's function word states how large the new frame is. A function that computes the new arguments in slots 0 upward makes the tail call with `TAILCALL 0,B,k`, which moves nothing and pays 3. A loop written as a tail call uses no stack.

**The move needs no staging.** Its result is the one that reading all B source words before writing any of them gives. The destination starts at slot 0 and the source at slot A, which is above it when anything moves, so copying the words in ascending order gives that result: a write lands on a word that either is no source or has been read already. `TAILCALL 1,3,k` on the slots *a, b, c, d* leaves *b, c, d, d*. This is how the rule of design section 9, that a destination is written only after all sources are read, applies to an instruction with several destinations. The move orders the words of one run. Putting the argument values into that run, when they come from each other's slots, is the compiler's parallel assignment (M4.5).

**Limits.** A step moves at most 13 words, because 3 + 13 is `MAXSTEP`. That is the interpreter's only limit, and `word_count_out_of_range` enforces it at admission. The language's limits are narrower and are the compiler's: 12 argument words and 12 result words (design section 9). The thirteenth word of a move is the closure of a callee that has one ([Closures](#closures)).

**Faults.** `StackLimit` is the only fault of the three instructions. It is paid for and leaves the process as it was, as every fault does under G1. The cost is a function of the operands, so a `TAILCALL` that faults with A not 0 has paid 3 + B although no word moved. A `RET` cannot fault.

**The result *returned*.** G1 defines four results of a call of the interpreter. The call family adds one: *returned, with a count of result words*, when a `RET` commits in the entry frame. The process has ended, and every later call returns the same result and spends nothing. The result words are part of the saved state of the ended process, like the rest of its stack. They stay as they are until the teardown of the process begins ([Concurrency and failure](#concurrency-and-failure)), and whoever uses them reads them before that. In 0.1 that is a test harness only: the entry function of a process class returns `unit` (design section 12), so its `RET` has a B of 0. `HALT` stays a test-only instruction. What the engine does with a process that has returned is the subject of design section 12.

### Golden test · sum down from four by tail call

Function 0 is `main` and function 1 is `loop (n, acc)`, which returns `acc` when `n` is 0 and otherwise calls itself with `n − 1` and `acc + n`. Both have 2 as their last slot. The function words are `02000000` and `02000007`.

| PC | Units in hex | Instruction | Note |
|---:|---|---|---|
| 0 | `0110 0004` | LI r1,4 | First argument, above the record slot r0 |
| 2 | `0120 0000` | LI r2,0 | Second argument |
| 4 | `2000 0001` | CALL r0,1 | Word 0 becomes `00000006`. Frame base 1, PC 7. |
| 6 | `2211` | RET r1,1 | The result word is in r1. Frame base 0: the process returns. |
| 7 | `0500 0001` | JNZ r0,+1 | `loop`: to PC 10 while n is not 0 |
| 9 | `2211` | RET r1,1 | acc moves to slot 0 of `loop`, which is r1 of `main` |
| 10 | `0310` | ADD r1,r0 | acc ← acc + n |
| 11 | `0120 0001` | LI r2,1 | |
| 13 | `0402` | SUB r0,r2 | n ← n − 1, in place |
| 14 | `2102 0001` | TAILCALL r0,2,1 | Both arguments are in place: nothing moves |

The program is sixteen units. The stack after the `CALL` is 6, 4, 0, 0. Each of the four iterations costs 7 fuel. The `RET` of `loop` leaves the stack as 6, 10, 10, 1 and the `RET` of `main` as 10, 10, 10, 1. The process returns one word, 10, after 2 + 3 + 28 + 1 + 4 + 4 = 42 fuel. It uses four words of stack, and it would use four words for any n.

### Worked vectors

**The loop with an entry argument.** `LI` loads at most 65,535, so a long run takes n as the argument of the entry function. `main (n)` calls `loop (n, 0)`. The function words are `03000000` and `02000006`, and the class has a stack of five words and one argument word.

| PC | Units in hex | Instruction | Note |
|---:|---|---|---|
| 0 | `0220` | MOV r2,r0 | n to the first argument slot |
| 1 | `0130 0000` | LI r3,0 | acc |
| 3 | `2010 0001` | CALL r1,1 | Word 1 becomes `01000005`. Frame base 2, PC 6. |
| 5 | `2221` | RET r2,1 | The result moves to word 0. The process returns. |
| 6 | `0500 0001` | JNZ r0,+1 | `loop`, as in the golden test, with its PCs one lower |
| 8 | `2211` | RET r1,1 | |
| 9 | `0310` | ADD r1,r0 | |
| 10 | `0120 0001` | LI r2,1 | |
| 12 | `0402` | SUB r0,r2 | |
| 13 | `2102 0001` | TAILCALL r0,2,1 | |

It returns the sum of 1 to n modulo 2³² after 14 + 7n fuel: 10 after 42 for n = 4, and `6A5A2920` (1,784,293,664) after 7,000,014 for n = 1,000,000. The frame base is 2 at every step boundary inside `loop`, and word 1 holds `01000005` throughout. With a stack of four words the `CALL` faults with `StackLimit` at PC 3 after 5 fuel.

**The same loop without the tail call.** Replacing the `TAILCALL` by a `CALL` in the same place would be a different program: the record would overwrite n. The loop that calls itself moves its arguments above a record slot first, and returns the callee's result. PCs 0 to 12 are as above, and then:

| PC | Units in hex | Instruction | Note |
|---:|---|---|---|
| 13 | `0221` | MOV r2,r1 | acc to the second argument slot |
| 14 | `0210` | MOV r1,r0 | n to the first |
| 15 | `2000 0001` | CALL r0,1 | The record takes the place of n |
| 17 | `2211` | RET r1,1 | The callee's result is in r1 |

It computes the same sum in 14 + 13n fuel and needs n + 5 words of stack. For n = 4 it returns 10 after 66 fuel in a stack of nine words. In a stack of eight it faults with `StackLimit` at PC 15 after 41 fuel, with the frame base at 5.

**The last word of the stack.** Function 0 has 256 slots (word `FF000000`) and is `CALL r255,1` followed by `RET 0,0`. Function 1 has one slot (word `00000004`) and is `RET 0,0`. The units are `FFF0 20F0 0001 2200 2200`. With a stack of 257 words the call writes `FF000003` to word 255, the frame base becomes 256, and the process returns after 9 fuel. With a stack of 256 words the call faults with `StackLimit` at PC 0 after 3 fuel, and every word of the stack is still zero.

**Moves, counts and the order of refusal.**

| Input | Result |
|---|---|
| `TAILCALL 1,3,k` in a four-slot frame that holds *a, b, c, d* | The callee starts with *b, c, d, d*. The step costs 6. |
| `RET 2,4` in a six-slot frame that holds *a, b, c, d, e, f* | The slots hold *c, d, e, f, e, f*. The step costs 7. |
| `RET 0,0` | Admitted. Nothing moves, and the step costs 3. |
| `RET 1,0`, in any frame | Refused: `unused_field_nonzero` |
| `RET 0,2` in a one-slot frame | Refused: `slot_out_of_frame` |
| `FF01 2200`, which is `RET 0,16`, in a one-slot frame | Refused: `word_count_out_of_range`, which comes before `slot_out_of_frame` |
| Function 0 is `NOP` alone, and function 1 begins with `FE00` | Refused: `runs_off_end` at PC 0. Function 0 is refused before function 1 is read. |
| A class with a stack of one word, a one-slot entry function `RET 0,0` and two argument words | Refused: `entry_arguments_exceed_frame` |
| The same class with no argument word and a two-slot entry function | Refused: `entry_frame_exceeds_stack` |

## Frame states

A frame is in one of three states. The state is not stored. It is the position of the frame in the stack, together with whether the process is collecting.

| State | Which frame | Its PC | Root map |
|---|---|---|---|
| Running | The top frame, when the process is not collecting | The PC of the process | None: no collection is in progress |
| At a reservation | The top frame of a process that is collecting | The PC of the process, which stays at the `RESERVE` (design section 6) | The reservation table, at that PC |
| Suspended at a call | Every frame below the top | The continuation PC in the record directly above the frame | The suspended-call table, at that PC |

| From | Step | To |
|---|---|---|
| No frame | The process starts | Running, with frame base 0 |
| Running | `CALL` commits | Suspended at a call, with a new running frame above it |
| Running | `TAILCALL` commits | Running: the same place and the same record, another function |
| Running | `RET` commits | No frame. The frame below becomes running, or the process has returned. |
| Suspended at a call | The `RET` of the frame directly above commits | Running |
| Running | A `RESERVE` finds too little space | At a reservation |
| At a reservation | The collection ends | Running, at the same `RESERVE` |
| Any | The process is torn down after it has ended | No frame. The stack is discarded. |

There is no fourth state, because only a call instruction puts one frame above another. A closure call and the call of a scoped callback are call instructions of the same kind and leave the same record. A scoped call adds no state: its opening and closing instructions run in a running frame, and between them that frame is suspended at a call. An import, a send, a receive and a spawn create no frame in this process. A process that waits in `receive` has a top frame at that instruction; a waiting process is not collected (design section 5), and what a wait saves is the messaging gate's. The frames below the top are suspended at calls in every case.

## What the collector sees

A collection starts only at a `RESERVE` of the top frame (design section 6). The collector walks the frames from the top:

```text
roots of the frames(process):                    // the process is collecting
    pc, base = the PC and the frame base of the process
    visit the reservation map of pc, in the frame at base
    while base is not 0:
        r    = the word at base - 1               // the record
        pc   = bits 23..0 of r
        base = base - 1 - (bits 31..24 of r)
        visit the suspended-call map of pc, in the frame at base
```

Each pass lowers the base by at least one, so the walk ends.

**The key is a PC and a kind.** Code offsets count from the start of the code section, so a PC names one instruction of one function, and a function ID in the key would repeat it. The kind selects one of two tables, and the walk above shows that the kind is the position of the frame: the first frame visited is at a reservation and all the others are suspended at calls.

**Why the key cannot go stale.** A stale key would be a PC or a kind that no longer describes its frame. The kind is not stored anywhere. The PC of the top frame is the PC of the process, which does not move while the process is collecting. The PC of a suspended frame is in a record, and a record is written once, by the call that suspended the frame, and is not written again before the return that resumes it ([The frame record](#the-frame-record)). Code and maps are immutable parts of the image. The collector moves heap objects and updates the slots that the maps list; it moves no frame and writes no record.

**The two maps at one PC** (R2 finding N06). In design section 6 a `CALL` followed directly by a `RESERVE` needs two maps at the PC of the `RESERVE`. Under this ABI:

```text
100   CALL    r4,f        ; the record is in r4, and the frame of f begins at r5
102   RESERVE 8
104   ... use r5, the result of f, as a reference ...
```

While `f` runs, the frame is suspended at PC 102, and r4 and everything above it belongs to the record and to `f`. After the return, the frame reaches the `RESERVE` at PC 102 with a live reference in r5. The two tables hold the two maps.

**The placement rule.** A map of a suspended call lists only slots below the record slot of its call. The verifier checks it when root maps exist (M5.5): it knows the record slot A of the call instruction that ends at the map's PC. The rule keeps the collector away from the record, from the arguments, which belong to the callee from the moment of the call, and from the result slots, which hold nothing of the caller's until the return. This is the general form of the statement in design section 6 that a continuation map leaves out the result slots. A reservation map lists a slot where a result arrived only for a component of the result that is a reference and is still live.

The layout of the two tables, and whether a PC with no live reference has an entry, are settled with root maps at the allocation gate.

### What a map does not establish

A map says which slots of its frame hold references at its PC. The sections above make sure that the collector applies the right map to the right frame. They do not make sure that a listed slot holds a reference.

The review of this note gives the case. A caller keeps a reference *p* in a slot below its record and passes a second copy as an argument. The callee treats that argument as a scalar, reaches a reservation that collects, and returns the word as it was. The callee's map does not list the word, so the collector does not update it, while it does update the caller's kept copy. The caller's next reservation map lists the returned word as a reference, and it holds the old place of an object that has moved. Every record and every key in this run is right, and the counts of argument and result words agree. What differs is the kind of one word on the two sides of a call.

**The layout rule.** Each function has one layout: the count of its parameter words and which of them are references, and the same for its result words. Every call that can reach the function, direct, tail or through a closure, supplies exactly its parameter words, each of them written. Every return of the function, and of a function it tail-calls, supplies exactly its result words. The code and the maps after a call read the results under that layout.

In a compiled program the rule follows from typing: the slots of a value are a function of its type (design section 6), a call is typed against the type of its callee, and functions that the compiler merges have identical code and identical layouts, hence one set of maps. The compiler also checks the rule where it could be broken, on the lowered program: each function carries its layout, each call the layout it supplies and expects, and an image in which they differ is not emitted. That is a check of the compiler's own passes, and a failure is a compiler defect.

**For an image that no compiler produced** the structural verifier does not check the rule, and it cannot: the rule is about the kinds of values, which is the subject of the typed verifier (design section 18). The same exposure exists with no call at all, since an image of one function can load a number into a slot that its reservation map lists. So what a wrong word in a listed slot can do is not settled by the call family. It is settled where a reference word is followed, by the collector and by every load, and the obligation is the allocation gate's: **a reference word is resolved through one function that gives nothing for a word that denotes no object of the process or of its image**, as the owner of a byte view is resolved under G1. With that, a wrong word harms only the process that holds it.

## Closures

**A function has one list of parameter words.** Slot *i* of a function's frame holds parameter word *i* when the function is entered, whichever instruction enters it. The interpreter knows nothing else about parameters, and it has one way to enter a function.

**A closure is parameter word 0 of its function.** A closure call places the closure reference in the first argument slot, and the function of the closure finds it in its slot 0. It reads what the closure captured by loading fields of that object, with the instructions that load a field of any object.

- Because a function has one list, this holds on every edge. A direct call of a function that some closure names passes the closure in the first argument slot as well. A function that no closure names has no closure parameter.
- Slot 0 is an ordinary reference slot. A root map lists it while the function still needs a captured value, and the collector updates it like any other root. It is not live for the whole activation by rule.
- There is one copy, so nothing is restored after a collection, a return or a tail call. The caller's own closure is in the caller's slot 0, untouched by the call. A tail call to a closure moves the new closure to slot 0 with the other arguments.
- The interpreter has no environment register and nothing to reload.

**One function, one layout.** Take a function that is called by name and also passed as a value:

```sml
val f = fn x => x + 1
val a = f 41
val b = apply (f, 41)
```

`f` is the function of a closure, the value that `apply` receives. Its parameter words are the closure and `x`, and `x` is in slot 1 on both edges. The direct call `f 41` passes the closure, which captures nothing and is a constant of the image (G5 note), in the first argument slot. If the compiler prefers to call a body that takes `x` alone, the body is a second function with its own ID, and the function of the closure is one instruction, `TAILCALL r1,1,body`, which drops the closure for 4 fuel. Either way each function ID has one layout and each PC one meaning for its maps. Which of the two the compiler emits is a choice of closure conversion (M5.4), made on the size report.

**The thirteenth word.** The closure does not count against the language's limit of 12 argument words, and the interpreter's limit of 13 words in one move is the same for every instruction that moves. So a function with a closure parameter and 12 others is reached by a direct `TAILCALL` of 13 words as well as through its closure, for exactly `MAXSTEP` fuel when the words move.

**The closure instructions** arrive with closures (M5.4), with the object layout of the allocation gate. Their frame behavior is fixed here.

| Instruction | The slots A names | Contract |
|---|---|---|
| `CALLC A` | Two: the record slot A and the closure in slot A + 1 | Find the function k of the closure in slot A + 1. Then as `CALL A,k`. |
| `TAILCALLC A,B` | B, with B from 1 to 13. The first, slot A, holds the closure. | Find the function k of the closure in slot A. Then as `TAILCALL A,B,k`. |

Both spans are operand spans under `slot_out_of_frame`, so `CALLC 0` in a one-slot function and `CALLC 255` in any function are refused at admission, and the read of the closure slot is inside the frame like every other read. Each instruction finds the function before it writes a word, so a closure call that faults has changed nothing.

**Finding the function is checked.** In an image that no compiler produced the word in the closure slot can be anything. For every admitted image a closure call either faults before it writes or continues at the entry of a function of the image. How a reference word is resolved to an object, what makes that object a closure, and what guarantees that the function ID it holds is below the count of functions belong to the closure layout of the allocation gate.

**Whether a closure call compares layouts is open.** Nothing above rests on a comparison of the argument and result words of the call with those of the function. No access outside a frame depends on it ([The frame invariant](#the-frame-invariant)), a comparison of counts would not catch the case of [What a map does not establish](#what-a-map-does-not-establish), where the counts agree, and the function word holds no widths to compare. Whether release 0.1 has such a check is put to the owner, with the options and what each needs: see [Questions for the owner](#questions-for-the-owner).

*Rejected:* a hidden slot with a cached copy in the interpreter. It is two copies of one reference, with a rule for which is authoritative and three places where the cache must be reloaded, and it makes every map of a closure's function list a slot whether or not the function still needs it. *Rejected:* a closure parameter only on the edges that go through a closure. One entry PC would then have two layouts, with `x` in slot 0 on one edge and in slot 1 on the other, and no map at a PC of the function could be right for both.

## Regions belong to the process

The region marks are a stack of the process. `ENTER` pushes a mark and `LEAVE` removes the innermost one. A call, a tail call and a return leave the marks as they are, and no frame record holds a region depth.

A mark records what made it: an `ENTER`, or the opening instruction of a scoped call ([Scoped calls](#scoped-calls)). `LEAVE` closes a region, so it removes the innermost mark only if an `ENTER` made it. It faults with `RegionLimit` when the process has no mark and when the innermost mark is that of a scope. The test is one comparison on a mark that `LEAVE` reads in any case, and it prevents two things: an instruction of 2 fuel that sets off the release of a host resource, and a scope whose mark goes without its closing instruction.

In a compiled program a `region` block is opened and left by the same activation, because the block is a syntactic scope, the language has no exceptions, and a call inside a block is not a tail call (design section 5). The count of open regions at a return therefore equals the count at the call, and neither condition of the fault arises.

*Rejected:* a region depth saved in the record, with `LEAVE` faulting when the function has no region of its own open and `RET` faulting when one is. In a compiled program neither test can fail. In a hand-assembled program they turn a region left open, or closed by the wrong function, into a fault. Without them such a program has a defined result, the same on every schedule, and no access outside the process's memory: the marks are a bounded stack that is checked at both ends, and a region holds no host resource. The tests would cost a field, two comparisons on every return and leave, a fault path in `RET`, and a rule about what a tail call does to the saved depth. Region depths that are checked across every edge are part of the typed verifier (design section 18), and the tracker idea `static_region_depth_in_verifier` is the way to that property without run-time tests.

## Scoped calls

A scoped operation such as `Rx.take` or `Tx.send` acquires a host resource, runs a callback and releases the resource (design section 13).

### Three instructions that stay together

**The cleanup of a scope is on its region mark, and the callback is called by an ordinary call.** The compiler lowers a scoped operation to three consecutive instructions that name one record slot:

1. The **opening instruction**. When it opens the scope it does so in one step: it acquires the resource, pushes a mark that records the scope, places the descriptor in the new region and writes the callback's argument, a view or a writer, into the argument slots of the call.
2. The **call** of the callback: a closure call, or a direct call when the compiler knows the function.
3. The **closing instruction**. It reads the callback's result, commits or abandons accordingly, releases the resource, removes the mark and writes the result of the operation.

Admission keeps the three together. An opening instruction is admitted only when a call with the same record slot and then the closing instruction of the same import follow it directly, a closing instruction is admitted only there, and neither the call nor the closing instruction is a branch target. The three are in one function, because an instruction does not run from one function into the next. So in every admitted image the closing instruction is reached in one way: its own opening instruction opened the scope, the call between them was made, and that call returned.

### What the opening instruction can do

| Outcome | What it does | Where the process continues |
|---|---|---|
| It opens the scope | Everything of item 1 above, in one step | At the call |
| It declines | The host does not grant the request: `Tx.send` finds no free transfer record, and its result is `Busy`. The instruction writes that result to the result place of the operation. It acquires nothing, pushes no mark and leaves every mark as it was. | After the closing instruction |
| It faults | `RegionLimit` when no mark is free or the descriptor does not fit under the ceiling, or a fault that the driver gate defines. The fault is paid for and changes nothing. | Nowhere: the process has ended |

Every check that can decline or fault is made before anything is acquired, so no outcome leaves a resource without a mark or a mark without a resource.

**One continuation, one result place.** Whether the operation was declined or ran to its close, the code continues at the instruction after the closing instruction and finds the result of the operation in the same slots. The opening and the closing instruction both name those slots, and the rows of the driver gate say which they are. A declined open skips the call and the close, so it cannot run the callback without a resource and cannot remove a mark that belongs to an enclosing scope. No instruction of the three carries a branch offset, and the compiler assigns slots for one continuation.

### The closing instruction is the commit point

A scope is open from the step in which its opening instruction opens it to the step in which its closing instruction commits. The return of the callback does not close it. Between the callback's `RET` and the closing instruction there is a step boundary like any other, where the process can be paused and can be ended.

The closing instruction decides, in one step, what the operation did: a writer's block is sealed and submitted or goes back to the pool, a stream's consumed count is applied, an observed request is released. Where design section 13 says that something happens when a callback returns, it happens in this step. A process that ends before the step commits has abandoned the operation, whatever its callback returned.

| The process is at | The scope | If the process ends here |
|---|---|---|
| The opening instruction | Not open | Nothing was acquired |
| The call, after the scope opened | Open | Abandoned |
| Any instruction of the callback or of what it calls | Open | Abandoned |
| The closing instruction, after the callback returned | Open, with the callback's result in the slots | Abandoned: nothing is submitted, consumed or observed |
| The instruction after the closing instruction | Closed | Nothing is left to do |

The second and the fourth row are the two boundaries that this lowering adds to those of the callback itself. An expiry of the scope's deadline that the engine observes at either of them ends the process, and the operation is abandoned.

### Two things remove a scope's mark

**The closing instruction of the scope and the teardown of the process remove a scope's mark, and nothing else does. Each resolves the scope as it removes the mark:** the closing instruction by the callback's result, and teardown by abandoning it. Teardown removes the marks of a process from the innermost outward, so scopes are resolved in the reverse of the order in which they were opened.

The mark exists from the step that acquires the resource, it is removed by a step that resolves the scope, and a mark that is gone cannot be removed again. So each scope is resolved exactly once, in every admitted image.

**A resource that an open scope holds is resolved through its mark and in no other way.** The teardown of a process removes its marks before it does anything else. The teardown of requests, registrations and blocks (design sections 12 and 13) therefore meets no reserved writer and no observation in progress: each has been resolved, as abandoned, with its mark. The release reads the mark and the engine's own table of scopes. It does not ask whether the process is alive or what its generation is, so the moment at which the engine advances the generation cannot make a release miss its resource.

A mark holds scalars only: the saved bump offset, the saved ceiling and what names its scope in the engine's own table. It holds no managed reference, and the release reads nothing that the program can write. The descriptor is an object in scratch. The collector reaches it as it reaches every object of an open region, by walking scratch, and not through a frame.

So no activation carries a cleanup record, and there is no boundary to protect. A frame and a record hold nothing that must be released, and nothing a call, a tail call or a return does can reach a mark.

### A close removes the mark of its own open

The closing instruction removes the innermost mark only if a scope's opening instruction made it, and faults with `RegionLimit` otherwise, as `LEAVE` does in the opposite case. With the rule that keeps the three instructions together, this is enough for the following to hold in every admitted image: **a closing instruction that commits removes the mark that its own opening instruction pushed.**

The argument is short. A frame that has opened a scope is at its call or suspended at it until the callback returns, and is then at its closing instruction. It cannot return or be replaced by a tail call before that instruction commits. So every scope that was opened after this one was opened by a frame above this one, and each of those frames has gone, which it could do only after its own closing instruction committed. Only a closing instruction removes a scope's mark while the process lives. By induction over the closing instructions in the order in which they commit, each removed its own mark, so the mark of this scope is still there and is the topmost mark of a scope. The closing instruction commits only if the innermost mark is that of a scope, and then it is this one.

| Property | Holds for | By |
|---|---|---|
| A closing instruction is reached only through its own opening instruction and the return of the call between them | Every admitted image | Admission: the three instructions are together, and the call and the close are not branch targets |
| `LEAVE` never removes the mark of a scope, and a closing instruction never removes the mark of a region | Every admitted image | One test of the innermost mark in each, at run time |
| A closing instruction that commits removes the mark of its own open | Every admitted image | The two rows above |
| Each scope is resolved exactly once | Every admitted image | Only the close and teardown remove its mark, and each resolves as it removes |
| Neither test ever fails, and a function returns with the regions open that were open when it was called | Compiled programs | The compiler: a `region` block is a syntactic scope |

What a hand-assembled image can still do is leave or keep an ordinary region in the wrong function. That changes what its own scratch holds and reaches no host resource.

### Failures inside nested scopes

A process is inside the callback of an outer `Tx.send`, whose mark is *m₁*, and runs an inner `Rx.take`.

| Event | Result |
|---|---|
| The inner open declines | The inner operation's error is in its result place. *m₁* is untouched, and the outer callback continues after the inner closing instruction. |
| The inner open faults with `RegionLimit` | The process ends. Teardown removes *m₁*: the writer's block goes back to the pool and nothing is submitted. |
| The inner open succeeds and the call of the inner callback faults with `StackLimit` | The process ends with the marks *m₁* and *m₂*. Teardown removes *m₂* and then *m₁*: the loan is returned, then the writer is abandoned. |
| The inner callback has returned, and the engine ends the process before the inner closing instruction, for an expired deadline | As the row above. The inner operation is abandoned, whatever its callback returned. |
| The inner closing instruction commits | *m₂* is removed and the inner scope is resolved by its callback's result. *m₁* is untouched. |
| Hand-assembled: the inner callback executes a `LEAVE` | `RegionLimit`, because the innermost mark is *m₂*. The process ends and teardown removes both marks. |
| Hand-assembled: the inner callback returns with an `ENTER` it has not left | The inner closing instruction faults with `RegionLimit`. Teardown removes the region's mark, *m₂* and *m₁*. |

**The preflight.** R2 finding N25 asks that what a scoped call needs be checked before the host acquires anything: a region mark, room for the descriptor, the callback's frame and the cleanup record. The opening instruction checks the mark and the room before it acquires. The mark is the cleanup record, and it is pushed in the step that acquires the resource, so the process holds the means of release from that step on. The callback's frame needs no check in advance. If the call that follows faults with `StackLimit`, the process ends and the mark is removed like any other. The checks that the opening instruction makes on the host's side (the quota of scopes, the request slot, the transfer record) are the driver gate's.

### The scenario of finding E7

A recursive parser is used in two ways: called directly, and passed to `Rx.take` as the callback.

```sml
fun parse (frame, acc) =
  case Frame.next frame of
    NONE => acc
  | SOME (item, rest) => parse (rest, add (acc, item))

fun handle rx = Rx.take (rx, fn frame => parse (frame, empty))
```

`parse` is compiled once, and its call of itself is a `TAILCALL`. In `handle`, the opening instruction pushes mark *m* and writes the view of the loaned frame into the argument slots. The call writes a record into a slot of `handle` and starts the callback. The callback's last call, of `parse`, is a tail call: it replaces the callback's slots. Each call of `parse` by itself replaces them again. Through a million items the frame base is the same at every entry of `parse`, and the stack holds the frame of `handle`, one record, the frame of `parse` and, while they run, the frames of the calls that `parse` makes and that return before its tail call, such as `Frame.next` and `add` when they are not inlined. Mark *m* and the record are not touched. When `parse` returns, `handle` continues at the closing instruction, which releases the loan and removes *m*.

Nothing marks `parse` as a callback, and the compiler has no rule about functions that might be one. A call in the last position of a callback is a proper tail call. R2 finding N25 proposes to prohibit it until the cleanup obligation can be transferred; here the frame holds no obligation to transfer. The call of the callback itself is never a tail call of `handle`: it is the second of the three instructions, and the closing instruction follows it.

The tracker idea `entry_trampoline`, an entry activation that cannot be replaced and that carries the cleanup, is not adopted: the mark carries the cleanup and there is nothing to make irreplaceable. The part of its claim that stays is that frames above a scope make tail calls in constant stack. Two tests settle it: the million tail calls of M4 for the frame stack, and the same parser as a callback when scoped calls exist (M9b.2).

### The points of finding B4

| Point of B4 | Answer |
|---|---|
| The parent may have cleanup state in addition to its return metadata | The parent's cleanup state is a region mark, in process control. Its return metadata is the ordinary record of the call. |
| A result slot of the callback must stay dead until the callback has committed its result | The callback is called by an ordinary call. Its result slots are above the record slot, and a suspended-call map cannot list them (the placement rule). |
| A cleanup record must hold no managed reference or have a layout that the collector can scan | A mark holds scalars only. The descriptor is an object with a shape, in scratch. |
| A process can be ended with a partly copied object and several scopes open | The teardown of a process removes its marks, resolving each scope, and discards its memory without visiting an object or a frame. A partly copied object lies beyond the free offset (design section 6). |

The scenario of R2 finding N25, a process inside an outer `Tx.send` and an inner `Rx.take` when a reservation starts a collection, has two marks that record scopes, two descriptors in scratch, and ordinary frames with ordinary maps.

*Rejected:* one instruction that pushes a marked frame record, so that returning through the record releases the resource. Every `RET` would test the mark. The release, with the handling of the callback's result for each kind of scope, would be part of `RET`. The record would need a field for the scope, and the callback's frame would need a preflight. *Rejected:* an entry trampoline, a small frame between the caller and the callback. It is a second frame and a second record for each scope, in order to hold a continuation that the caller's own frame holds already. *Rejected:* an opening instruction with a branch offset for the declined case. The target is always the instruction after the closing instruction, so the operand would state what the layout of the three already says, and admission would need a rule that the two agree. *Rejected:* letting `LEAVE` remove any mark and release what it records. It is one rule fewer and still resolves every scope once. It also lets a closing instruction act on the scope of an enclosing operation after a callee has removed its own, and it charges 2 fuel for a release.

## Functions and the code section

**The function table is one 32-bit word for each function.**

| Bits | Field | Meaning |
|---|---|---|
| 23…0 | Entry | The PC of the function's first code unit |
| 31…24 | Last slot | The number of the function's last slot, 0 to 255. The frame has that many slots plus one. |

The table has no count field: the count of functions is the size of the section divided by four. It is at most 65,536, the range of a function ID in a trailing unit, so the count itself needs a type wider than an ID. A `CALL` reads one word of the table.

**The functions tile the code section.** The entries ascend strictly, the first is 0, and the last is below the count of code units. The code of a function runs from its entry to the entry of the next function, and the code of the last function to the end of the section. Every code unit therefore belongs to exactly one function, every function has at least one unit, and no end offset exists that could contradict an entry. An image with no function has an empty code section. The table in ascending order also gives the function of a PC by binary search, which is what a backtrace and a listing use.

**Admission is the admission of G1, applied to each function.** Its input is a role, a function table and a code section. Each function is admitted with its own code units and its own last slot, by the two passes and the rules of design section 9. "The code" in those rules is the code of the function. It follows, with no rule added, that an instruction does not run from one function into the next (`truncated_instruction`), that a branch lands on an instruction start of its own function (`branch_target_not_start`), that the last instruction of a function does not fall through into the next function (`runs_off_end`), and that an operand is checked against the frame of the function that holds it (`slot_out_of_frame`). PCs stay offsets from the start of the code section, in refusals as everywhere.

**Neither rule of the function as a whole remains.** A byte that holds the number of the last slot states every frame size from 1 to 256 and no other, so `slot_count_out_of_range` has no input that could break it. This confirms the tracker idea `slots_minus_one`. Under tiling a function has at least one code unit, and a table of one function over an empty code section breaks `functions_do_not_tile`, so `empty_code` has none either. Both are removed. M1's single function is a table of one word with entry 0.

**One order of refusal.** An image is refused for the first rule that fails, in this order: the rules of the image, in the order of the table below; then the functions, in the order of the function table, which is the order of their code; within a function the first pass before the second; within a pass the lowest PC; and at one PC the order of the rules. Admission of a function is G1's, and admission of an image stops at the first function that is refused. For an image of one function the order is G1's.

The call family adds these refusals. The first three concern the image and are checked before any function is admitted; they name the rule and, where there is one, the function.

| Rule | Refused when | The failure it prevents |
|---|---|---|
| `code_section_size` | The code section has an odd count of bytes, or more than 2²⁴ code units | Half a code unit; a PC that a record or a function word cannot hold |
| `function_table_size` | The size of the function table is not a multiple of four bytes, or it holds more than 65,536 words | Part of a function word; a function that no ID can name |
| `functions_do_not_tile` | The first entry is not 0, an entry is not above the one before it, the last entry is not below the count of code units, or there is code and no function | Code that belongs to no function or to two, and a function with no code |
| `word_count_out_of_range` | The B of a `RET`, a `TAILCALL` or a `TAILCALLC` is above 13, or the B of a `TAILCALLC` is 0 | A step that costs more than `MAXSTEP`; a closure tail call with no closure |
| `function_id_out_of_range` | The k of a `CALL` or `TAILCALL` is not below the count of functions | A read past the function table |

The last two belong to the first pass. Its rules, in order, are `undefined_opcode`, `truncated_instruction`, `redundant_prefix`, `unused_field_nonzero`, `word_count_out_of_range`, `slot_out_of_frame`, `shift_amount_not_below_32`, `function_id_out_of_range` and `test_only_in_app`. That is the order in which a decoder learns things: the fields of the instruction word, then the trailing unit, then the role. A count is judged as a count before a span is derived from it, so a B above 13 is refused as `word_count_out_of_range` whether or not B slots fit the frame.

`slot_out_of_frame` covers the slot operands with no change to its wording: the A of `CALL` names one slot, the A of `CALLC` two, and the A of `RET`, `TAILCALL` and `TAILCALLC` names B slots. `unused_field_nonzero` covers an A that names no slot. `runs_off_end` gains the returns and the tail calls as instructions that do not fall through. A `WIDE` prefix extends A and B as it does everywhere.

No rule compares the B of a `TAILCALL` with the callee, or the B of a `RET` with a caller. Neither comparison protects memory, and the function word holds no argument or result width for it. Those widths have no reader in the interpreter or in the structural verifier. The compiler keeps them for its check of the layout rule, the debug section carries them for listings, and the typed verifier will need them (design section 18).

*Rejected:* an end offset or a length for each function. It is a second statement of what the next entry says, and each pair of the two can disagree in two ways. *Rejected:* a function word of eight bytes with argument and result widths. No rule of this note reads them; option (b) of [Questions for the owner](#questions-for-the-owner) is the one thing that would. *Rejected:* a PC relative to the function. Every record and every map key would need the function as well. *Rejected:* two passes over the whole code section, with one order by pass, PC and rule across all functions. A refusal in a later function would then come before a second-pass refusal in an earlier one, and admission could not stop at the first function it refuses.

## Changes to what G1 states

| G1 states | With this note |
|---|---|
| Eleven admission rules, the first two being `slot_count_out_of_range` and `empty_code` | Nine of them remain. A function declares the number of its last slot, and the functions tile the code. |
| Admission takes a role, a slot count and a sequence of code units | Admission takes a role, a function table and a code section, and admits each function with its last slot and its code units. M1's single function is the case of one function at entry 0. |
| The first refusal is the least by pass, PC and rule | The least by image rule, function, pass, PC and rule. For one function the two are the same. |
| `unused_field_nonzero`: an operand field that the instruction does not use | Also an operand that names no slot: the A of a `RET` or a `TAILCALL` whose B is 0 |
| `LEAVE` faults with `RegionLimit` if the function has no region open | It faults if the innermost mark of the process is not that of a region: there is none, or a scoped call made it. In M1's single frame, with no scoped call, the two are the same. |
| `runs_off_end`: only `JMP` and `HALT` cannot fall through | Also the returns and the tail calls |
| A destination is written only after all sources are read | For an instruction that moves a run of words, the result is the one that reading every source first gives |
| Four results of a call of the interpreter | A fifth, *returned* |
| The saved state is the PC, the slots, the region state and the status | Also the frame base and the whole frame stack |
| The entry frame holds its arguments and zero in every other slot | Unchanged. It follows from a stack that is zero at the start, and class admission keeps the arguments inside the frame. |

Everything else in the G1 note stands, and the call family is built on it: each of the three instructions is one step with one cost, charged before it has any effect, and a fault is paid for and changes nothing.

## Concurrency and failure

The interpreter is a single-threaded function of the saved state and the quantum, as under G1. The frame stack is private to its process. No interrupt handler and no other process reads or writes it.

**Ended and torn down.** A process *ends* in the interpreter: by a fault, by *returned*, by `HALT` in a test, or because the engine ends it. Its saved state then stays as the last committed step left it, with the PC, the stack, the result words and the marks, and every later call of the interpreter returns the same result. The engine then *tears down* the ended process (design section 11). Teardown removes the marks from the innermost outward, resolving each scope, then does the rest of its work, and the stack is discarded as memory. Nothing reads the saved state after teardown begins.

| Failure | Result | What is left behind |
|---|---|---|
| An image breaks one of the rules above | A refusal: the rule, and the function or the PC | Nothing. No admitted code exists. |
| A process class breaks one of the two rules of the entry frame | A refusal at admission of the class | Nothing. No process of the class exists. |
| A frame does not fit the stack | The fault `StackLimit` | The process has ended at the instruction, with the cost charged, no word of the stack written and the frame base unchanged |
| A closure call finds no closure in its closure slot | A fault that the allocation gate names | As for `StackLimit` |
| A `LEAVE` or a closing instruction finds an innermost mark of the other kind | The fault `RegionLimit` | As for `StackLimit`. The marks are as they were, and teardown removes them. |
| An opening instruction is declined by the host | The error result of the import | Nothing acquired and no mark |
| A process ends for any reason while frames are suspended or scopes are open | The result of that end | Teardown removes the marks from the innermost outward and resolves each scope as abandoned. The stack is discarded. No frame is visited. |

Deep recursion that is not a tail call ends in `StackLimit` (design section 5). The fault is a resource fault, outside the reference semantics.

## Costs against the least needed

A call must record where the caller continues and where its frame is, must find where the callee starts, and must know that the callee's frame fits. A return must restore the two facts. Nothing else is necessary, and the instructions do nothing else.

| Step | Function words read | Stack words read | Stack words written | Fuel |
|---|---:|---:|---:|---:|
| `CALL` | 1 | 0 | 1, the record | 3 |
| `CALL` that faults | 1 | 0 | 0 | 3 |
| `RET` with the result in place | 0 | 1, the record | 0 | 3 |
| `RET` that moves B words | 0 | B + 1 | B | 3 + B |
| `RET` in the entry frame | 0 | 0, or B when it moves | 0, or B | 3, or 3 + B |
| `TAILCALL` with the arguments in place | 1 | 0 | 0 | 3 |
| `TAILCALL` that moves B words | 1 | B | B | 3 + B |
| `TAILCALL` that faults | 1 | 0 | 0 | 3, or 3 + B when A is not 0 |
| A frame, for the collector | 0 | 1, the record, and one map lookup by PC | 0 | As design section 6 charges roots |

No call, tail call or return allocates, zero-fills, decodes an instruction twice or searches a table. A call and the return that answers it cost 6 fuel plus the result words that the return moves, 7 in the golden test, and one word of stack beyond the caller's and the callee's own slots. The stack that a chain of calls uses is, for each suspended frame, its record slot number plus one, and the whole frame of the top function.

What the caller pays is the placing of the arguments in consecutive slots, which a call that copied them would need as well, and the reading of results from the place of the arguments. Whether the compiler computes an argument directly in its slot or moves it there is slot assignment (M4.5).

Each figure has a counting test in [Tests M4 derives](#tests-m4-derives). The fuel is counted by the conservation test of G1. The reads and writes are counted where they are made: the interpreter reaches a word of the frame stack through two functions and a word of the function table through one, and in the host test build these count their calls. Comparing the stack before and after a step cannot do it, because a step can write a word with the value it already held.

## What the specifications must gain

Nothing is edited here. Relation and constraint names are proposals; the facts and the findings are the requirement.

**`spec/isa`**

1. Rows for `CALL`, `TAILCALL` and `RET`, with flows of their own (a call, a return, a tail call) so that fall-through still comes from the flow.
2. Operand facts that the three need: an operand that is a count and not a slot, with its range; a slot operand whose span is the value of another operand, and is unused when that value is 0; a cost with a part for each word moved and the condition that A is not 0.
3. Constants: the greatest count of words moved, derived as `MAXSTEP` less the cost of a call (13); the slots of a frame record (1); the bits of a PC (24).
4. `fault` gains `:stack_limit`. The result kinds gain `:returned` with a count of words.
5. `reason` loses `slot_count_out_of_range` and `empty_code`, and a program's frame is a last slot typed 0 to 255. It gains `word_count_out_of_range` and `function_id_out_of_range`, at their places in the order of the first pass, and the two rules of the entry frame.
6. A program has functions: for each, an entry and a last slot. Starts, refusals and the slot check are derived for each function from its own range and its own frame. `first_refusal` is the least row by function, pass, PC and order.
7. A program has a class: the entry function, the stack size and the argument words. The model's state gains the frame base and the stack as words keyed by fuel spent, and rules for the three instructions.
8. `partition_dependent_state` compares the stack words and the frame base as well.
9. A constraint that the frame of every state ends inside the stack, with a broken variant in which `CALL` commits without the comparison. A constraint that the record of a suspended frame does not change between the call that wrote it and the return that reads it, with a broken variant in which `TAILCALL` writes the word below slot 0.
10. Cases: the golden test with its complete results, and every vector of [Worked vectors](#worked-vectors); one refused program for each rule that is added or reordered, each one edit of a valid case.

The mark that records what made it, and the fault of `LEAVE` on the mark of a scope, enter the model with scoped calls (M9b.2).

**`spec/image`**

1. The function word and the frame of the code section as layouts: a field that is a run of bits inside a 32-bit word (the entry, the last slot), which the `field` relation cannot state while it holds scalar sizes only.
2. The three image rules of the table above, each with a broken image that breaks only it.
3. Named bounds: 2²⁴ code units, 65,536 functions.

**`spec/layout`**

Nothing from this note alone. The allocation gate adds the closure and descriptor layouts; what it takes from here is that a closure names its function, that a closure's function receives the closure in slot 0, and that a region mark holds no reference.

**`spec/ownership`**

The driver gate adds the two boundaries of [The closing instruction is the commit point](#the-closing-instruction-is-the-commit-point) to the transitions at which the exploration ends a process, and the declined open as a transition that changes nothing.

No TLA+ model is needed for the call family. It has no ordering in time to explore: each instruction is one atomic step of one process.

## Tests M4 derives

Each test has a passing case and a seeded failure that shows the check ran. As in the G1 note, a seed is an edited input or a deliberately wrong adapter around `interpret`. The counts of reads and writes are the one thing these tests ask of the host test build of the runtime. Every interpreter suite also runs under the single-step schedule.

### Interpreter and verifier (M4.2, M4.7)

| Test | Passes when | Seeded failure |
|---|---|---|
| Golden trace | The golden test returns one word, 10, after 42 fuel; the stack is 6, 4, 0, 0 after the `CALL` and 10, 10, 10, 1 at the end; states by fuel spent equal the specification's | `LI r1,4` changed to `LI r1,3`: the process returns 6 after 35 fuel |
| A million tail calls in constant stack | The loop with an entry argument, n = 1,000,000, in a stack of exactly five words, returns `6A5A2920` after 7,000,014 fuel; the frame base is 2 at every step boundary inside `loop` and word 1 holds `01000005` throughout | The loop without the tail call. With n = 4 in nine words it returns 10 after 66 fuel, which shows that it computes the same sum. In eight words it faults with `StackLimit` at PC 15 after 41 fuel. |
| Differing layouts | `even` and `odd` with different argument counts and frame sizes, each calling the other by `TAILCALL`, 100,000 times: the result is right and the frame base never moves | The larger of the two frames made one slot larger than the stack allows: `StackLimit` at the first tail call into it |
| Overlapping move | `TAILCALL 1,3,k` and `RET 2,4` give the two results of the vector table | An expected stack computed by copying in descending order disagrees with the interpreter |
| The last word of the stack | The vector with 256 slots and a stack of 257 words: the record is `FF000003` and the process returns | The stack one word smaller: `StackLimit`, with the cost charged and the PC, the frame base and every stack word as before the step |
| Words a step writes | A step is run from two stacks that agree on the words it reads and differ in every other word. Afterwards the two agree in the words the step writes, which are the record slot after a `CALL`, slots 0 to B − 1 after a move, and none after `RET 0,B`, `TAILCALL 0,B,k` and a step that faults, and they still differ in every word that the step neither reads nor writes. This holds when the record has the value its slot already held. | A harness that expects two words written by a `CALL` |
| Counted accesses | For each row of the cost table, the counts of function words read, stack words read and stack words written around one step are at most the figures of the row | The figure for a `CALL` lowered to no word written: the test fails with a count of 1 |
| Conservation | For every call of the interpreter, the fuel spent is the sum of the costs of the steps it ran, with 3 for `CALL` and 3 or 3 + B for `RET` and `TAILCALL`, a `TAILCALL` that faults included | A harness cost table with `RET` at 3 for every A |
| Equal prefixes | Random programs of several functions with calls, tail calls and returns, random quanta from 0 to 40: after every call of the interpreter the whole saved state, every stack word included, equals the reference state at the same fuel spent | An adapter that clears the stack words above the running frame after each call of the interpreter |
| What a frame holds | In a process that has not used the word, a callee that reads a slot it has not written gets zero, under every schedule | The same read after an earlier call whose callee wrote 7 to that word gives 7, under every schedule |
| Returned | A `RET` in the entry frame ends the process with the count B and the words in slots 0 to B − 1; every later call returns the same and spends nothing | The same function called by another: the caller continues |
| The start | A class with *n* = *F* = *W* = 2 is admitted and its process runs with its two argument words in slots 0 and 1. Starting a process from anything but an admitted class does not compile, which is kept as a negative compile test. | The two refused classes of the vector table, each refused with its rule |
| Functions tile | A two-function image is admitted function by function, and its instruction starts are the specification's | A branch in function 0 to the entry of function 1: `branch_target_not_start`. Function 0 ending in `ADD`: `runs_off_end`. |
| Order of refusal | The image whose function 0 is `NOP` alone and whose function 1 begins with `FE00` is refused with `runs_off_end` at PC 0; `FF01 2200` in a one-slot frame with `word_count_out_of_range`; `RET 1,0` with `unused_field_nonzero` | Function 0 given a `RET 0,0` after its `NOP`: the refusal becomes `undefined_opcode` at PC 2 |
| One rule, one sample | For each of the five rules of [Functions and the code section](#functions-and-the-code-section), and for `slot_out_of_frame` on the A of each of the three instructions, a valid image with one edit is refused with exactly that rule | The image without the edit is admitted |
| Fuzz | Arbitrary function tables, code and classes: no crash and no read outside the input. What is admitted runs under a random schedule in a small stack that is an allocation of its own, so that an access outside the stack is a sanitizer report, and there is none. | A corpus entry for each rule is refused with it |

### Compiler (M4.5, M4.8)

M4 compiles first-order code over scalars. The cases that need closures, regions or a callback are listed under the milestone that brings them.

| Test | Passes when | Seeded failure |
|---|---|---|
| Tail-call selection | A call of a first-order function in tail position is emitted as `TAILCALL`, and the listing shows it | The same call with its result used afterward, as in `1 + loop (n − 1, acc)`, is emitted as `CALL` |
| Constant stack, compiled | A compiled loop of a million iterations over `u32`, written as a tail call, runs in a stack that holds two frames and returns `6A5A2920`. The sum wraps, which a `u32` does and a default `int` would fault on. | The loop written with the call not in tail position ends in `StackLimit` and never in another result |
| Permuted arguments | `loop (y, x, n − 1)`, a tail call that exchanges two of its own parameters, agrees with the evaluator | A hand-edited image that places the arguments by two moves and no temporary: the result differs from the evaluator's |
| Slots across a call | Generated programs with values live across calls, and with results used after further calls, agree with the evaluator | A slot assignment with one live value placed above the record slot, as a hand-edited image: the result differs from the evaluator's |
| The layout rule | Every generated program passes the compiler's check of the lowered program: each call supplies the callee's parameter words and expects its result words | A lowered program with one argument word removed from one call is refused by the check and no image is emitted |
| Frame limits | A function that needs more than 256 slots, or more than 12 argument or result words, is rejected with a diagnostic, and so is an entry function whose argument and mailbox need more than 12 words | The same function at exactly 256 slots and 12 words compiles and runs |

### Derived later from this note

- **M5.4.** A closure reads its captures through slot 0. `CALLC 0` in a one-slot function and `CALLC 255` are refused with `slot_out_of_frame`. A closure call on a word that denotes no closure faults and writes nothing. The function `f` of [Closures](#closures), called by name and through `apply` with inlining off, agrees with the evaluator on both edges. A tail call to a closure moves 13 words for exactly `MAXSTEP` fuel, and so does a direct `TAILCALL` of a function with a closure parameter and 12 others.
- **M5.5 and M5.7.** The `CALL` followed directly by `RESERVE`, collected in both states. A map of a suspended call that lists the record slot or a slot above it is refused. The closure in slot 0 is updated by a collection. The layout check of the lowered program covers which words are references. The case of [What a map does not establish](#what-a-map-does-not-establish), as a hand-edited image, is reported by the shadow interpreter of M5.5.
- **M6.** A call that is the last thing a `region` block does is emitted as `CALL`, and a recursive cycle of that shape is the build error of design section 5.
- **M8.** The count of argument words of a class is derived from its argument schema. A hand-edited image whose class has an argument wider than its entry frame is refused with `entry_arguments_exceed_frame`. The start step writes exactly that count of words.
- **M9b.2.** The E7 parser as a callback of `Rx.take`, a million items, with `Frame.next` and `add` not inlined: the frame base is the same at every entry of `parse` and the stack stays under a constant bound. Every row of [Failures inside nested scopes](#failures-inside-nested-scopes), with each resource released exactly once. A process ended at each row of the table of [The closing instruction is the commit point](#the-closing-instruction-is-the-commit-point). An opening instruction without its call and its closing instruction, a closing instruction elsewhere, and a branch to the call or to the closing instruction are each refused at admission.

## Where the design records this

| Section | What it states |
|---|---|
| 6, "Collection points and root maps" | Maps keyed by PC and kind; the placement rule; the closure in slot 0; what a map does not establish, and the layout rule |
| 9, "A slot machine" | The last slot; functions tiling the code section; what a frame holds; the entry frame and the two rules of class admission |
| 9, "Call and return" | The window, the record, the three instructions with their operands and costs, the frame invariant, closures and the one list of parameter words, regions, *returned* |
| 9, "Stop invariant" | The two observable states of a call; the boundaries of a scoped call |
| 9, "Bring-up instruction slice" | Nine admission rules and the one order of refusal; `LEAVE` and the mark of a region; `runs_off_end` |
| 10, "Container version 1" and "Verification" | The code section and the function word; the image rules; admission function by function, in order |
| 13, "Scoped resources" | The three instructions and what keeps them together; the declined open; the closing instruction as the commit point; the two things that remove a scope's mark |
| 20, "Design gates" | The questions of this gate, with those that G1 and G6 passed to it and the review of this note |

## What other gates own

Each row states what is fixed here and what this note asks of the owner of the rest.

| Subject | Fixed here | Owner of the rest, and what it must keep |
|---|---|---|
| A zero frame stack at the start of a process | The requirement, and that no instruction of a process runs before it holds | G2 and G6: where the clearing is done. The clearing that an app can cause is bounded for each period and charged to that app, under repeated reuse of one slot. A test runs short-lived children of one slot beside another runnable app. |
| The arguments of a process's entry function | They are words 0 to *n* − 1 of the stack, and *n* ≤ *F* ≤ *W* by class admission | G6: the start step writes exactly the *n* slot words of the argument and no slot word beyond them, with *n* derived from the schema it decodes by. Its charge is G6's. |
| The slots that a receive writes | They are an operand span of the receive instruction, checked by `slot_out_of_frame` | G6: the span is the slot words of the mailbox's type, with the origin and the count, taken from the validated schema |
| The width of a sendable type in slots | A value that crosses a call is at most 12 words, and the argument of a class with its mailbox is at most 12 | G6: the limit of a sendable type, which its two limits of objects and heap words do not give |
| The two rules of the entry frame | The rules and what they prevent | G8a: their wording, and where they are checked when host policy lowers a stack reservation |
| A process that has returned | The result, where its words are and until when | Design section 12; G6 |
| Closure objects and recursive groups | The closure is parameter word 0, and it names its function; the spans of the two closure instructions; a closure call faults before it writes or reaches a function of the image | G4: the layout, and how the function is found |
| What a reference word denotes | Nothing | G4: one function resolves a reference word and gives nothing for a word that denotes no object of the process or of its image, for the collector and for every load |
| Root-map tables | The key, the walk and the placement rule | G4 and M5.5: the layout, empty maps, the verifier's checks |
| Reservations across calls | Nothing | G4 |
| Scopes | The three instructions and the admission that keeps them together; the outcomes of the open; the close as the commit point; what removes a mark; no frame takes part | G7b: the rows of each scoped import inside this contract, how a mark names its scope and the RAM of that field, and a model that ends the process at both added boundaries, with expiry, nested scopes and a `StackLimit` in the call. Mark removal is the only release of what an open scope holds, it comes first in a teardown, and it does not depend on the generation of the process. G4: the descriptor. G9: what a writer's close does with the result. |
| `SWITCH` | Its targets are branches of its function, under `branch_target_not_start` | M4.2, with its row in `spec/isa` first |
| Region depths as a static fact | Regions belong to the process; `LEAVE` tests the kind of the innermost mark | The typed verifier; the idea `static_region_depth_in_verifier` |

## Answers to the external review

The review is `records:reviews/2026-12-16-gpt-6.3-astra-g3.md@da4099d`. Its verdict was that the note needed another draft, and that the sliding window and the one-word record should be kept. Each finding is answered here with the rule that settles it, or with the reason it is declined or the gate it goes to.

| Finding | Answer |
|---|---|
| H1. The entry frame can be too small for the argument decoder | Accepted. A class is admitted only if *n* ≤ *F* ≤ *W*, with *n* derived from the validated schema, and a process is made only from an admitted class, the test descriptor of M4 included ([The start of a process](#the-start-of-a-process)). The review's one-word class is a vector. The 12-word limit applies to the entry function as to every function. The charge is reconciled: the frame costs nothing, and the start step is charged as G6 says. The bound for a receive's destination and the limit of a sendable type go to G6 with what this note fixes ([What other gates own](#what-other-gates-own)). |
| H2. `CALLC` has an implicit read | Accepted. `CALLC A` names two slots and `TAILCALLC A,B` names B slots with B from 1 to 13, both under `slot_out_of_frame`, and sums are formed without narrowing ([Closures](#closures), [The frame invariant](#the-frame-invariant)). The closure is resolved before a word is written. The object, the validity of the reference and the function ID stay with G4, as the review says. |
| H3. Two layouts for one entry PC | Accepted. A function has one list of parameter words, and a function that a closure names has its closure as parameter word 0 on every edge. The review's `f` is worked, with the adapter of one `TAILCALL` as the other legal choice. The interpreter's limit is 13 words for every move, so a direct tail call can pass the thirteenth. Merged functions have identical code, layouts and maps. |
| H4. No failure continuation for the scoped call | Accepted. The opening instruction opens, declines or faults; a declined open writes the error to the result place and continues after the closing instruction, with every mark as it was ([What the opening instruction can do](#what-the-opening-instruction-can-do)). One part is done differently from the review's wording: there is no branch, because the three instructions are consecutive and the continuation is fixed by their layout. Nested cases are in [Failures inside nested scopes](#failures-inside-nested-scopes). |
| H5. Callback return and release at different boundaries | Accepted. The closing instruction is the commit point for submission, consumption and release, and an end before it abandons. Mark removal is the only release of what an open scope holds, it is the first part of a teardown, and it does not depend on the process's generation. The model with both boundaries goes to G7b. Design section 13 states how its sentences about a callback's return are read. |
| M1. A valid key does not establish valid root contents | Accepted. The claim about signature checks is narrowed, the layout rule is stated as the compiler's invariant and checked on the lowered program, a reservation map lists only live reference components of results, and a suspended map leaves out everything from the record slot upward ([What a map does not establish](#what-a-map-does-not-establish)). The bound for an image that no compiler produced goes to G4 as an obligation on how a reference is resolved. The review's answer to the owner's question is quoted in [Questions for the owner](#questions-for-the-owner). |
| M2. A generic `LEAVE` can consume a scoped mark | Accepted. A mark records what made it; `LEAVE` removes only the mark of a region and a closing instruction only the mark of a scope, each faulting otherwise. With the admission that keeps the three instructions together, a closing instruction that commits removes the mark of its own open, in every admitted image ([A close removes the mark of its own open](#a-close-removes-the-mark-of-its-own-open)). The table there says what admission, the run-time tests and the compiler each establish. |
| M3. Zero-word transfers | Accepted. When B is 0, A names no slot and must be 0, under `unused_field_nonzero`. No rule is added, and no address is formed for an empty run. |
| M4. Refusal ordering across functions | Accepted, with the order the review recommends: image rules, function, pass, PC, rule. A count is judged before the span derived from it, so `word_count_out_of_range` precedes `slot_out_of_frame`. Both of the review's inputs are vectors. |
| M5. The counting test cannot count writes | Accepted. Reads and writes are counted at the functions through which the interpreter reaches the stack and the function table, in the host test build; the comparison of stacks stays as a test of behavior and is made from two differing stacks, so that a word written with its old value shows. The cost of a call and its return is 6 plus the result words moved, an entry return reads no record, and a tail call that faults pays for its move. |
| M6. Stack clearing has a recurring service cost | Handed to G2 and G6 with the requirement: bounded for each period under repeated reuse and charged to the app that causes it, no instruction of a process before its stack is zero, and the test the review names. The recommendation is to clear in the new process's own turns, which needs no accounting rule. The high-water bound is defined so that it covers every word a frame of the process could write. |
| L1. The overlap explanation contradicts G1 literally | Accepted. The move is defined by its result, as if every source were read first, and ascending copy is how the interpreter obtains it. |
| L2. Compiler tests that belong to later milestones | Accepted. M4's compiler tests are first-order and scalar; the region case and the build error are under M6, and the callback under M9b.2. |
| L3. The lifetime of a terminal result | Accepted. Ending and teardown are told apart ([Concurrency and failure](#concurrency-and-failure)): the result words and the marks stay as they are until the teardown of the process begins, and the reader of a result reads it before that. |
| Vectors: the million-iteration sum | Accepted. n is an entry argument, the arithmetic is unsigned, and the result is `6A5A2920` after 7,000,014 fuel. |
| Vectors: the replacement without the tail call | Accepted. The loop that calls itself moves its arguments above a record slot. It is run first where it succeeds and then in one word less. Called from the `main` of this note it needs n + 5 words; the review's n + 4 is for the golden test's `main`, whose record slot is r0. |
| Vectors: the E7 parser | Accepted. The claim is an unchanged frame base at every entry of `parse` and a constant bound, with helper calls counted. A test of permuted arguments is added, and the note says that the move does not do the compiler's parallel assignment. |
| Security: results beyond a caller's frame, arguments beyond a callee's | Stated in [The frame invariant](#the-frame-invariant): the words lie in the frame that moves them. |
| Security: the vector at slot 255 | Added, with both stack sizes, unsigned packing of the record and sums wider than a byte. |
| Security: references that resolve only to objects; the compiler as part of the proof | Stated as the obligation on G4 and as the scope of the layout rule. |
| Security: 65,536 functions | The count is held in a type wider than an ID. |
| Security: structural admission and catalog authorization stay distinct | Unchanged: design section 10 keeps them apart, and this note adds nothing to either that the other could stand for. |
| Security: the owner lookup of a loaned view | G1's one function from an owner word to its bytes stands. That it answers by the present state of the scope, after an expiry and after the block is used again, goes to G7b and G4 with the loan descriptor. |
| Security: exhaustion and cleanup | A million tail calls leave no record behind, and a frame with no live reference is still charged to the collector (design section 6). The three risks the review names are M6, H4 and H5 above. |
| Tracker items | Listed as the review asks, under [Tracker items](#tracker-items): the gate item stays open, the root contents go to G4, the clearing cost to G2, the interruption and ownership cases to G7b, and the vectors to the alignment of `spec/isa` and the M4 tests. |
| Cut: keep the one-word record | Kept. |
| Cut: keep maps keyed by PC and kind, with one convention for each function | Kept, and the convention is stated. |
| Cut: keep cleanup on region marks | Kept, with the commit point and the single owner of the release. |
| Cut: drop the run-time width comparison for 0.1 | The recommendation to the owner, with the review's condition that it is not extended to untrusted execution. |
| Cut: one canonical zero-width encoding | Done, by an existing rule. |
| Cut: remove `empty_code` | Done. Admission takes a function table, so no interface meets an empty function. |
| Cut: remove the blanket claims of 6 fuel and of 2 fuel more than `JMP` | Done. |
| Cut: the ownership model for the three steps, and no temporal model for call arithmetic | Kept: `spec/ownership` and the model of G7b gain the two boundaries. |

Three rules go beyond what the review asked, because each removes a special case that the review exposed. The three instructions of a scoped call are consecutive, which gives the declined open its continuation with no operand and gives the close its matching with no saved identity. The interpreter's limit on a move is 13 for every instruction, which removes the thirteenth word as a case of closure calls. A process is made only from an admitted class, which removes the start as a place where a harness could write unchecked.

## Questions for the owner

One, and it holds up only the closure call of M5.4.

1. **May a closure call in release 0.1 go without a run-time check of the callee's signature?**

   What is not in question. A closure call reads only inside its frame and finds its function through a checked resolution. A function has one layout on every edge. Both hold whatever the answer.

   What the review adds. A check that compares the counts of argument and result words does not make roots right: in the case of [What a map does not establish](#what-a-map-does-not-establish) the counts agree and the kind of one word differs. Its own answer is: "Omit the runtime width comparison in 0.1 once that compiler invariant is explicit. Retain checked closure resolution." It adds that the decision should not be extended to untrusted execution.

   What going without a check leaves. In any admitted image, a caller and a callee that disagree stay inside the stack and cannot reach a record or a slot the caller kept below its record. The caller can read a wrong value, and a wrong word can stand in a slot that a map lists, in that process only once G4's obligation is met. In a compiled program the layout rule excludes the disagreement, and the compiler checks the rule on the lowered program.

   Options:

   - (a) No signature check. A closure call checks that it found a closure and a function of the image, and nothing about layouts.
   - (b) Compare the counts of words. It needs the widths in every function word, which doubles the function table to eight bytes for each function, or in every closure; the expected widths in every closure call; one comparison on each call; and a fault that no compiled program can raise. It catches a disagreement of counts, which cannot leave the stack, and misses a disagreement of kinds.
   - (c) Compare a signature ID that covers counts and kinds. It needs a table of signatures in the image, an ID in every function word and in every closure call, the comparison and the fault. It establishes agreement only if code is known to obey the signature it declares, which is what the typed verifier checks. Before that verifier exists it compares two declarations that nothing has checked.

   Recommendation: (a), for images of the trusted compiler (design section 3, Trust model), with the layout rule checked in the compiler. The question is taken up again at the gate for untrusted images (design section 18), where (c), or static types for closures in the image, is decided together with the typed verifier. Nothing in M4 depends on the answer.

Six decisions answer a review finding otherwise than Appendix A of the design records, or change a rule of G1. They are listed so that the owner sees them, and each is argued above.

2. A scoped call is three consecutive instructions around an ordinary call, with its cleanup on the region mark, and a callback's last call is a proper tail call. Appendix A records for R2 finding N25 that a callback's last call is not a tail call.
3. Root maps are keyed by PC and kind, and a closure is the first parameter word of its function. Appendix A records for R2 finding N06 a key of function, PC and kind, and a hidden frame slot for the environment.
4. Regions belong to the process, and the frame record has no region depth. `LEAVE` faults when the innermost mark is not that of a region.
5. The admission rules `slot_count_out_of_range` and `empty_code` are removed. A function declares its last slot, and admission takes a function table.
6. The interpreter moves at most 13 words in one step, for every instruction that moves. The language's limits of 12 argument words and 12 result words are unchanged.
7. The entry function of a process class is under the 12-word limit of every function, so the argument of a class and its mailbox together are at most 12 words. Whether a sendable type needs a limit of its own in slots is G6's to state.

## Tracker items

For the coordinator to file; tracker files are outside this note's change.

1. `g3_memory_abi_calls`, update: the note is revised after the external review (`records:reviews/2026-12-16-gpt-6.3-astra-g3.md@da4099d`) and waits for the owner's review of the revision. The question is question 1 above, with three options and the review's own answer. The line taken from the G6 note is answered: the start writes *n* words inside a frame that class admission has checked, and the limit of a sendable type in slots returns to G6.
2. `g1_execution_contract`, update: G3 also removes `empty_code`, so nine rules remain; admission takes a function table; the first refusal is ordered by image rule, function, pass, PC and rule; an operand that names no slot is unused; `LEAVE` faults when the innermost mark is not that of a region; a move is defined by its result.
3. `isa_spec_lags_g1`, update: the items of [What the specifications must gain](#what-the-specifications-must-gain) are what G3 changes in the same specification. They differ from the item's present text in `word_count_out_of_range`, which stands in place of `word_count_above_limit` with a limit of 13; the order of the first pass; the removal of `empty_code`; a class with its two rules; the frame constraint with its broken variant; and the vectors.
4. `image_spec_lags_g3`, update: the rule name `word_count_out_of_range`; no `empty_code`; the count of functions held wider than an ID; the two rules of the entry frame, whose home is G8a's.
5. `g2_engine_ports_scheduling`, update: the clearing of a frame stack must be bounded for each period under repeated reuse of one slot and charged to the app that causes it; the test of short-lived children beside another runnable app. Idea `zero_to_high_water`, claim extended: the mark is the greatest frame base plus last slot over the entry frame and every frame a `CALL` or `TAILCALL` made. New idea `clear_stack_in_own_turns`, untested: a starting process clears its stack in its own turns before its first instruction, as a collecting process collects, so the work is paid from its app's fuel and no service accounting is needed; settled by the same test, with the other app's share of fuel unchanged.
6. `g4_memory_abi_allocation`, update: a reference word is resolved through one function that gives nothing for a word that denotes no object, for the collector and for every load; a closure call faults before it writes or reaches a function of the image; `CALLC` names two slots and `TAILCALLC` names B slots with B from 1 to 13; a reservation map lists a result slot only for a live reference component. The item's line that no width check guards a closure call waits for the owner's answer to question 1.
7. `g6_messaging`, update: the start step writes exactly the *n* slot words of the argument, with *n* from the schema; the slots a receive writes are an operand span taken from the schema; a sendable type has no limit in slots, and 256 `u8` in a tuple passes both of its limits; a teardown removes the marks before anything else; no instruction of a process runs before its stack is zero, whether the clearing is done at teardown or at the start.
8. `g7b_asynchronous_ownership`, update: the rows of each scoped import inside the contract of [Scoped calls](#scoped-calls); the admission rule that keeps the three instructions together and keeps branches out of them; the declined open; the close as the commit point, and the sentences of design section 13, "Requests and transfers", that say "when the callback returns"; mark removal as the only release of what an open scope holds, first in a teardown and independent of the process's generation; a model that ends the process at both added boundaries; the RAM of the field by which a mark names its scope; the owner lookup of a loaned view answers by the present state of its scope, after an expiry and after the block is used again.
9. `g8a_admission_activation`, update: the rules `entry_frame_exceeds_stack` and `entry_arguments_exceed_frame`, with *n* derived from the argument schema; where they are checked when host policy lowers a stack reservation.
10. `static_region_depth_in_verifier`, update: `LEAVE` and the closing instruction each test the kind of the innermost mark. The idea would remove both tests and would keep a callee from leaving its caller's region in every admitted image. The matching of a close to its open does not depend on it. Verdict untested.
11. `writer_record_any_image_invariant`, update: G3's part is settled. The scope of a writer is open from the commit of its opening instruction to the commit of its closing instruction or the teardown of the process, only those two remove its mark, and no frame or record holds writer state. The record's fields and the paused write stay with G4 and M7.5.
12. `frame_over_256_slots_diagnostic`, update: the same diagnostic work covers an entry function whose argument and mailbox need more than 12 words.
13. New, `counting_accessors_host_build`, area `runtime`, medium: the counting tests of G3, G6 and G9 need counts of reads, writes and copies that a comparison of memory cannot give. Decide once how the host test build counts: for G3, the two functions that reach a word of the frame stack and the one that reads a function word.
14. New, `lowered_layout_check`, area `project`, medium, for M4.5 and M5.4: the compiler checks the layout rule on the lowered program, counts of words from M4 and kinds of words from M5, and emits no image that breaks it.
15. New, `appendix_a_rows_after_g3`, area `project`, low: Appendix A of the design records, for R2 findings N06 and N25 and for the row "G2, G3", answers that differ from sections 6, 9 and 13. Align the rows when the owner accepts this note.
16. New, `plan_wording_after_g3`, area `project`, low: the edits of [Plan wording](#plan-wording).

Unchanged and still open: `switch_without_gate`, `scramble_dead_stack_words`, `wide_prefix_share`.

## Plan wording

Edits to the implementation plan that follow from this note. The plan is not changed here.

- **M2.4.** The test descriptor names the entry function, the stack size and the argument words, and is admitted by the two rules of the entry frame.
- **M4.2.** One function word for each function; the result *returned*; a move of at most 13 words in place of "up to 12 words each way", which stays the language's limit; the counted accesses.
- **M4.5.** The check of the layout rule on the lowered program.
- **M4.7.** The verifier admits function by function, in order, with the five rules of this note.
- **M5.4.** The two closure instructions with their spans; a function that a closure names takes the closure on every edge.
- **M5.5.** "The two map tables keyed by function, PC and kind" becomes "keyed by PC".
- **M9b.2.** "Scoped calls as an instruction … cleanup records … the protected callback boundary" becomes three consecutive instructions around an ordinary call, marks that record scopes, the declined open, the close as the commit point, and release in reverse order at the close and at teardown.
