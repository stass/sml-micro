# G3 · Memory ABI for calls and frames

This note settles gate G3 of the [implementation plan](../implementation-plan.md) (section 4), which comes before items M4.2 and M4.5. It fixes what a frame is, what a call, a return and a tail call do to the frame stack, how a process gets its first frame, how the collector finds and reads the frames, where the cleanup of a scoped call lives and what each step of a scoped call can do, and how the code section divides into functions, so that M4 can be built from [design](../design/README.md) sections 6, 9 and 10 and this note. The rules are stated in the design. This note gives the reasons and the alternatives that were rejected, and lists what the specifications and the M4 tests take from them.

It builds on G1's execution contract ([design section 9](../design/09-virtual-machine.md), "Execution contract"). Where it changes something G1 states, [Changes to what G1 states](#changes-to-what-g1-states) says so.

## Questions and evidence

Design section 20 and the tracker item `g3_memory_abi_calls` list the questions. The findings are in the external reviews, cited by path and commit in the records repository: R2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88`, R3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`, and the two reviews of this note are `records:reviews/2026-12-16-gpt-6.3-astra-g3.md@da4099d`, the first, and `records:reviews/2026-12-16-gpt-6.3-astra-g3-round2.md@a470731`, the second.

| Question | Source | Answered in |
|---|---|---|
| The frame record and the frame states | R2 section 1.2, row G3; R3 section 3.1, row G3 ("metadata widths, continuation convention and call-boundary root state") | [The frame record](#the-frame-record), [Frame states](#frame-states) |
| Root-map keys | R2 finding N06; R3 finding B4 | [What the collector sees](#what-the-collector-sees) |
| The environment slot | R2 finding N06, second part ("the authoritative copy must be specified and restored after collection, return and tail-call replacement") | [Closures](#closures) |
| Tail-call replacement | R2 finding N25; R3 section 3.1, row G3 | [Call, tail call, return](#call-tail-call-return) |
| Where the cleanup of a scoped call lives. The reviews ask for the activation that carries cleanup records and the boundary that protects it; the answer is that no activation carries one. | R2 finding N25; R3 findings B4 and E7 | [Scoped calls](#scoped-calls) |
| What a frame made by a call holds outside its arguments, and the charge for the entry frame | G1's hand-off to G3 | [What a new frame holds](#what-a-new-frame-holds) |
| The argument slots of the entry frame, and the width of a message in slots | G6 note, "What other gates own" | [The start of a process](#the-start-of-a-process) |
| Function code ranges | G1's hand-off to G3 | [Functions and the code section](#functions-and-the-code-section) |
| Region depth across calls | The retired G1 note (`22d9468:docs/gates/g1-execution-contract.md`), "What other gates own" | [Regions belong to the process](#regions-belong-to-the-process) |
| A function table that cannot state a bad slot count | Tracker item `function_table_slot_count_encoding` | [Functions and the code section](#functions-and-the-code-section) |
| The edges of the construction for an image that no compiler produced: the entry frame, the closure call, one layout for one function, every outcome of a scoped call | The first review of this note | [For every admitted image](#for-every-admitted-image), [Answers to the external review](#answers-to-the-external-review) |
| How other instructions use a frame, what the compiler must establish about root maps, and what makes a scope the one holder of its resource: the start of a process as an edge, what merging compares, the slots of a scoped call, its outcome and its close | The second review of this note | [The start of a process](#the-start-of-a-process), [What a map does not establish](#what-a-map-does-not-establish), [Scoped calls](#scoped-calls), [Answers to the external review, round 2](#answers-to-the-external-review-round-2) |

Design section 20 also lists R2 finding N08 against this gate. Its two points, non-regular datatypes and arrays of elements that occupy no slot, are answered in design section 6. What it leaves for calls is that a value with no slot passes no word, so a call with no argument word and a return with no result word are ordinary cases here.

## What exists

`spec/isa` holds the sixteen instructions of the bring-up slice, none of which creates a frame, and its model runs one function in one frame. `spec/image` names the Functions section and gives it no layout. No specification states a frame record, and G1 fixes one frame per process, zero outside its arguments.

## The construction

Three statements carry the ABI. Every answer below follows from them.

1. **A frame is a window on the frame stack, and a call slides the window.** The frame stack of a process is an array of 32-bit words. Slot *i* of the running function is the word at the frame base plus *i*. The caller puts the arguments in consecutive slots of its own frame, above one slot that it leaves free. The call writes one word, the frame record, into that slot, and the callee's frame begins at the next. Nothing is copied. Results come back in the same place.

2. **Everything that describes a frame is derived from the stack, and nothing else records it.** The process holds a PC and a frame base. The function of a frame is the one whose code holds its PC. The state of a frame is its position: the top frame is running, and every frame below it is suspended at a call, at the PC that the record above it holds. No field names a function, a state, a result place or a frame size, so none can disagree with the stack.

3. **A frame holds values and its record holds a return address. Neither holds an obligation.** Regions, and the scopes of loans and writers, are on the region marks of the process (design section 5). A call, a return and a tail call do not touch the marks. A scoped call is three consecutive instructions around a closure call, and its cleanup is on its mark. The teardown of a process removes its marks from the innermost outward and discards its frame stack as memory.

What disappears under this construction:

- The copy of the arguments into a fresh frame, the copy of the results back, and the result base in the record.
- The question of what a fresh frame holds. There is no fresh frame: the callee's slots are words of the stack, which hold what the process last wrote there.
- A current-function field in the process, a caller-function field in the record, and their restoration on return.
- A frame-state field, and a root-map key that includes one.
- The environment as a hidden slot, a process register and a cache to reload. A closure is the first parameter word of its function.
- A second calling convention for a function that is called by name and also passed as a value, or named as the entry of a process class. A function has one list of parameter words, on every edge that enters it.
- The marked frame record of a scoped call, the entry trampoline, and the rule that a callback's last call is not a tail call.
- A branch operand and a second continuation for a scoped operation that the host declines. The three instructions have one continuation and one place for the outcome.
- A second way to call a scoped callback, and with it the question of where the callback's argument begins. The call is always a closure call.
- An allocation inside the instruction that closes a scope. The outcome of a scoped operation is a fixed run of slots.
- Staging of overlapping argument moves in a tail call.
- An end offset for each function, and with it gaps and overlaps between functions.
- Unwinding. No path walks the frames to end a process.
- Two admission rules of G1, `slot_count_out_of_range` and `empty_code`.

### For every admitted image

An image is untrusted input, whoever produced it. The three properties below hold for every image that admission accepts, and each is argued in the section it names.

| Property | It rests on |
|---|---|
| No call, tail call or return reads or writes a word outside the running frame. The one exception is the ABI itself: a return reads its own record, the word below the frame. | [The frame invariant](#the-frame-invariant): one inequality that every step keeps, and the admission rule `slot_out_of_frame` |
| The collector reads as a root only a slot that the map of its own frame, PC and state lists. No map lists a record, a slot of another frame, a slot that a callee owns or a word outside the stack. | [What the collector sees](#what-the-collector-sees): keys derived from the stack, and the two placement rules |
| No instruction of a scoped call reads or writes a slot outside its frame. No scope is resolved twice, and each is resolved by its own closing instruction or by the teardown of its process. | [Scoped calls](#scoped-calls): operand spans derived from one slot and the counts of the import, three instructions that admission keeps together, two tests of a mark, and one rule for removing a mark |

The third property speaks of scopes. That it holds of resources as well, so that no block is released twice, needs one more fact, and that fact is about the imports and not about the image: opening a scope moves its resource to the scope, which then holds it alone. This note states it as the contract of every opening instruction ([A scope holds its resource alone](#a-scope-holds-its-resource-alone)), and the driver gate shows it for each import.

One property is not on this list: whether a slot that a map lists holds a reference. It is a property of the values a program computes, it does not depend on calls, and for a compiled program it follows from the layout rule of [What a map does not establish](#what-a-map-does-not-establish). What a wrong word in such a slot can do in any other image is bounded where a reference is followed, which is an obligation this note places on the allocation gate.

## The frame stack

The frame stack is the part of a process's memory block that design section 16 budgets as "frame stack". It holds *W* words, where *W* is the reservation of the process class divided by four. A position in it is a word index from 0 to *W* − 1.

**Process state.** The call family adds one word to the saved state of G1: the **frame base**, the index of slot 0 of the running function. The whole frame stack, every word of it, is part of the saved state as well.

### The start of a process

**A process starts in one way.** Its class has been admitted with an entry function, a stack of *W* words and a count *n* of argument words. The start sets the PC to the entry of the entry function and the frame base to 0, with the *n* argument words in words 0 to *n* − 1 of a stack that is zero everywhere else. The entry frame has no caller, so it has no record: a frame base of 0 is what says so.

**A class is admitted only if its entry is a function and its first frame holds its arguments and fits its stack.** With *F* the frame size of the entry function, which is its last slot plus one, that is *n* ≤ *F* ≤ *W*.

| Rule | Refused when | The failure it prevents |
|---|---|---|
| `function_id_out_of_range` | The entry of the class is not below the count of functions | A read past the function table |
| `entry_frame_exceeds_stack` | *F* is above *W* | A process whose first frame is not inside its stack |
| `entry_arguments_exceed_frame` | *n* is above *F* | An argument word written outside the entry frame, or outside the stack |

A process is made only from an admitted class, so no start can fail and none writes outside the entry frame. The count *n* is not declared for this check. It is derived from the validated schema of the class's argument: the count of slots of a value of the argument type (G6 note). The mailbox parameter adds none, because a mailbox occupies no slot (design section 12). What admission compares is therefore what the start writes.

**The order of the three rules.** A class is admitted against admitted code, so every refusal of a function comes before every refusal of a class. The classes are taken in the order of their table, and for one class the rules are tried in the order of the table above. The entry must be a function before its frame size can be read. The frame is then compared with the stack, two fields that are read as they stand, before it is compared with *n*, which is derived. A class with *n* = 3, *F* = 2 and *W* = 1 breaks both rules of the frame and is refused with `entry_frame_exceeds_stack`. Where the rules of the class table itself and of the schemas stand in the order of the whole image is the admission gate's. It keeps one thing: the schema of the argument is validated before *n* is taken from it.

The class is a class of the manifest from M8 on. Before that it is the test descriptor of M2.4, which names the entry function, *W* and the argument words, and it is admitted by the same rules. A test harness has no other way to start a process.

| Start | Who writes the argument words | Charged to |
|---|---|---|
| By a test | The start, from the descriptor | Nobody |
| At the start of the app, or a restart | Nobody: the argument is `unit` and the mailbox occupies no slot, so *n* is 0 | Nobody |
| By `spawn` | The start step of the messaging gate, which decodes the argument record (G6 note, "Spawn") | The new process, as a message step |

In each case exactly *n* words are written, at words 0 to *n* − 1.

**The entry function is a function like any other, and the start is one of its edges.** The start enters the entry function as a call does: the *n* argument words are the function's parameter words, all of them and no other. Two things follow for the compiler.

- *The entry function has no closure parameter.* A process starts with no closure, so the function that a class names is one that no closure names ([Closures](#closures)). The second review gives the case, a binding that is both the entry of a class and a value:

  ```sml
  val worker = fn (n, self) =>
    if n = 0w0 then () else Process.progress ()
  ```

  If one function served both uses, its slot 0 would hold the closure and its slot 1 `n`. A spawn with the argument 7 would start it with 7 in slot 0 and zero in slot 1, in a two-slot frame that passes both rules of the entry frame, and it would read zero for `n`. So the compiler emits two functions. The entry function takes `n` in slot 0. The function of the closure is the adapter of [Closures](#closures), `TAILCALL r1,1,entry`, which drops the closure for 4 fuel. This is one of the two choices that the compiler has for a function that is called by name and passed as a value, and for an entry it is the only one.
- *The class is an edge of the layout rule.* The compiler's check of the lowered program ([What a map does not establish](#what-a-map-does-not-establish)) treats each class as a caller. It supplies the slot words of the argument type, with their kinds, as the schema gives them, and it expects the result words of `unit`, which are none (design section 12). A class whose entry function has another layout is not emitted.

The width of the argument needs no rule here. The argument of a class is of a sendable type, which has at most ten slots (G6 note), and the mailbox adds none, so the entry function is within the 12 argument words of every function (design section 9). The three rules above do not rest on the compiler: they refuse the image that a compiler defect or a hand produces. What they cannot refuse is an entry function that reads its parameter words in other slots than the start writes them. That stays inside the frame, and it is the exposure of [What a map does not establish](#what-a-map-does-not-establish).

*Rejected:* checking only that the entry frame fits the stack. A class with a one-word stack, a one-slot entry function `RET 0,0` and an argument of type `u32 * u32` passes that check and every check of the G6 note, and its start step writes word 1 of a one-word stack. *Rejected:* a count of argument words stated in the class. It is a second statement of what the schema says, and the two could disagree.

### What a new frame holds

**The frame stack of a process is all zero when the process starts**, outside its argument words. From then on, a slot holds the last value the process wrote to that word. A callee's frame therefore holds its arguments where the caller put them and, in every other slot, whatever the stack holds there: zero if the process has not used the word, and otherwise the remains of an earlier frame of the same process.

This keeps what G1 requires. The entry frame holds its arguments and zero in every other slot, as design section 9 states, and that is a consequence here and not an action. A word holds only what the start or a step of the same process wrote there, so the stack adds no input to a run: whatever determines the steps of a process determines every word of its stack, dead words included. For the instruction slice of G1, which takes nothing from outside the process, that is the fuel spent, and G1's statement that the state is a function of the fuel spent (design section 9, "Execution contract") holds for the whole stack. For a process that receives messages and calls imports it is the schedule of design section 11. A process never sees a word that another process wrote, or that an earlier process in the same block wrote.

The compiler never emits a read of a slot that it has not written on every path, so a compiled program cannot observe what a slot held before. A slot that has not been written is dead, and no root map lists a dead slot, so the collector never reads it as a reference.

*Rejected:* zero-filling the callee's slots at the call. A frame has up to 256 slots and a step costs at most `MAXSTEP` = 16, so the fill would have to run in charged chunks, and a call would stop being one atomic step with two observable states (design section 9, "Stop invariant"). It is also work that no compiled program needs. *Rejected:* a verifier proof that every slot is written before it is read. G1 rejected it for the entry frame (design section 9, "Execution contract"), and the reason stands: it is the dataflow analysis of the typed verifier, which is later work (design section 18).

**The work before the first instruction.** Making the entry frame is no work: it has no record, and nothing is filled. Two pieces of work come before the first instruction, and each is charged where its owner says. Writing the argument words is the row of the table above. Making the stack zero is *W* word stores, 384 in the envelope of design section 16. This note fixes the requirement: **every word of the stack is zero, outside the argument words, when the first instruction of the entry function runs.** No process runs an instruction on a stack that is not yet clear.

The scheduling gate and the messaging gate fix where the work is done (design section 11; G6 note, "Spawn"; design section 12). A process clears its whole stack at its start, in its own turns, before its start step and its first instruction, at the cost of a collection step for every 16 words: 24 steps and 216 fuel for 384 words. The work is paid from the fuel of the app that owns the process. A class with one slot can spawn a child that returns at once, again and again, and it pays for every clearing itself.

**The whole stack is cleared, at every start.** A start that is ended part of the way through leaves a stack that is partly clear, and the next start in the same block begins again at word 0. The clearing therefore needs no state that outlives a start. Clearing only up to the highest word that the previous process wrote does not have this property. When a process A has written up to word 300 and its successor B is ended after it has cleared 16 words, the high-water mark of B says nothing about the words that A left, and a process C that trusted it would start on a stack that is not zero. The idea stays in the tracker, with that case as a condition ([Tracker items](#tracker-items)).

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

The three instructions are in the range 20–2F. Opcode numbers are proposed here and enter `spec/isa` with M4.2. The costs in this table are those of cost profile 1: design section 11 refers to this table and states no formula of its own.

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

**Faults.** `StackLimit` is the only fault of the three instructions. It is paid for and leaves the process as it was, as every fault does under G1. The cost is a function of the operands, so a `TAILCALL` that faults with A not 0 has paid 3 + B although no word moved, and 3 + B is also the fuel that the interpreter reports as needed when the quantum is too small for the step (G1). A `RET` cannot fault.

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

**A tail call of thirteen words that faults.** Function 0 has 14 slots (word `0D000000`) and is `TAILCALL r1,13,1`, the units `211D 0001`. Function 1 has 15 slots (word `0E000002`) and is `RET 0,0`, the unit `2200`. The class has 14 argument words, the values 1 to 14. With a stack of 14 words the tail call faults with `StackLimit` at PC 0 after 16 fuel, which is `MAXSTEP`, and every word of the stack is as the start left it. A quantum of 15 does not run the step: the call of the interpreter is out of fuel with 16 needed. With a stack of 15 words the tail call commits, words 0 to 12 hold the values 2 to 14, and the process returns no word after 19 fuel.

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
| A class with three argument words, a two-slot entry function and a stack of one word | Refused: `entry_frame_exceeds_stack`, which comes before `entry_arguments_exceed_frame` |
| A class whose entry is function 2, in an image of two functions | Refused: `function_id_out_of_range`, naming the class |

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

There is no fourth state, because only a call instruction puts one frame above another. A closure call leaves the same record as a direct call, and the call of a scoped callback is a closure call. A scoped call adds no state: its opening and closing instructions run in a running frame, and between them that frame is suspended at a call. An import, a send, a receive and a spawn create no frame in this process. A process that waits in `receive` has a top frame at that instruction; a waiting process is not collected (design section 5), and what a wait saves is the messaging gate's. The frames below the top are suspended at calls in every case.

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

**The placement rules.** The verifier checks where every map is placed, when root maps exist (M5.5), so that the collector reads no word outside the frame it visits.

| Map | Its key is | It lists only |
|---|---|---|
| Reservation | The PC of a `RESERVE` | Slots 0 to *F* − 1, with *F* the frame size of the function that holds the PC |
| Suspended call | The PC directly after a call instruction, `CALL` or `CALLC` | Slots 0 to A − 1, with A the record slot of that call |

A table holds at most one map for a key. A key with no map lists no slot: the collector visits the frame and reads none of its words as a root. The key decides the bound, so a map whose key is not the PC of such an instruction has no bound and is refused.

Without the first bound, a one-slot function that runs at the top of its stack, with a reservation map that lists r1, would send the collector to the word after the stack: the operand checks do not look at maps. The second bound keeps the collector away from the record, from the arguments, which belong to the callee from the moment of the call, and from the result slots, which hold nothing of the caller's until the return. This is the general form of the statement in design section 6 that a continuation map leaves out the result slots. A reservation map lists a slot where a result arrived only for a component of the result that is a reference and is still live.

The names of these rules, their place in the order of refusal and the layout of the two tables are settled with root maps at the allocation gate.

### What a map does not establish

A map says which slots of its frame hold references at its PC. The sections above make sure that the collector applies the right map to the right frame. They do not make sure that a listed slot holds a reference.

The first review of this note gives the case. A caller keeps a reference *p* in a slot below its record and passes a second copy as an argument. The callee treats that argument as a scalar, reaches a reservation that collects, and returns the word as it was. The callee's map does not list the word, so the collector does not update it, while it does update the caller's kept copy. The caller's next reservation map lists the returned word as a reference, and it holds the old place of an object that has moved. Every record and every key in this run is right, and the counts of argument and result words agree. What differs is the kind of one word on the two sides of a call.

**The layout rule.** Each function has one layout: the count of its parameter words and which of them are references, and the same for its result words. Every edge that enters the function supplies exactly its parameter words, each of them written: a call, direct, tail or through a closure, and the start of a process whose class names the function as its entry. Every return of the function, and of a function it tail-calls, supplies exactly its result words. The code and the maps after a call read the results under that layout.

In a compiled program the rule follows from typing: the slots of a value are a function of its type (design section 6), and a call is typed against the type of its callee. The compiler also checks the rule where it could be broken, on the lowered program: each function carries its layout, each call and each process class the layout it supplies and expects, and an image in which they differ is not emitted. That is a check of the compiler's own passes, and a failure is a compiler defect.

**What merging compares.** The compiler merges functions after it has specialized them (design section 6). Equal code and equal layouts do not make two functions one. The second review gives the case:

```sml
fun during (get, put) =
  let
    val x = get ()
    val p = ref 0w0
  in
    put x;
    p
  end
```

In one specialization `x` is a `u32`, in the other a `u32 ref`. Both take two closures and return one reference, the two closure calls have the same encoding in both, and the allocation of `p` is the same, so the code and the layouts are equal. At the reservation for `p`, `x` is live, and it is a root in one specialization and not in the other. With one function and one map, a collection there either leaves a stale reference in `x` or updates a number as if it were one.

So two functions are merged only when the image would hold the same for both: **the same code, the same last slot, the same layout and the same root maps at every PC.** That is everything that the interpreter, the collector and a caller can read of a function, so a merged function is one function to each of them. It has one set of maps because the maps were compared, not because they were inferred from the layouts. The two specializations of `during` differ in one map and stay two functions. Nothing needs saying about slots that no map tells apart: a local that is a number in one specialization and a reference in the other, and is live at no reservation and across no call, is a word that only the code reads, and the code is the same. How the comparison treats a call of a function that is itself merged is the compiler's affair; the condition is on what the image ends up holding.

**For an image that no compiler produced** the structural verifier does not check the rule, and it cannot: the rule is about the kinds of values, which is the subject of the typed verifier (design section 18). The same exposure exists with no call at all, since an image of one function can load a number into a slot that its reservation map lists. So what a wrong word in a listed slot can do is not settled by the call family. It is settled where a reference word is followed, by the collector, by every load and by every store, and the obligation is the allocation gate's: **a reference word is resolved through one function that gives nothing for a word that denotes no object of the process or of its image**, as the owner of a byte view is resolved under G1. An object here is a complete object that the access may reach. The function gives nothing for a word of the frame stack, for an offset inside an object, for storage beyond the free offset or the bump offset, where a discarded or an unfinished object may lie, and for an object that the access may not touch, such as a constant of the image as the target of a store. Recognizing an address inside the process block is not enough. With that, a wrong word harms only the process that holds it. What the test costs on each access is the allocation gate's to weigh.

## Closures

**A function has one list of parameter words.** Slot *i* of a function's frame holds parameter word *i* when the function is entered, however it is entered: by a call instruction of any kind, or by the start of a process ([The start of a process](#the-start-of-a-process)). The interpreter knows nothing else about parameters.

**A closure is parameter word 0 of its function.** A closure call places the closure reference in the first argument slot, and the function of the closure finds it in its slot 0. It reads what the closure captured by loading fields of that object, with the instructions that load a field of any object.

- Because a function has one list, this holds on every edge. A direct call of a function that some closure names passes the closure in the first argument slot as well. A function that no closure names has no closure parameter, and the entry function of a process class is such a function.
- Slot 0 is an ordinary reference slot. A root map lists it while the function still needs a captured value, and the collector updates it like any other root. It is not live for the whole activation by rule.
- There is one copy, so nothing is restored after a collection, a return or a tail call. A caller that needs its own closure after a call keeps it below the record slot, as it keeps every value it needs. `CALL 0,k` writes its record over slot 0, which is right when the closure is dead. A tail call to a closure moves the new closure to slot 0 with the other arguments.
- The interpreter has no environment register and nothing to reload.

**One function, one layout.** Take a function that is called by name and also passed as a value:

```sml
val f = fn x => x + 1
val a = f 41
val b = apply (f, 41)
```

`f` is the function of a closure, the value that `apply` receives. Its parameter words are the closure and `x`, and `x` is in slot 1 on both edges. The direct call `f 41` passes the closure, which captures nothing and is a constant of the image (design section 5, "Costs"), in the first argument slot. If the compiler prefers to call a body that takes `x` alone, the body is a second function with its own ID, and the function of the closure is one instruction, `TAILCALL r1,1,body`, which drops the closure for 4 fuel. Either way each function ID has one layout and each PC one meaning for its maps. Which of the two the compiler emits is a choice of closure conversion (M5.4), made on the size report.

**The thirteenth word.** The closure does not count against the language's limit of 12 argument words, and the interpreter's limit of 13 words in one move is the same for every instruction that moves. So a function with a closure parameter and 12 others is reached by a direct `TAILCALL` of 13 words as well as through its closure, for exactly `MAXSTEP` fuel when the words move.

**The closure instructions** arrive with closures (M5.4), with the object layout of the allocation gate. Their frame behavior is fixed here.

| Instruction | The slots A names | Contract |
|---|---|---|
| `CALLC A` | Two: the record slot A and the closure in slot A + 1 | Find the function k of the closure in slot A + 1. Then as `CALL A,k`. |
| `TAILCALLC A,B` | B, with B from 1 to 13. The first, slot A, holds the closure. | Find the function k of the closure in slot A. Then as `TAILCALL A,B,k`. |

Both spans are operand spans under `slot_out_of_frame`, so `CALLC 0` in a one-slot function and `CALLC 255` in any function are refused at admission, and the read of the closure slot is inside the frame like every other read. Each instruction finds the function before it writes a word, so a closure call that faults has changed nothing. The callback of a scoped call is always called by `CALLC` ([Scoped calls](#scoped-calls)).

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

**The cleanup of a scope is on its region mark, and the callback is called by an ordinary closure call.** The compiler lowers a scoped operation to three consecutive instructions that name one slot A:

1. The **opening instruction**. When it opens the scope it does so in one step: it acquires the resource, pushes a mark that records the scope, places the descriptor in the new region and writes the callback's argument, a view or a writer, into the argument slots of the call.
2. The **call** of the callback, `CALLC A`.
3. The **closing instruction**. It checks the callback's result, commits by it, releases the resource, removes the mark and writes the outcome of the operation.

Admission keeps the three together. An opening instruction is admitted only when a `CALLC` and then the closing instruction of the same import follow it directly and name the same slot A, a closing instruction is admitted only there, and neither the call nor the closing instruction is a branch target. The three are in one function, because an instruction does not run from one function into the next. So in every admitted image the closing instruction is reached in one way: its own opening instruction opened the scope, the call between them was made, and that call returned.

**The callback is always called through its closure.** A callback is a function value, and `CALLC` is how a function value is called. With one call instruction the callback's argument has one place, the slots above the closure. A direct `CALL` would save one load when the compiler knows the function, since a callback that captures nothing is a constant of the image. It would also give the opening instruction two layouts to choose between, because the function that a `CALL` reaches may or may not have a closure parameter, and the opcode does not say which. One load is not worth a second layout.

### The slots of a scoped call

The opening and the closing instruction read and write slots beside the record slot. All of them are operand spans, derived from A and from three counts that the row of the import states:

- *v*, the argument words that the opening instruction writes for the callback;
- *c*, the result words of the callback that the closing instruction reads;
- *R*, the words of the **outcome** of the operation.

| Slots | Hold | Written by |
|---|---|---|
| A | The frame record, while the callback runs | The `CALLC` |
| A + 1 | The closure | The code before the opening instruction |
| A + 2 to A + 1 + *v* | The callback's argument | The opening instruction, when it opens the scope |
| A + 1 to A + *c* | The callback's result | The callback's `RET` |
| A to A + *R* − 1 | The outcome | The opening instruction, when the host declines. Otherwise the closing instruction, and the callback's `RET` for words that stay in place. |

**The A of an opening instruction and of a closing instruction names as many slots as the largest of 2 + *v*, 1 + *c* and *R*,** under `slot_out_of_frame`, as the A of `CALLC` names two. What the opening instruction reads of the operation's own arguments, a handle or a completion message, is in further operands with spans of their own. So no instruction of a scoped call reads or writes a slot outside a span that admission has checked against the frame, and the frame invariant places every such slot inside the stack. The callback's own frame is checked by the `CALLC`, as the frame of every callee is.

The second review gives the case that this rule refuses. A caller with four slots, in a stack of four words, uses the record slot 2, with the closure in r3 and a loaned view in r4 to r6. `CALLC 2` names r2 and r3 and is admitted. The opening instruction names r2 to r6, because *v* is 3, and is refused with `slot_out_of_frame`. With no such span it would write three words beyond the frame and beyond the stack, one step before the call found that the callee does not fit.

**One source for the counts.** The verifier checks the spans with the counts that the interpreter then uses. Both take them from one generated table of the import ABI that the image names (design section 10), and no count that an image states about an import takes part. Keeping this true where imports are resolved is the driver gate's and the admission gate's.

**The outcome is slots, with one layout.** The outcome is a fixed run of *R* slots, laid out as a flat datatype is (design section 6). Each word is a scalar or a reference whichever way the operation went, and the instruction that writes the outcome leaves every word of it written, with zero, which is null in a reference word, where this way has no value. The maps at the continuation are therefore the same for an operation that ran and for one that was declined. The outcome begins at slot A, which held the record and is dead after the return, so an import can lay its outcome out as a status word followed by the callback's result and leave that result where the `RET` put it. Whether it does is the choice of its row.

Neither instruction allocates. Where the result of the operation in the language is a boxed value, ordinary code after the closing instruction builds it from the outcome, under an ordinary reservation whose map lists the references of the outcome that are live. The G6 note does the same for `receiveBy`. `Rx.take` with a callback that returns four scalar words is such a case: its `SOME` is an object (design section 6), the closing instruction leaves a status and four words in five slots, and the allocation is the compiler's, at the one continuation.

*Rejected:* an outcome in slots A + 1 upward, where the results of a call are. It could not use the dead record slot, so a status in front of a callback's result would move the result. *Rejected:* a reservation between the callback's return and the closing instruction. The three instructions are consecutive, and a reservation made before the opening instruction ends at the scoped call (design section 6). *Rejected:* a closing instruction that allocates. It would be a second collection point, in a state that no other instruction has, with a scope open, and its commit could fail for want of heap after the callback had returned.

### What the opening instruction can do

It decides in this order, and it acquires nothing before the last line.

| Order | Test | When the test fails |
|---:|---|---|
| 1 | The process's own state: a region mark is free, and the descriptor fits under the ceiling | The instruction **faults** with `RegionLimit`. The fault is paid for and changes nothing, and the process has ended. |
| 2 | The host, asked once: it grants the request | The instruction **declines**: `Tx.send` finds no free transfer record, and its outcome is `Busy`. It writes the outcome, acquires nothing, pushes no mark and leaves every mark as it was. The process continues after the closing instruction. For an import with no error result the row of the driver gate names a fault instead. |
| 3 | None is left | The instruction **opens the scope**: everything of item 1 of the list above, in one step. The process continues at the call. |

Every test is made before anything is acquired, so no outcome leaves a resource without a mark or a mark without a resource.

**Why the process's own state comes first.** A `Tx.send` can find no free transfer record while its region has no room for the descriptor, and the order decides whether the program sees `Busy` or ends with `RegionLimit`. With the local test first, whether an opening instruction faults for want of room is a fact about the process alone. A region limit that is too small faults the first time the instruction runs, on every board and under every load, and not only on the day the host has a record free. The host is then asked once and its answer is final: no question to the host has to be confirmed by a second call, and nothing is ever given back.

The second review recommends the other order, the resource error first, so that a process is not ended for room it would not have used. That order makes a defect of the program show only when the host grants. It also needs either a question to the host ahead of the acquisition or an acquisition that a failed local test undoes.

**One continuation, one place for the outcome.** Whether the operation was declined or ran to its close, the code continues at the instruction after the closing instruction and finds the outcome in the same slots, from A upward. Both instructions name those slots by the one rule above, so they cannot disagree about them. A declined open skips the call and the close, so it cannot run the callback without a resource and cannot remove a mark that belongs to an enclosing scope. No instruction of the three carries a branch offset, and the compiler assigns slots for one continuation.

### A scope holds its resource alone

**Opening moves the resource to the scope.** From the step that opens a scope to the step that removes its mark, the scope's entry in the engine's table of scopes is the one holder of the resource. Whatever held it before, the pool, a driver's queue or a completed request, does not hold it during that time.

The second review gives the case that needs this. A completed input request with the handle *h* keeps its block until it is observed, and observing is a scoped call (design section 13). A callback that observes *h* makes a second observation of *h*. If the request still held the block, the inner scope would open, its close would release the block and the request slot, and the outer callback would go on reading a view of a block that is free, which the outer close would then release a second time. One release for each mark is one release for each resource only if each mark has a resource of its own.

With the rule, the inner opening instruction finds a request whose block is lent. There is nothing to take, so it opens no scope. A cancellation of the request, an explicit release and the completion or retirement of its transfer find the same, and none of them releases a block that a scope holds. The block comes back through the removal of the scope's mark and in no other way.

This is a contract on every opening instruction, which is to say on the runtime and not on the image. No image can break it, because an image reaches a resource only through these instructions. What the driver gate owes for each scoped import is in [What other gates own](#what-other-gates-own): the state of a request, a block and a queue entry while a scope holds it, what a second open, a cancellation and a release return in that state, and both traces in the ownership model.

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

**Abandoning takes back nothing that the callback committed.** A callback can send a message, as the callback in the walkthrough of design section 19 sends its report. The send is a step of its own and commits when it runs. When the deadline of the scope expires between the callback's return and the closing instruction, the observation is abandoned and the report has been sent.

### What the closing instruction checks

**The closing instruction has two outcomes: it commits, or it faults and changes nothing.** The words it reads are the *c* result words of the callback, and they can hold anything. In a compiled program a count is still a number that the program computed: a stream callback that was offered eight bytes can return nine. A callback written by hand can return no word at all, so that the closing instruction reads what the slot held before, a word of the callback's argument.

So the row of each scoped import says, for every value of the *c* words, whether the result is **valid**.

- The check is bounded, and it is made before the instruction has any effect.
- It compares the words with the scope's own record, which the program cannot write. A consumed count is at most the count that was offered. A tag is one of the tags of its type.
- It follows a reference only through the resolving function of [What a map does not establish](#what-a-map-does-not-establish), and a word that resolves to no object is not a valid result.
- A part of the result that the instruction only passes on is not interpreted: the error value of a writer's callback, or the value that the callback of `Rx.take` returns. It stays or moves as words, under the layout rule.

| The closing instruction finds | Result | What is left |
|---|---|---|
| An innermost mark that is not that of a scope | The fault `RegionLimit` | Everything as it was. Teardown removes the marks. |
| A result that is not valid | A fault that the row of the import names | Everything as it was: nothing submitted, consumed or released, and the mark in place. Teardown abandons the scope. |
| A valid result | It commits: the effect on the host, the release, the removal of the mark and the outcome, in one step | The scope is closed |

A writer's record keeps its own count of the bytes written (design section 7), so the close of a writer takes no length from the callback. What it reads is the tag that says `Ok` or `Err`, and a word that is neither is not a valid result.

*Rejected:* clamping a count to the count offered, or turning a result that is not valid into an error result of the operation. Either gives a wrong program a result that looks right, and the second needs an error case in the outcome of every scoped import for a thing that no correct program does. A fault is what the language does with an index out of bounds (design section 4), and the teardown that follows already releases everything.

### Two things remove a scope's mark

**The closing instruction of the scope and the teardown of the process remove a scope's mark, and nothing else does. Each resolves the scope as it removes the mark:** the closing instruction by the callback's result, and teardown by abandoning it. Teardown removes the marks of a process from the innermost outward, so scopes are resolved in the reverse of the order in which they were opened.

The mark exists from the step that acquires the resource, it is removed by a step that resolves the scope, and a mark that is gone cannot be removed again. So no scope is resolved twice, in every admitted image and on every schedule. A scope is resolved when its closing instruction commits or when the teardown of its process reaches its mark. That the teardown of an ended process runs to its end is the engine's progress (design section 11) and not a result of this note. Because a scope holds its resource alone, what holds of the scope holds of its resource.

**A resource that an open scope holds is resolved through its mark and in no other way.** The teardown of a process removes its marks before it does anything else. The teardown of requests, registrations and blocks (design sections 12 and 13) therefore meets no reserved writer and no observation in progress: each has been resolved, as abandoned, with its mark. The release reads the mark and the engine's own table of scopes. It does not ask whether the process is alive or what its generation is, so the moment at which the engine advances the generation cannot make a release miss its resource.

A mark holds scalars only: the saved bump offset, the saved ceiling and what names its scope in the engine's own table. It holds no managed reference, and the release reads nothing that the program can write. The descriptor is an object in scratch. The collector reaches it as it reaches every object of an open region, by walking scratch, and not through a frame.

So no activation carries a cleanup record, and there is no boundary to protect. A frame and a record hold nothing that must be released, and nothing a call, a tail call or a return does can reach a mark.

### A close removes the mark of its own open

The closing instruction removes the innermost mark only if a scope's opening instruction made it, and faults with `RegionLimit` otherwise, as `LEAVE` does in the opposite case. With the rule that keeps the three instructions together, this is enough for the following to hold in every admitted image: **a closing instruction that commits removes the mark that its own opening instruction pushed.**

The argument is short. A frame that has opened a scope is at its call or suspended at it until the callback returns, and is then at its closing instruction. It cannot return or be replaced by a tail call before that instruction commits. So every scope that was opened after this one was opened by a frame above this one, and each of those frames has gone, which it could do only after its own closing instruction committed. Only a closing instruction removes a scope's mark while the process lives. By induction over the closing instructions in the order in which they commit, each removed its own mark, so the mark of this scope is still there and is the topmost mark of a scope. The closing instruction commits only if the innermost mark is that of a scope, and then it is this one.

| Property | Holds for | By |
|---|---|---|
| A closing instruction is reached only through its own opening instruction and the return of the call between them | Every admitted image | Admission: the three instructions are together, and the call and the close are not branch targets |
| No instruction of a scoped call reads or writes a slot outside its frame | Every admitted image | Admission: the spans of [The slots of a scoped call](#the-slots-of-a-scoped-call) |
| `LEAVE` never removes the mark of a scope, and a closing instruction never removes the mark of a region | Every admitted image | One test of the innermost mark in each, at run time |
| A closing instruction that commits removes the mark of its own open | Every admitted image | The first and the third row |
| No scope is resolved twice, and each is resolved by its close or by teardown | Every admitted image | Only the close and teardown remove its mark, and each resolves as it removes |
| No two open scopes hold one resource | Every admitted image | The runtime: opening moves the resource to the scope. The driver gate shows it for each import. |
| A closing instruction has no effect on the host unless the callback's result is valid | Every admitted image | One bounded check in the closing instruction, at run time, before any effect |
| Neither test of a mark ever fails, and a function returns with the regions open that were open when it was called | Compiled programs | The compiler: a `region` block is a syntactic scope |

What a hand-assembled image can still do is leave or keep an ordinary region in the wrong function. That changes what its own scratch holds and reaches no host resource.

### Failures inside nested scopes

A process is inside the callback of an outer `Tx.send`, whose mark is *m₁*, and runs an inner `Rx.take`.

| Event | Result |
|---|---|
| The inner open declines | The inner operation's outcome says so, in its outcome slots. *m₁* is untouched, and the outer callback continues after the inner closing instruction. |
| The inner open faults with `RegionLimit` | The process ends. Teardown removes *m₁*: the writer's block goes back to the pool and nothing is submitted. |
| The inner region has no room for the descriptor, and the host would decline as well | `RegionLimit`, as in the row above: the process's own state is tested first. |
| The inner open succeeds and the call of the inner callback faults with `StackLimit` | The process ends with the marks *m₁* and *m₂*. Teardown removes *m₂* and then *m₁*: the loan is returned, then the writer is abandoned. |
| The inner callback opens a scope on the request that the inner scope observes | That open finds the block lent and opens no scope. *m₂* and the inner view are untouched. |
| The inner callback has returned, and the engine ends the process before the inner closing instruction, for an expired deadline | As for `StackLimit`. The inner operation is abandoned, whatever its callback returned. |
| The inner callback has returned a result that is not valid | The inner closing instruction faults and has no effect on the host. The process ends with both marks, and teardown removes *m₂* and then *m₁*. |
| The inner closing instruction commits | *m₂* is removed and the inner scope is resolved by its callback's result. *m₁* is untouched. |
| Hand-assembled: the inner callback executes a `LEAVE` | `RegionLimit`, because the innermost mark is *m₂*. The process ends and teardown removes both marks. |
| Hand-assembled: the inner callback returns with an `ENTER` it has not left | The inner closing instruction faults with `RegionLimit`. Teardown removes the region's mark, *m₂* and *m₁*. |

**The preflight.** R2 finding N25 asks that what a scoped call needs be checked before the host acquires anything: a region mark, room for the descriptor, the callback's frame and the cleanup record. The opening instruction tests the mark and the room first, then asks the host, and acquires last. The mark is the cleanup record, and it is pushed in the step that acquires the resource, so the process holds the means of release from that step on. The slots that the opening instruction writes are checked at admission. The callback's frame needs no check in advance: if the call that follows faults with `StackLimit`, the process ends and the mark is removed like any other. The tests that the opening instruction makes on the host's side (the quota of scopes, the request slot, the transfer record) are the driver gate's.

### The scenario of finding E7

A recursive parser is used in two ways: called directly, and passed to `Rx.take` as the callback.

```sml
fun parse (frame, acc) =
  case frame of
    <<item:u8, rest:bytes>> => parse (rest, add (acc, item))
  | _ => acc

fun handle rx = Rx.take (rx, fn frame => parse (frame, 0w0))
```

`acc` is a `u32`, and `add` is a function over scalars, of type `u32 * u8 -> u32`. The match binds `item` and the view `rest` in slots of the frame, so nothing is allocated and nothing that borrows from the loan is stored in an object. A helper that returned `SOME (item, rest)` would not do: a scalar and a view are four payload slots, which makes that `option` a boxed object (design section 6), and an object in the heap may not hold a view of a loan (design section 5).

`parse` is compiled once, and its call of itself is a `TAILCALL`. In `handle`, the opening instruction pushes mark *m* and writes the view of the loaned frame into the argument slots. The `CALLC` writes a record into a slot of `handle` and starts the callback. The callback's last call, of `parse`, is a tail call: it replaces the callback's slots. Each call of `parse` by itself replaces them again. Through every item of the frame the frame base is the same at every entry of `parse`, and the stack holds the frame of `handle`, one record, the frame of `parse` and, while it runs, the frame of a call that `parse` makes and that returns before its tail call, such as `add` when it is not inlined. Mark *m* and the record are not touched. When `parse` returns, `handle` continues at the closing instruction, which releases the loan and removes *m*.

The count of iterations is the count of bytes in the loaned frame. The test of this scenario lends a frame of 256 bytes and runs in a stack that has room for exactly the frames named above. The million iterations are the test of M4, which needs no loan.

Nothing marks `parse` as a callback, and the compiler has no rule about functions that might be one. A call in the last position of a callback is a proper tail call. R2 finding N25 proposes to prohibit it until the cleanup obligation can be transferred; here the frame holds no obligation to transfer. The call of the callback itself is never a tail call of `handle`: it is the second of the three instructions, and the closing instruction follows it.

The tracker idea `entry_trampoline`, an entry activation that cannot be replaced and that carries the cleanup, is not adopted: the mark carries the cleanup and there is nothing to make irreplaceable. The part of its claim that stays is that frames above a scope make tail calls in constant stack. Two tests settle it: the million tail calls of M4 for the frame stack, and the parser above as a callback when scoped calls exist (M9b.2).

### The points of finding B4

| Point of B4 | Answer |
|---|---|
| The parent may have cleanup state in addition to its return metadata | The parent's cleanup state is a region mark, in process control. Its return metadata is the ordinary record of the call. |
| A result slot of the callback must stay dead until the callback has committed its result | The callback is called by an ordinary closure call. Its result slots are above the record slot, and a suspended-call map cannot list them (the placement rules). |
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

**One order of refusal.** An image is refused for the first rule that fails, in this order: the rules of the image, in the order of the table below; then the functions, in the order of the function table, which is the order of their code; within a function the first pass before the second; within a pass the lowest PC; and at one PC the order of the rules. Admission of a function is G1's, and admission of an image stops at the first function that is refused. For an image of one function the order is G1's. The process classes come after the functions, because a class is admitted against admitted code: the classes in the order of their table, and for one class the three rules of [The start of a process](#the-start-of-a-process) in their order.

The call family adds these refusals. The first three concern the image and are checked before any function is admitted; they name the rule and, where there is one, the function.

| Rule | Refused when | The failure it prevents |
|---|---|---|
| `code_section_size` | The code section has an odd count of bytes, or more than 2²⁴ code units | Half a code unit; a PC that a record or a function word cannot hold |
| `function_table_size` | The size of the function table is not a multiple of four bytes, or it holds more than 65,536 words | Part of a function word; a function that no ID can name |
| `functions_do_not_tile` | The first entry is not 0, an entry is not above the one before it, the last entry is not below the count of code units, or there is code and no function | Code that belongs to no function or to two, and a function with no code |
| `word_count_out_of_range` | The B of a `RET`, a `TAILCALL` or a `TAILCALLC` is above 13, or the B of a `TAILCALLC` is 0 | A step that costs more than `MAXSTEP`; a closure tail call with no closure |
| `function_id_out_of_range` | The k of a `CALL` or `TAILCALL`, or the entry of a process class, is not below the count of functions | A read past the function table |

For an instruction, the last two belong to the first pass. Its rules, in order, are `undefined_opcode`, `truncated_instruction`, `redundant_prefix`, `unused_field_nonzero`, `word_count_out_of_range`, `slot_out_of_frame`, `shift_amount_not_below_32`, `function_id_out_of_range` and `test_only_in_app`. That is the order in which a decoder learns things: the fields of the instruction word, then the trailing unit, then the role. A count is judged as a count before a span is derived from it, so a B above 13 is refused as `word_count_out_of_range` whether or not B slots fit the frame.

`slot_out_of_frame` covers the slot operands with no change to its wording: the A of `CALL` names one slot, the A of `CALLC` two, and the A of `RET`, `TAILCALL` and `TAILCALLC` names B slots. The A of the opening and of the closing instruction of a scoped call names the slots of [The slots of a scoped call](#the-slots-of-a-scoped-call). `unused_field_nonzero` covers an A that names no slot. `runs_off_end` gains the returns and the tail calls as instructions that do not fall through. A `WIDE` prefix extends A and B as it does everywhere.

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

Everything else that G1 states stands, and the call family is built on it: each of the three instructions is one step with one cost, charged before it has any effect, and a fault is paid for and changes nothing.

## Concurrency and failure

The interpreter is a single-threaded function of the saved state and the quantum, as under G1. The frame stack is private to its process. No interrupt handler and no other process reads or writes it.

**Ended and torn down.** A process *ends* in the interpreter: by a fault, by *returned*, by `HALT` in a test, or because the engine ends it. Its saved state then stays as the last committed step left it, with the PC, the stack, the result words and the marks, and every later call of the interpreter returns the same result. The engine then *tears down* the ended process (design section 11). Teardown removes the marks from the innermost outward, resolving each scope, then does the rest of its work, and the stack is discarded as memory. Teardown itself reads the marks that it removes. No client of the interpreter reads the saved state after teardown begins.

| Failure | Result | What is left behind |
|---|---|---|
| An image breaks one of the rules above | A refusal: the rule, and the function or the PC | Nothing. No admitted code exists. |
| A process class breaks one of its three rules | A refusal at admission of the class, with the first rule it breaks in their order | Nothing. No process of the class exists. |
| A frame does not fit the stack | The fault `StackLimit` | The process has ended at the instruction, with the cost charged, no word of the stack written and the frame base unchanged |
| A closure call finds no closure in its closure slot | A fault that the allocation gate names | As for `StackLimit` |
| A `LEAVE` or a closing instruction finds an innermost mark of the other kind | The fault `RegionLimit` | As for `StackLimit`. The marks are as they were, and teardown removes them. |
| An opening instruction is declined by the host | The outcome of the import for that case, in the outcome slots | Nothing acquired and no mark |
| An opening instruction names a resource that an open scope holds | It opens no scope. What it returns is the driver gate's. | The open scope and its resource are untouched |
| A closing instruction finds a callback result that is not valid | A fault that the row of the import names | As for `StackLimit`: no effect on the host, and the mark in place. Teardown abandons the scope. |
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

The opening and the closing instruction of a scoped call are rows of the driver gate. What this note fixes of their cost: each is one step within `MAXSTEP`, neither allocates, the opening instruction asks the host once, and the closing instruction moves no word of a callback result that the outcome keeps in place.

What the caller pays is the placing of the arguments in consecutive slots, which a call that copied them would need as well, and the reading of results from the place of the arguments. Whether the compiler computes an argument directly in its slot or moves it there is slot assignment (M4.5).

Each figure has a counting test in [Tests M4 derives](#tests-m4-derives). The fuel is counted by the conservation test of G1. The reads and writes are counted where they are made: the interpreter reaches a word of the frame stack through two functions and a word of the function table through one, and in the host test build these count their calls. Comparing the stack before and after a step cannot do it, because a step can write a word with the value it already held.

## What the specifications must gain

Nothing is edited here. Relation and constraint names are proposals; the facts and the findings are the requirement.

**`spec/isa`**

1. Rows for `CALL`, `TAILCALL` and `RET`, with flows of their own (a call, a return, a tail call) so that fall-through still comes from the flow.
2. Operand facts that the three need: an operand that is a count and not a slot, with its range; a slot operand whose span is the value of another operand, and is unused when that value is 0; a cost with a part for each word moved and the condition that A is not 0.
3. Constants: the greatest count of words moved, derived as `MAXSTEP` less the cost of a call (13); the slots of a frame record (1); the bits of a PC (24).
4. `fault` gains `:stack_limit`. The result kinds gain `:returned` with a count of words.
5. `reason` loses `slot_count_out_of_range` and `empty_code`, and a program's frame is a last slot typed 0 to 255. It gains `word_count_out_of_range` and `function_id_out_of_range`, at their places in the order of the first pass, and the three rules of a class in their order: `function_id_out_of_range` for its entry, then the two rules of the entry frame.
6. A program has functions: for each, an entry and a last slot. Starts, refusals and the slot check are derived for each function from its own range and its own frame. `first_refusal` is the least row by function, pass, PC and order.
7. A program has a class: the entry function, the stack size and the argument words. The model's state gains the frame base and the stack as words keyed by fuel spent, and rules for the three instructions.
8. `partition_dependent_state` compares the stack words and the frame base as well.
9. A constraint that the frame of every state ends inside the stack, with a broken variant in which `CALL` commits without the comparison. A constraint that the record of a suspended frame does not change between the call that wrote it and the return that reads it, with a broken variant in which `TAILCALL` writes the word below slot 0.
10. Cases: the golden test with its complete results, and every vector of [Worked vectors](#worked-vectors); one refused program for each rule that is added or reordered, each one edit of a valid case.

The mark that records what made it, and the fault of `LEAVE` on the mark of a scope, enter the model with scoped calls (M9b.2). So do the span of an opening and of a closing instruction, as a slot operand whose span is a function of the counts of its import, the order of the opening tests, and the two outcomes of a close.

**`spec/image`**

1. The function word and the frame of the code section as layouts: a field that is a run of bits inside a 32-bit word (the entry, the last slot), which the `field` relation cannot state while it holds scalar sizes only.
2. The three image rules of the table above, each with a broken image that breaks only it.
3. Named bounds: 2²⁴ code units, 65,536 functions.
4. With the root-map section (M5.5): the key and the bound of each kind of map, one map for a key, and a broken image for each bound and for a key that is not the PC of its instruction.

**`spec/layout`**

Nothing from this note alone. The allocation gate adds the closure and descriptor layouts; what it takes from here is that a closure names its function, that a closure's function receives the closure in slot 0, and that a region mark holds no reference.

**`spec/ownership`**

The driver gate adds the two boundaries of [The closing instruction is the commit point](#the-closing-instruction-is-the-commit-point) to the transitions at which the exploration ends a process, and the declined open and the close that faults as transitions that change nothing. It adds the scope as the one holder of its resource, with two traces: a second observation of one request from inside the first, and a cancellation of a request while its observation is open. Each trace is also run with the process ended at both added boundaries. The invariant is that no block is released twice and none is released while a scope holds it, with a broken variant in which opening leaves the block with the request.

No TLA+ model is needed for the call family. It has no ordering in time to explore: each instruction is one atomic step of one process.

## Tests M4 derives

Each test has a passing case and a seeded failure that shows the check ran. As in G1's tests, a seed is an edited input or a deliberately wrong adapter around `interpret`. The counts of reads and writes are the one thing these tests ask of the host test build of the runtime. Every interpreter suite also runs under the single-step schedule.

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
| Conservation | For every call of the interpreter, the fuel spent is the sum of the costs of the steps it ran, with 3 for `CALL` and 3 or 3 + B for `RET` and `TAILCALL`. The tail call of thirteen words that faults is among the programs: it spends 16, and a quantum of 15 reports 16 needed and spends nothing. | A harness cost table with `RET` at 3 for every A. A harness that charges a `TAILCALL` that faults for the words it moved, which is 3. |
| Equal prefixes | Random programs of several functions with calls, tail calls and returns, random quanta from 0 to 40: after every call of the interpreter the whole saved state, every stack word included, equals the reference state at the same fuel spent | An adapter that clears the stack words above the running frame after each call of the interpreter |
| What a frame holds | In a process that has not used the word, a callee that reads a slot it has not written gets zero, under every schedule | The same read after an earlier call whose callee wrote 7 to that word gives 7, under every schedule |
| Returned | A `RET` in the entry frame ends the process with the count B and the words in slots 0 to B − 1; every later call returns the same and spends nothing | The same function called by another: the caller continues |
| The start | A class with *n* = *F* = *W* = 2 is admitted and its process runs with its two argument words in slots 0 and 1. Starting a process from anything but an admitted class does not compile, which is kept as a negative compile test. | The four refused classes of the vector table, each refused with its rule. The class that breaks both rules of the frame is refused with `entry_frame_exceeds_stack`. |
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
| The layout rule | Every generated program passes the compiler's check of the lowered program: each call supplies the callee's parameter words and expects its result words, and the class of the test supplies the parameter words of its entry function | A lowered program with one argument word removed from one call is refused by the check and no image is emitted. So is one whose class names an entry function with one parameter word more than the argument has. |
| Frame limits | A function that needs more than 256 slots, or more than 12 argument or result words, is rejected with a diagnostic | The same function at exactly 256 slots and 12 words compiles and runs |

### Derived later from this note

- **M5.4.** A closure reads its captures through slot 0. `CALLC 0` in a one-slot function and `CALLC 255` are refused with `slot_out_of_frame`. A closure call on a word that denotes no closure faults and writes nothing. The function `f` of [Closures](#closures), called by name and through `apply` with inlining off, agrees with the evaluator on both edges. A tail call to a closure moves 13 words for exactly `MAXSTEP` fuel, and so does a direct `TAILCALL` of a function with a closure parameter and 12 others. The binding `worker` of [The start of a process](#the-start-of-a-process), spawned with 7 and called through its closure with 7, reads 7 for `n` both ways, and the listing shows an entry function with no closure parameter and an adapter. Seeded: a hand-edited image whose class names the function of the closure reads 0 for `n`, and the lowered program of that image is refused by the layout check.
- **M5.5 and M5.7.** The `CALL` followed directly by `RESERVE`, collected in both states. Each placement rule has its refused sample: a reservation map that lists slot *F*, in a one-slot function that runs at the top of its stack; a suspended-call map that lists the record slot; a map whose key is not the PC of its instruction; two maps for one key. A frame with no map is visited and none of its words is read. The closure in slot 0 is updated by a collection. The layout check of the lowered program covers which words are references. The two specializations of `during` ([What a map does not establish](#what-a-map-does-not-establish)) stay two functions, and with a collection forced at the reservation for `p` both agree with the evaluator. Seeded: a merge that compares code and layouts only makes them one function, and the run in which `x` is a reference is reported by the shadow interpreter of M5.5. The case of the first review, as a hand-edited image, is reported by it as well.
- **M6.** A call that is the last thing a `region` block does is emitted as `CALL`, and a recursive cycle of that shape is the build error of design section 5.
- **M8.** The count of argument words of a class is derived from its argument schema, with none for the mailbox. A hand-edited image whose class has an argument wider than its entry frame is refused with `entry_arguments_exceed_frame`, and one whose class names no function with `function_id_out_of_range`, each after every function has been admitted. The start step writes exactly that count of words.
- **M9b.2.** Each line is a passing case with its seeded failure.
  - *Constant stack.* The parser of [The scenario of finding E7](#the-scenario-of-finding-e7) as a callback of `Rx.take`, over a loaned frame of 256 bytes, with `add` not inlined, in a stack with room for exactly the frames that the scenario names: the frame base is the same at every entry of `parse`, and the result is the sum of the bytes. Seeded: the parser written as `add (parse (rest, acc), item)`, whose recursive call is not a tail call, ends in `StackLimit` in that stack.
  - *Admission.* An opening instruction without its `CALLC` and its closing instruction, one followed by a `CALL`, one whose call or close names another slot, a closing instruction elsewhere, and a branch to the call or to the closing instruction are each refused. The four-slot caller of [The slots of a scoped call](#the-slots-of-a-scoped-call) is refused with `slot_out_of_frame` at its opening instruction. For each of the three terms of the span, an import in which that term is the largest has its opening instruction refused in a frame one slot too small. Seeded: in a frame one slot larger each is admitted, and under the sanitizer it writes no word outside the frame.
  - *Opening.* Every row of [Failures inside nested scopes](#failures-inside-nested-scopes), with each resource released exactly once. An open that finds no free transfer record and no room for its descriptor faults with `RegionLimit`. Seeded: the same open with room returns `Busy`.
  - *Outcome.* `Rx.take` with a callback that returns four scalar words: the `SOME` is built after the closing instruction, a collection is forced at that reservation, and the result agrees with the evaluator on the path that ran and on the declined path. The opening and the closing instruction allocate nothing, by count. Seeded: a declined open that leaves a reference word of the outcome unwritten is reported by the shadow interpreter at that collection.
  - *Closing.* A stream callback that is offered eight bytes and returns 0, 8 and 9: the first two commit with none and all of the bytes consumed, and the third faults, with nothing consumed and the block released once, by teardown. A hand-assembled callback that returns no word, and a writer callback whose tag word is neither `Ok` nor `Err`: the close judges the word it finds, and a word that is not valid is the fault, with nothing submitted. Seeded: a close without the check applies a count of nine to eight bytes, which the adapter's own count of the bytes it holds shows.
  - *One holder.* A second observation of a request from inside its observation opens no scope, the outer view still reads its bytes, and the block is released once. A cancellation while an observation is open releases nothing, and the block returns once, at the close. Both are also run with the process ended at each of the two added boundaries. Seeded: an open that leaves the block with the request lets the inner close release it, and the pool reports the release of a block that a scope holds.
  - *Commit point.* A process ended at each row of the table of [The closing instruction is the commit point](#the-closing-instruction-is-the-commit-point): the operation is abandoned in the second, third and fourth row. In the fourth row a message that the callback sent has been delivered. Seeded: a close that commits at the callback's return submits the block of a process that was ended at the fourth row.

## Where the design records this

| Section | What it states |
|---|---|
| 6, "Collection points and root maps" | Maps keyed by PC and kind; the placement rules for both kinds of map, one map for a key, and what a missing map means; the closure in slot 0; what a map does not establish, the layout rule on every edge that enters a function, and what merging compares |
| 9, "A slot machine" | The last slot; functions tiling the code section; what a frame holds; the entry frame, the three rules of class admission in their order, and the start as an edge into the entry function |
| 9, "Call and return" | The window, the record, the three instructions with their operands and costs, the frame invariant, closures and the one list of parameter words, the entry function of a class with no closure parameter, regions, *returned* |
| 9, "Stop invariant" | The two observable states of a call; the boundaries of a scoped call, and what abandoning leaves committed |
| 9, "Bring-up instruction slice" | Nine admission rules and the one order of refusal, with the classes after the functions; `LEAVE` and the mark of a region; `runs_off_end` |
| 10, "Container version 1" and "Verification" | The code section and the function word; the image rules; admission function by function and then class by class, in order |
| 11, "Cost profile 1" | The row for calls, tail calls and returns, which refers to the table of section 9 |
| 13, "Scoped resources" | The three instructions around a `CALLC` and what keeps them together; their slots as operand spans; the outcome in slots; the order of the opening tests and the declined open; the scope as the one holder of its resource; the closing instruction as the commit point, and its check of the callback's result; the two things that remove a scope's mark |
| 20, "Design gates" | The questions of this gate, with those that G1 and G6 passed to it and the two reviews of this note |

Three passages of the design outside these sections lag this note: the sentence on merging in section 6, "Slots"; the request states of section 13, "Requests and transfers"; and the resource trace of section 19. They are listed under [Tracker items](#tracker-items).

## What other gates own

Each row states what is fixed here and what this note asks of the owner of the rest.

| Subject | Fixed here | Owner of the rest, and what it must keep |
|---|---|---|
| A zero frame stack at the start of a process | The requirement, and that no instruction of a process runs before it holds | G2 and G6 have fixed where: the whole stack, at every start, in the process's own turns (design section 12). Nothing further is asked. |
| The arguments of a process's entry function | They are words 0 to *n* − 1 of the stack, they are the parameter words of the entry function, and *n* ≤ *F* ≤ *W* by class admission | G6: the start step writes exactly the *n* slot words of the argument and no slot word beyond them, with *n* derived from the schema it decodes by. Its charge is G6's. |
| The slots that a receive writes | They are an operand span of the receive instruction, checked by `slot_out_of_frame` | G6: the span is the slot words of the mailbox's type, with the origin and the count, taken from the validated schema |
| The width of a sendable type in slots | A value that crosses a call is at most 12 words | G6 has fixed ten slots. With a mailbox that occupies no slot, the argument of a class is within the limit of every function. |
| The rules of a process class | The three rules, what each prevents, and their order after the functions | G8a: their wording; where they are checked when host policy lowers a stack reservation; their place among the rules of the class table and of the schemas, with the schema of the argument validated before *n* is taken from it |
| A process that has returned | The result, where its words are and until when | Design section 12; G6 |
| Closure objects and recursive groups | The closure is parameter word 0, and it names its function; the spans of the two closure instructions; a closure call faults before it writes or reaches a function of the image | G4: the layout, and how the function is found |
| What a reference word denotes | Nothing | G4: one function resolves a reference word, for the collector, for every load and for every store. It gives nothing for a word that denotes no complete object that the access may reach: a word of the frame stack, an offset inside an object, storage beyond the free offset or the bump offset, an object that the access may not touch. A test that the address lies in the process block is not enough. |
| Root-map tables | The key of each kind of map, the walk, the two placement rules, one map for a key, and that a key with no map lists no slot | G4 and M5.5: the layout of the tables, the names of the rules and their place in the order of refusal, and a refused sample for each bound |
| Reservations across calls | A scoped call ends a reservation, and neither its opening nor its closing instruction allocates | G4 |
| The slots of a scoped call | The three instructions around a `CALLC`, and the admission that keeps them together; the spans from A and the counts *v*, *c* and *R*; the outcome as a fixed run of slots with one layout, every word written on both paths | G7b: the row of each scoped import with its three counts, the further operands of its opening instruction, the layout of its outcome and the cost of each instruction within `MAXSTEP`. G7b and G8a: the verifier and the interpreter take the counts from one generated table of the import ABI that the image names. G9: the outcome of a writer's operation. |
| Opening a scope | The order: the process's own mark and room, then the host, asked once, then the acquisition; the declined open | G7b: the tests on the host's side and their order among themselves; which imports decline and which fault |
| The holder of a resource | Opening moves the resource to the scope, which holds it alone until its mark is removed. Mark removal is the only release of what an open scope holds, it comes first in a teardown, and it does not depend on the generation of the process. | G7b: the state of a request, a block and a queue entry while a scope holds it, which the request states of design section 13 do not have; what a second open, a cancellation, an explicit release and the end of a transfer return in that state; a model that ends the process at both added boundaries, with expiry, nested scopes, a `StackLimit` in the call, a second observation of one request and a cancellation during an observation. G7b: how a mark names its scope and the RAM of that field. G4: the descriptor. |
| Closing a scope | The close as the commit point; two outcomes, commit or a fault that changes nothing; the check is bounded, is made before any effect, compares with the scope's own record and follows a reference only through the resolving function | G7b: for each scoped import, which values of the callback's result words are valid, and the fault for one that is not. G9: the same for a writer's close, which reads a tag and takes no length. |
| The cost of mandatory mark removal | Marks are removed first in a teardown | G2 and G7b: the bound on this work counts every process lifetime in a period, not the processes that exist, since a class can be started again and again |
| The walkthrough of design section 19 | The callback's return and the release are two steps, and abandoning keeps what the callback committed | The owner of section 19: its resource trace shows the close as a step of its own. G4: the loan descriptor fits the 52 bytes that the outer limit of the walkthrough leaves, 192 less the closure of 12 and the nested region of 128, or the limit changes. |
| Tail calls and regions | A call, a tail call and a return leave the marks as they are, and no frame or record below a callback carries cleanup | G5: a call inside a `region` block is not a tail call. The locality gate asks nothing else of this one. |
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
| M6. Stack clearing has a recurring service cost | Handed to G2 and G6 with the requirement: bounded for each period under repeated reuse and charged to the app that causes it, no instruction of a process before its stack is zero, and the test the review names. G2 and G6 clear the whole stack in the new process's own turns, which needs no accounting rule. |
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

## Answers to the external review, round 2

The second review is `records:reviews/2026-12-16-gpt-6.3-astra-g3-round2.md@a470731`. Its verdict is "ready after the listed fixes". It keeps the sliding window, the one-word record and the direct call construction, and finds no critical defect in them. Its findings concern how other instructions use a frame, what the compiler must establish about root maps, and what makes a scope the one holder of its resource. Each finding was checked against the note and the design before it was answered.

| Finding | Answer |
|---|---|
| H1. Identical function layouts do not imply identical root maps | Accepted. The example is right: the two specializations of `during` have equal code and equal parameter and result words, and differ in one reservation map. Functions are merged only when the image would hold the same for both, root maps included, so a merged function has one set of maps because the maps were compared ([What a map does not establish](#what-a-map-does-not-establish); design section 6). The example is a test under forced collection (M5.5). The sentence on merging in design section 6, "Slots", is outside the sections that this gate edits and is listed as lagging. |
| H2. Process entry is a second incoming convention | Accepted. The start is an edge into the entry function, and the layout rule covers it. The entry function of a class has no closure parameter, and a binding that is an entry and also a value gets the adapter that the note had for a function called by name. The compiler's check treats each class as a caller that supplies the slot words of the argument and expects no result word ([The start of a process](#the-start-of-a-process)). The review's `worker` is the worked case and a test (M5.4). The structural verifier still cannot tell in which slots an entry function reads its parameters, which is the exposure that the note states for every edge. |
| H3. The opening and closing instructions have unchecked implicit spans | Accepted. The A of both names the largest of 2 + *v*, 1 + *c* and *R* slots, from the counts of the import's row, under `slot_out_of_frame`. The outcome has one place, from A upward, which both instructions name by the same rule ([The slots of a scoped call](#the-slots-of-a-scoped-call)). The callback is always called by `CALLC`, as the review suggests, so its argument begins at A + 2 in every case. The review's four-slot caller is refused at admission. The rows with their counts stay with G7b. |
| H4. One release per mark is not one release per resource | Accepted. The claim for every admitted image is restated as what this note proves: no scope is resolved twice. That the same holds of resources rests on a contract of every opening instruction, which moves the resource to the scope, and the scope holds it alone until its mark is removed ([A scope holds its resource alone](#a-scope-holds-its-resource-alone)). A second observation opens no scope, and a cancellation or a release frees nothing that a scope holds. What each returns, the state of a lent block in the request table, and both traces in the model go to G7b. |
| H5. `CLOSE` has no complete contract for invalid callback results | Accepted. A closing instruction commits or faults. The row of each import defines which values of the callback's result words are valid, by a bounded check against the scope's own record, made before any effect. A result that is not valid is a fault that changes nothing, so the mark stays for teardown ([What the closing instruction checks](#what-the-closing-instruction-checks)). The four cases that the review names are tests. Clamping and an error result are rejected there, with reasons. |
| M1. A scoped operation can need an allocation between the callback and its continuation | Accepted, as the review suggests. The outcome is a fixed run of slots with one layout, every word of it written on both paths, and a boxed result is built by ordinary code at the continuation, as G6 does for `receiveBy`. |
| M2. The reservation-map bounds need a verifier obligation | Accepted. Both placement rules are stated together, with the key of each kind of map, one map for a key and the meaning of a missing map ([What the collector sees](#what-the-collector-sees)). The representation, the names of the rules and the refused samples go to G4 and M5.5. |
| M3. The preflight has competing outcomes | The finding is accepted, and the order is fixed. It is not the order that the review recommends: the process's own state is tested first, so `RegionLimit` comes before `Busy`. The reasons are in [What the opening instruction can do](#what-the-opening-instruction-can-do): a region that is too small faults on the first run and under every load, and the host is asked once, with a final answer. The nested case in which both tests fail is a row and a test. The choice is listed for the owner. |
| M4. The cost profile disagrees with the instruction contracts | Accepted. The row of design section 11 refers to the table of section 9 and states no formula and no limit of its own. The tail call of thirteen words that faults is a worked vector and is in the conservation test, with the fuel that the interpreter reports as needed. |
| M5. The E7 parser can fail locality before it reaches the tail-call test | Accepted. The review is right that `SOME (item, rest)` is a boxed object that would hold a view of the loan. The parser matches the frame directly and keeps a scalar helper out of line, the accumulator is a `u32`, and the test lends 256 bytes, which is its count of iterations ([The scenario of finding E7](#the-scenario-of-finding-e7)). |
| M6. Clearing to a high-water mark needs a rule for an interrupted start | Accepted. The note keeps what design section 12 states, the whole stack at every start, and does not say that the work may stop at a high-water mark. The interrupted start is the reason it gives, and the tracker idea gains that case as a condition. |
| L1. Class refusal ordering | Accepted. Classes come after the functions, in the order of their table, and each by three rules in order: the entry is a function, the frame fits the stack, the arguments fit the frame. The review's class is a vector. The place of these among the rules of the class table and of the schemas is G8a's. |
| L2. The walkthrough releases the loan at the callback's return | The principle is stated here and in design sections 9 and 13: abandoning a scope takes back nothing that its callback committed. The trace of section 19 is outside the sections that this gate edits, so its sentence is handed over with what it must say, and the size of the loan descriptor against the walkthrough's limit goes to G4. |
| L3. Blanket statements that have outgrown their scope | Accepted, all four. The argument of a class is within ten slots by G6, and the mailbox occupies none. The state as a function of the fuel spent is claimed for the instruction slice, and the schedule of design section 11 stands in for a process that takes input. A caller keeps its closure below the record slot when it needs it. Teardown reads the marks, and it is the clients of the interpreter that do not read the saved state after teardown begins. |
| The owner's question | Unchanged in substance. The review agrees with option (a) for trusted builds, "with checked closure resolution and the strengthened compiler invariants", and those invariants are the ones of H1 and H2. |
| Security: object resolution | The obligation on G4 names stores as well as loads and the collector, and says what the resolving function gives nothing for. |
| Security: the count of 65,536 functions, catalog authorization, the owner lookup of a loaned view | As answered for the first review. |
| Security: mark removal consumes host grants | Handed to G2 and G7b: the bound counts the process lifetimes in a period. |
| Security: release exactly once relies on the host's opportunities | Stated. That no scope is resolved twice holds on every schedule. That every scope is resolved rests on the engine's progress (design section 11). |
| Cut: one convention for scoped callbacks | Done: `CALLC` only. |
| Cut: the ordinary allocation machinery for boxed results | Done, with M1. |
| Cut: full stack clearing | Done, with M6. |
| Cut: state the transfer costs once | Done, with M4. |
| Cut: remove descriptions of what G1, G2 and G6 have settled | Done: where the stack is cleared, the words of the mailbox, the limit of a sendable type and the limit on the argument of a class. |
| Cut: keep the record, absolute PCs, sliding windows, cleanup on marks, the access counters and the structural negative cases, and add no temporal model for call arithmetic | Kept. |
| Tracker items | Listed under [Tracker items](#tracker-items) as the review recommends, with one more for the three passages of the design that lag. |

Two choices go beyond the review's wording or against it. The outcome of a scoped operation begins at slot A and not above it, so that an import can put a status word in the dead record slot and leave the callback's result where it is. The opening instruction tests the process's own room before it asks the host.

## Questions for the owner

One, and it holds up only the closure call of M5.4.

1. **May a closure call in release 0.1 go without a run-time check of the callee's signature?**

   What is not in question. A closure call reads only inside its frame and finds its function through a checked resolution. A function has one layout on every edge. Both hold whatever the answer.

   What the reviews add. A check that compares the counts of argument and result words does not make roots right: in the case of [What a map does not establish](#what-a-map-does-not-establish) the counts agree and the kind of one word differs. The first review's own answer is: "Omit the runtime width comparison in 0.1 once that compiler invariant is explicit. Retain checked closure resolution." It adds that the decision should not be extended to untrusted execution. The second review read the note with the invariant in it and agrees: "Choose option (a) for trusted 0.1 builds", and "Revisit the decision with the typed verifier." Its findings H1 and H2 do not change the question. They add two things to what the compiler establishes, and both are in the layout rule: the start of a process is an edge into its entry function, and functions are merged only when their root maps are equal.

   What going without a check leaves. In any admitted image, a caller and a callee that disagree stay inside the stack and cannot reach a record or a slot the caller kept below its record. The caller can read a wrong value, and a wrong word can stand in a slot that a map lists, in that process only once G4's obligation is met. In a compiled program the layout rule excludes the disagreement, and the compiler checks the rule on the lowered program, on every edge that enters a function.

   Options:

   - (a) No signature check. A closure call checks that it found a closure and a function of the image, and nothing about layouts.
   - (b) Compare the counts of words. It needs the widths in every function word, which doubles the function table to eight bytes for each function, or in every closure; the expected widths in every closure call; one comparison on each call; and a fault that no compiled program can raise. It catches a disagreement of counts, which cannot leave the stack, and misses a disagreement of kinds.
   - (c) Compare a signature ID that covers counts and kinds. It needs a table of signatures in the image, an ID in every function word and in every closure call, the comparison and the fault. It establishes agreement only if code is known to obey the signature it declares, which is what the typed verifier checks. Before that verifier exists it compares two declarations that nothing has checked.

   Recommendation: (a), for images of the trusted compiler (design section 3, Trust model), with the layout rule checked in the compiler. The question is taken up again at the gate for untrusted images (design section 18), where (c), or static types for closures in the image, is decided together with the typed verifier. Nothing in M4 depends on the answer.

Eight decisions answer a review finding otherwise than Appendix A of the design records or than a review of this note recommends, or change a rule of G1. They are listed so that the owner sees them, and each is argued above.

2. A scoped call is three consecutive instructions around a closure call, with its cleanup on the region mark, and a callback's last call is a proper tail call. Appendix A records for R2 finding N25 that a callback's last call is not a tail call.
3. Root maps are keyed by PC and kind, and a closure is the first parameter word of its function. Appendix A records for R2 finding N06 a key of function, PC and kind, and a hidden frame slot for the environment.
4. Regions belong to the process, and the frame record has no region depth. `LEAVE` faults when the innermost mark is not that of a region.
5. The admission rules `slot_count_out_of_range` and `empty_code` are removed. A function declares its last slot, and admission takes a function table.
6. The interpreter moves at most 13 words in one step, for every instruction that moves. The language's limits of 12 argument words and 12 result words are unchanged.
7. The callback of a scoped call is always called through its closure, by `CALLC`, also where the compiler knows the function. The cost is one load of a constant closure.
8. An opening instruction tests the process's own mark and room before it asks the host, so a process with no room ends with `RegionLimit` where the host would have answered `Busy`. The second review recommends the other order.
9. A callback result that is not valid makes the closing instruction fault. A stream callback that returns more bytes than it was offered ends its process, and the count is not clamped.

## Tracker items

For the coordinator to file; tracker files are outside this note's change. The list holds what the second review changes. An item that is not named keeps its text.

1. `g3_memory_abi_calls` (high), update: the note and its design text answer the second review (`records:reviews/2026-12-16-gpt-6.3-astra-g3-round2.md@a470731`, verdict "ready after the listed fixes") and wait for the owner. Question 1 is unchanged in substance, and both reviews recommend option (a). Decisions 7 to 9 are added for the owner's eye: a scoped callback is always called by `CALLC`; an opening instruction tests the process's own room before it asks the host, against the review's recommended order; a callback result that is not valid is a fault of the closing instruction. The item's line taken from G5, a cleanup record below the callback's frame, goes: G5 has withdrawn that request and asks of this gate only what design section 5 states, that a call inside a `region` block is not a tail call.
2. `lowered_layout_check` (medium), update: the check treats each process class as an edge, which supplies the slot words of the argument with their kinds and expects no result word (the class of the test from M4.5, manifest classes from M8). The entry function of a class has no closure parameter, with an adapter where the binding is also a value (M5.4). Functions are merged only when code, last slot, layout and the root maps at every PC are equal, with the two specializations of `during` under forced collection as the test (M5.5).
3. `g4_memory_abi_allocation` (existing severity), update: the two placement rules of root maps with their keys (a reservation map at the PC of a `RESERVE` lists slots below *F*; a suspended-call map at the PC after a call lists slots below the record slot), one map for a key, a key with no map lists no slot; their names, place in the order of refusal and a refused sample for each bound. The resolving function serves the collector, every load and every store, and gives nothing for a stack word, an offset inside an object, storage beyond the free or the bump offset, or an object that the access may not touch. Neither instruction of a scoped call allocates. The loan descriptor fits the 52 bytes that the walkthrough of design section 19 leaves, or that limit changes.
4. `g7b_asynchronous_ownership` (existing severity), update: the row of each scoped import states *v*, *c* and *R*, the further operands of its opening instruction, the layout of its outcome with every word written on both paths, and costs within `MAXSTEP`; the verifier and the interpreter take the counts from one generated table of the import ABI. The opening instruction tests the process's own mark and room, then asks the host once. Opening moves the resource to the scope: the state of a request, a block and a queue entry while a scope holds it, which design section 13, "Requests and transfers", lacks; what a second open, a cancellation, an explicit release and the end of a transfer return in that state; the two traces in the ownership model, each also with the process ended at both added boundaries. For each import, which values of the callback's result words are valid and the fault for one that is not, with the tests of zero, the exact limit, over the limit and a malformed result. The bound on mandatory mark removal counts the process lifetimes in a period.
5. `g2_engine_ports_scheduling` (existing severity), update: idea `zero_to_high_water`, claim extended with a condition: the bound has to cover the words that an earlier process left when a start was ended while it cleared, and the first content of fresh arena storage, and the settling test ends a start after each clearing step. The design keeps the full clearing. The bound on mandatory mark removal counts process lifetimes, as in item 4.
6. `g8a_admission_activation` (existing severity), update: classes are admitted after the functions, in the order of their table, each by `function_id_out_of_range` for its entry, then `entry_frame_exceeds_stack`, then `entry_arguments_exceed_frame`; the schema of the argument is validated before *n* is taken from it; the place of these rules among those of the class table and the schemas. The counts of a scoped import that admission checks spans with are those of the import ABI that the loader resolves.
7. `isa_spec_lags_g1` (medium), update: the vector of the thirteen-word tail call that faults (16 fuel; a quantum of 15 reports 16 needed), the two class vectors for the order of refusal, `function_id_out_of_range` for the entry of a class, and, with M9b.2, the span of an opening and of a closing instruction as a slot operand whose span comes from the counts of the import.
8. `image_spec_lags_g3` (medium), update: the order of class admission and the rule for the entry ID; with the root-map section, the key and the bound of each kind of map.
9. `plan_wording_after_g3` (low), update: the edits of [Plan wording](#plan-wording), which include M8 and the E7 fixture of M9b.2.
10. `writer_record_any_image_invariant` (existing severity), update: the close of a writer takes no length from the callback. It reads a tag, which it checks, and a tag that is neither `Ok` nor `Err` is a fault that submits nothing; the block returns to the pool with the mark, at teardown.
11. `frame_over_256_slots_diagnostic` (existing severity), update: the note asks for no diagnostic on the argument and mailbox of an entry function. The limit of ten slots on a sendable type (G6) covers the argument, and the mailbox occupies no slot.
12. New, `design_passages_lag_g3`, area `project`, low: three passages of the design outside the sections that G3 edits lag its note. Section 6, "Slots", says that functions are merged when code and layouts are identical, and the condition includes the root maps. Section 13, "Requests and transfers", has no state for a request whose block a scope holds and says that the slot is released when the callback returns, where it is the closing instruction. Section 19, the resource trace, returns the buffer at the callback's return; it should show the close as a step of its own, say that an abandoned observation leaves the sent report sent, and count the loan descriptor in its scratch. The G4 row of section 20 speaks of cleanup records as the collector sees them; under this note a mark holds scalars and the descriptor is an ordinary object in scratch.

Unchanged and still open: `appendix_a_rows_after_g3`, `counting_accessors_host_build`, `static_region_depth_in_verifier`, `switch_without_gate`, `scramble_dead_stack_words`, `wide_prefix_share`.

## Plan wording

Edits to the implementation plan that follow from this note. The plan is not changed here.

- **M2.4.** The test descriptor names the entry function, the stack size and the argument words, and is admitted by the three rules of a class.
- **M4.2.** One function word for each function; the result *returned*; a move of at most 13 words in place of "up to 12 words each way", which stays the language's limit; the costs of the table of design section 9, with the tail call that faults; the counted accesses.
- **M4.5.** The check of the layout rule on the lowered program, with the class of the test as an edge.
- **M4.7.** The verifier admits function by function and then class by class, in order, with the five rules of this note.
- **M5.4.** The two closure instructions with their spans; a function that a closure names takes the closure on every edge; the entry function of a class takes none, with an adapter where its binding is also a value.
- **M5.5.** "The two map tables keyed by function, PC and kind" becomes "keyed by PC"; the two placement rules with their keys; merging compares the root maps.
- **M8.** The count of argument words from the schema, with none for the mailbox; classes admitted after the functions, by three rules in order.
- **M9b.2.** "Scoped calls as an instruction … cleanup records … the protected callback boundary" becomes three consecutive instructions around a `CALLC`, their slots as spans from the counts of the import, marks that record scopes, the order of the opening tests and the declined open, the outcome in slots with a boxed result built after the close, the scope as the one holder of its resource, the close as the commit point with its check of the callback's result, and release in reverse order at the close and at teardown. The E7 fixture is the parser of this note, which matches the frame directly, over a loaned frame of 256 bytes.
