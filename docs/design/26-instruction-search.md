# 26 Instruction search

Decisions every reader needs:

- **The search proposes and a board decides.** It ranks candidate instructions over the tuning programs of the benchmark set and writes a report. A row enters the table only as section 9, "Instructions that a sequence already gives", says: with its own design text, its facts in `spec/isa`, review, the gate, and a board's measurement.
- **A candidate is what a sequence the compiler emits computes, as one instruction.** A *form* is one or two operations and the way their operands are connected. Its *occurrences* are the places in emitted code where those operations stand together with the moves and constant loads that feed them. Its meaning is that sequence's, so nothing about it is invented.
- **One notion covers operand forms and fusions.** The compiler emits each placement of an operand as an instruction of its own. A constant held in the instruction word, a result written where it is wanted and a test joined with its branch are therefore all sequences in emitted code, and need no rule each.
- **The search certifies nothing.** It calls a form a candidate only when every instruction in it is on a short allow-list of word arithmetic, branches and placements, and its operands have a shape the table already admits. That label says a form is cheap to design. Memory safety and fuel are established where they always are: by the row's facts, its forbidden samples, its execution tests and review. Every other form, an object access or a new kind of operand among them, is listed for a person.
- **Counts rank and boards accept.** A form is ranked by a score of the instruction starts and of the code it removes, every program counting the same, and proposed only if it is chosen with each cluster of related programs left out in turn. A family is accepted on the cycles of held-out programs on a board. A figure counts only for the platform that measured it.
- **No learned selector and no fitted model.** A greedy choice with a recount suffices for a few dozen candidates and a few tens of programs, and the simplest model of cycles turns out to be the count itself.
- **The first version builds no instruction.** It counts with the compare-and-branch and add-constant switches off and gives four verdicts, each with its rule and an inconclusive outcome. Stated results end the work.

## Context and evidence

**How instructions are found without it.** A person reads the counts of executed steps, builds a prototype and measures it. The study behind section 9, "Compare and branch, add a constant" (`records:measurements/2026-12-21-more-work-per-step.md@12187e4`, eight programs) found `MOV` at 26.6% of executed steps, `LI` at 13.8%, `JNZ` at 9.7% and `JMP` at 5.7%. Its prototype, ten opcodes and one rule of the compiler alone, removes 28.7% of the steps (1.3% on list, 45.9% on permute) and 13.8% to 16.2% of the p620 host's instructions, by dispatch strategy. No board has run it.

**What others found** (`records:research/2026-12-22-automated-instruction-set-design.md@654da5f`, which says how far each work was read):

| Finding | Source | What this section takes from it |
|---|---|---|
| Instructions have been chosen from counts of sample programs since 1988, by a greedy count. A limited search found no work that uses a learned selector, and none in which a verifier admits the chosen instructions from an untrusted image. | [V16], [V19] | The method is the known one. Admission, the part with no precedent, stays out of the search's hands. |
| The first few instructions carry the gain: over 90% of a code-size saving from the first 41; 8 sequences remove a third of the dispatches that 2,048 remove; 50 are about as fast as 200. | [V16], [V17], [V19] | A small search, and a stop when nothing clears its floor. |
| Steps saved are not speed. Ten times the fused instructions took the dispatches removed from a factor of 2.76 to one of 6.0 and lost speed. Here, 28.7% fewer steps are 13.8% to 16.2% fewer host instructions. | [V19], [V20] | Counts rank. Cycles on a board accept. |
| Choosing on the programs that are then tested overstates the gain, by about 1.4 to 4 times in the studies that measure it. | [V18], [V21] | A held-out group, and the gains on both groups reported side by side. |
| With few programs, counts of occurrences in the code, alone or with run counts, choose better for unseen programs than run counts alone, and long sequences recur rarely in other programs. | [V17], [V18] | A score from both counts, clusters left out in turn, at most two operations. |
| Better operand forms save more than fusion, and removing work saves more than removing a dispatch. | [V16], [V20] | Sequences that include placements, not pairs of neighbors. |
| The layout of the interpreter's code alone moves the result: a frequency order of handlers between 8.5% better and 15.6% worse. Here, ten opcodes that no image uses moved the p620 host's cycles under computed goto by 6.7%, and by 13% on one program. | [V21] | Every comparison of two builds is taken over several layouts of each, and a gain must show in use. |
| A greedy choice that recounts is the standard. In the one study that compares them, for processor extensions, an exact choice gave the same set in almost every case, and its largest case could not be run exactly. | [V16], [V22] | No heavier search. |

**The compiler competes with instructions.** In the same study the compiler's own rule, a value written where its one move would put it, takes no opcode and removes 2.7% of the steps, 12.4% on queens. List gains 1.3% from the whole prototype: its steps are moves and jumps that better layout of blocks and sharing of slots would remove. Every pass the compiler gains changes the counts.

**What a step costs on a board.** On the Alif DevKit's M55 one step of a loop of an addition, a subtraction and a branch takes 35 to 48 cycles and 27 to 33 instructions, with 1.7 to 4.3 mispredicted branches, by strategy and charging mode (`records:measurements/2026-12-21-alif-devkit-measurements.md@4624eb0`). One loop ranks nothing for real programs. On the p620 host the instructions saved per step removed differ by rule, from 0.33 for the add-constant row to 1.08 for a load of two fields, in percent of instructions per percent of steps under tail calls.

**What a row costs.** The ten rows of the prototype add on average 432 bytes each to the M55's interpreter object under tail calls, 263 under computed goto and 196 under `switch`. The target for the whole engine is 64 KiB (section 16, "Flash"), and that object under tail calls is 66,824 bytes before the ten rows.

## What the search rests on

Each of these exists apart from the search.

- **Rows.** `spec/isa` states every instruction: its `opcode` row and its family, and in other relations and constraints the shapes it accepts, the bounds of its numbers and what it may do. Admission and the charge read those facts and name no opcode (section 9, "Operands and prices").
- **One definition of each step** serves the three dispatch strategies, reads its operands through the one operand reader and follows references through the one resolver (sections 6 and 9).
- **The compiler selects** the rows of each family by a rule of its own in the one selection of section 8, under an off switch that emits the sequence instead.
- **Counts.** The host test build counts each instruction start at its PC (section 9, "Block fuel charging"). A step that resumes a creation or a collection is not a start.
- **Timing.** `bench/run.rb` times the set on a host and has a layout probe, a second build that links the same objects at other addresses (`bench/README.md`); each board's suite runs the set on that board.
- **Acceptance.** Section 9 states when a row that a sequence already gives stays in the table, and section 16 which figures are a board's own and which every target shares.

Nothing finds or ranks candidates: every candidate comes from a person reading counts.

## Forms

**A form** is the meaning of one candidate instruction: one or two *operations*, in their order, and how their operands are connected. An operation is any instruction that is not a *placement*, and a placement is a move, `MOV`, or a constant load, `LI`. Each operand of an operation is a *source*, a slot whose value comes from outside the form; a *constant*; or the first operation's result. Each result is consumed inside the form or goes to a *destination*, a slot that something reads afterwards. A form names its operations by their rows: less-than of a slot and a constant, then a branch on the result, is one form, and the same test of two slots is another. Two operations are the limit because long sequences recur rarely in other programs [V17], [V18].

**An occurrence** of a form is a place where one instruction with that meaning could stand for what the compiler emitted: consecutive instructions, none but the first a branch target, that hold the form's operations in their order and otherwise only the placements that belong to them. A placement belongs when it writes a word that an operation of the sequence reads, directly or through another placement, or moves an operation's result. The loop test `i < 8` is such a sequence of four: a copy of `i`, a load of 8, the comparison and the branch. The copy and the load are independent of each other, and both feed the comparison.

The occurrence fixes the operands:

- a source is the slot, or the constant, that reaches an operation's operand from outside the sequence. Reaching definitions decide it, never slot numbers, so a word that one instruction of the sequence writes and a later one reads is a link inside the form and no source;
- a constant is the form's constant only where its value lies in the range that the form's field or trailing unit holds. Otherwise its load is no part of the occurrence and stays;
- a destination is the slot in which a result is read after the sequence;
- every other word the sequence writes is dead after it, or the place is no occurrence of this form.

A word is dead after the sequence when no instruction that can be reached from there reads the value the sequence left in it; a frame that ends without reading it is enough. A read that a row does not bound, a call's arguments or a span that a table gives, counts as a read of every slot it could reach.

**Why the sequence and the instruction agree.** The instruction reads every source and then writes every destination. A source is by definition a word defined outside the sequence, so the instruction leaves each live word as the sequence leaves it. Members are consecutive and entered only at the first, so no operation is moved past an instruction that can fault or write, and every path into the sequence runs all of it. What differs is the dead words, the fuel, the places a process can stop, and, at a fault, words the sequence had written before the faulting operation, which nothing reads once the process has ended. For operand slots that overlap in ways the compiler never emits, the rule "every source, then every destination" is the instruction's contract, as section 9 requires an outcome for every operand an image may hold.

**The estimate sees consecutive instructions only.** The compiler places operands directly before the instruction that reads them (section 8), so most places qualify. A test whose branch stands further on is missed, and so is everything the selection gains by choosing before slots are assigned. That shortfall is measured ("Counting" below).

## Candidates and listed forms

**The allow-list.** An instruction can be part of a candidate only if the tool's list names its row. The list holds the operations on 32-bit words of section 9, "Integers", the two branches `JNZ` and `JMP`, and the two placements. It admits by name, never by columns or by a range of opcode values: a tag load, a region entry and a yield have the columns of word instructions and effects that no column shows, and one range of the table holds `ADD` beside the region entry. A person adds a row to the list after reading its step. Until then every form that holds the row is a listed one, so a row the list lacks costs a candidate and never admits one. Each name on the list must be a row of the checked model whose slot operands are one word, or the tool stops.

**A form is a candidate** when all of these hold:

| Condition | Why |
|---|---|
| Every instruction in it is on the allow-list | Its whole effect is a computation on words or a branch, so it brings no obligation that a new row could lose: no shape to accept, no object to resolve, no region, process or test-only step |
| Its operands fit roles the table has: field A reads, writes or updates one word; field B reads one word or holds an immediate and is never written; at most one trailing unit holds a constant or a branch delta | `spec/isa`'s constraints on rows admit these shapes and refuse a written B and an immediate in A, so a candidate asks for no change to a constraint |
| An immediate kept from an operation keeps the range that operation's row gives it, both ends. A constant that takes field B has the range that `spec/isa`'s constraint on immediates allows a row of that flow, and one that takes the trailing unit has that unit's range | The operation has an outcome for every word a slot can hold, and only for the immediates its row admits; a wider range would need a change to that constraint |
| At most one operation can fault, and only the last one is a branch | Every fault of the step is that operation's, so the instruction's one source construct is the right one (section 9); and the step has no stop inside |

**What the label means.** For a candidate, an instruction with the form's meaning needs nothing that admission lacks: each slot it touches is one word, named by a field whose role says whether it is read or written, which is what `slot_out_of_frame` judges; its branch delta is judged as `JNZ`'s is; its row has one fixed price from the table, paid before the step runs, so it cannot run unpaid. That makes a candidate cheap to design. It is not a proof about any row or step, and nothing may treat it as one.

**A listed form** is every other form: one with an object access or a call in it, one that needs a third slot, a written field B or a second trailing unit, one with two operations that can fault. It is counted like a candidate and reported with what stands in its way: an element load with its index in a slot of its own needs a third slot, and a load of two fields is an object access with two faults. A listed form is evidence for a person who may bring a new operand role or a new admission rule to section 9. The search never proposes it.

**The search derives no row.** A row derived from the columns of existing rows was considered and rejected ("Alternatives considered"). The row of a candidate that is built, with every fact the table holds of it, is written and reviewed in the normal work item.

**What a form cannot say.** None of these is found by the search, whatever the counts:

- a check made once at admission instead of at every step (a field's index, the start map, the object memory). It changes what admission proves, and is a decision of sections 6, 9 and 10;
- moves with no operation among them, such as two moves as one: that is placement, which slot assignment decides;
- a slot or a constant fixed in the opcode;
- a change to the instruction word, the prefix, the decoding, the order of handlers or where the code sits in memory;
- a sequence entered in its middle or spread over other instructions, a call or a stop; a loop as one instruction (section 22); a switch as a table of targets;
- a form that needs a fact the compiler has and admission lacks: a known shape, a reference that is not null, the type of a slot;
- the value a slot holds at run time;
- a compiler pass. The search sees the instructions a pass would remove and cannot weigh the pass.

## The objective

**One table, judged board by board.** One instruction set serves every board and host, so a family is in the table or it is not. Its gain is measured on each board apart and never weighted into one figure across boards (section 16, "Own figures and shared figures").

**Families are section 9's.** The search ranks forms. A person groups the forms worth building into a family, the rows that one switch of the compiler selects, when writing its text, and a board judges that family as one.

**A proposal** is at most two families in a stated order. Each is judged as an addition to the table that the families accepted before it leave, so the table that is kept is always one that was measured. **A look** is everything that judges one frozen proposal: its comparisons on every board and every release host platform. A *configuration* is a platform, its configuration in section 16's sense and a dispatch strategy.

- *Builds.* The base build has the table without the proposal's rows, and there is one build for each table the order can reach: for two families, each alone and both. All are built and measured before any result is read. The rows carry the prices of the one shared profile, which the pricing rule sets from the cycle tables of the boards measured (section 16), never working prices: a price changes which runs fit a quantum, and so the cycles. A later change of a price voids the look for the rows it changes.
- *Images that each build admits.* An image is refused by a build whose table it was not made for (section 10). Each program is therefore compiled for each table, with the family's switch on and with it off.
- *Several layouts.* Adding a row moves the interpreter's code, and that alone changes cycles. Under a board's default configuration each build is linked in at least four layouts, the same paddings for every build, by the layout probe's means. Each measurement is repeated, and the spread between repeats of one build in one layout is recorded.
- *The gain* of a family at one layout is one less the geometric mean, over a group's programs, of the cycles per unit of work under the table with the family, its switch on, divided by those under the table before it. Its *gain in use* is the same with both images run by the build that holds the family: the switch on against the switch off.
- *Starts.* For each tuning program, the starts per unit of work of the images the look runs are counted on a host and recorded with the look, so that the worth of a removed start ("The cost model" below) is read from one record.
- *The verdict on a board.* A family is **faster** there when, at every layout, its gain is at least what its rows must bring (the open question) and its gain in use exceeds the spread between repeats. A family that no program uses can win by layout alone, and that is not a gain. It is **slower** when its gain is negative by more than that spread at every layout, and otherwise **inconclusive**. Inconclusive is reported as such, never as zero; it accepts nothing and blocks nothing.
- *Complete observations.* A group's figure needs every member under every build. A member that fails, or that the compiler refuses with the switch on, makes the comparison inconclusive, and a refusal that the family introduces is resolved under the compiler's own rules before the family is turned on.

**Acceptance** is section 9's rule, taken on the held-out group under each board's default configuration, its default strategy and its default for block charging: faster on at least one measured board and slower on none. Where the owner has set no least gain, the first condition of faster is a gain above the spread between repeats.

| Question | Answer |
|---|---|
| The other strategies | Measured in one layout and reported; only the default decides. A platform's default is then chosen again by its own rule (section 9), because a table with fewer dispatches can change which strategy is fastest. |
| Hosts | Each release host platform is measured the same way. A host gain accepts nothing. A host that is slower sends the family to the owner with both figures (section 16, "Host performance"). |
| One program slower | A program that is slower at every layout on a board's default configuration is named in the look's record and holds the family until the cause is known. Its group has had its look by then, so it may be profiled ("Overfitting" below). |
| The size of an image, frames | Reported from the builds of the look. Nothing is assumed: an exchanged branch can cost a jump, and other liveness can cost a prefix. |
| The size of the interpreter | The budget that binds, as the figures above show. It is read from the size report of the table that would be kept, all its searched rows together, against the owner's figure (the open question). The search itself does not estimate text. |
| Opcode values | A proposal states the free values in the range that section 9 gives each row's family. Where a range is full, the row waits for section 9 to assign another, which is that section's decision. |
| Fuel | The search proposes and scores no price. |

## Counting

**The run record** is what the search reads about a program. The benchmark harness writes it in a counting mode: the program and its group, the digest of the image, the compiler's identity and switches, the count of work and whether the check passed; and for every instruction of the image's code, as the runtime's own reader decoded it in the run that counted it, its row, its operands and its starts. The listing is not an input: section 17 keeps it for people. The record's format is stated once, and its writer and its reader are both made from that statement.

**Where records come from.** A report that a verdict or a proposal cites is made in one invocation in which the tool itself has the harness build each named tuning member from the tree and count it. The name alone selects the program, so no record of another image can stand under it, and no count is older than the code. Records read from files serve the tool's tests, and a report made from them says so.

**What is counted.** Instruction starts. Steps that resume a creation or a collection are not starts, so every share below is a share of starts and says nothing about collection. Starts are a fact of one image, one input and one schedule: a count is compared with a board's cycles only for the same image at the same size, and a member whose path depends on its schedule is counted under one fixed schedule or left out.

**Per unit of work.** The harness makes a run longer by compiling another count into the program, so two run lengths are two images. Every total of starts is taken in each image apart, and a figure for a unit of work is the difference of the two totals over the difference of the work. No PC of one image is compared with a PC of another. A share of the code's instructions is taken on the shorter run's image.

**What a set of forms saves** in an image is taken over occurrences that share no instruction: where two overlap, the one with more instructions is taken, and then the first in code order. Each saves its instructions less one, as often as it starts. A load, a comparison and a branch hold both the test against a constant and the test of two slots; only the longer is counted.

**Choosing.** Forms are ordered by a *score*: on a program, the mean of the share of starts and the share of the code's instructions that the form removes; on a set of programs, the mean of the programs' scores. The second share keeps one hot loop from choosing the set [V17]. A form is *eligible* when the share of starts it removes, as a mean over the tuning programs, is at least the floor of half a percent. The best eligible form is chosen, its occurrences are replaced in every tuning program, and everything is counted again. The choice stops after ten forms or when none is eligible, and the report says which: it means that nothing more clears this search's floor on this compiler and these programs, not that nothing is left. Counts updated without recounting, on the assumption that neighbors are independent, chose fourteen instructions that were never used [V16].

**The count is an estimate, and its error is measured.** For every family the compiler selects, each tuning program is counted twice, with the family's switch off and on. The difference is what the family saves in fact. The estimate is what the family's forms, chosen alone, save on the switch-off code. Each round's record states the mean absolute error over the tuning programs.

**Not chasing what the compiler should remove.**

- *Each count is of one compiler.* A ranking is a statement about the compiler that built the images, and is taken again when a pass lands.
- *What is removed is shown.* The report splits each form's saving into placements removed and dispatches joined between operations. The split describes; it decides nothing, since a pass may remove an operation and no pass may remove a given move.
- *A form waits for the passes that overlap it.* A proposal names, for each form, the open tracker items for compiler changes that a person judges to remove some of the same instructions. The form is built only when each has landed and the count has been taken again, or the proposal says why the item does not touch these occurrences. This follows section 16's order: work removed at compile time comes before fetch and dispatch.

An accepted family is measured again at each board checkpoint, as section 9 requires, on the programs that are tuning programs by then, and one that a board then measures slower leaves the table by the rule that let it in.

## The cost model

**There is none beyond the count.** The order of forms by score is the only prediction the search makes, and nothing is measured on a board for the search's sake.

**Why.** The simplest model of cycles gives each row a cost per step and a form the cost of its members less one dispatch for each member after the first. Under it a form saves exactly its starts removed times the cost of a dispatch: the count again, in other units. To order forms differently a model must know what work a form removes beyond dispatch, a resolution made once or an operand decoded more cheaply, and that is known only when the form is built and measured. A learned model of cycles reached 9.5% mean error on x86 from a very large set of measured blocks, where a formula of a few terms reached 17.2%; the research record knows of no such data for these cores (its section 2.4, the last as its own inference).

**Its test** is the worth of a removed start: for each family that is built, on each board, the cycles its use saves for each start it removes. Where two families differ little in it, the count orders them as the board does. The first version records it as its fourth verdict.

**What the count may decide:** the order in which forms are designed and measured. **What it may never decide:** that a family is accepted or rejected, a price, a default strategy, or anything about a platform. A model that would replace the count needs a design of its own, with evidence that it orders cases it has not seen.

## The search

Greedy over forms, as "Choosing" states. The prototype's six rules interact little: each alone removes steps that sum to 31.0%, and together they remove 28.7%.

**On machine learning.** It is not what this problem lacks at this size. The data is the tuning group, a few tens of programs: that many samples, however many million steps each runs, since the steps of one program are not independent. The candidates number in the dozens, few enough to count each one. A limited search found no work that uses reinforcement learning, Bayesian optimization or a neural selector for this problem, and the one comparison of an exact choice with a greedy one found the same sets in almost every case [V22]. What limits the work is a board run and a person's review for each row, and a search that needs thousands of measured candidates has none to spend. Two neighbors of this problem are different and stay outside this section: the order of handlers for one board, which changes no image and for which a search by measurement has precedent [V21], and a person or a language model as a source of forms the grammar cannot say, which the same measurement judges at no cost to the design.

## Overfitting

**Groups and clusters.** The benchmark list gives each member a group, tuning or held-out, when it is ported, and a *cluster*: programs that share a source or a style, such as the small array programs of one suite. A cluster lies whole in one group. A program that has ever been profiled is a tuning program, and the eight of the hand study are.

**What may be done with a held-out program.**

| | |
|---|---|
| At any time | Its results as a whole program under one table and one setting of the compiler: time, fuel and check value, against the baselines of section 16 |
| Only in a look | Any comparison of it between two tables or two settings of a family's switch |
| Never while it is held out | Counts by instruction, a listing or a disassembly of its image, a run record |

The harness holds the part of the rule that a program can hold: it runs the tuning group unless a look's frozen proposal is named, and it refuses its counting mode for a held-out member. The rest binds whoever measures: every before-and-after comparison that a plan item asks for outside a look, of two tables or of two settings of a switch, is taken on the tuning group.

**Left out in turn.** The search runs once for each cluster of the tuning group, with that cluster left out. A form is proposed only if it is chosen in every one of those runs, so a form that falls below the floor without one cluster is not proposed. The *left-out share* is the mean, over the runs, of the starts removed on the left-out cluster by the forms chosen without it; a round reports it beside the share that the forms chosen on the whole group remove.

**One look for each held-out group.** The proposal is frozen in the records repository before the run: the families, their order and their forms, the configurations, the layouts and the thresholds. The look measures the tuning group and the held-out group in the same runs and reports both gains. When every comparison of the look is recorded, on every board and host, the group's members become tuning programs, which is also what lets a regression among them be profiled. The next proposal needs a held-out group that nobody has profiled, from the programs ported since; while there is none, no look is taken. A group that is looked at twice tells the second proposal what the first learned, and no threshold undoes that.

**When gains do not carry over.** Where a family is faster on the tuning group of a board and its held-out gain there is under half its tuning gain, both as medians over the layouts, the round's ranking is not trusted, and the next round waits for a larger tuning group.

## From a proposal to an instruction

| Step | Who | What |
|---|---|---|
| The round's report | The tool | Candidates in the order chosen, each with its operations, sources, destination and constants with the ranges seen, its starts saved split into placements and dispatches, and the runs that chose it; the left-out share of the chosen set; the listed forms with what stands in their way; the estimate's error; what ended the choice |
| The choice of what to build | A person | Reads the report, groups forms into a family, names the compiler items that overlap it, and refuses what is not worth a row's complexity |
| The family's text in section 9 | A design agent and its review | Contract, costs, alternatives, as for every instruction |
| Rows with every fact the table holds of them, steps, forbidden samples, fixture, decoder check, fuzz entry, and section 9's execution tests | The normal work item | Vectors that include operands the compiler never emits, overlaps and prefixes, each fault before any write, and every fuel cutoff; the rows at a working price, their switch off |
| Selection in the compiler | The normal work item | Under an off switch, with the differential suite both ways |
| Prices, then the look | The board suites | The shared profile; the frozen proposal; each family kept or removed |

**Nothing new is built automatically for measuring.** A row already gets its tables, encoder, decoder and admission from the generators. Its step and its selection are written once, by hand, and what a board measures is that code, never a prototype that differs from it.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| The search changes nothing that an image or a build depends on | Its output is a report; it writes no row, rule, constraint or price, and no build step reads the report | A candidate label taken as proof of a row or a step | Review of each row's commit against section 9; tests 5 and 6 keep the label narrow |
| No held-out program is counted, and none is compared before its look | The harness refuses the count and runs the tuning group unless a look is named; the tool selects programs by name from the list; plan items compare on the tuning group | A comparison taken by hand on a build of another table | Test 8 for the count and the default; review of each measurement record for the rest |
| A cited count is of the code that ran | The tool has the harness build and count each member in the invocation that writes the report | A record kept from an earlier build | Test 9 |
| No instruction is claimed twice | Occurrences counted together share no instruction, and everything is counted again after each choice | Counts updated by subtraction | Test 2 |
| A figure names its platform | Counts of starts name none; every measured figure carries its configuration, and no table of a record joins two platforms | A mean across boards | Review of the look's record |
| The same inputs give the same report | The report is a function of the tree, the table and the list | An order that the host chooses | The test suite runs the tool twice and compares bytes |

## Interfaces and place

**The tool** is `tools/isa-search`, in Ruby, the language of harnesses and reports. It has one job: to rank forms over the tuning group. It times nothing and writes nothing into the tree. It is run by hand, and its tests run in the gate; no build step runs it.

| Input | From |
|---|---|
| The rows and their operands | The checked model of `spec/isa`, through the reader that `tools/gen` uses. The tool has no instruction table of its own: its allow-list holds names, and every fact of a row comes from the model |
| A tuning program's code and starts | Run records that it has the harness produce, two run lengths for each program |
| Groups and clusters | `bench/README.md`, the one list of the set, in a form the harness reads as it reads each member's unit of work |

Two producers change for it: the host test build's counting runner writes the decoded instructions with their starts, and `bench/run.rb` gains the counting mode and the rule on held-out members above. The compiler does not change. The report goes to a directory outside the tree and is kept in the records repository with the run records it read.

## Failure handling

The tool stops, says what is wrong and writes no report when a named program is held out or in no group; a run record is incomplete, appears twice or contradicts another; its check failed; it holds a start at a PC that is no instruction start, or an instruction that the table of its build lacks; a name on the allow-list is no row of the table or names a row with an operand wider than a word; or `spec/isa` has a finding. Every size and count it reads is bounded, and so is the work it does on its whole input. What cannot be decided is reported as inconclusive or not measured, never as zero.

There is no concurrency: the tool reads what one invocation produced.

## Security

- **The tool is on no trust boundary.** Its output is a report that no build step reads. A row reaches the table only in a commit that a person reviews.
- **The label is not the proof.** A landed instruction is safe against a hostile image for the reasons every instruction is: admission judges it by all its facts in `spec/isa`, its step reads operands through the one operand reader and follows references through the one resolver, each rule has a forbidden sample, and its execution tests cover operands the compiler never emits.
- **A weaker check is out of reach.** A form cannot say one, a listed form is never proposed, and the search writes no row in which a bound or an authority could be lost.
- **Fuel.** A row has a fixed price paid before its step runs. The search sets no price, and the look is taken at the shared profile's prices.
- **Inputs.** A run record is parsed with bounds and validated against the table of its build, and its reader lands with a fuzz target. Names from a program reach the report through its one escaping funnel.
- **Evidence.** A structurally valid record proves nothing about where it came from. What a verdict cites is counted in the tool's own invocation from the tree; a report made from files says so and settles nothing. The held-out rule protects a result, not a secret.

## Verification

Each passing case has a seeded failure that it must catch. Tests 1 to 10 use small hand-made run records.

| # | Test | Passes when | Seeded failure it catches |
|---|---|---|---|
| 1 | The loop test `i < 8` as four instructions, a back edge landing on the first and the loop's exit ending in a return; the increment as a load, an addition and a move of the result | One occurrence each, saving three starts and two | Placements required to feed one another, or a dead word required to be written again: an occurrence is lost |
| 2 | A load, a comparison and a branch, which hold the test against a constant and the test of two slots; then a second form that shares the comparison | Only the longer occurrence is counted; after the first form is chosen the second's count has fallen | Overlapping occurrences both counted, or no recount: the starts saved exceed the starts present |
| 3 | A move into a call's argument slot before the call; a sequence whose intermediate word is read later and is no destination; a branch target on the sequence's second instruction | None is an occurrence | Liveness from the reads a row declares: the first is counted |
| 4 | A sequence in which the second operation reads the slot the first wrote, and one in which the destination is also a source | The first is a link inside the form, the second has one slot operand | Sources taken by slot number: a source that the sequence itself wrote is reported |
| 5 | A tag load with its move, a region entry after a constant load, a field load, a form that needs three slots, one with two destinations, one with two operations that can fault | Each is listed, naming what stands in its way | Candidates judged by columns: the tag load and the region entry are candidates |
| 6 | A comparison against 500 and a branch; a form that keeps an operation's immediate whose least value is 1 | The load of 500 stays and the test of two slots is counted; the report gives the immediate's range, both ends | Constants taken whatever their value: the test against a constant is claimed for 500 |
| 7 | A set of records in which a form falls below the floor once its one supporting cluster is left out | The form is not proposed | The runs that leave a cluster out skipped: it is proposed |
| 8 | The counting mode asked for a held-out member; the tool given a held-out member's name | The harness refuses, and the tool stops before it has anything built | The group not read: the member is counted |
| 9 | A record cut short, one with a start at a PC inside an instruction, one whose check failed, the same record twice; a report made from files | The tool stops, naming the record and the fault; the report from files says what it was made from | The record taken as it comes: a report is written that a verdict could cite |
| 10 | The same work repeated ten times in one program | The order of the forms does not change | Raw counts summed across programs: that program's forms move first |
| 11 | For each family the compiler selects, its counting program of section 9, whose occurrences are consecutive, counted with the switch off and on | The estimate on the switch-off code equals the starts the switch removes | A reader that skips an instruction carrying a prefix: the two differ |

Test 11 checks the count on one small program and nothing about a row's behavior; that is the execution tests' job ("From a proposal to an instruction").

## Costs

| What | Cost |
|---|---|
| A run of the tool | The harness's counting runs of each tuning member, and bounded work over their code for each choice and each cluster left out. Expected in minutes on a host; the first version records it |
| A round that ends in a proposal | A person's reading of one report; then, for each family built, its design text and two work items of about a day each |
| A look | For each board, the base build and one build for each table the proposal's order can reach, three for two families, each in at least four layouts under the default configuration and in one under each other strategy, running both groups; and a held-out group, which the look uses up |
| A row that lands | Its interpreter text (on average 196 to 432 bytes on the M55, by strategy), one opcode value, its facts and samples in `spec/isa`, and a rerun at each board checkpoint |
| The compiler | Nothing |

## The first version

It tests the method on rows that exist, so it proposes no row and builds no instruction.

**Inputs.** The tuning group as it is frozen for the look; the harness's counts of each member with the compare-and-branch and add-constant switches off, and with each on; the look that judges those two families under section 9. The forms that belong to each switch are fixed in the records repository before the tool is run: for the first, a branch on the result of an equality or a less-than of two slots, or of a slot and a constant in either order; for the second, a checked addition of a slot and a constant in either order and a checked subtraction of a constant from a slot, with or without the move of the result. The estimate knowingly leaves out two things that the compiler does: the jump that an exchanged branch can cost, and a constant that an exchange moves out of its field's range.

**Verdicts.** Each is yes, no or inconclusive, and the third is given for each family.

| # | Claim | Rule |
|---|---|---|
| 1 | The search finds both families | Yes when the first five candidates chosen on the tuning group, counted with both switches off, hold a form of each switch |
| 2 | The count on emitted code is close to the compiler's | For each switch: yes when the mean absolute error of the estimate over the tuning programs is at most a quarter of the mean starts the switch removes; inconclusive when the switch removes none |
| 3 | A family's gain carries over | For each family on each board: inconclusive unless the family is faster on the tuning group there; then yes when its held-out gain is at least half its tuning gain, both as medians over the layouts |
| 4 | A removed start is worth about the same in both families | On each board: inconclusive unless the gain in use of both families on the tuning group exceeds the spread between repeats at every layout; then yes when the cycles that a family's use saves for each start it removes, as a median over the tuning programs that use the family and over the layouts, differ between the two families by less than a factor of two. The starts are those the look records for its own images |

**Order.** The tool's run needs the two switches in the compiler and nothing from a board. The look is the board run that judges the two families under section 9. Where the tool's report is in the records before that run, verdicts 1 and 2 are predictions; where the board run comes first they are labeled retrospective, and three things hold until the verdicts are recorded: no family leaves the tree, the groups do not change, and the tool reads the groups as they were frozen for the look.

**Cost.** About 1,300 lines with their tests, in four work items of about a day each, the run record's two producers among them, and one short item for the verdicts: about five days of agent work. On the boards it adds to the run that is owed for the two families the held-out group, the builds of the three tables and the layouts of each.

**What the verdicts end.**

- Verdict 1 no: the search does not find what a person found, and the idea is dropped with the tool's directory. An error in the tool against this section is fixed and the run repeated. A change of the grammar made after the answer is known settles nothing: it is a new design with a claim of its own.
- Verdict 2 no: the count on emitted code cannot be trusted, and the idea is dropped. Its replacement, a compiler whose selection and slot assignment read forms as data so that the compiler itself counts, is a rewrite of both for one consumer.
- Verdict 3 no for both families on every board where it is decided: gains found on the tuning group do not carry over, whoever finds them. That is a finding about the set, not about the tool: no round is planned until the tuning group is larger. A yes for one family and a no for the other is recorded and ends nothing.
- Verdict 4 no on a board: counts do not order families there. Rounds may still run; on that board the order in which their forms are built is not relied on.
- After the two families, the choice stops with no eligible candidate: no round follows on this compiler and these programs. The tool stays, since counting again after a compiler pass costs minutes.
- An inconclusive verdict ends nothing and is taken again when the data exists.

## Alternatives considered

- *Forms as meanings, found as consecutive sequences in emitted code and ranked by count*, chosen: one description gives the count and the test, and operand forms need no rules apart from fusions.
- *A row derived by the search from the columns of existing rows, and checked by loading it beside `spec/isa`.* Rejected: the `opcode` row is not the whole of what admission relies on. A bound, the shapes a store accepts and a test-only step are stated in other relations and in constraints that name their rows, so a derived row can pass every constraint and still lose one of them. Deriving the full contract is the design work of section 9, and the search leaves it there.
- *Word instructions recognized by their columns.* Rejected: a tag load has the columns of a move and follows a reference. The allow-list names what is known to be word computation, and everything else is listed.
- *Families as rows with equal columns.* Rejected: an addition and a comparison have the same columns and no selection rule in common, and the rows of one switch come from sequences of different lengths.
- *The most frequent neighboring pairs and triples*, the common method. Not chosen: the pairs of the measured programs are flat after two moves, and a pair of opcodes says nothing about which operand becomes a constant or which word is dead.
- *Patterns over the SSA program, counted by the compiler itself.* Exact where the chosen count is an estimate. Not chosen: selection and slot assignment would read forms as data, a rewrite of both whose only consumer is the search. The first version's second verdict says whether the estimate is good enough.
- *E-graphs or anti-unification to find patterns that differ in form* (the research record, sections 2.2 and 2.3). Not chosen: machinery for equalities that a small instruction set does not have.
- *A generated step and selection for every candidate*, so that many are measured. Not chosen: a generated handler that is worse than a written one gives a false no, the selection cannot be generated without the rewrite above, and with two families measured in a round, building is not what limits the work.
- *A table of step costs with a fitted cost of a dispatch.* Rejected: "The cost model" above.
- *The interpreter's text estimated before a row is built*, as a condition of choosing. Rejected: only a ten-row average exists, and the size report of the real build decides.
- *A learned selector, a genetic search or reinforcement learning.* Rejected: "On machine learning" above.
- *One objective weighted across platforms.* Rejected: it pools the figures of two boards, which section 16 forbids, and hides a board that loses.
- *Each family judged alone against the base.* Rejected: the table that is kept could hold two families that were never measured together.
- *Several looks at one held-out group.* Rejected: "One look for each held-out group" above.
- *Run records handed to the tool as files.* Rejected for anything a verdict cites: a valid record says nothing of where it came from.
- *Raw run counts summed over programs.* Rejected: the longest program chooses the set.
- *Acceptance on a host, on QEMU or on a count.* Rejected: section 16, "Host performance".
- *An instruction set for each board.* Rejected: one image runs on every board.
- *Fusion inside the runtime with the image unchanged* (tracker `paid_run_superinstructions`). A separate mechanism with its own item, and no candidate here. It removes dispatches and no placement; if it lands, every count is taken again.
- *A search of handler order for each board.* Outside this section: it changes no image, and it needs board runs in the thousands.

## Risks and open questions

- **The set is small.** A few tens of programs in two groups, the tuning group in a handful of clusters, make coarse left-out runs, and every look uses up a held-out group. The third verdict measures whether the set is enough.
- **Benchmarks are not products.** A program of the set counts the same as any other; none stands for a class of firmware. The workloads of tier 5 are the nearest, and they are few.
- **The compiler moves.** A ranking is outdated by each pass. The recount and the wait for overlapping passes bound the damage; they do not remove it.
- **Layouts that disagree.** Where the layouts of a board disagree about a gain, there is no verdict, and the record says inconclusive.

One question is the owner's (tracker `instruction_search`), **what a row must earn**, because it trades speed against flash:

- (a) A family's gain on the held-out group, on at least one board, is at least 1% of cycles for each of its rows, and searched rows take at most 4 KiB of interpreter text on any device target: 9 rows under tail calls at the measured average of 432 bytes, 20 under `switch`. Recommended: the prior art puts most of the gain in the first few rows, and text is the M55's scarcest resource under tail calls.
- (b) 0.5% a row and 8 KiB: more rows for less gain each.
- (c) 2% a row and 2 KiB: only the strongest one or two families pass.

For scale, on the programs they were chosen on and with all ten rows in the build: on the p620 host under tail calls the prototype's five compare-and-branch rows remove 3.7% of instructions and its add-constant row 1.8%. No board figure exists.
