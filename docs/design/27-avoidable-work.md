# 27 Avoidable work

Decisions every reader needs:

- **The tool ranks steps that need not run; section 26 ranks steps that could be one instruction.** Together they are where the next optimization is looked for, so that it is found from a list and not by chance.
- **One traced run sorts the steps.** `tools/avoidable-work` runs each tuning program once in a test build that shows a tracer every instruction as it starts. The tracer puts each step into the classes of avoidable work that it fits. There are five.
- **Classes overlap and are never added up.** One step can be in several.
- **A share is a bound and no promise.** It says that this run did not need the work. It does not say that a compiler can know so, nor what it would cost to avoid it.
- **Steps only.** A step's price belongs to a board (section 16), and a table of prices kept by hand would go stale.
- **It writes a report and nothing else.** No build reads it, and no change is accepted by it.

## Context and requirements

A study traced the tuning programs and sorted their steps into about forty classes (`records:measurements/2026-12-23-limit-study.md@524845f`). It found costs that no item of the tracker held, and a compiler pass switched off showed up in the class it serves. Five of its classes named work to do; the others were counted by another tool or came to little.

**Requirements.** The report is for a person who looks for the next optimization. It is no oracle: nothing rests on the second digit of a share, so where a rule can be simple at the price of a few steps, it is simple. After a batch of changes to the compiler or the instruction set, the report answers three questions about the tuning programs: what share of the steps is in each class, which places in the sources carry most of each class, and what changed since the report before.

## What a class means

A *step* is one start of an instruction. A *call* is one activation of a function, and a tail call begins a new one although it takes over the slots. Values are followed by number: a move hands its number on, a load gives the number that was stored, and in one call the same operation on the same numbers gives the same number.

**Near.** Four classes ask whether an earlier step did the work already. That step counts when it is *near*: in the same call, and not before the last run but one of the present instruction in that call. In a loop this is about one round, so a value from the round before counts, and a table read again from its start does not.

Near is a rule of thumb that needs no analysis of loops. An instruction in its first two runs of a call sees the whole call, so the first round of a second pass over a table counts although no slot could hold the table. What a caller or a callee knew never counts.

| Class | A step is in it when |
|---|---|
| Dead | Nothing the program needed read its result. Needed are the outcomes of branches and of checks of a width, calls, the program's result and every step that the tracer does not follow, with all that these read. The rule carries through: a sum that only a dead sum reads is dead, and so is a store that a later store overwrites unread, even with equal bits. A word that a function returns is needed when the caller reads it |
| Known | It loads a word that a step near loaded from or stored to the same place of the same object, with no store to it since; or it computes what the same operation on the same numbers gave near. The tag and the length of an object count as computed from it, so the first length read of an array that the call made is new |
| Settled | It is a branch or a check of a width whose operands are all constants that this call loaded, or the same test of the same values was made near. That one test implies another is not looked for |
| Tested | It tests a reference, and a step near made or tested the object it names |
| Constant | It loads a constant that a step near loaded. A wide constant's second half is compared with both halves |

- **In *tested*, only the test could go.** The step stays. The tests are also not all of one strength: reading a tag shows less than reading a field does.
- **A computation on constants that the call loaded always counts as new.** A loop counter starts at a constant, and two of them would otherwise pass for one value. So folding constants is no class, and a sum of two constants made twice is missed.
- **A constant from memory or from another call is not one thing with its equals.** Two flags that both hold `true` do not settle each other's tests, and two counters that both start at a stored 0 are not one.
- **A step that can fault can be dead.** The class says that nothing read the result. Removing the step also takes a proof that it would not have faulted.
- **Bits are not followed.** A step that reads or writes a string of bits is needed with all it reads, and its result is new each time, so such steps come out too rarely as *dead* and *known*. An instruction whose effect the tracer has not been told stops its build, and one that reaches another process or a device stops the run.

**All of them.** For each place the report gives how many steps of its instruction were in the class, of how many. Where all were:

- It says which form a compiler would look for: a fact of the code and not one of some paths. It says no more than that this run did not contradict it.
- It does not show that the fact holds for other input, nor that the compiler could prove it: a call or a store through another reference may have stood between and happened to change nothing. An instruction that ran once is there by accident, and its share is small for the same reason.
- Fewer than all does not mean that nothing can be done. A load in a loop that repeats itself in every round but the first can be held over the loop. Work done before a test and needed on one side of it can be moved to that side.

## Overview

The runtime's test build that counts instruction starts has one hook: it is given the PC and the slots of each instruction as it is counted, before the instruction changes anything. The bench tracer is section 26's counting runner with a tracer on that hook, and the tracer reads slots and objects through what the runner lent the process. No other build of the runtime has the hook, and the shipped one is the same to the byte.

The tracer decides all classes. *Dead* is known only when the run is over, so it keeps for each step what it read. For the other classes it keeps one table of *facts*: what a call computed, loaded, stored, tested or made, by number, with the step that last asked for it. A step is in a class when its fact is near. It then writes, beside the starts of each instruction, how many of its steps fell in each class. The Ruby tool turns those counts into the report.

- **A table of facts may forget.** A new fact takes the place of an old one whose hash is the same, so nothing grows or is cleaned up. A step can then be counted wrongly; what is near is recent, so this is rare, and the same image gives the same counts each time.
- **A store into a packed element can cut its word.** Where a load gives other bits than the word that was stored, they are a new value.
- **A whole run or none.** A trace holds a stated number of steps, and the tool stops at a longer run: its first part is another program than the whole, and shares and changes of it would mislead. One tuning program, `tak`, takes thousands of millions of steps at its smallest count, and the tool leaves it out unless it is named.
- **Nothing is collected while a program is traced.** The runner lends enough object memory, and a run that collects is refused. An address can still serve a second object, after a region has ended, so an object is followed by its creation, which replaces what was known of its address.

**The report** gives for each class its mean share over the programs, where every program weighs the same; how many programs have more than 1%; and the ten instructions that carry most of the mean, each with its program, PC and place in the source. Its head names the commit and the programs that were not counted.

**The change.** Beside the report the tool writes its counts as a table. Given the directory of an earlier report, it adds how many steps the programs gained or lost, in all and in each class, as a share of the steps that each took before. *All steps* is what a batch is judged by here; the classes say where the change came from. A program that the earlier report does not hold with the same source is named and not compared. The earlier report lives in the records repository, and the tree holds none.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| The shipped runtime does not change | The hook is in the counting build alone | A hook outside that build's condition | The archive's objects compared without and with the hook |
| Steps with one number hold one value | Numbers are made only by the rules above | A store the tracer does not see, where it changes bits | At each read of a slot the tracer compares the bits, and stops the run where they differ |
| Every instruction has a stated effect | The tracer names each one, with no case for the rest | A case for the rest | The compiler refuses the tracer |
| No held-out program is traced or shown | The programs come through section 26's selection, and of an earlier report only what it says of those is shown | A second list; a name printed from an earlier report | Test 8 |

## Interfaces

Shared with `tools/isa-search`: the program table and its split, the images, the check value, the counting runner and the reader of its listing. The operand roles are those of `spec/isa`. The place of each PC comes from the compiler's own source map (section 17), written by a build of the test tree that gives `smlmc`'s image to the byte.

## Failure handling

The tool stops and writes no report on whatever stops section 26's, and also when a run collects, when equal numbers hold unequal bits, when an instruction reaches what the tracer does not follow, when a run is longer than a trace, and when an earlier report is malformed.

## Security

As in section 26: the tool reads what this tree's build writes about this tree's programs, and is on no trust boundary. It also reads an earlier report, of which it shows numbers alone. The tracer computes the address of a load or a store itself, so it bounds each by the memory that the runner lent and stops outside it.

## Verification

Tests 1 to 6 are hand-made programs of a few instructions, one for each class and one for *near*, whose counts are worked out by hand before the run. Each has a build of the tracer with one fault, and the count must then be another, also worked out by hand.

| # | Case | Seeded failure |
|---|---|---|
| 1 | Dead: a sum that feeds a sum nobody reads; a store overwritten by one of equal bits | Only what no step reads is dead |
| 2 | Known: a computation made twice; a field read twice, and again after a called function changed it and put the old value back | A store does not end what was known |
| 3 | Settled: a test repeated on the same value, and on the next one; a test of a constant | A test is remembered without its values |
| 4 | Tested: two fields of one object in a loop, and a second object of its shape | One object stands for all |
| 5 | Constant: loaded in each round, and in a function called in each round | A load in another call counts |
| | Beside these: an element of several words, equal constants from memory, and one address used by objects of two regions | |
| 6 | Near: a loop that reads a table twice, where the second reading is not known | The whole call is near |
| 7 | A small program compiled with and without the compiler's reuse of values: without it, *known* gains more steps than the other classes that hold whole steps together | Covered by 2 |
| 8 | A held-out name, asked for or in an earlier report; malformed lines of a run and of an earlier report | Each is refused, or left out of the report |

These tests run in the gate; the report does not.

## Costs

About a minute on a host for a report. The check in the gate runs hand-made programs alone and takes seconds after its builds. A new instruction costs a word in the tracer, and one that touches objects also its effect. That effect is written a second time here. The comparison of bits catches a wrong one only where it shows in the bits of a later read.

## Alternatives considered

- *A hook and a tracer in the test build*, chosen: the interpreter runs the program, and the tool only watches.
- *No hook: calls to the interpreter with fuel for one step each.* It leaves the runtime's sources alone, but it changes which calls resume a step and pays the entry of a call for each step.
- *The study by hand from its record, twice a year.* Cheaper, and it misses what each batch leaves behind.
- *Natural loops and blocks from the code*, as the study had, to say in which round a value was known. *Near* needs neither, and its first counts are close to the study's, on compilers a day apart: 15.2% of the steps against 15.3% for *tested*, 4.0% against 3.6% for *known*.
- *A sixth class, of the objects that never leave the call that made them.* It held 0.23% of the steps, 4% in one program and 1 to 2% in two, and took a flag on every value and a mark on every way out of a call. Dropped: a share so small names no next optimization. Steps on such objects still count as *tested* and *known*.
- *A plain trace, and the classes decided in Ruby.* The tracer needs the same rules in either language, a run has up to tens of millions of steps, and the trace of one is gigabytes.
- *Ranges of values*, so that `x < 8` settles `x < 10`. Counted once: it added 0.07 points to the mean of *settled*. Left out.
- *The share of the steps in no class*, as the figure that a good change leaves alone. Rejected: it falls when an instruction takes over two steps and rises as a share when waste goes.
- *A cut after a number of steps* for a long program. Rejected: when a change shortens the first phase of a program, the cut moves into the next, and the shares change with nothing gained.

## Risks and open questions

- **The programs are small benchmarks on one input.** One that repeats its work on the same data lets a trace see more than a compiler can.
- **Classes hide each other.** Removing one changes the rest: a value held over a loop takes a slot, and perhaps a move.
- **What no class names is not proved needed.** Moves, calls, jumps, what a caller could pass on, the shape of an algorithm and two steps that could be one are outside this list; section 26 finds the last.
