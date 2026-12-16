# G3 · Memory ABI for calls and frames

This note settles gate G3 of the [implementation plan](../implementation-plan.md) (section 4), which comes before items M4.2 and M4.5. It fixes what a frame is, what a call, a return and a tail call do to the frame stack, how the collector finds and reads the frames, where the cleanup of a scoped call lives, and how the code section divides into functions, so that M4 can be built from [design](../design.md) sections 6, 9 and 10 and this note. The rules are stated in the design. This note gives the reasons and the alternatives that were rejected, and lists what the specifications and the M4 tests take from them.

It builds on the [G1 note](g1-execution-contract.md). Where it changes something G1 states, [Changes to what G1 states](#changes-to-what-g1-states) says so.

## Questions and evidence

Design section 20 and the tracker item `g3_memory_abi_calls` list the questions. The findings are in the external reviews, cited by path and commit in the records repository: R2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88` and R3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`.

| Question | Source | Answered in |
|---|---|---|
| The frame record and the frame states | R2 section 1.2, row G3; R3 section 3.1, row G3 ("metadata widths, continuation convention and call-boundary root state") | [The frame record](#the-frame-record), [Frame states](#frame-states) |
| Root-map keys | R2 finding N06; R3 finding B4 | [What the collector sees](#what-the-collector-sees) |
| The environment slot | R2 finding N06, second part ("the authoritative copy must be specified and restored after collection, return and tail-call replacement") | [The environment](#the-environment) |
| Tail-call replacement | R2 finding N25; R3 section 3.1, row G3 | [Call, tail call, return](#call-tail-call-return) |
| The activation that carries cleanup records, and the boundary that protects it | R2 finding N25; R3 findings B4 and E7 | [Scoped calls](#scoped-calls) |
| What a frame made by a call holds outside its arguments, and the charge for the entry frame | G1 note, tracker item 2 | [What a new frame holds](#what-a-new-frame-holds) |
| Function code ranges | G1 note, tracker item 3 | [Functions and the code section](#functions-and-the-code-section) |
| Region depth across calls | G1 note, "What other gates own" | [Regions belong to the process](#regions-belong-to-the-process) |
| A function table that cannot state a bad slot count | Tracker item `function_table_slot_count_encoding` | [Functions and the code section](#functions-and-the-code-section) |

Design section 20 also lists R2 finding N08 against this gate. Its two points, non-regular datatypes and arrays of elements that occupy no slot, are answered in design section 6. What it leaves for calls is that a value with no slot passes no word, so a call with no argument word and a return with no result word are ordinary cases here.

## What exists

`spec/isa` holds the sixteen instructions of the bring-up slice, none of which creates a frame, and its model runs one function in one frame. `spec/image` names the Functions section and gives it no layout. No specification states a frame record, and the G1 note fixes one frame per process, zero outside its arguments.

## The construction

Three statements carry the ABI. Every answer below follows from them.

1. **A frame is a window on the frame stack, and a call slides the window.** The frame stack of a process is an array of 32-bit words. Slot *i* of the running function is the word at the frame base plus *i*. The caller puts the arguments in consecutive slots of its own frame, above one slot that it leaves free. The call writes one word, the frame record, into that slot, and the callee's frame begins at the next. Nothing is copied. Results come back in the same place.

2. **Everything that describes a frame is derived from the stack, and nothing else records it.** The process holds a PC and a frame base. The function of a frame is the one whose code holds its PC. The state of a frame is its position: the top frame is running, and every frame below it is suspended at a call, at the PC that the record above it holds. No field names a function, a state, a result place or a frame size, so none can disagree with the stack.

3. **A frame holds values and its record holds a return address. Neither holds an obligation.** Regions, and the scopes of loans and writers, are on the region marks of the process (design section 5). A call, a return and a tail call do not touch the marks. Ending a process discards its frame stack as memory and releases its marks from the innermost outward.

What disappears under this construction:

- The copy of the arguments into a fresh frame, the copy of the results back, and the result base in the record.
- The question of what a fresh frame holds. There is no fresh frame: the callee's slots are words of the stack, which hold what the process last wrote there.
- A current-function field in the process, a caller-function field in the record, and their restoration on return.
- A frame-state field, and a root-map key that includes one.
- The environment as a hidden slot, a process register and a cache to reload. A closure is argument zero.
- The marked frame record of a scoped call, the entry trampoline, and the rule that a callback's last call is not a tail call.
- Staging of overlapping argument moves in a tail call.
- An end offset for each function, and with it gaps and overlaps between functions.
- Unwinding. No path walks the frames to end a process.
- One admission rule of G1, `slot_count_out_of_range`.

## The frame stack

The frame stack is the part of a process's memory block that design section 16 budgets as "frame stack". It holds *W* words, where *W* is the reservation of the process class divided by four. A position in it is a word index from 0 to *W* − 1.

**Process state.** The call family adds one word to the saved state of G1: the **frame base**, the index of slot 0 of the running function. The whole frame stack, every word of it, is part of the saved state as well.

**The entry frame.** A process starts with its PC at the entry of its entry function, a frame base of 0 and its argument words in the stack from word 0 upward. The entry frame has no caller, so it has no record: a frame base of 0 is what says so. Admission of a process class refuses an entry function whose frame does not fit *W*; a process that could not hold its first frame never exists.

### What a new frame holds

**The frame stack of a process is all zero when the process starts.** From then on, a slot holds the last value the process wrote to that word. A callee's frame therefore holds its arguments where the caller put them and, in every other slot, whatever the stack holds there: zero if the process has not used the word, and otherwise the remains of an earlier frame of the same process.

This keeps what G1 requires. The entry frame holds its arguments and zero in every other slot, as the G1 note states, and that is a consequence here and not an action. The content of every word is a function of what the process started with and of the fuel it has spent, so the third statement of the G1 note (the state is a function of the fuel spent) holds for the whole stack, dead words included. A process never sees a word that another process wrote.

The compiler never emits a read of a slot that it has not written on every path, so a compiled program cannot observe what a slot held before. A slot that has not been written is dead, and no root map lists a dead slot, so the collector never reads it as a reference.

*Rejected:* zero-filling the callee's slots at the call. A frame has up to 256 slots and a step costs at most `MAXSTEP` = 16, so the fill would have to run in charged chunks, and a call would stop being one atomic step with two observable states (design section 9, "Stop invariant"). It is also work that no compiled program needs. *Rejected:* a verifier proof that every slot is written before it is read. The G1 note rejected it for the entry frame, and the reason stands: it is the dataflow analysis of the typed verifier, which is later work (design section 18).

**The charge for the entry frame.** The new process pays nothing for it. Its first charge is the cost of its first instruction. What a start or a spawn does to the stack is to make it zero and to write the argument words. Zeroing is *W* word stores, 384 in the envelope of design section 16. This note fixes the requirement, a zero stack at the first step, and not where the work is done. The recommendation is to do it where a process block becomes free: at engine initialization and in the teardown of a process, which is mandatory service work done in bounded parts. A start or a spawn then does no work in proportion to the stack. The decision is the scheduling gate's and the messaging gate's; see [Tracker items](#tracker-items).

## The frame record

A frame record is one word. It lies in the slot directly below slot 0 of the callee, which is a slot of the caller's frame.

| Bits | Field | Meaning |
|---|---|---|
| 23…0 | Continuation PC | The PC of the caller's instruction after the call |
| 31…24 | Record slot | The number A of the caller's slot that holds this word. The caller's frame base is the callee's frame base − 1 − A. |

That is all a return needs: where the caller continues and where its frame is. The widths are those of the facts. A slot number is 0 to 255. A PC is below 2²⁴ because a code section holds at most 2²⁴ code units (32 MiB), which is a bound of the image format (design section 10).

**Nothing can write a live record but the call that makes it.** Slots are numbered upward from the frame base, so the callee and every frame above it cannot name the word. The frame that can name it, the caller, is suspended until the return that reads the record. A tail call replaces slots and not the record. The collector writes reference slots that a root map lists, and a map of a suspended call lists only slots below the record slot ([What the collector sees](#what-the-collector-sees)). After the return the word is a dead slot of the caller like any other.

*Rejected:* four words (caller frame offset, continuation PC, caller function with result metadata, saved region depth). The caller's function is derived from the PC. The result place is the argument place. The region depth has no reader ([Regions belong to the process](#regions-belong-to-the-process)). The frame offset fits beside the PC. With a frame stack of 384 words, three more words for every call are a large share of the depth a process can reach. *Rejected:* two words, a full PC and a full frame base. It buys a code section above 32 MiB, which no target has flash for. *Rejected:* a separate stack of records. It needs a second limit and a second high-water mark, and it gives a record nothing that the slot below the callee does not.

## Call, tail call, return

The three instructions are in the range 20–2F. Opcode numbers are proposed here and enter `spec/isa` with M4.2. Costs are those of cost profile 1 (design section 11): 3, plus the words moved.

| Op | Mnemonic | Contract | Fuel |
|---|---|---|---:|
| 20 | CALL A,k | Write the frame record into slot A. Continue at the entry of function k, whose frame begins at slot A + 1. `StackLimit` fault if that frame does not fit the stack. | 3 |
| 21 | TAILCALL A,B,k | Move B words from slot A to slot 0. Continue at the entry of function k, in the same place. `StackLimit` fault if the frame of function k does not fit the stack. | 3 when A is 0, otherwise 3 + B |
| 22 | RET A,B | Move B words from slot A to slot 0. Then resume the caller after its call. In the entry frame, end the process instead. | 3 when A is 0, otherwise 3 + B |

A is a slot and B is a count of words from 0 to 12. k is a trailing unit, a function ID. Each instruction is one atomic step, and each has one cost, known from its operands before it runs.

**CALL A,k**, with the frame base *b*, the function word of k giving entry *e* and last slot *l*, and *n* the PC of the next instruction:

1. Charge 3.
2. If *b* + A + 1 + *l* is not below *W*, fault with `StackLimit`. Nothing has been written.
3. Write (A « 24) | *n* to word *b* + A.
4. Set the frame base to *b* + A + 1 and the PC to *e*.

The caller prepares a call by placing the argument words in slots A + 1, A + 2 and so on. Slot A must hold nothing it needs. From the call to the return, the caller's slots from A upward are not the caller's: slot A holds the record, and the callee's frame covers the rest. A value that the caller needs after the call is in a slot below A.

**RET A,B**, with the frame base *b*:

1. Charge 3, or 3 + B when A is not 0.
2. Move words *b* + A … *b* + A + B − 1 to *b* … *b* + B − 1.
3. If *b* is 0, the process ends with the result *returned* and the count B. Its result words are words 0 to B − 1 of the stack. The PC stays at the `RET`.
4. Otherwise read the record *r* at word *b* − 1. Set the PC to bits 23…0 of *r* and the frame base to *b* − 1 − (*r* » 24).

The caller finds the result words in slots A + 1 upward of its own frame, where A is the record slot of its call: the place where it had put the arguments. A function whose result is already in slot 0 returns with `RET 0,B`, moves nothing and pays 3.

**TAILCALL A,B,k**, with the frame base *b*, entry *e* and last slot *l* of function k:

1. Charge 3, or 3 + B when A is not 0.
2. If *b* + *l* is not below *W*, fault with `StackLimit`. Nothing has been written.
3. Move words *b* + A … *b* + A + B − 1 to *b* … *b* + B − 1.
4. Set the PC to *e*.

The frame base does not change and the record below the frame is neither read nor written. The callee returns to the caller of the function that made the tail call, through the same record. The frame of the callee may be larger or smaller than the one it replaces, and its argument layout may differ in every way: the instruction states how many words to move, and the callee's function word states how large the new frame is. A function that computes the new arguments in slots 0 upward makes the tail call with `TAILCALL 0,B,k`, which moves nothing and pays 3. A loop written as a tail call therefore costs 2 more than `JMP` for each iteration, and uses no stack.

**The move needs no staging.** The destination starts at slot 0 and the source at slot A, which is above it when anything moves. Copying the words in ascending order reads each source word before any write reaches it. This is the rule of design section 9 that a destination is written only after all sources are read, obtained without a temporary.

**Limits.** A call passes at most 12 argument words and a return at most 12 result words, as design section 9 states. The limit bounds the move: 3 + 12 is below `MAXSTEP`. A closure call passes the closure as one more word ([The environment](#the-environment)), and its tail call moves at most 13 words, which costs exactly `MAXSTEP`.

**Faults.** `StackLimit` is the only fault of the three instructions. It is paid for and leaves the process as it was, as every fault does under G1. A `RET` cannot fault.

**The result *returned*.** G1 defines four results of a call of the interpreter. The call family adds one: *returned, with a count of result words*, when a `RET` commits in the entry frame. The process has ended, and every later call returns the same result and spends nothing. `HALT` stays a test-only instruction. What the engine does with a process that has returned is the subject of design section 12.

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
| Any | The process ends by a fault or is ended by the engine | No frame. The stack is discarded. |

There is no fourth state, because only a call instruction puts one frame above another. A closure call and the call of a scoped callback are call instructions of the same kind and leave the same record. An import, a send, a receive and a spawn create no frame in this process. A process that waits in `receive` has a top frame at that instruction; a waiting process is not collected (design section 5), and what a wait saves is the messaging gate's. The frames below the top are suspended at calls in every case.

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

**The key is a PC and a kind.** Code offsets count from the start of the code section, so a PC names one instruction of one function, and a function ID in the key would repeat it. The kind selects one of two tables, and the walk above shows that the kind is the position of the frame: the first frame visited is at a reservation and all the others are suspended at calls.

**Why the key cannot go stale.** A stale key would be a PC or a kind that no longer describes its frame. The kind is not stored anywhere. The PC of the top frame is the PC of the process, which does not move while the process is collecting. The PC of a suspended frame is in a record, and a record is written once, by the call that suspended the frame, and is not written again before the return that resumes it ([The frame record](#the-frame-record)). Code and maps are immutable parts of the image. The collector moves heap objects and updates the slots that the maps list; it moves no frame and writes no record.

**The two maps at one PC** (R2 finding N06). In design section 6 a `CALL` followed directly by a `RESERVE` needs two maps at the PC of the `RESERVE`. Under this ABI:

```text
100   CALL    r4,f        ; the record is in r4, and the frame of f begins at r5
102   RESERVE 8
104   ... use r5, the result of f, as a reference ...
```

While `f` runs, the frame is suspended at PC 102, and r4 and everything above it belongs to the record and to `f`. After the return, the frame reaches the `RESERVE` at PC 102 with a live reference in r5. The two tables hold the two maps.

**The placement rule.** A map of a suspended call lists only slots below the record slot of its call. The verifier checks it when root maps exist (M5.5): it knows the record slot A of the call instruction that ends at the map's PC. The rule keeps the collector away from the record, from the arguments, which belong to the callee from the moment of the call, and from the result slots, which hold nothing of the caller's until the return. This is the general form of the statement in design section 6 that a continuation map leaves out the result slots.

The layout of the two tables, and whether a PC with no live reference has an entry, are settled with root maps at the allocation gate.

## The environment

**A closure is argument zero.** A closure call places the closure reference in the first argument slot, and the function of the closure finds it in its slot 0. It reads what the closure captured by loading fields of that object, with the instructions that load a field of any object.

- Slot 0 is an ordinary reference slot. A root map lists it while the function still needs a captured value, and the collector updates it like any other root. It is not live for the whole activation by rule.
- There is one copy, so nothing is restored after a collection, a return or a tail call. The caller's own closure is in the caller's slot 0, untouched by the call. A tail call to a closure moves the new closure to slot 0 with the other arguments.
- The interpreter has no environment register and nothing to reload.
- A function that captures nothing and is called directly has no closure argument.

The closure does not count against the limit of 12 argument words. The two closure instructions arrive with closures (M5.4), with the object layout of the allocation gate. Their frame behavior is fixed here: `CALLC A` is `CALL` with the callee's function read from the closure in slot A + 1, and `TAILCALLC A,B` is `TAILCALL` with the callee read from the closure in slot A and with B from 1 to 13.

**What a closure call checks.** A run-time check of the closure's signature, which would compare the argument and result widths of the call with those of the function, protects no memory under this ABI. A callee with the wrong number of argument or result words reads and writes words of its own frame, which the stack check has placed inside the stack; the caller's slots below the record are out of its reach. In a compiled program the types make the mismatch impossible. What a closure call must check when it reads a function from an object belongs to the closure layout, and the recommendation to the allocation gate is that it checks nothing about widths. See [Questions for the owner](#questions-for-the-owner).

*Rejected:* a hidden slot with a cached copy in the interpreter. It is two copies of one reference, with a rule for which is authoritative and three places where the cache must be reloaded, and it makes every map of a closure's function list a slot whether or not the function still needs it.

## Regions belong to the process

The region marks are a stack of the process. `ENTER` pushes a mark and `LEAVE` pops the innermost one. A call, a tail call and a return leave the marks as they are, and no frame record holds a region depth.

`LEAVE` faults with `RegionLimit` when the process has no region open. In a compiled program a `region` block is opened and left by the same activation, because the block is a syntactic scope, the language has no exceptions, and a call inside a block is not a tail call (design section 5). The count of open regions at a return therefore equals the count at the call, by construction of the compiler and without a run-time test.

*Rejected:* a region depth saved in the record, with `LEAVE` faulting when the function has no region of its own open and `RET` faulting when one is. In a compiled program neither test can fail. In a hand-assembled program they turn a region left open, or closed by the wrong function, into a fault. Without them such a program has a defined result, the same on every schedule, and no access outside the process's memory: the marks are a bounded stack that is checked at both ends. The tests would cost a field, two comparisons on every return and leave, a fault path in `RET`, and a rule about what a tail call does to the saved depth. Region depths that are checked across every edge are part of the typed verifier (design section 18), and the tracker idea `static_region_depth_in_verifier` is the way to that property without run-time tests.

## Scoped calls

A scoped operation such as `Rx.take` or `Tx.send` acquires a host resource, runs a callback and releases the resource (design section 13).

**The cleanup of a scope is on its region mark, and the callback is called by an ordinary closure call.** The compiler lowers a scoped operation to three instructions:

1. An instruction that opens the scope. It has the host validate the request, checks that a region mark and room for the descriptor are available, and then, in the same step, acquires the resource, pushes a region mark that records the scope, places the descriptor in the new region and writes the callback's argument, a view or a writer, into slots of the frame.
2. A closure call of the callback.
3. An instruction that closes the scope. It reads the callback's result, commits or abandons accordingly, releases the resource and pops the mark.

One rule gives every release: **whatever pops a mark releases what the mark records.** A mark is popped by an instruction that leaves its region, and by the end of the process, which pops every mark from the innermost outward. Scopes are released in the reverse of the order in which they were opened, because the marks are a stack.

So no activation carries a cleanup record, and there is no boundary to protect. A frame and a record hold nothing that must be released, and nothing a call, a tail call or a return does can reach a mark.

A mark holds scalars only: the saved bump offset, the saved ceiling and what names its scope in the engine's own table. It holds no managed reference, and the release reads nothing that the program can write. The descriptor is an object in scratch. The collector reaches it as it reaches every object of an open region, by walking scratch, and not through a frame.

**The preflight.** R2 finding N25 asks that what a scoped call needs be checked before the host acquires anything: a region mark, room for the descriptor, the callback's frame and the cleanup record. The mark is the cleanup record, and it is pushed in the step that acquires the resource, so the process holds the means of release from that step on. The callback's frame needs no check in advance. If the closure call that follows faults with `StackLimit`, the process ends and the mark is released like any other. The checks that the opening instruction makes on the host's side (the quota of scopes, the request slot, the transfer record) are the driver gate's.

### The scenario of finding E7

A recursive parser is used in two ways: called directly, and passed to `Rx.take` as the callback.

```sml
fun parse (frame, acc) =
  case Frame.next frame of
    NONE => acc
  | SOME (item, rest) => parse (rest, add (acc, item))

fun handle rx = Rx.take (rx, fn frame => parse (frame, empty))
```

`parse` is compiled once, and its call of itself is a `TAILCALL`. In `handle`, the opening instruction pushes mark *m* and writes the view of the loaned frame into the argument slots. The closure call writes a record into a slot of `handle` and starts the callback. The callback's last call, of `parse`, is a tail call: it replaces the callback's slots. Each call of `parse` by itself replaces them again. Through a million items the stack holds the frame of `handle`, one record and one frame above it. Mark *m* and the record are not touched. When `parse` returns, `handle` continues at the closing instruction, which releases the loan and pops *m*.

Nothing marks `parse` as a callback, and the compiler has no rule about functions that might be one. A call in the last position of a callback is a proper tail call. R2 finding N25 proposes to prohibit it until the cleanup obligation can be transferred; here the frame holds no obligation to transfer. What remains is the rule of design section 5: a call inside a region is not a tail call. The closure call of the callback is inside the region of its scope, so `handle` does not make it as a tail call, and the closing instruction runs after it.

The tracker idea `entry_trampoline`, an entry activation that cannot be replaced and that carries the cleanup, is not adopted: the mark carries the cleanup and there is nothing to make irreplaceable. The part of its claim that stays is that frames above a scope make tail calls in constant stack. Two tests settle it: the million tail calls of M4 for the frame stack, and the same parser as a callback when scoped calls exist (M9b.2).

### The points of finding B4

| Point of B4 | Answer |
|---|---|
| The parent may have cleanup state in addition to its return metadata | The parent's cleanup state is a region mark, in process control. Its return metadata is the ordinary record of the closure call. |
| A result slot of the callback must stay dead until the callback has committed its result | The callback is called by an ordinary call. Its result slots are above the record slot, and a suspended-call map cannot list them (the placement rule). |
| A cleanup record must hold no managed reference or have a layout that the collector can scan | A mark holds scalars only. The descriptor is an object with a shape, in scratch. |
| A process can be ended with a partly copied object and several scopes open | Ending a process pops its marks, releasing each scope, and discards its memory without visiting an object or a frame. A partly copied object lies beyond the free offset (design section 6). |

The scenario of R2 finding N25, a process inside an outer `Tx.send` and an inner `Rx.take` when a reservation starts a collection, has two marks that record scopes, two descriptors in scratch, and ordinary frames with ordinary maps.

*Rejected:* one instruction that pushes a marked frame record, so that returning through the record releases the resource. Every `RET` would test the mark. The release, with the handling of the callback's result for each kind of scope, would be part of `RET`. The record would need a field for the scope, and the callback's frame would need a preflight. *Rejected:* an entry trampoline, a small frame between the caller and the callback. It is a second frame and a second record for each scope, in order to hold a continuation that the caller's own frame holds already.

## Functions and the code section

**The function table is one 32-bit word for each function.**

| Bits | Field | Meaning |
|---|---|---|
| 23…0 | Entry | The PC of the function's first code unit |
| 31…24 | Last slot | The number of the function's last slot, 0 to 255. The frame has that many slots plus one. |

The table has no count field: the count of functions is the size of the section divided by four, and it is at most 65,536, the range of a function ID in a trailing unit. A `CALL` reads one word of the table.

**The functions tile the code section.** The entries ascend strictly, the first is 0, and the last is below the count of code units. The code of a function runs from its entry to the entry of the next function, and the code of the last function to the end of the section. Every code unit therefore belongs to exactly one function, every function has at least one unit, and no end offset exists that could contradict an entry. An image with no function has an empty code section. The table in ascending order also gives the function of a PC by binary search, which is what a backtrace and a listing use.

**Admission is the admission of G1, applied to each function.** Each function is admitted with its own code units and its own last slot, by the two passes and the rules of design section 9. "The code" in those rules is the code of the function. It follows, with no rule added, that an instruction does not run from one function into the next (`truncated_instruction`), that a branch lands on an instruction start of its own function (`branch_target_not_start`), that the last instruction of a function does not fall through into the next function (`runs_off_end`), and that an operand is checked against the frame of the function that holds it (`slot_out_of_frame`). PCs stay offsets from the start of the code section, in refusals as everywhere.

**Last slot, not slot count.** The tracker idea `slots_minus_one` is confirmed by this layout. A byte that holds the number of the last slot states every frame size from 1 to 256 and no other, so the rule `slot_count_out_of_range` has no input that could break it and is removed.

The call family adds these refusals. The first three concern the image and are checked before any function is admitted; they name the rule and, where there is one, the function.

| Rule | Refused when | The failure it prevents |
|---|---|---|
| `code_section_size` | The code section has an odd count of bytes, or more than 2²⁴ code units | Half a code unit; a PC that a record or a function word cannot hold |
| `function_table_size` | The size of the function table is not a multiple of four bytes, or it holds more than 65,536 words | Part of a function word; a function that no ID can name |
| `functions_do_not_tile` | The first entry is not 0, an entry is not above the one before it, the last entry is not below the count of code units, or there is code and no function | Code that belongs to no function or to two, and a function with no code |
| `function_id_out_of_range` | The k of a `CALL` or `TAILCALL` is not below the count of functions | A read past the function table |
| `word_count_above_limit` | The B of a `RET` or `TAILCALL` is above 12 | A step that costs more than `MAXSTEP` |

The last two rules belong to the first pass of a function's admission and follow `shift_amount_not_below_32` in its order. `slot_out_of_frame` covers the slot operands with no change to its wording: the A of `CALL` names one slot, and the A of `RET` and `TAILCALL` names B slots. `runs_off_end` gains `RET` and `TAILCALL` as instructions that do not fall through. A `WIDE` prefix extends A and B as it does everywhere, and a B that it raises above 12 is refused by `word_count_above_limit`.

No rule compares the B of a `TAILCALL` with the callee, or the B of a `RET` with a caller. Neither comparison protects memory, and the function word holds no argument or result width for it. Those widths have no reader in the interpreter or in the structural verifier. The debug section carries them for listings, and the typed verifier will need them (design section 18).

*Rejected:* an end offset or a length for each function. It is a second statement of what the next entry says, and each pair of the two can disagree in two ways. *Rejected:* a function word of eight bytes with argument and result widths. No rule of this note reads them. *Rejected:* a PC relative to the function. Every record and every map key would need the function as well.

## Changes to what G1 states

| G1 states | With this note |
|---|---|
| Eleven admission rules, the first being `slot_count_out_of_range` | Ten of them remain. A function declares the number of its last slot, and admission takes that number. |
| Admission takes a role, a slot count and a sequence of code units | Admission of an image admits each function with the role, its last slot and its code units. M1's single function is the case of one function at entry 0. |
| `LEAVE` faults with `RegionLimit` if the function has no region open | It faults if the process has no region open. In M1's single frame the two are the same. |
| `runs_off_end`: only `JMP` and `HALT` cannot fall through | Also `RET` and `TAILCALL` |
| Four results of a call of the interpreter | A fifth, *returned* |
| The saved state is the PC, the slots, the region state and the status | Also the frame base and the whole frame stack |
| The entry frame holds its arguments and zero in every other slot | Unchanged. It follows from a stack that is zero at the start. |

Everything else in the G1 note stands, and the call family is built on it: each of the three instructions is one step with one cost, charged before it has any effect, and a fault is paid for and changes nothing.

## Concurrency and failure

The interpreter is a single-threaded function of the saved state and the quantum, as under G1. The frame stack is private to its process. No interrupt handler and no other process reads or writes it.

| Failure | Result | What is left behind |
|---|---|---|
| An image breaks one of the rules above | A refusal: the rule, and the function or the PC | Nothing. No admitted code exists. |
| A frame does not fit the stack | The fault `StackLimit` | The process has ended at the instruction, with the cost charged, no word of the stack written and the frame base unchanged |
| The entry function of a process class does not fit the stack reservation of the class | A refusal at admission of the class | Nothing |
| A process ends for any reason while frames are suspended | The result of that end | The stack is discarded as memory. No frame is visited. The marks are released from the innermost outward. |

Deep recursion that is not a tail call ends in `StackLimit` (design section 5). The fault is a resource fault, outside the reference semantics.

## Costs against the least needed

A call must record where the caller continues and where its frame is, must find where the callee starts, and must know that the callee's frame fits. A return must restore the two facts. Nothing else is necessary, and the instructions do nothing else.

| Step | Reads | Stack words written | Copies | Fuel |
|---|---|---|---|---:|
| `CALL` | The instruction; one function word | 1, the record | None | 3 |
| `RET` with the result in place | The instruction; one record | None | None | 3 |
| `RET` otherwise | The instruction; one record | B | B words, at most 12 | 3 + B |
| `TAILCALL` with the arguments in place | The instruction; one function word | None | None | 3 |
| `TAILCALL` otherwise | The instruction; one function word | B | B words, at most 12 | 3 + B |
| A frame, for the collector | One record; one map lookup by PC | None | None | As design section 6 charges roots |

No call, tail call or return allocates, zero-fills, decodes an instruction twice or searches a table. A call and its return cost 6 fuel and one word of stack beyond the caller's and the callee's own slots. The stack that a chain of calls uses is, for each suspended frame, its record slot number plus one, and the whole frame of the top function.

What the caller pays is the placing of the arguments in consecutive slots, which a call that copied them would need as well, and the reading of results from the place of the arguments. Whether the compiler computes an argument directly in its slot or moves it there is slot assignment (M4.5).

Each figure has a counting test in [Tests M4 derives](#tests-m4-derives): the fuel by the conservation test of G1, and the words written by comparing the stack before and after one step.

## What the specifications must gain

Nothing is edited here. Relation and constraint names are proposals; the facts and the findings are the requirement.

**`spec/isa`**

1. Rows for `CALL`, `TAILCALL` and `RET`, with flows of their own (a call, a return, a tail call) so that fall-through still comes from the flow.
2. Operand facts that the three need: an operand that is a count and not a slot; a slot operand whose span is the value of another operand; a cost with a part for each word moved and the condition that A is not 0.
3. Constants: the greatest count of words moved (12), the slots of a frame record (1), the bits of a PC (24).
4. `fault` gains `:stack_limit`. The result kinds gain `:returned` with a count of words.
5. `reason` loses `slot_count_out_of_range`, and a program's frame is a last slot typed 0 to 255. It gains `function_id_out_of_range` and `word_count_above_limit`.
6. A program has functions: for each, an entry and a last slot. Starts, refusals and the slot check are derived for each function from its own range and its own frame.
7. The model's state gains the frame base and the stack as words keyed by fuel spent, with the stack size a fact of the program, and rules for the three instructions.
8. `partition_dependent_state` compares the stack words and the frame base as well.
9. A constraint that the record of a suspended frame does not change between the call that wrote it and the return that reads it, with a broken variant in which `TAILCALL` writes the word below slot 0.
10. Cases: the golden test above with its complete results; the same program with `CALL` and `RET` in place of `TAILCALL`, which faults with `StackLimit` at a depth that follows from the stack size; a tail call that moves overlapping words; a `RET` in the entry frame; and one refused program for each new rule, each one edit of a valid case.

**`spec/image`**

1. The function word and the frame of the code section as layouts: a field that is a run of bits inside a 32-bit word (the entry, the last slot), which the `field` relation cannot state while it holds scalar sizes only.
2. The three image rules of the table above, each with a broken image that breaks only it.
3. Named bounds: 2²⁴ code units, 65,536 functions.

**`spec/layout`**

Nothing from this note alone. The allocation gate adds the closure and descriptor layouts; what it takes from here is that a closure names its function, that a closure's function receives the closure in slot 0, and that a region mark holds no reference.

No TLA+ model is needed. The call family has no ordering in time to explore: each instruction is one atomic step of one process.

## Tests M4 derives

Each test has a passing case and a seeded failure that shows the check ran. As in the G1 note, a seed is an edited input or a deliberately wrong adapter around `interpret`; none needs an option in the runtime's sources. Every interpreter suite also runs under the single-step schedule.

### Interpreter and verifier (M4.2, M4.7)

| Test | Passes when | Seeded failure |
|---|---|---|
| Golden trace | The golden test returns one word, 10, after 42 fuel; the stack is 6, 4, 0, 0 after the `CALL` and 10, 10, 10, 1 at the end; states by fuel spent equal the specification's | `LI r1,4` changed to `LI r1,3`: the process returns 6 after 35 fuel |
| A million tail calls in constant stack | `loop` with n = 1,000,000, in a process whose stack is exactly four words, returns the sum; the frame base is 1 at every step boundary inside `loop` | The same program with `CALL` and `RET` in place of `TAILCALL`, in a stack of 4,096 words: `StackLimit` at the depth that the stack size gives, with the PC at the `CALL` |
| Differing layouts | `even` and `odd` with different argument counts and frame sizes, each calling the other by `TAILCALL`, 100,000 times: the result is right and the frame base never moves | The larger of the two frames made one slot larger than the stack allows: `StackLimit` at the first tail call into it |
| Overlapping move | `TAILCALL 1,3,k` and `RET 2,4`: the callee, or the caller, sees the source words in order | An expected stack computed by copying in descending order disagrees with the interpreter |
| Stack limit | A callee whose frame ends exactly at the last word of the stack runs | The stack one word smaller: `StackLimit`, with the cost charged and the PC, the frame base and every stack word as before the step |
| One word for a call | The stack before and after a `CALL` differs in exactly one word, at the record slot, with the value (A « 24) \| continuation PC. Before and after `RET 0,B` and `TAILCALL 0,B,k` it does not differ. After `RET A,B` and `TAILCALL A,B,k` with A above 0, at most B words differ, all in slots 0 to B − 1. | A harness that expects two words written by a `CALL` |
| Conservation | For every call of the interpreter, the fuel spent is the sum of the costs of the steps it ran, with 3 for `CALL` and 3 or 3 + B for `RET` and `TAILCALL` | A harness cost table with `RET` at 3 for every A |
| Equal prefixes | Random programs of several functions with calls, tail calls and returns, random quanta from 0 to 40: after every call of the interpreter the whole saved state, every stack word included, equals the reference state at the same fuel spent | An adapter that clears the stack words above the running frame after each call of the interpreter |
| What a frame holds | In a process that has not used the word, a callee that reads a slot it has not written gets zero, under every schedule | The same read after an earlier call whose callee wrote 7 to that word gives 7, under every schedule |
| Returned | A `RET` in the entry frame ends the process with the count B and the words in slots 0 to B − 1; every later call returns the same and spends nothing | The same function called by another: the caller continues |
| Functions tile | A two-function image is admitted function by function, and its instruction starts are the specification's | A branch in function 0 to the entry of function 1: `branch_target_not_start`. Function 0 ending in `ADD`: `runs_off_end`. |
| One rule, one sample | For each of the five rules of [Functions and the code section](#functions-and-the-code-section), and for `slot_out_of_frame` on the A of each of the three instructions, a valid image with one edit is refused with exactly that rule | The image without the edit is admitted |
| Fuzz | Arbitrary function tables and code: no crash and no read outside the input. What is admitted runs under a random schedule in a small stack, with no sanitizer report and no write outside the stack. | A corpus entry for each new rule is refused with it |

### Compiler (M4.5, M4.8)

| Test | Passes when | Seeded failure |
|---|---|---|
| Tail-call selection | A call in tail position outside every region is emitted as `TAILCALL`; the listing of the E7 parser shows it | The same call as the last thing a `region` block does is emitted as `CALL` |
| Constant stack, compiled | A compiled loop of a million iterations, written as a tail call, runs in a stack that holds two frames | The loop written with the call not in tail position ends in `StackLimit` and never in another result |
| Slots across a call | Generated programs with values live across calls, and with results used after further calls, agree with the evaluator | A slot assignment with one live value placed above the record slot, as a hand-edited image: the result differs from the evaluator's |
| Frame limits | A function that needs more than 256 slots, or more than 12 argument or result words, is rejected with a diagnostic | The same function at exactly 256 slots and 12 words compiles and runs |

### Derived later from this note

- **M5.4.** A closure reads its captures through slot 0; a tail call to a closure moves 13 words for exactly `MAXSTEP` fuel.
- **M5.5 and M5.7.** The `CALL` followed directly by `RESERVE`, collected in both states; a map of a suspended call that lists the record slot or a slot above it is refused; the closure in slot 0 is updated by a collection.
- **M9b.2.** The E7 parser as a callback of `Rx.take`, a million items in constant stack; a process ended inside the callback releases the loan; two nested scopes are released innermost first.

## Where the design records this

| Section | What it states |
|---|---|
| 6, "Collection points and root maps" | Maps keyed by PC and kind; the placement rule; the closure in slot 0 |
| 9, "A slot machine" | The last slot; functions tiling the code section; what a frame holds |
| 9, "Call and return" | The window, the record, the three instructions with their costs, the environment, regions, *returned* |
| 9, "Stop invariant" | The two observable states of a call under this ABI |
| 9, "Bring-up instruction slice" | Ten admission rules; `LEAVE` and the process; `runs_off_end` |
| 10, "Container version 1" and "Verification" | The code section and the function word; the image rules; admission function by function |
| 13, "Scoped resources" | The scope on a region mark, the three instructions, release by popping |
| 20, "Design gates" | The questions of this gate, with those that G1 passed to it |

## What other gates own

| Subject | Fixed here | Owner of the rest |
|---|---|---|
| A zero frame stack at the start of a process | The requirement, and that the new process is charged nothing | G2 and G6: where the zeroing is done and what it is charged to |
| The arguments of a process's entry function | They are words 0 upward of the stack | G6: how a spawn encodes and writes them |
| An entry function whose frame does not fit the stack of its process class | It is refused when the class is admitted | G8a: the rule and its wording |
| A process that has returned | The result and where its words are | Design section 12; G6 |
| Closure objects and recursive groups | The closure is argument zero, and it names its function | G4: the layout, and what a closure call checks |
| Root-map tables | The key, the walk and the placement rule | G4 and M5.5: the layout, empty maps, the verifier's checks |
| Reservations across calls | Nothing | G4 |
| Scopes | The scope is recorded on a region mark; popping releases; no frame takes part | G7b: the opening and closing instructions of each scoped import and how a mark names its scope. G4: the descriptor. G9: what a writer's close does with the result. |
| `SWITCH` | Its targets are branches of its function, under `branch_target_not_start` | M4.2, with its row in `spec/isa` first |
| Region depths as a static fact | Regions belong to the process | The typed verifier; the idea `static_region_depth_in_verifier` |

## Questions for the owner

One, and it holds up only the closure call of M5.4.

1. **May a closure call go without a run-time check of the closure's signature?** Under this ABI no access outside the frame stack depends on such a check ([The environment](#the-environment)), and the function word holds no widths for it to compare. Options: (a) no check, with widths left to the typed verifier; (b) a check, which needs a word of widths in every closure or in every function word, and a fault for the mismatch that no compiled program can produce. Recommendation: (a). The design leaves the point to the allocation gate, so nothing in M4 depends on the answer.

Four decisions answer a review finding otherwise than Appendix A of the design records, or change a rule of G1. They are listed so that the owner sees them, and each is argued above.

2. A scoped call is three instructions around an ordinary closure call, with its cleanup on the region mark, and a callback's last call is a proper tail call. Appendix A records for R2 finding N25 that a callback's last call is not a tail call.
3. Root maps are keyed by PC and kind, and a closure is argument zero. Appendix A records for R2 finding N06 a key of function, PC and kind, and a hidden frame slot for the environment.
4. Regions belong to the process, and the frame record has no region depth. `LEAVE` faults only when the process has no region open.
5. The admission rule `slot_count_out_of_range` is removed, and a function declares its last slot.

## Tracker items

Found while writing this note. None is filed, because tracker files are outside this change.

1. **`g3_memory_abi_calls`, idea `entry_trampoline`.** Not adopted. Evidence: this note, "Scoped calls": the cleanup of a scope is on its region mark, so no activation needs to be irreplaceable. The settling test, a recursive parser as a callback with a million iterations in constant stack, stays and moves to M9b.2. Proposed verdict: `:refuted`, in the sense that the mechanism is not needed.
2. **`function_table_slot_count_encoding`, idea `slots_minus_one`.** Confirmed by the function word of this note. Close the item with it.
3. **`spec/isa` lags this note.** The items of [What the specifications must gain](#what-the-specifications-must-gain). Area `spec`, high: the M4.2 tests are derived from it. Fold into `isa_spec_lags_g1` the removal of `slot_count_out_of_range`.
4. **`spec/image` lags this note.** The function word, the three image rules and the two bounds; a field that is a run of bits in a word. Area `spec`, medium. Related: `isa_word_layout_not_facts`.
5. **The G1 note states eleven rules and a `LEAVE` that tests the function.** Align its text with [Changes to what G1 states](#changes-to-what-g1-states). Area `project`, low.
6. **Who zeroes the frame stack.** A question for `g2_engine_ports_scheduling` and `g6_messaging`: zero when a block becomes free (engine initialization and teardown, in bounded parts), or in the start and the spawn. With it, an idea for the `performance` area: claim, zeroing only up to the high-water mark of the ended process makes the work proportional to the stack the process used; settled by measuring the teardown of a process on the board at B1. Verdict untested.
7. **For `g4_memory_abi_allocation`.** A closure names its function at a fixed place; the recommendation that a closure call checks no widths; the layout of the two root-map tables and whether a PC with no live reference has an entry; the placement rule as a verifier check; a mark holds no reference. A single recursive closure reaches itself through slot 0 and needs no capture of itself, which bears on the idea `shared_environment`.
8. **For `g7b_asynchronous_ownership`.** The opening and closing instructions of each scoped import; how a region mark names its scope; the RAM for that field in the process control line of design section 16 (sixteen marks).
9. **`static_region_depth_in_verifier`.** With regions belonging to the process, the idea would remove the one test that `LEAVE` makes, of a mark stack that is empty. Its claim about a function's own depth becomes a rule on the order of code: the depth at an instruction is the count of `ENTER` less `LEAVE` before it in its function, and every branch joins equal depths. Settle it with the reservation balance of G4, which needs a rule of the same shape. Verdict still untested.
10. **`SWITCH` has no gate.** M4.2 specifies its row in `spec/isa` first: the table's place, its bound and its cost. Area `runtime`, low.
11. **Idea: scramble dead stack words in the differential harness.** Claim: overwriting, between steps of the single-step schedule, the stack words above the running frame exposes a compiler that keeps a live value above a record slot or reads a slot it has not written, as a difference from the evaluator. Settled by running the M4.8 corpus with one seeded slot-assignment error. Verdict untested. Area `runtime`, low.
12. **Watch: prefixed instructions.** Arguments lie above a function's other live slots, so a function with more than about a dozen live slots names its argument slots through `WIDE`. Idea for the `performance` area: claim, the share of prefixed instructions in compiled examples stays small; settled by the size report of M4.9. Verdict untested.
13. **The limits of a function in the language.** A function that needs more than 256 slots is rejected. Design section 9 states the limit; the diagnostic, its user impact and the negative test belong with M4.5. Area `project`, low.

## Plan wording

Edits to the implementation plan that follow from this note. The plan is not changed here.

- **M4.2.** One function word for each function; the result *returned*.
- **M4.7.** The verifier admits function by function, with the five rules of this note.
- **M5.5.** "The two map tables keyed by function, PC and kind" becomes "keyed by PC".
- **M9b.2.** "Scoped calls as an instruction … cleanup records … the protected callback boundary" becomes the opening and closing instructions around an ordinary closure call, marks that record scopes, and release in reverse order at the close and at the end of a process.
