# 9 Virtual machine

## A slot machine

The interpreter is register-style: operands name frame-relative slots. This avoids pushing, popping and redispatching through an operand stack for each field access. The risk is larger code and more flash reads. 0.1 uses 16-bit code units and short operand forms. A compact stack encoding is a later experiment; results from desktop interpreters do not predict the M55 winner. [V1] [V2]

Each function declares its entry offset and the number of its last slot, 0 to 255, in one word of the function table (section 10). A frame is exactly the declared slots, numbered from zero, so it has 1 to 256 slots and no declaration can state another count. Narrow instruction forms name slots 0 to 15. A `WIDE` prefix extends the indices to all 256. Operands are slots, never hardware registers. A multiword value occupies consecutive slots and does not overlap an unrelated live slot. An operand names the first slot of its value, and the verifier rejects an operand any of whose slots lies outside the frame. No C recursion implements a SMLMicro call.

A function's code is a run of at least one code unit that begins at its entry offset, and the entry is an instruction start. The code runs to the entry of the next function in the table, and that of the last function to the end of the code section, so the functions tile the code section. Code units are numbered consecutively from zero from the start of the code section, so a PC is a count of code units, is never negative, and names one instruction of one function. Each function is admitted by itself, with its own code and its own frame: "the code" in the admission rules below is the code of one function, so an instruction does not run from one function into the next and a branch lands on an instruction start of its own function.

The frame stack of a process is an array of 32-bit words, all zero when the process starts, and a frame is a run of those words. The frame of the entry function begins at word 0 and holds the argument words from slot 0 upward and zero in every other slot. A process class is admitted against admitted code, so after every function, and the classes of an image are admitted in the order of their table. Three rules are tried for a class, in this order. Its entry is a function of the image, or `function_id_out_of_range` refuses the class. The frame of that function fits the stack of the class, or `entry_frame_exceeds_stack` refuses it. The argument words fit that frame, or `entry_arguments_exceed_frame` refuses it. The count of argument words is not declared for this check: it is the count of slots that the validated schema of the class's argument gives, and the mailbox parameter adds none (section 12). A process is made only from an admitted class, in a test as on a device, so the start of a process writes no word outside its first frame. The start is an edge into the entry function as a call is: the argument words are that function's parameter words, all of them and no other ("Call and return" below). A frame made by a call holds its arguments and, in every other slot, what the stack holds there: zero, or what an earlier frame of the same process left. No slot is therefore read before it has a defined value, a word holds only what the start or a step of the same process wrote there, and no process sees a word that another wrote. The stack adds no input to a run: whatever determines the steps of a process determines every word of its stack. For the instruction slice below that is the fuel it has spent, and for a process that receives messages and calls imports it is the schedule of section 11. The compiler never emits a read of a slot that it has not written.

The instruction set is defined once, in the Strata specification `spec/isa`, which lists each opcode's number, mnemonic, operand form, the fuel cost of each of its paths, and whether it is a collection point. Today it holds the sixteen instructions of the first interpreter slice. The interpreter's dispatch enumeration, the compiler's encoder, the disassembler and the verifier's decoder are all generated from that table. The interpreter gives every member of the generated enumeration a step and has no default case, so a build whose table lists an instruction that the interpreter cannot run fails. A later family is specified and reviewed at its gate, and its rows enter the table in the change that implements it. The encoding is versioned with the compiler and is frozen only at the 0.1 release.

## Call and return

A frame is a window on the frame stack: slot *i* of the running function is the word at the frame base plus *i*. A call does not copy its arguments. The caller places them in consecutive slots of its own frame, above one slot that it leaves free. The call writes one word, the frame record, into that slot, and the callee's frame begins at the next. The results come back in the place of the arguments.

| Op | Mnemonic | Contract | Fuel |
|---|---|---|---:|
| 20 | CALL A,k | Write the frame record into slot A. Continue at the entry of function k, whose frame begins at slot A + 1. `StackLimit` fault if that frame does not fit the stack. | 3 |
| 21 | TAILCALL A,B,k | Move B words from slot A to slot 0. Continue at the entry of function k, in the same place. `StackLimit` fault if the frame of function k does not fit the stack. | 3 when A is 0, otherwise 3 + B |
| 22 | RET A,B | Move B words from slot A to slot 0. Then resume the caller after its call. In the entry frame, end the process instead. | 3 when A is 0, otherwise 3 + B |

A is a slot, B is a count of words from 0 to 13, and k is a trailing unit that holds a function ID. The A of `CALL` names one slot, and the A of `RET` and `TAILCALL` names B slots. When B is 0 it names none, so A is a field the instruction does not use and must be 0: a return with no result word has one encoding. Each of the three is one step with one cost, known from its operands, and a step that faults has paid it. A step moves at most 13 words, because 3 + 13 is `MAXSTEP`, and that is the interpreter's only limit on a call. The language's limits are narrower. A call passes at most 12 argument words and returns at most 12 result words, which covers three views in and out, and the thirteenth word of a move is the closure of a callee that has one. A function that needs more is rejected with a diagnostic, and the programmer declares a datatype for the group, whose values are objects with a stated place. The entry function of a process class is a function under the same limit. The compiler never invents an aggregate, so a call cannot hide an allocation. No call searches a table, allocates or fills a frame.

**The frame record** is one word: the continuation PC, which is the PC of the caller's instruction after the call, in bits 23…0, and the number A of the slot that holds the record in bits 31…24. The caller's frame base is the callee's frame base less 1 and less A. From the call to the return the caller's slots from A upward are not the caller's: slot A holds the record and the callee's frame covers the rest, so a value that the caller needs afterward is in a slot below A. Only the call writes the record. The callee and the frames above it cannot name a word below their own slot 0, the caller is suspended until the return, and a tail call does not touch it.

**Process state.** The PC and the frame base are process state, and with every word of the frame stack they are what the call family adds to the saved state of the execution contract below. Nothing else describes the running frame. Its function is the one whose code holds the PC, and it is the entry frame exactly when the frame base is 0. No field of the process or of a record names a function, a frame size, a result place or a frame state.

**The frame invariant.** With *b* the frame base, *F* the frame size of the function whose code holds the PC and *W* the count of words in the frame stack, *b* + *F* ≤ *W* at every step boundary. Class admission establishes it for the entry frame. A `CALL` and a `TAILCALL` commit only if the frame they make ends inside the stack, and a `RET` restores a base and a function for which it held. Admission keeps every slot of every operand below *F*, so each word that a step reads or writes lies in the running frame. The one exception is the record that a `RET` reads, the word below its frame. This holds for every admitted image, whoever produced it. The words that a `RET` or a `TAILCALL` moves lie in the frame that moves them. They can lie beyond the frame of the function that receives them, which cannot name them there. Comparisons with *W* are made by subtraction, a slot number plus a count of slots is formed in a type wider than a byte, and the record is packed in unsigned 32-bit arithmetic.

**Call.** `CALL A,k` reads the word of function k. If the callee's last slot would lie beyond the stack, the step faults with `StackLimit` and writes nothing. Otherwise it writes the record, moves the frame base to slot A + 1 and sets the PC to the entry. Stack capacity is always checked before a word is written, and the stack never grows beyond the process's reservation.

**Return.** `RET A,B` moves the B result words to slots 0 upward, where the caller finds them in its slots A′ + 1 upward, A′ being the record slot of its call. It then restores the PC and the frame base from the record. A function whose result is already in slot 0 moves nothing. A `RET` in the entry frame ends the process with the result *returned* and the count B; its result words are the first B words of the stack. They are part of the saved state of the ended process and stay as they are until its teardown begins, and whoever uses them reads them before that. This is a fifth result of a call of the interpreter, beside the four of the execution contract.

**Tail call.** `TAILCALL A,B,k` moves the B argument words to slots 0 upward and continues at the entry of function k with the same frame base. The record below the frame is neither read nor written, so the callee returns to the caller of the function that made the tail call. The new frame may be larger or smaller than the one it replaces and its argument layout may differ in every way, and the same holds for a tail call through a closure. The move has the result that reading every source word before writing any of them gives. Because the destination is below the source, copying in ascending order gives that result, and overlapping moves need no temporary. A function that computes the new arguments in place moves nothing. Section 5 defines which calls are tail calls. A proper tail call never becomes growing recursion silently: a loop written as a tail call uses no stack.

**Closures.** A function has one list of parameter words, and slot *i* of its frame holds parameter word *i* on entry, however it is entered: by a call instruction of any kind, or by the start of a process. A closure call passes the closure itself as the first argument word, in addition to at most 12 others, so the function of a closure finds its closure in slot 0 and reads what it captured with ordinary field loads. Because a function has one list, a direct call of a function that some closure names passes the closure in the first argument slot as well, and a function that no closure names has no closure parameter. A process starts with no closure, so the entry function of a class is a function that no closure names. When the binding that a class names is also used as a value, the function of that closure is a second function: one tail call that drops the closure and continues in the entry function. One function ID therefore has one layout, and each PC of its code has one meaning for the root maps (section 6). There is no environment register and no hidden slot. Immutable values are captured by value and mutable cells by reference. The closure instructions are `CALL` and `TAILCALL` with the function found through the closure. `CALLC A` names two slots, the record slot and the closure in the slot above it. `TAILCALLC A,B` names B slots, the first of which holds the closure, with B from 1 to 13, so a tail call to a closure moves at most 13 words, which costs exactly `MAXSTEP`. Each finds the function before it writes a word, and for every admitted image it either faults there or continues at the entry of a function of the image. The layout of closures, how the function is found, and what else a closure call checks are settled at the allocation gate (section 20).

**Regions.** A call, a tail call and a return leave the region marks as they are. A region belongs to the process, not to a frame, and the frame record holds no region depth. A mark records what made it, an `ENTER` or the opening instruction of a scoped call (section 13), and `LEAVE` removes only a mark that an `ENTER` made. Compiled code leaves every region in the activation that entered it, because a `region` block is a syntactic scope and a call inside one is not a tail call (section 5).

Admission adds two rules for these instructions. `word_count_out_of_range` refuses a `RET`, a `TAILCALL` or a `TAILCALLC` whose B is above 13, and a `TAILCALLC` whose B is 0. `function_id_out_of_range` refuses a `CALL` or `TAILCALL` whose k is not below the count of functions, and a process class whose entry is not ("A slot machine" above). For an instruction, both rules belong to the first pass. The first comes directly before `slot_out_of_frame`, so that a count is judged before a span is derived from it, and the second directly after `shift_amount_not_below_32`. The slot operands fall under `slot_out_of_frame`: the A of `CALL` names one slot, the A of `CALLC` two, and the A of `RET`, `TAILCALL` and `TAILCALLC` names B slots.

## Stop invariant

The engine can pause a process at any step boundary (section 11). At every step boundary the PC identifies the next instruction that has not committed, or a resumable phase of one, and memory is well formed (section 6). The interpreter caches the PC, slot base and fuel in C locals and writes them back before any helper that can allocate, collect, fault or call the host.

`CALL`, `TAILCALL` and `RET` are atomic steps, so a call has exactly two observable states. Before it, the caller is at the call instruction and its frame is whole, with the arguments in the slots above the record slot. After it, the callee's frame begins at the first argument, and the record below it holds the continuation PC. From then until `RET` has committed, the caller's slots from the record slot upward are dead to the caller, the slots where the results arrive included. A frame is therefore in one of three states, and its position says which: the top frame is running, or at a `RESERVE` while the process collects, and every frame below the top is suspended at a call. Root maps of suspended callers are keyed by the continuation PC (section 6).

A scoped call (section 13) adds no frame state and two step boundaries in the function that makes it: after its scope has been opened and before the callback is called, and after the callback has returned and before the scope is closed. At both the scope is open, and a process that is ended there has abandoned the operation. Abandoning takes back nothing that the callback itself committed, such as a message it sent.

## Execution contract

The interpreter runs admitted code only. Runnable code is a type that only admission constructs: the verifier, and on a device the loader for an image that the catalog lists (section 10). A call of the interpreter on unchecked code units cannot be written. Admission establishes once everything a step relies on that does not depend on data: the PC is always an instruction start, the instruction there is in the opcode table, every slot of its operands lies inside the frame, and no path leaves the code. A step therefore checks only what depends on data.

Admitted code is one value: the role it was admitted in, the function table and the code section. The class of a process names admitted code and one of its functions ("A slot machine" above), and the first frame of the process is the one that function's word declares, so no interface accepts a frame size, a code length or a role beside the code they belong to.

Admitted code borrows its storage. The function table and the code section are bytes, in the byte order of section 10, and admission and the interpreter read a code unit or a function word from them through one load function for each. The storage therefore needs no alignment, and a count of bytes that is not a whole number of units or words is an input that admission refuses. Those bytes are not written from the call of admission until the last use of the admitted code and of every process made from it. The storage of a process belongs to that process alone from its start until it is discarded, the time between two calls included: the start and the interpreter's calls on that process write it, and everything else only reads it. Writable storage, which is the scratch memory of admission during its call and the storage of each process, overlaps nothing else that is lent at the same time. Keeping these loans is an obligation of the host, like the arenas it supplies (section 14); on a device the loader accepts execute-in-place storage only with integrity guarantees (section 10). No admitted program can break them, because a step writes only the storage of its own process.

A process is what it started with and its saved state. What it started with is fixed when it is made: its admitted code, its entry function and arguments, the sizes of its stack and of its scratch reservation, the count of its region marks and the bytes its views reach. None of it changes while the process lives.

Admission gives admitted code or one refusal, and a refusal names a rule and the place the rule is about. The rule fixes the kind of place. For an instruction rule of "Bring-up instruction slice" below it is the function and the PC of the instruction. For a rule of section 10 on the form of the code section and the function table it is the section, and the function where the rule concerns one. No refusal carries a PC that it does not have. The working memory of admission is lent by its caller, and when it is too small for the code, admission says so before it reads the input; that answer is no verdict on the code. A record that stands for admission, as an entry of the firmware catalog does (section 10), stands for admission as an app and for no other role: an image verified as a test has the same bytes and the same digest, and gets no entry.

The contract below is complete for the bring-up slice. Later instruction families add to the saved state and to the results, for example a process that waits or one that is collecting, each at its gate. They keep its rule: there is one pending step, and it runs only when its whole cost has been paid.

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

The interpreter is a function of the process and of the quantum, and has no other input. Of the process it changes only the saved state. In the slice the saved state is the PC, the slots, the region state (bump offset, ceiling and marks) and whether the process is ready or has ended, with its result if it has. A slot is a 32-bit word, and every instruction has an outcome for every value of the slots it reads. Every call returns one of four results.

| Result | When | The process afterwards |
|---|---|---|
| Out of fuel, with the fuel needed | The pending step costs more than the fuel that is left | Ready, and exactly as the last committed step left it. The fuel needed is the cost of the pending step, from 1 to `MAXSTEP`. |
| Yielded | A `YIELD` committed | Ready, with the PC after the `YIELD` |
| Halted, with a value | A `HALT` committed | Ended. The PC stays at the `HALT`. |
| Faulted, with the fault | The pending step was paid for and could not commit | Ended. The PC stays at the faulting instruction, and the slots and the region state are as they were before it. |

- **A quantum too small is not a separate result.** It is the out-of-fuel result of a call that spent nothing. The process is unchanged, bit for bit, and the caller learns how much the pending step needs. A quantum of zero is allowed and asks exactly that question.
- **A fault is paid for.** The step's cost is taken before the step can fault, so a fault is never reported from a quantum that could not have run the step, and it falls at the same fuel count however the fuel is divided.
- **No fuel is kept between calls.** What a call leaves unspent goes back to the caller. Two quanta of one fuel do not run a step that costs two.
- **Resuming is calling again.** There is no resume operation, and a quantum, a turn or a host grant leaves no trace in the process. A process that has ended returns the same result to every later call, which spends nothing.
- **Unsupported is a refusal, not a result.** An opcode that the table does not define is refused at admission as `undefined_opcode` and never reaches the interpreter. The interpreter in turn has a step for every instruction of the table ("A slot machine" above), so no call meets an instruction it cannot run. An instruction becomes executable in one change, which holds its row in the table, its step and every admission rule that the step relies on, so no step ever runs on input that its rules have not checked.
- **An ended process is not at a step boundary.** It has no next instruction, and its PC is that of the instruction that ended it. The stop invariant above describes a ready process.
- **The result is the whole answer.** A call returns its result, the fuel needed when it is out of fuel, and through the fuel left what it spent. None of the three can be derived from the others, and the caller reads all three. To the engine a process is a worker (section 11): out of fuel and yielded are two of a worker's answers, and halted, faulted and the *returned* of the call family are its answer *ended*. Section 11 says which answers end a turn and which suspend it.

No instruction of the slice takes anything from outside the process. It follows that the state of a process is a function of what it started with and of the fuel it has spent. Two processes of the same code that started with different things, for example with different bytes under one owner word, are two runs. The steps a process commits under any sequence of quanta are a prefix of the one sequence of steps it commits when run without interruption, in the same order, and two runs that have spent the same fuel are in the same state. A run under a finite sequence of quanta is the result of each call and the saved state after the last. When the quanta run out before the process ends, that state is ready, at the pending step that the uninterrupted run has after the same fuel. A call whose quantum is at least the fuel needed runs at least one step, so a sequence of quanta that keeps offering `MAXSTEP` reaches every step of the run. Progress is fuel spent: a step can leave the saved state as it was, as a jump to itself does. The fuel needed that a call reports stays true until it is paid, because the cost of the pending step of a ready process does not change until that step commits, in this slice and in every later family. Pausing a process at every step boundary, the stress mode of section 17, is a choice of quanta by the caller: each step is run by a call that is given exactly its cost. Where the previous call reported no need, which is at the start and after a yield, a call with a quantum of zero asks for it first; that call is a question, hands out no fuel and changes nothing. The interpreter has no mode for it.

## Bring-up instruction slice

The first word of an instruction is `(op << 8) | (A << 4) | B`. Opcodes are in hex. A trailing `k` is one more 16-bit code unit and `s` is its signed reading. Slots are numbered from zero. Unused nibbles and reserved bits must be zero. A destination is written only after all sources are read. Costs are those of cost profile 1 and are independent of elapsed cycles.

| Op | Mnemonic | Contract | Fuel |
|---|---|---|---:|
| 00 | NOP | Advance only | 1 |
| 01 | LI A,k | Load zero-extended u16 into u32 | 1 |
| 02 | MOV A,B | Copy one slot of the same type | 1 |
| 03 | ADD A,B | A ← A + B modulo 2³² | 1 |
| 04 | SUB A,B | A ← A − B modulo 2³² | 1 |
| 05 | JNZ A,s | If u32 A ≠ 0, jump by s | 1 |
| 06 | JMP s | Unconditional branch | 1 |
| 07 | HALT A | Test harness only: end the process with the result u32 A | 1 |
| 08 | YIELD | Advance, then end the call of the interpreter and with it the turn. The process stays ready and the unspent credit returns to its app. | 1 |
| 09 | ENTER k | Open a region with a ceiling of k bytes above the bump offset. `RegionLimit` fault if every region mark is in use. | 2 |
| 0A | LEAVE | Close the innermost region: restore the bump offset and the ceiling. `RegionLimit` fault if the innermost mark is not that of a region. | 2 |
| 0B | GET8 A,B,k | Load byte k of the byte view in slots B to B+2 into u32 A. `Bounds` fault if the view has no byte k. | 2 |
| 0C | EQ A,B | A ← 1 if u32 A equals u32 B, otherwise 0 | 1 |
| 0D | AND A,B | Bitwise conjunction into A | 1 |
| 0E | SHR A,k | A ← A shifted right by k, filling with zeros. k is a trailing unit below 32, and the verifier rejects a larger one. | 1 |
| 0F | OR A,B | Bitwise disjunction into A | 1 |

**Encoding.** Branch offsets are signed deltas in code units from the end of the instruction. `WIDE` is the only prefix. It is the unit `FF AB`, whose A and B nibbles are the high nibbles of the following instruction's operands, so an operand is an index from 0 to 255. A prefix and the instruction word after it are one instruction and one step: it starts at the prefix, its length counts the prefix, its cost is the instruction's, and a branch to it targets the prefix. Every instruction has exactly one encoding: it carries a prefix exactly when one of its operands is above 15. These two statements settle every use of a prefix. The word after a prefix is an instruction word, and the byte FF is not an opcode, so a prefix cannot follow a prefix. A branch to the word after a prefix lands inside an instruction. A prefix nibble for an operand that the instruction does not have is a nonzero unused field. A prefix whose nibbles are both zero is redundant. Every branch target is the start of an instruction, and the position just past the last instruction is not one.

**Admission.** Code is admitted in a role, for a test or for an app, as a function table and a code section (section 10), and each function is admitted with the number of its last slot and its code units. The role is the caller's statement of how the code will be used. Nothing in the code or in an image states it, so an image cannot admit its own test-only instructions. `HALT` cannot appear in an installed app, and it is the only test-only opcode outside the range 70–7F. The verifier (section 10) makes one pass over the units of a function in order, ignoring control flow, and decodes one instruction after another; that pass fixes the instruction starts. A second pass checks every branch, including those of unreachable code, and the end of the code. An image is refused for the first rule that fails, in one order: the rules of section 10 on the code section and the function table; then the functions in the order of the table, which is the order of their code, so that admission stops at the first function it refuses; within a function the first pass before the second. The process classes come after the functions ("A slot machine" above). The first seven rules of the table belong to the first pass, which stops at the lowest PC that breaks one of them and reports the first it breaks, in the order of the table. The last two belong to the second pass, which does the same. A refusal names the rule and the PC of the instruction, which is its prefix when it has one. No rule concerns a function as a whole: its word in the function table cannot state a frame of no slot or of more than 256, and the functions tile the code section, so a function always has a code unit. Bounds are checked by subtraction and a branch target is computed without wrapping.

| Rule | Code is refused when |
|---|---|
| `undefined_opcode` | The opcode of an instruction word is not in the table. The reserved ranges are refused by this rule, and so is a prefix that follows a prefix. |
| `truncated_instruction` | The code ends inside an instruction: after its prefix, or before its trailing unit |
| `redundant_prefix` | Both nibbles of a prefix are zero |
| `unused_field_nonzero` | An operand field that the instruction does not use is not zero, the prefix nibble included. An operand that names no slot is not used: the A of a `RET` or a `TAILCALL` that moves no word. |
| `slot_out_of_frame` | A slot of an operand lies outside the frame |
| `shift_amount_not_below_32` | `SHR` has a k of 32 or more |
| `test_only_in_app` | A test-only instruction appears in an app |
| `branch_target_not_start` | A branch lands anywhere but on an instruction start: inside an instruction, before the first unit, or at or past the end of the code |
| `runs_off_end` | The last instruction of the function can fall through. `JMP` and `HALT` cannot, and neither can the returns and the tail calls of the call family. |

Every instruction of this slice has a single path and so a single cost, which a step that faults pays too. An unconditional loop is legal because every executed instruction costs positive fuel.

**Regions and views.** A process starts with no region open, a bump offset of zero and a ceiling equal to its scratch reservation. `ENTER k` takes one of the process's region marks, saves the bump offset and the ceiling in it, and sets the ceiling to the smaller of the old ceiling and the bump offset plus k, where k is a u16 count of bytes. `LEAVE` restores both from the innermost mark and frees the mark. Both ends of the mark stack are `RegionLimit` faults: an `ENTER` when every mark is in use, and a `LEAVE` when the innermost mark is not that of a region, because the process has no mark or because a scoped call made it (section 13). Compiled code never executes such a `LEAVE`. No instruction of the slice allocates, so the bump offset does not move.

`GET8` reads its view as owner, bit offset and bit length in three consecutive slots (section 6). The view has a byte k when its bit offset is a multiple of eight, 8k + 8 is at most its bit length, and the owner holds a byte at index offset / 8 + k. The interpreter reaches the bytes of an owner only through the one function that maps an owner word, for the process that holds it, to the bytes that this process may read and their count. An owner word has no meaning outside its process: the same word in two processes denotes two unrelated runs of bytes, or none. That function gives nothing for null and for any other word that denotes no bytes of the process. The bytes it gives are initialized and are no more than the process was given, and the last of the three tests is made against the count it returns. No value of the three slots therefore makes `GET8` read a byte that the function did not return, and a view that claims more than its owner holds reads nothing beyond the owner.

The three tests are tests of one load. Nothing in `GET8` asks whether the view as a whole lies inside its owner or whether its length is a whole number of bytes: those are invariants of compiled programs (section 7), which the compiler keeps wherever it makes a view. A view that breaks them still reads every byte that its length covers and its owner holds, and faults only at a byte that one of the two does not. Over an owner of four bytes, a view of 40 bits reads bytes 0 to 3 and faults at byte 4, and a view of 12 bits reads byte 0 and faults at byte 1.

## Golden test · sum down from three

| PC | Units in hex | Instruction | State after first execution |
|---:|---|---|---|
| 0 | `0100 0003` | LI r0,3 | r0 = 3 |
| 2 | `0110 0000` | LI r1,0 | r1 = 0 |
| 4 | `0120 0001` | LI r2,1 | r2 = 1 |
| 6 | `0310` | ADD r1,r0 | r1 = 3 |
| 7 | `0402` | SUB r0,r2 | r0 = 2 |
| 8 | `0500 FFFC` | JNZ r0,−4 | next PC = 6 |
| 10 | `0710` | HALT r1 | reached once, with r0 = 0 and r1 = 6; returns 6 |

The program is one function of eleven units, 22 bytes, whose last slot is 2. Three loads, nine loop instructions and the halt cost 13 fuel. Run through the interpreter with quanta of four fuel, it stops with the next PC at 7, 8 and 10, each time out of fuel with one fuel needed, and a final quantum of one completes it. The conformance test checks the exact trace, every quantum size from 1 to 16 and the little-endian byte representation. The final state must be identical for every way of partitioning the fuel. This test drives the interpreter directly. Section 11 defines how the engine treats host grants.

## Instruction families

| Range | Families and required behavior |
|---|---|
| 10–1F | Checked signed arithmetic, multiply, divide, compare, wide constants, conversions, 64-bit operations. Fault before committing an invalid result. |
| 20–2F | Direct call, closure call, tail call, return, switch. Calls check frame bounds. Switch tables are immutable. |
| 30–3F | Reserve, allocate in heap or region, load tag or field, store, index, length. Enforce bounds and mutability. |
| 40–4F | Begin match, demand bits, read integer, test literal, slice, commit, restore. A mismatch jumps to a verified clause continuation. |
| 50–5F | Reserve builder, emit integer, bulk copy, seal, discard. Track the private writer and progress. |
| 60–6F | Spawn, send, receive, monitor, timer, native import, scoped call. Reserve the host request before publication. |
| 70–7F | Explicit poll, profiling and slow-path operations. Production images reject test-only instructions. |

All other opcodes are rejected. The ranges reserve design space, not an encoding. The first compiler lowers bit patterns to ordinary byte operations. Fused binary instructions are added only after a measured comparison against the unfused form, and they must have the same logical costs, interruption states and fault locations.

