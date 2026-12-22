# 26 Instruction search

Decisions every reader needs:

- **The search proposes and a board decides.** It ranks candidate instructions over the tuning programs of the benchmark set and writes a report. A row enters the table only as section 9, "Instructions that a sequence already gives", says: with its own design text, its facts in `spec/isa`, review, the gate, and a board's measurement.
- **A candidate is what a sequence the compiler emits computes, as one instruction.** A *form* is one or two operations and the way their operands are connected. Its *occurrences* are the places in emitted code where those operations stand together with the moves and constant loads that feed them. Its meaning is that sequence's, so nothing about it is invented.
- **One notion covers operand forms and fusions.** The compiler emits each placement of an operand as an instruction of its own. A constant held in the instruction word, a result written where it is wanted and a test joined with its branch are therefore all sequences in emitted code, and need no rule each.
- **The search certifies nothing.** It calls a form a candidate only when every instruction in it works on one-word slots and constants alone, where the existing admission rules cover every access. That label says a form is cheap to design. Memory safety and fuel are established where they always are: by the row's facts, its forbidden samples, its execution tests and review. Every other form, an object access or a new kind of operand among them, is listed for a person.
- **Counts rank and boards accept.** A form is ranked by the instruction starts it removes, every program counting the same, and proposed only if it is chosen with each cluster of related programs left out in turn. A family is accepted on the cycles of held-out programs on a board. A figure counts only for the platform that measured it.
- **No learned selector and no fitted model.** A greedy choice with a recount suffices for a few dozen candidates and a few tens of programs, and the simplest model of cycles turns out to be the count itself.
- **The first version builds no instruction.** It counts with the compare-and-branch and add-constant rows withheld and gives four verdicts, each with its rule and an inconclusive outcome. Stated results end the work.

## Context and evidence

**How instructions are found without it.** A person reads the counts of executed steps, builds a prototype and measures it. The study behind section 9, "Compare and branch, add a constant" (`records:measurements/2026-12-21-more-work-per-step.md@12187e4`, eight programs) found `MOV` at 26.6% of executed steps, `LI` at 13.8%, `JNZ` at 9.7% and `JMP` at 5.7%. Its prototype, ten opcodes and one rule of the compiler alone, removes 28.7% of the steps (1.3% on list, 45.9% on permute) and 13.8% to 16.2% of the p620 host's instructions, by dispatch strategy. No board has run it.

**What others found** (`records:research/2026-12-22-automated-instruction-set-design.md@654da5f`, which says how far each work was read):

| Finding | Source | What this section takes from it |
|---|---|---|
| Instructions have been chosen from counts of sample programs since 1988, by a greedy count. A limited search found no work that uses a learned selector, and none in which a verifier admits the chosen instructions from an untrusted image. | [V16], [V19] | The method is the known one. Admission, the part with no precedent, stays out of the search's hands. |
| The first few instructions carry the gain: over 90% of a code-size saving from the first 41; 8 sequences remove a third of the dispatches that 2,048 remove; 50 are as fast as 200. | [V16], [V17], [V19] | A small budget, and a stop when nothing eligible is left. |
| Steps saved are not speed. Ten times the fused instructions took the dispatches removed from a factor of 2.76 to one of 6.0 and lost speed. Here, 28.7% fewer steps are 13.8% to 16.2% fewer host instructions. | [V19], [V20] | Counts rank. Cycles on a board accept. |
| Choosing on the programs that are then tested overstates the gain, by about 1.4 to 4 times in the studies that measure it. | [V18], [V21] | A held-out group, and the gains on both groups reported side by side. |
| With few programs, counts of occurrences in the code, alone or with run counts, choose better for unseen programs than run counts alone, and short sequences better than long ones. | [V17], [V18] | A score from both counts, clusters left out in turn, at most two operations. |
| Better operand forms save more than fusion, and removing work saves more than removing a dispatch. | [V16], [V20] | Sequences that include placements, not pairs of neighbors. |
| The layout of the interpreter's code alone moves the result: a frequency order of handlers between 8.5% better and 15.6% worse. Here, ten opcodes that no image uses moved the p620 host's cycles under computed goto by 6.7%, and by 13% on one program. | [V21] | Every comparison of two builds is taken over several layouts of each. |
| A greedy choice that recounts is the standard, and in the one study that compares them, for processor extensions, an exact choice gives the same set in almost every case. | [V16], [V22] | No heavier search. |

**The compiler competes with instructions.** In the same study the compiler's own rule, a value written where its one move would put it, takes no opcode and removes 2.7% of the steps, 12.4% on queens. List gains 1.3% from the whole prototype: its steps are moves and jumps that better layout of blocks and sharing of slots would remove. Every pass the compiler gains changes the counts.

**What a step costs on a board.** On the Alif DevKit's M55 one step of a loop of an addition, a subtraction and a branch takes 35 to 48 cycles and 27 to 33 instructions, with 1.7 to 4.3 mispredicted branches, by strategy and charging mode (`records:measurements/2026-12-21-alif-devkit-measurements.md@4624eb0`). One loop ranks nothing for real programs. On the p620 host the instructions saved per step removed differ by rule, from 0.33 for the add-constant row to 1.08 for a load of two fields, in percent of instructions per percent of steps under tail calls.

**What a row costs.** The ten rows of the prototype add on average 432 bytes each to the M55's interpreter object under tail calls, 263 under computed goto and 196 under `switch`. The target for the whole engine is 64 KiB (section 16, "Flash"), and that object under tail calls is 66,824 bytes before the ten rows.

## What the search rests on

Each of these exists apart from the search.

- **Rows.** `spec/isa` states every instruction: its `opcode` row, and in other relations and constraints the shapes it accepts, the bounds of its numbers and what it may do. Admission and the charge read those facts and name no opcode (section 9, "Operands and prices").
- **One definition of each step** serves the three dispatch strategies, reads its operands through the one operand reader and follows references through the one resolver (sections 6 and 9).
- **The compiler selects** the rows of each family by a rule of its own in the one selection of section 8, under an off switch that emits the sequence instead.
- **Counts.** The host test build counts each instruction start at its PC (section 9, "Block fuel charging"). A step that resumes a creation or a collection is not a start.
- **Timing.** `bench/run.rb` times the set on a host and has a layout probe, a second build that links the same objects at other addresses (`bench/README.md`); each board's suite runs the set on that board.
- **Acceptance.** Section 9 states when a row that a sequence already gives stays in the table, and section 16 which figures are a board's own.

Nothing finds or ranks candidates: every candidate comes from a person reading counts.

## Forms

**A form** is the meaning of one candidate instruction: one or two *operations*, in their order, and how their operands are connected. An operation is any instruction that is not a *placement*, and a placement is a move or a constant load. Each operand of an operation is a *source*, a slot whose value comes from outside the form; a *constant*; or the first operation's result. Each result is consumed inside the form or goes to a *destination*, a slot that something reads afterwards. A form names its operations by their rows: less-than of a slot and a constant, then a branch on the result, is one form, and the same test of two slots is another. Two operations are the limit because short sequences carry over to unseen programs and long ones do not [V17], [V18].

**An occurrence** of a form is a place where one instruction with that meaning could stand for what the compiler emitted: consecutive instructions of one straight run, with no branch target among them, that hold the form's operations in their order and otherwise only the placements that belong to them. A placement belongs when it writes a word that an operation of the sequence reads, directly or through another placement, or moves an operation's result. The loop test `i < 8` is such a sequence of four: a copy of `i`, a load of 8, the comparison and the branch. The copy and the load are independent of each other, and both feed the comparison.

The occurrence fixes the operands:

- a source is the slot, or the constant, that reaches an operation's operand from outside the sequence. Reaching definitions decide it, never slot numbers, so a word that one instruction of the sequence writes and a later one reads is a link inside the form and no source;
- a destination is the slot in which a result is read after the sequence;
- every other word the sequence writes is dead after it, or the place is no occurrence of this form.

A word is dead only when every path from the sequence writes it before any instruction can read it. An instruction whose reads its row does not bound, a call's arguments or a span that a table gives, is taken to read every slot it could.

**Why the sequence and the instruction agree.** The instruction reads every source and then writes every destination. A source is by definition a word defined outside the sequence, so the instruction leaves each live word as the sequence leaves it. Members are consecutive, so no operation is moved past an instruction that can fault or write. What differs is the dead words, the fuel, the places a process can stop, and, at a fault, words the sequence had written before the faulting operation, which nothing reads once the process has ended. For operand slots that overlap in ways the compiler never emits, the rule "every source, then every destination" is the instruction's contract, as section 9 requires an outcome for every operand an image may hold.

**The estimate sees consecutive instructions only.** The compiler places operands directly before the instruction that reads them (section 8), so most places qualify. A test whose branch stands further on is missed, and so is everything the selection gains by choosing before slots are assigned. That shortfall is measured ("Counting" below).

## Candidates and listed forms

**A word instruction** is a row of which its `opcode` row is all the table says: each operand is a slot of one word, an immediate, or a trailing constant or branch delta; it is priced by the table; it is no collection point, takes no intake, does not resume and is not test-only; and `spec/isa` gives it nothing else, no shape, bound, authority or effect in another relation or in a constraint that names it. The tool derives the set from the checked model. The only rows it names are the placements, the rows that copy a word or load a constant.

**A form is a candidate** when all of these hold:

| Condition | Why |
|---|---|
| Every operation and placement in it is a word instruction | Rows with other facts carry obligations that the `opcode` row does not show: which shapes a store may name, the bounds of a width, a test-only step. A new row does not inherit them |
| Its sources and destinations fit fields A and B, each as a one-word slot that is read, written or both; it has at most one constant as an immediate and at most one constant or branch delta in a trailing unit | The instruction needs no operand role and no trailing kind that the table lacks |
| An immediate kept from an operation keeps the range that operation's row gives it, both ends. A constant that stands for a source slot may take any range the field holds | The operation has an outcome for every word a slot can hold, and only for the immediates its row admits |
| At most one operation can fault, and only the last one branches, jumps or returns | Every fault of the step is that operation's, so the instruction's one source construct is the right one (section 9); and the step has no stop inside |

**What the label means.** For a candidate, an instruction with the form's meaning needs nothing that admission lacks: each slot it touches is one word, named by a field whose role says whether it is read or written, which is what `slot_out_of_frame` judges; its branch delta is judged as `JNZ`'s is; its row has one fixed price from the table, paid before the step runs, so it cannot run unpaid. That makes a candidate cheap to design. It is not a proof about any row or step, and nothing may treat it as one.

**A listed form** is every other form: one with an object access or a call in it, one that needs a third slot or a second trailing unit, one with two operations that can fault. It is counted like a candidate and reported with what stands in its way: an element load with its index in a slot of its own needs a third slot, and a load of two fields is an object access with two faults. A listed form is evidence for a person who may bring a new operand role or a new admission rule to section 9. The search never proposes it.

**The search derives no row.** A row derived from the columns of existing rows was considered and rejected ("Alternatives considered"). The row of a candidate that is built, with every fact the table holds of it, is written and reviewed in the normal work item.

**What a form cannot say.** None of these is found by the search, whatever the counts:

- a check made once at admission instead of at every step (a field's index, the start map, the object memory). It changes what admission proves, and is a decision of sections 6, 9 and 10;
- moves with no operation among them, such as two moves as one: that is placement, which slot assignment decides;
- a slot or a constant fixed in the opcode;
- a change to the instruction word, the prefix, the decoding, the order of handlers or where the code sits in memory;
- a sequence across a branch target, a call or a stop; a loop as one instruction (section 22); a switch as a table of targets;
- a form that needs a fact the compiler has and admission lacks: a known shape, a reference that is not null, the type of a slot;
- the value a slot holds at run time;
- a compiler pass. The search sees the instructions a pass would remove and cannot weigh the pass.

## The objective

**One table, judged board by board.** One instruction set serves every board and host, so a family is in the table or it is not. Its gain is measured on each board apart and never weighted into one figure across boards (section 16, "Own figures and shared figures").

**Families are section 9's.** The search ranks forms. A person groups the forms worth building into a family, the rows that one switch of the compiler selects, when writing its text, and a board judges that family as one.

**A look** is the one run on a board that judges every family of a frozen proposal, each family by itself. A *configuration* is a platform, its configuration in section 16's sense and a dispatch strategy.

- *Two builds for each family.* The base build has the table without the proposal's rows. A family's new build adds that family's rows alone, at the prices that the pricing rule has set from that board's cycle table (section 16), never at working prices: a price changes which runs fit a quantum, and so the cycles.
- *Images that each build admits.* An image is refused by a build whose table it was not made for (section 10). Each program is therefore compiled for each table: for the base; and for the new table with the switch on and with it off, which holds the base image's code under the new table's identification.
- *Several layouts.* Adding a row moves the interpreter's code, and that alone changes cycles. Under the board's default configuration each build is linked in at least four layouts, the same paddings for every build, by the layout probe's means.
- *The gain* at one layout is one less the geometric mean, over a group's programs, of the cycles per unit of work with the new build and the switch on, divided by those with the base build. Each program counts the same however long it runs.
- *The verdict on a board.* A family is **faster** there when its gain on the group is at least what its rows must bring (the open question) at every layout, **slower** when its gain is negative at every layout, and otherwise **inconclusive**. Inconclusive is reported as such, never as zero; it accepts nothing and blocks nothing.
- *Two parts, reported and deciding nothing.* Use is the new build with the switch on against the same build with it off; presence is the new build with it off against the base.

**Acceptance** is section 9's rule, taken on the held-out group under each board's default configuration, its default strategy and its default for block charging: faster on at least one measured board and slower on none. Where the owner has set no least gain, faster means a positive gain at every layout.

| Question | Answer |
|---|---|
| The other strategies | Measured in one layout and reported; only the default decides. A platform's default is then chosen again by its own rule (section 9), because a table with fewer dispatches can change which strategy is fastest. |
| Hosts | Each release host platform is measured the same way. A host gain accepts nothing. A host that is slower sends the family to the owner with both figures (section 16, "Host performance"). |
| One program slower | A program that is slower at every layout on a board's default configuration is named in the look's record and holds the family until the cause is known. Its group has had its look by then, so it may be profiled ("Overfitting" below). |
| The size of an image, frames, refusals | Reported from the builds of the look: bytes of code, frame sizes, and any program that the compiler refuses with the switch on. Nothing is assumed: an exchanged branch can cost a jump, and other liveness can cost a prefix. |
| The size of the interpreter | The budget that binds, as the figures above show. The text that searched rows may take on a device target is the owner's figure (the open question), read from the size report of the new build. |
| Opcode values | A proposal states the free values in the range that section 9 gives each row's family. Where a range is full, the row waits for section 9 to assign another, which is that section's decision. |
| Fuel | The search proposes and scores no price. |

## Counting

**The run record** is all the search reads about a program. The benchmark harness writes it in a counting mode: the program and its group, the digest of the image, the compiler's identity and switches, the count of work and whether the check passed; and for every instruction of the image's code, as the runtime's own reader decoded it in the run that counted it, its row, its operands and its starts. The code and the counts come from one process that ran the image, so neither can be laid over the other's. The listing is not an input: section 17 keeps it for people. The record's format is stated once, and its writer and its reader are both made from that statement.

**What is counted.** Instruction starts. Steps that resume a creation or a collection are not starts, so every share below is a share of starts and says nothing about collection. A count of starts holds on every platform for a program whose path does not depend on its schedule, which is every single-process member.

**Per unit of work.** The harness makes a run longer by compiling another count into the program, so two run lengths are two images. Every total is taken in each image apart, and a figure for a unit of work is the difference of the two totals over the difference of the work. No PC of one image is compared with a PC of another.

**What a form saves** in an image is taken over occurrences that share no instruction, chosen by one fixed rule, the first in code order. Each saves its instructions less one, as often as it starts. Two occurrences that overlap are never both counted.

**Choosing.** A form is *eligible* when the starts it saves are at least the floor, half the least gain a row must bring (half a percent of the tuning group's starts at the recommended figure), and its row's text fits what is left of the text budget. Eligible forms are ordered by a *score*: on a program, the mean of the share of starts and the share of the code's instructions that the form removes; on a set of programs, the mean of the programs' scores. The second share keeps one hot loop from choosing the set [V17]. The best eligible form is chosen, its occurrences are replaced in every tuning program, and everything is counted again; the choice stops when no form is eligible. Counts updated without recounting, on the assumption that neighbors are independent, chose fourteen instructions that were never used [V16].

**The count is an estimate, and its error is measured.** For every family the compiler selects, each tuning program is counted twice by the harness, with the family's switch off and on. The difference is what the family saves in fact. The estimate is what the search counts for that family's forms on the switch-off image with the family's rows withheld. Each round's record states the mean absolute error over the tuning programs, and a difference between two forms counts only beyond it.

**Not chasing what the compiler should remove.**

- *Each count is of one compiler.* A ranking is a statement about the compiler that built the images, and is taken again when a pass lands.
- *What is removed is shown.* The report splits each form's saving into placements removed and dispatches joined between operations. The split describes; it decides nothing, since a pass may remove an operation and no pass may remove a given move.
- *A form waits for the passes that overlap it.* A proposal names, for each form, the open tracker items for compiler changes that a person judges to remove some of the same instructions. The form is built only when each has landed and the count has been taken again, or the proposal says why the item does not touch these occurrences. This follows section 16's order: work removed at compile time comes before fetch and dispatch.

An accepted family is measured again at each board checkpoint, as section 9 requires, on the programs that are tuning programs by then, and one that a board then measures slower leaves the table by the rule that let it in.

## The cost model

**There is none beyond the count.** The order of forms by starts removed is the only prediction the search makes, and nothing is measured on a board for the search's sake.

**Why.** The simplest model of cycles gives each row a cost per step and a form the cost of its members less one dispatch for each member after the first. Under it a form saves exactly its starts removed times the cost of a dispatch: the count again, in other units. To order forms differently a model must know what work a form removes beyond dispatch, a resolution made once or an operand decoded more cheaply, and that is known only when the form is built and measured. Learned models of cycles need measured blocks in the thousands for one core, and none exist for these cores (the research record, section 2.4).

**Its test.** For every family that is built, on each board: each tuning program's counted share of starts against its measured gain in use. The first version records the rank agreement.

**What the count may decide:** the order in which forms are designed and measured. **What it may never decide:** that a family is accepted or rejected, a price, a default strategy, or anything about a platform. Where the count does not order measured gains on a board, the search has no order to offer for that board, and a model that would replace the count needs a design of its own, with evidence that it orders cases it has not seen.

## The search

Greedy over forms, as "Choosing" states. The prototype's six rules interact little: each alone removes steps that sum to 31.0%, and together they remove 28.7%. That says a recounting greedy choice loses little here; it does not measure the distance to the best set.

**On machine learning.** It is not what this problem lacks at this size. The data is the tuning group, a few tens of programs: that many samples, however many million steps each runs, since the steps of one program are not independent. The candidates number in the dozens, few enough to count each one. No work was found that uses reinforcement learning, Bayesian optimization or a neural selector for this problem, and the one comparison of an exact choice with a greedy one found the same sets [V22]. What limits the work is a board run and a person's review for each row, and a search that needs thousands of measured candidates has none to spend. Two neighbors of this problem are different and stay outside this section: the order of handlers for one board, which changes no image and for which a search by measurement has precedent [V21], and a person or a language model as a source of forms the grammar cannot say, which the same measurement judges at no cost to the design.

## Overfitting

**Groups and clusters.** The benchmark list gives each member a group, tuning or held-out, and a *cluster*: programs that share a source or a style, such as the small array programs of one suite. A cluster lies whole in one group. A program that has ever been profiled is a tuning program, and the eight of the hand study are.

**What may be done with a held-out program.**

| | |
|---|---|
| At any time | Its results as a whole program under one table and one setting of the compiler: time, fuel and check value, against the baselines of section 16 |
| Only in a look | Any comparison of it between two tables or two settings of a family's switch |
| Never while it is held out | Counts by instruction, a listing or a disassembly of its image, a run record |

The harness refuses its counting mode for a held-out member, so the rule holds at the producer and no such record exists for the search to read.

**Left out in turn.** The search runs once for each cluster of the tuning group, with that cluster left out. A form is proposed only if it is chosen in every one of those runs, so a form that one cluster alone pays for is not proposed. The *left-out share* is the mean, over the runs, of the starts removed on the left-out cluster by the forms chosen without it; a round reports it beside the share that the forms chosen on the whole group remove.

**One look for each held-out group.** The proposal is frozen in the records repository before the run: the families and their forms, the configurations, the layouts and the thresholds. The look measures the tuning group and the held-out group in the same run and reports both gains. After its look a held-out group's members are tuning programs, which is also what lets a regression among them be profiled. The next proposal needs a held-out group that nobody has profiled, from the programs ported since; while there is none, no look is taken. A group that is looked at twice tells the second proposal what the first learned, and no threshold undoes that.

**When gains do not carry over.** Where both are resolved on a board and the held-out gain is under half the tuning gain, that round's ranking is not trusted, and the next round waits for a larger tuning group.

## From a proposal to an instruction

| Step | Who | What |
|---|---|---|
| The round's report | The tool | Candidates in the order chosen, each with its operations, sources, destinations and constants with the ranges seen, its starts saved split into placements and dispatches, its left-out share and the runs that chose it; the listed forms with what stands in their way; the estimate's error |
| The choice of what to build | A person | Reads the report, groups forms into a family, names the compiler items that overlap it, and refuses what is not worth a row's complexity |
| The family's text in section 9 | A design agent and its review | Contract, costs, alternatives, as for every instruction |
| Rows with every fact the table holds of them, steps, forbidden samples, fixture, decoder check, fuzz entry, and section 9's execution tests | The normal work item | Vectors that include operands the compiler never emits, overlaps and prefixes, each fault before any write, and every fuel cutoff; the rows at a working price, their switch off |
| Selection in the compiler | The normal work item | Under an off switch, with the differential suite both ways |
| Prices, then the look | The board suites | The pricing rule; the frozen proposal; the family kept or removed |

**Nothing new is built automatically for measuring.** A row already gets its tables, encoder, decoder and admission from the generators. Its step and its selection are written once, by hand, and what a board measures is that code, never a prototype that differs from it.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| The search changes nothing that an image or a build depends on | Its output is a report; it writes no row, rule, constraint or price, and no build step reads the report | A candidate label taken as proof of a row or a step | Review of each row's commit against section 9; tests 5 and 6 keep the label narrow |
| No held-out program is counted | The harness refuses the counting mode for it, and the tool reads run records only, each naming its program and group | A count taken by another route | Test 8 |
| A count is of the code that ran | One run record holds the code and the counts of one process, with the image's digest and the check's result | Counts and code joined from two files | Test 9 |
| No instruction is claimed twice | Occurrences counted for a form share no instruction, and everything is counted again after each choice | Counts updated by subtraction | Test 2 |
| A figure names its platform | Counts of starts name none; every measured figure carries its configuration, and no table of a record joins two platforms | A mean across boards | Review of the look's record |
| The same inputs give the same report | The report is a function of the run records, the table and the list | An order that the host chooses | The test suite runs the tool twice and compares bytes |

## Interfaces and place

**The tool** is `tools/isa-search`, in Ruby, the language of harnesses and reports. It has one job: to rank forms over the tuning group. It times nothing, builds nothing and writes nothing into the tree. It is run by hand, and its tests run in the gate; no build step runs it.

| Input | From |
|---|---|
| The rows and every fact about them | The checked model of `spec/isa`, through the reader that `tools/gen` uses. The tool has no instruction table of its own |
| A tuning program's code and starts | Run records, two run lengths for each program |
| Groups and clusters | `bench/README.md`, the one list of the set, in a form the harness reads as it reads each member's unit of work |

Two producers change for it: the host test build's counting runner writes the decoded instructions with their starts, and `bench/run.rb` gains the counting mode that writes run records and refuses held-out members. The compiler does not change. The report goes to a directory outside the tree and is kept in the records repository with the run records it read.

## Failure handling

The tool stops, says what is wrong and writes no report when a run record is incomplete, appears twice or contradicts another; its check failed; its group is not tuning or disagrees with the list; it holds a start at a PC that is no instruction start, or an instruction that the table lacks; or `spec/isa` has a finding. Every size and count it reads is bounded, and so is the work it does for one record. What cannot be decided is reported as inconclusive or not measured, never as zero.

There is no concurrency: the tool is one process.

## Security

- **The tool is on no trust boundary.** Its output is a report that no build step reads. A row reaches the table only in a commit that a person reviews.
- **The label is not the proof.** A landed instruction is safe against a hostile image for the reasons every instruction is: admission judges it by all its facts in `spec/isa`, its step reads operands through the one operand reader and follows references through the one resolver, each rule has a forbidden sample, and its execution tests cover operands the compiler never emits.
- **A weaker check is out of reach.** A form cannot say one, a listed form is never proposed, and the search writes no row in which a bound or an authority could be lost.
- **Fuel.** A row has a fixed price paid before its step runs. The search sets no price, and the look is taken at the prices the pricing rule set.
- **Inputs.** A run record is untrusted input to the tool: parsed with bounds, validated against the list and against the table, and its reader lands with a fuzz target. Names from a program reach the report through its one escaping funnel.
- **Evidence.** A record's identity and its check come from the process that ran the image, not from a file's name. The held-out rule protects a result, not a secret.

## Verification

Each passing case has a seeded failure that it must catch. Tests 1 to 9 use small hand-made run records.

| # | Test | Passes when | Seeded failure it catches |
|---|---|---|---|
| 1 | The loop test `i < 8` as four instructions, and the increment as a load, an addition and a move of the result | One occurrence each, saving three starts and two | Placements required to feed one another: the copy or the load is left out |
| 2 | Three additions in a row, which hold two overlapping occurrences of add-then-add; and two forms that share a comparison | One occurrence is counted; after the first form is chosen the second's count has fallen | Overlapping occurrences both counted, or no recount: the starts saved exceed the starts present |
| 3 | A move into a call's argument slot before the call; a sequence whose intermediate word is read later and is no destination | Neither is an occurrence | Liveness from the reads a row declares: the first is counted |
| 4 | A sequence in which the second operation reads the slot the first wrote, and one in which a destination is also a source | The first is a link inside the form, the second has one slot operand | Sources taken by slot number: a source that the sequence itself wrote is reported |
| 5 | A field load with its move, a form that needs three slots, a form with two operations that can fault, a constant load before a test-only step | Each is listed, naming what stands in its way | Candidates judged by operand count alone: the field load and the test-only step are candidates |
| 6 | A form that keeps an operation's immediate whose least value is 1 | The report gives that range, both ends | The widest range the field holds: the report gives 0 |
| 7 | A set of records in which one cluster alone executes a form heavily | The form is not proposed | The runs that leave a cluster out skipped: it is proposed |
| 8 | The counting mode asked for a held-out member; a record whose group is not tuning | The harness refuses, and the tool stops before it reads the record's code | The group not checked: the member is counted |
| 9 | A record cut short, one with a start at a PC inside an instruction, one whose check failed, the same record twice | The tool stops, naming the record and the fault | The record taken as it comes: a report is written |
| 10 | The same work repeated ten times in one program | The order of the forms does not change | Raw counts summed across programs: that program's forms move first |
| 11 | For each family the compiler selects, its counting program of section 9, counted with the switch off and on | The estimate on the switch-off record equals the starts the switch removes | A reader that skips an instruction carrying a prefix: the two differ |

Test 11 checks the count on one small program and nothing about a row's behavior; that is the execution tests' job ("From a proposal to an instruction").

## Costs

| What | Cost |
|---|---|
| A run of the tool | One pass over each tuning program's code for each choice, repeated for each cluster left out. Expected in minutes on a host; the first version records it |
| A round that ends in a proposal | A person's reading of one report; then, for each family built, its design text and two work items of about a day each |
| A look | For each board, the base build and one build for each family, each in at least four layouts under the default configuration and in one under each other strategy, running both groups; and a held-out group, which the look uses up |
| A row that lands | Its interpreter text (on average 196 to 432 bytes on the M55, by strategy), one opcode value, its facts and samples in `spec/isa`, and a rerun at each board checkpoint |
| The compiler | Nothing |

## The first version

It tests the method on rows that exist, so it proposes no row and builds no instruction.

**Inputs.** Run records of the tuning programs with the compare-and-branch and add-constant switches off, and with each on; the table with those five rows withheld; the groups and clusters; and, fixed in the records repository before the tool is run, which forms belong to each of the two switches: a branch on the result of an equality or a less-than of two slots, or of a slot and a constant in either order, for the first; a checked addition or subtraction of a slot and a constant, with or without the move of its result, for the second. The estimate leaves out the jump that an exchanged branch can cost. For the last two verdicts, the look that judges those two families.

**Verdicts.** Each is yes, no or inconclusive.

| # | Claim | Rule |
|---|---|---|
| 1 | The search finds both families | Yes when the first five candidates chosen on the whole tuning group hold a form of each switch |
| 2 | The count on emitted code is close to the compiler's | For each switch: yes when the mean absolute error of the estimate over the tuning programs is at most a quarter of the mean starts the switch removes; inconclusive when the switch removes none |
| 3 | The gain carries over | On each board: inconclusive unless the two families are faster on the tuning group there; then yes when their held-out gain, as the median over the layouts, is at least half their tuning gain |
| 4 | The count orders measured gains | On each board and for each switch, over the tuning programs whose gain in use has one sign at every layout: inconclusive when fewer than eight remain or the counted shares are all equal; else yes when Spearman's rank correlation of counted share and measured gain, ties given their mean rank, is at least 0.7 |

**Order.** The tool's run needs the two switches in the compiler and nothing from a board. The look is the board run that judges the two families under section 9. Where the tool's report is in the records before that run, verdicts 1, 2 and 4 are predictions; where the board run comes first they are labeled retrospective. A family that the board run removes is counted at the last tree that held it.

**Cost.** About 900 lines of Ruby and C and 400 of tests, in four work items of about a day each, the run record's two producers among them, and one short item for the verdicts: about five days of agent work. On the boards it adds to the run that is owed for the two families the held-out group and the layouts of each build.

**What the verdicts end.**

- Verdict 1 no: the search does not find what a person found, and the idea is dropped with the tool's directory. An error in the tool against this section is fixed and the run repeated. A change of the grammar made after the answer is known settles nothing: it is a new design with a claim of its own.
- Verdict 2 no: the count on emitted code cannot be trusted, and the idea is dropped. Its replacement, a compiler whose selection and slot assignment read forms as data so that the compiler itself counts, is a rewrite of both for one consumer.
- Verdict 3 no on every board where it is decided: gains found on the tuning group do not carry over, whoever finds them. That is a finding about the set, not about the tool: no round is planned until the tuning group is larger.
- After the two families, no candidate is eligible: there is nothing left for the search to find. The list is recorded and no round follows; the tool stays, since counting again after a compiler pass costs minutes.
- Verdict 4 no on a board: the count offers no order there ("The cost model"). Rounds may still run; their order is not trusted on that board.
- An inconclusive verdict ends nothing and is taken again when the data exists.

## Alternatives considered

- *Forms as meanings, found as consecutive sequences in emitted code and ranked by count*, chosen: one description gives the count and the test, and operand forms need no rules apart from fusions.
- *A row derived by the search from the columns of existing rows, and checked by loading it beside `spec/isa`.* Rejected: the `opcode` row is not the whole of what admission relies on. A bound, the shapes a store accepts and a test-only step are stated in other relations and in constraints that name their rows, so a derived row can pass every constraint and still lose one of them. Deriving the full contract is the design work of section 9, and the search leaves it there.
- *Families as rows with equal columns.* Rejected: an addition and a comparison have the same columns and no selection rule in common, and the rows of one switch come from sequences of different lengths.
- *The most frequent neighboring pairs and triples*, the common method. Not chosen: the pairs of the measured programs are flat after two moves, and a pair of opcodes says nothing about which operand becomes a constant or which word is dead.
- *Patterns over the SSA program, counted by the compiler itself.* Exact where the chosen count is an estimate. Not chosen: selection and slot assignment would read forms as data, a rewrite of both whose only consumer is the search. The first version's second verdict says whether the estimate is good enough.
- *E-graphs or anti-unification to find patterns that differ in form* (the research record, sections 2.2 and 2.3). Not chosen: machinery for equalities that a small instruction set does not have.
- *A generated step and selection for every candidate*, so that many are measured. Not chosen: a generated handler that is worse than a written one gives a false no, the selection cannot be generated without the rewrite above, and with two or three families measured in a round, building is not what limits the work.
- *A table of step costs with a fitted cost of a dispatch.* Rejected: "The cost model" above.
- *A learned selector, a genetic search or reinforcement learning.* Rejected: "On machine learning" above.
- *One objective weighted across platforms.* Rejected: it pools the figures of two boards, which section 16 forbids, and hides a board that loses.
- *Use and presence subtracted as two percentages.* Rejected: they have different denominators; the gain is taken as one ratio between the two builds.
- *Several looks at one held-out group.* Rejected: "One look for each held-out group" above.
- *Raw run counts summed over programs.* Rejected: the longest program chooses the set.
- *Acceptance on a host, on QEMU or on a count.* Rejected: section 16, "Host performance".
- *An instruction set for each board.* Rejected: one image runs on every board.
- *Fusion inside the runtime with the image unchanged* (tracker `paid_run_superinstructions`). A separate mechanism with its own item, and no candidate here. It removes dispatches and no placement; if it lands, every count is taken again.
- *A search of handler order for each board.* Outside this section: it changes no image, and it needs board runs in the thousands.

## Risks and open questions

- **The set is small.** A few tens of programs in two groups, the tuning group in a handful of clusters, make coarse left-out runs, and every look uses up a held-out group. The third verdict measures whether the set is enough.
- **Benchmarks are not products.** A program of the set counts the same as any other; none stands for a class of firmware. The workloads of tier 5 are the nearest, and they are few.
- **The compiler moves.** A ranking is outdated by each pass. The recount and the wait for overlapping passes bound the damage; they do not remove it.
- **Layouts that disagree.** Where the layouts of a board disagree about a gain's sign, there is no verdict, and the record says inconclusive.

One question is the owner's (tracker `instruction_search`), **what a row must earn**, because it trades speed against flash:

- (a) A family's gain on the held-out group, on at least one board, is at least 1% of cycles for each of its rows, and searched rows take at most 4 KiB of interpreter text on any device target: 9 rows under tail calls at the measured average of 432 bytes, 20 under `switch`. Recommended: the prior art puts most of the gain in the first few rows, and text is the M55's scarcest resource under tail calls.
- (b) 0.5% a row and 8 KiB: more rows for less gain each.
- (c) 2% a row and 2 KiB: only the strongest one or two families pass.

For scale, on the programs they were chosen on and with all ten rows in the build: on the p620 host under tail calls the prototype's five compare-and-branch rows remove 3.7% of instructions and its add-constant row 1.8%. No board figure exists.
