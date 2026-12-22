# 26 Instruction search

Decisions every reader needs:

- **The search proposes and a board decides.** It ranks candidate instructions over the tuning programs of the benchmark set. A row enters the table only as section 9, "Instructions that a sequence already gives", says: with its own design text, its rows in `spec/isa`, review, the gate, and a board's measurement.
- **A candidate is a sequence the compiler emits, run as one step.** A *form* is a short chain of existing instructions inside a straight run, joined by the words one writes and a later one reads, with a row whose every column holds a value that some existing row has. Its meaning is its sequence's. What it does, where it faults, that it has one price and no stop inside it, how admission judges it and how it is tested all follow from rows that exist. The search decides nothing about memory safety or fuel.
- **One notion covers operand forms and fusions.** The compiler emits each placement of an operand as an instruction of its own, a move or a constant load. A constant held in the instruction word, a result written where it is wanted and a test joined with its branch are therefore all chains in emitted code, and need no rule each.
- **What has no such description is not a candidate.** A check made once instead of at every step, a new kind of operand, another instruction word: the search counts what it can of these, lists them for a person and builds nothing.
- **Counts rank and boards accept.** A family is ranked by the share of steps it removes, every program counting the same, and chosen with each cluster of related programs left out in turn. It is accepted on the cycles of the held-out programs on a board. A figure counts only for the platform that measured it.
- **No learned selector.** A greedy choice with a recount after each choice suffices for a few dozen candidates and a few tens of programs. A fitted figure may enter in one place, a cost per dispatch for each platform, and only where counting steps is shown to rank wrongly.
- **The first version builds no instruction.** It counts with the compare-and-branch and add-constant rows withheld and gives four verdicts, among them whether it finds those rows and whether their gain carries over to the held-out programs on a board. A stated result ends the work.

## Context and evidence

**How instructions are found without it.** A person reads the counts of executed steps, builds a prototype and measures it. The study behind section 9, "Compare and branch, add a constant" (`records:measurements/2026-12-21-more-work-per-step.md@12187e4`, eight programs) found `MOV` at 26.6% of executed steps, `LI` at 13.8%, `JNZ` at 9.7% and `JMP` at 5.7%, and a prototype of ten opcodes that removes 28.7% of the steps (1.3% on list, 45.9% on permute) and 13.8% to 16.2% of the p620 host's instructions, by dispatch strategy. No board has run them.

**What others found** (`records:research/2026-12-22-automated-instruction-set-design.md@654da5f`):

| Finding | Source | What this section takes from it |
|---|---|---|
| Instructions have been chosen from counts of sample programs since 1988, by a greedy count. No work was found that uses a learned selector, and none in which a verifier admits the chosen instructions from an untrusted image. | [V16], [V19] | The method is the known one. The part with no precedent, admission, is the part this section keeps out of the search's hands. |
| The first few instructions carry the gain: over 90% of the saving from the first 41; 8 sequences give a third of what 2,048 give; 50 do as well as 200. | [V16], [V17], [V19] | A small budget, and a stop at the first family that does not pay. |
| Steps saved are not speed. Going from 200 to 2,000 fused instructions doubled the steps saved and lost speed. Here, 28.7% fewer steps are 13.8% to 16.2% fewer host instructions. | [V19], [V20] | Counts rank. Cycles on a board accept. |
| Choosing on the programs that are then tested overstates the gain by 1.4 to 4 times. | [V18], [V21] | A held-out group, and the gains on both groups reported side by side. |
| With few programs the general choice wins: counts of occurrences in the code and short sequences do better on unseen programs than run counts and long sequences, and the two kinds of count together do best. | [V17], [V18] | A score from both counts, clusters left out in turn, short chains. |
| Better operand forms save more than fusion, and removing work saves more than removing a dispatch. | [V16], [V20] | Chains that include placement instructions, not pairs of neighbors. |
| The layout of the interpreter's code alone moves the result: a frequency order of handlers between 8.5% better and 15.6% worse. Here, ten opcodes that no image uses moved the p620 host's cycles under computed goto by 6.7%, and by 13% on one program. | [V21] | The effect of using a row is measured inside one build. |
| A greedy choice that recounts is close to the best set for its objective, and an exact choice gives the same set in almost every case. | [V16], [V22] | No heavier search. |

**The compiler competes with instructions.** In the same study a change of the compiler alone, a value written where its one move would put it, takes no opcode and removes 2.7% of the steps, 12.4% on queens. List gains 1.3% from all ten opcodes: its steps are chains of moves and jumps that better layout of blocks and sharing of slots would remove. Every pass the compiler gains changes the counts.

**What a step costs on a board.** On the Alif DevKit's M55 one step of a three-instruction loop takes 35 to 48 cycles and 27 to 33 instructions, with 1.7 to 4.3 mispredicted branches, by strategy and charging mode (`records:measurements/2026-12-21-alif-devkit-measurements.md@4624eb0`). Most of a plain step there is its fixed cost, so a removed step is expected to be worth about a whole step. One loop ranks nothing for real programs. On the p620 host the instructions saved per step removed differ by rule, from 0.33 for the add-constant row to 1.08 for a load of two fields, in percent of instructions per percent of steps under tail calls.

**What a row costs.** The ten rows of the prototype add 432 bytes each to the M55's interpreter under tail calls, 263 under computed goto and 196 under `switch`. The whole engine has 64 KiB (section 16, "Flash").

## What the search rests on

Each of these exists apart from the search, and the search adds to none of them.

- **A row's columns say everything admission and fuel need.** Admission and the charge read the columns of `spec/isa` and name no opcode, and one generator gives the runtime and the compiler their tables (section 9, "Operands and prices").
- **One definition of each step** serves the three dispatch strategies, reads its operands through the one operand reader and follows references through the one resolver (sections 6 and 9).
- **The compiler selects** the rows of each family by a rule of its own in the one selection of section 8, under an off switch that emits the sequence instead.
- **Counts.** The host test build counts each started step at its PC (section 9, "Block fuel charging"), and `smlmc build --listing` gives the instruction at each PC (section 17).
- **Timing.** `bench/run.rb` times the set on a host and has a layout probe, a second build that links the same objects at other addresses (`bench/README.md`); each board's suite runs the set on that board.
- **Acceptance.** Section 9 states when a row that a sequence already gives stays in the table, and section 16 which figures are a board's own.

Nothing finds or ranks candidates: every candidate comes from a person reading counts.

## Forms and families

**A form** is a candidate instruction. It has three parts.

- *A sequence*: instructions of one straight run, with no branch target, call or stop between them, in the order the compiler emits them. Each after the first reads a word that an earlier one wrote, or repeats the first on the neighboring slots. At most two of them do work, because short sequences carry over to unseen programs and long ones do not [V17], [V18]; the others are *placement instructions*, which only put a word where a row reads it: a move or a constant load. No instruction between them reads or writes a word of the chain.
- *A binding*: each word the sequence reads from outside it, and each word it writes that something reads afterwards, is an operand of the form, in field A, in field B or in the one trailing kind. A constant that the sequence loads may become an immediate or the trailing constant. An operand that has one value in every counted place may be fixed in the opcode.
- *Dead words*: every other word the sequence writes is read by nothing after it. Liveness is computed from the code and from the slots each row's columns say it reads and writes.

Two places in the code are the same form when their sequences and bindings agree; slot numbers and the values of constants are the form's parameters. The range of an immediate is the widest that `spec/isa`'s constraints allow in its field.

**The row is derived, not declared.** The role of each field is the role whose slots read and written cover what the bound constituents read and write through it. The trailing kind is the one constituent operand bound there. The flow is the last constituent's, and whether it faults is whether any constituent does. The pricing kind is the table's, or that of the one constituent that has another. A form adds no column value, so admission, the charge, block charging, the encoder, the decoder, the assembler and the disassembler handle its row with no change.

**Its meaning is its sequence's.** The step reads every source, computes what the constituents compute in their order, passing each intermediate word as a value and never through a slot, and then faults or writes every destination. That rule gives an outcome for every operand value and every overlap of operands that admission admits, as every instruction must have (section 9, "Execution contract"). Where the operand slots overlap only as the binding states, the step leaves the process as the sequence does, except for the dead words, the fuel and the places a process can stop, and the compiler emits the form only there. Under any other overlap, which the compiler never emits and an image may hold, the rule above is the contract.

**A form is admissible** when all of these hold. Each is read from the columns.

| Condition | Why |
|---|---|
| Every field has a role that an existing row has, the row has at most one trailing kind of an existing kind, and it passes every constraint of `spec/isa` unchanged | Admission gains no rule, so what a hostile image can do is what the existing rules already bound |
| Only the last constituent has a flow other than sequential, and no constituent is a collection point, an intake, resumable or priced by the state of the process | One step with a step boundary before it and none inside it; block charging follows from the columns |
| At most one constituent can fault | Every fault of the step is that constituent's, so the one source construct of the instruction is the right one for it (section 9), and the step faults before it writes |
| The prices of the sequence sum to at most `MAXSTEP`, and at most one constituent has a pricing kind other than the table's | A price no higher than the sequence's exists within the bound, computed by the one price function; the pricing rule then sets it from the boards' cycle tables (section 16) |

Exact fuel needs no condition of its own. A form is a row with a fixed price, paid before the step runs, so nothing the search proposes can run unpaid. The off switch that section 9 requires exists by construction: with it off the compiler emits the sequence.

**A family** is the forms whose sequences differ only in which row stands at a position, among rows whose columns are equal. The compiler would select them by one rule, so they are judged as one (section 9). A family's rows are its forms that remove more than the floor ("Counting" below); the others stay sequences.

**A listed form** is a chain that fails the first or the third condition; one that fails the second or the fourth is no form. A listed form is counted like any form and reported with the column value, the constraint or the second fault that stands in its way: an element load with its index in a slot of its own lacks a third field, and a load of two fields has two faults to attribute. It is evidence for a person who may bring a new operand role to section 9. The search never proposes its row. The tool changes no constraint: the prototype's rows went in by dropping three, and a form that needs that is listed with their names.

**What a form cannot say.** None of these is found by the search, whatever the counts:

- a check made once at admission instead of at every step (a field's index, the start map, the object memory). It changes what admission proves, and is a decision of sections 6, 9 and 10;
- a new operand role, trailing kind, pricing kind or flow, or a third field. Counted as a listed form where the chain exists in emitted code, never built;
- a change to the instruction word, the prefix, the decoding, the order of handlers or where the code sits in memory;
- a chain across a branch target, a call or a stop; a loop as one instruction (section 22); a switch as a table of targets;
- a form that needs a fact the compiler has and admission lacks: a known shape, a reference that is not null, the type of a slot;
- the value a slot holds at run time. The counts see operands written in the code only;
- a compiler pass. The search sees the steps a pass would remove and cannot weigh the pass.

## The objective

**One table, judged board by board.** One instruction set serves every board and host, so a family is in the table or it is not. Its gain is measured on each board apart and never weighted into one figure across boards (section 16, "Own figures and shared figures").

**Gain.** A *configuration* is a platform, its configuration in section 16's sense and a dispatch strategy. The gain of a family on a program in a configuration is the share of cycles per unit of work it removes: the program compiled with the family's switch off and on, both images run by one build of the interpreter. The gain on a group is one less the geometric mean of the programs' ratios, so each program counts the same however long it runs.

**Layout.** Adding a row moves the interpreter's code, and that alone changes cycles. Three things keep it apart from the row's effect.

- *Use is measured inside one build.* Both images run on the same interpreter at the same addresses, each image placed alike, so the gain above has no layout of the interpreter in it.
- *Presence is measured apart.* What the rows cost a program that uses none is the build that holds them against the build that does not, both running the images built with the switch off, each at every variant of the layout probe, compared by their medians.
- *The layout band* of a configuration is the spread of one build's results across those variants, taken on the base build for each program before a family is judged. A difference inside the band is reported as no difference.

A family's gain on a board is its gain in use, less its presence cost where that lies outside the band.

**Acceptance** is section 9's rule, taken on the held-out group under each board's default configuration, its default strategy and its default for block charging: faster on at least one measured board and slower on none, where faster and slower mean outside the band. The least gain a row must bring is the owner's figure (the open question); where none is set, section 9's rule alone accepts.

| Question | Answer |
|---|---|
| The other strategies | Measured and reported; only the default decides. A platform's default is then chosen again by its own rule (section 9), because a table with fewer dispatches can change which strategy is fastest. |
| Hosts | Each release host platform is measured the same way. A host gain accepts nothing. A host that is slower outside its band sends the family to the owner with both figures (section 16, "Host performance"). |
| One program slower | A program of either group that is slower outside the band on a board's default configuration is named in the proposal and holds the family until the cause is known. An effect of layout leaves with another layout; a real one is the owner's to accept. |
| The size of an image | Reported, never traded: a form's instruction is never longer than its sequence. |
| The size of the interpreter | The budget that binds. The text that searched rows may take on a device target is the owner's figure (the open question), read from the size report of the build that holds the family. The search stops choosing when the next family's rows, at the measured bytes a row, would pass it. |
| Opcode values | They are not what limits a round; operand bits are, which is why a form must fit the existing columns. A row takes its value from the range that section 9 gives its family when it lands. |
| Fuel | The search proposes and scores no price. A row has a working price until its board record, as section 9 says. |

## Counting

**What is counted.** The steps a tuning program executes for one unit of its work, as the difference of two runs of different lengths under the host test build's counters, and the instructions in its code. A count of steps holds on every platform for a program whose path does not depend on its schedule, which is every single-process member. Each count names the image it came from, by digest, and the compiler and switches that built the image.

**The score of a family** on a program is the mean of two shares that its forms remove: of the program's executed steps, and of the instructions in its code. The second keeps one hot loop from choosing the set [V17]. Its score on a set of programs is the mean of the programs' scores. Gains are always stated in executed steps; the score only orders. A family below the *floor* is not chosen: half the least gain a row must bring (the open question; half a percent at the recommended figure), in executed steps of the tuning group.

**A recount after each choice.** When a family is chosen, its places in every tuning program are replaced and everything is counted again. Two forms that share an instruction cannot both claim it. Counts updated on the assumption that neighbors are independent chose fourteen instructions that were never used [V16].

**The count is an estimate, and its error is measured.** It is taken on emitted code. It sees what a rewrite of that code saves, not what selection gains by choosing before slots are assigned: a word never allocated, a branch whose arms are exchanged (section 8). For every family the compiler selects, the estimate made with that family's rows withheld is compared with the compiler's own count with the switch on, and each round's record states the error. A difference between two families counts only beyond it.

**Not chasing what the compiler should remove.** Three rules.

- *Each count is of one compiler.* A ranking is a statement about the compiler that built the images. It is taken again when a pass lands, which costs minutes.
- *Two figures for each family.* Its gain is given as counted, and as the *dispatch-only figure*: what it would be if the compiler placed every operand at no cost, which leaves only the dispatches saved between instructions that do work. The second does not depend on how well the compiler places operands.
- *A family that lives on placement waits.* A proposal names, for each family whose gain is mostly placement instructions, the open tracker items for compiler changes that would remove the same instructions. The family is not built while one of them is open. This follows section 16's order: work removed at compile time comes before fetch and dispatch.

An accepted family is measured again at each board checkpoint, as section 9 requires, and one whose gain has fallen below what accepted it leaves the table by the rule that let it in.

## The cost model

**The count of steps is the model** until a board shows that it ranks wrongly. It has no fitted figure.

**Its test.** For every family that is built, on each board: each tuning program's counted share of steps against its measured gain. The model ranks well in a configuration when the order of the programs by the two agrees and the order of the families agrees. The record states the rank agreement.

**Where it ranks wrongly**, one table is added for that configuration, and only there: the cycles of one step of each row that carries the tuning programs' steps, about fifteen rows for 95% of them, each from one hand-assembled loop on that board with the code placed as the board places programs, and the same for each built form. The model stays linear. A program's predicted change in cycles is the change of each row's count times that row's step cost, and a form's step is predicted to cost its constituents' steps less one dispatch for each constituent after the first. The cost of a dispatch is the one fitted figure, taken from the built forms' measured steps. No program's cycles enter the fit, so the model's error can be read on every tuning program: the difference between the predicted and the measured gain of the built families. Every prediction is stated with that error.

**What the model may decide:** the order in which families are built and measured, and which are not worth building. **What it may never decide:** that a family is accepted or rejected once built, a price, a default strategy, or anything about a configuration other than its own. A configuration without a table has no prediction, and the report says not measured.

**Why no more than this.** A learned model of cycles needs measured blocks in the thousands for one core; a formula of a few terms reaches 17.2% mean error where the learned one reaches 9.5% on x86 (`records:research/2026-12-22-automated-instruction-set-design.md@654da5f`, section 2.4). No such data exists for these cores, and the search needs an order, not a cycle count.

## The search

Greedy over families: choose the family with the highest score, recount, and repeat until the best remaining family is below the floor or the text budget is reached. The rules of the prototype interact little: each alone removes steps that sum to 31.0%, and together they remove 28.7%, so a greedy choice loses little here.

**On machine learning.** It is not what this problem lacks at this size. The data is the tuning group, a few tens of programs: that many samples, however many million steps each runs, since the steps of one program are not independent. The candidates number in the dozens, few enough to count each one exactly. The published work that compares methods finds exact selection and greedy selection agreeing in almost every case [V22], and nothing found uses reinforcement learning, Bayesian optimization or a neural selector for this problem. What limits the work is a board run and a person's review for each row, and a search that needs thousands of measured candidates has none to spend. A fitted figure earns a place in one spot, the cost of a dispatch above, and only on evidence. Two neighbors of this problem are different and stay outside this section: the order of handlers for one board, which changes no image and for which a search by measurement has precedent [V21], and a person or a language model as a source of forms the grammar cannot say, which the same measurement judges at no cost to the design.

## Overfitting

**Groups and clusters.** The benchmark list gives each member a group, tuning or held-out, and a *cluster*: programs that share a source or a style, such as the small array programs of one suite. A cluster lies whole in one group.

**The tuning group** is all the search reads: counts, listings, the cost model's test and every choice.

**The held-out group judges and is never profiled.** No count of its steps, no listing and no share of its steps by instruction is taken, by the tool or by a person. Its only use is the acceptance run: cycles per unit of work with a family's switch off and on.

**Left out in turn.** The search runs once for each cluster of the tuning group, with that cluster left out. A family is proposed only if it is chosen in every one of those runs, so a family that one cluster alone pays for is not proposed. The *left-out share* is the mean, over the runs, of the steps removed on the left-out cluster by the set chosen without it. A round reports it beside the share that the set chosen on the whole group removes there; the gap is the overfitting the search can see by itself.

**Both groups on the board.** A look (below) measures the tuning group and the held-out group in the same run, and every report of an accepted or rejected family gives both gains. The gap is the overfitting that remains. When the held-out gain of a round's set is under half its tuning gain on every board measured, the ranking of that round is not trusted, and the next round waits for a larger tuning group.

**Looks.** A *look* is one acceptance run for one frozen proposal: the families, the configurations and the thresholds are committed to the records repository before the run. A round has one look. A held-out group serves four looks. Then its members join the tuning group, and the held-out group is filled again from programs that nobody has profiled, the next ones ported; while there are none, no look is taken. Each look can pass a family by chance; four keeps those chances few, and the prior art says the instruction set needs few rounds. Keeping a used group with a higher threshold was not chosen: no threshold undoes what the looks have told.

## From a proposal to an instruction

| Step | Who | What |
|---|---|---|
| The round's report | The tool | Families in order; for each, its forms with their derived rows and sequences, both gain figures, the left-out share, the runs that chose it, the code units and the interpreter text it is expected to cost; the listed forms with what stands in their way |
| The choice of what to build | A person | Reads the report, names the competing compiler items, and refuses what is not worth a row's complexity |
| The family's text in section 9 | A design agent and its review | Contract, costs, alternatives, as for every instruction |
| Rows, steps, admission samples, fixture, decoder check, fuzz entry | The normal work item | The rows at a working price, their switch off |
| Selection in the compiler | The normal work item | Under an off switch, with the differential suite both ways |
| The board record | The board suites | Prices by the pricing rule; the look; the family kept or removed |

**Nothing new is built automatically for measuring.** A row already gets its tables, encoder, decoder and admission from the generators. Its step and its selection are written once, by hand, in the tree's normal way, and what a board measures is that code at a working price, never a prototype that differs from it. Generating a step and a selection for every candidate was considered and is not chosen ("Alternatives considered").

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| No proposal weakens admission or fuel | A form's row has only column values that exist and passes `spec/isa` unchanged; the tool has no input that states a rule, a constraint or a price | A tool option that drops a constraint, as the prototype did by hand | The candidate rows are loaded as facts beside `isa.dl` and checked by its constraints; test 4 |
| No held-out program is read | The tool takes programs by name and reads each one's group from the benchmark list | A path to a count or a listing given directly | Test 6 |
| A count is of the code it is laid over | Counts and listing carry the digest of one image | Counts of one build laid over the listing of another | Test 7 |
| No form claims an instruction twice | Everything is counted again after each choice | Counts updated by subtraction | Test 2 |
| A figure names its platform | Every measured figure carries its configuration, and no column of a report joins two platforms | A mean across boards | Review of the report's form |
| The same inputs give the same report | One process, inputs read once, every order sorted | Iteration in an order the host chooses | The test suite runs the tool twice and compares bytes |

## Interfaces and place

**The tool** is `tools/isa-search`, in Ruby, the language of harnesses and reports. It has one job: to rank forms over the tuning group. It times nothing, builds no firmware and writes nothing into the tree. It is run by hand, and its tests run in the gate; no build step runs it.

| Input | From |
|---|---|
| The rows and their columns | The checked model of `spec/isa`, through the reader that `tools/gen` uses. The tool has no instruction table of its own |
| A tuning program's code | The listing of `smlmc build --listing` |
| Its executed steps | The host test build's counters, for two run lengths |
| Groups and clusters | `bench/README.md`, the one list of the set, in a form the harness reads as it reads each member's unit of work |
| Step costs for a configuration, where a table exists | The records repository |

Its output is a report, readable and machine-readable, in a directory outside the tree, kept in the records repository with the counts it read. The compiler does not change for the search. The one fit, if a table is ever added, is least squares with Ruby's standard library.

## Failure handling

The tool stops, says what is wrong and writes no report when: a named program is in the held-out group or in no group; a count's digest differs from its listing's; the run that gave a count faulted or failed its check; a listing holds an instruction that the table lacks; or `spec/isa` has a finding. A form whose row breaks a constraint is not a failure: it is a listed form. A prediction that cannot be made is shown as not measured, never as zero.

There is no concurrency. The tool is one process whose report is a function of its inputs.

## Security

- **The tool is on no trust boundary.** Its output is a report that no build step reads. A row reaches the table only in a commit that a person reviews.
- **A landed form against a hostile image.** Admission judges it by its columns, like every row. Its step reads operands through the one operand reader, so the slots it indexes are the slots admission kept in the frame, and follows references through the one resolver. It makes every test its constituents make: with at most one constituent that can fault, no test is shared or dropped.
- **A removed check is out of reach.** The grammar has no word for it, and a listed form is never built by this path.
- **Fuel.** A form has a fixed price paid before it runs. The search sets no price.
- **Inputs.** Listings and counts are files that the project's own tools write. They are parsed with bounds on every size and count, and names that come from a program reach the report through its one escaping funnel.

## Verification

Each passing case has a seeded failure that it must catch. The cases of tests 1 to 8 are fixed small listings and counts, hand-made.

| # | Test | Passes when | Seeded failure it catches |
|---|---|---|---|
| 1 | A loop that tests `i < 8` and adds 1, as the compiler emits it without the rows of section 9's family | The report holds compare with a constant and branch, and add a constant, each with the exact steps removed, the copy of the live operand among them | Chains taken as neighboring pairs only: the copy and the load are not counted |
| 2 | Two forms that share the comparison | After the first is chosen, the second's count has fallen, and the steps removed never exceed the steps present | The recount left out: the two counts sum past the steps present |
| 3 | A chain whose intermediate word is read after it, and one with a call between two constituents | Neither is a form | Liveness or the run's ends ignored: each is counted |
| 4 | A chain that needs a third slot field, one with two constituents that can fault, and one whose immediate would break `spec/isa`'s constraint on a shift | Each is a listed form that names what stands in its way | The candidate rows not checked by `spec/isa`: all three are proposed |
| 5 | A fixture in which one cluster alone executes a form heavily | The form is not proposed | The runs that leave a cluster out skipped: it is proposed |
| 6 | A held-out member named as input | The tool stops before it opens a file of that member | The group not read: the member is counted |
| 7 | Counts from another build of the same program | The tool stops, naming the two digests | The digest not compared: a report is written |
| 8 | A program whose run is made ten times longer | The order of the families does not change | Raw counts summed across programs: the long program's family moves first |
| 9 | For each family the compiler selects, its counting program of section 9, compiled with the switch off and counted | The estimate with the rows withheld equals the compiler's count with the switch on | A reader that skips an instruction carrying a prefix: the estimate differs |

Test 9 runs where the compiler's count exists, and its programs are small enough for the two to be equal; on whole programs the two may differ, and that difference is the error that "Counting" records.

## Costs

| What | Cost |
|---|---|
| A run of the tool | One pass over each tuning program's code for each choice, repeated for each cluster left out. Expected in minutes on a host; the first version records it |
| A round that ends in a proposal | A person's reading of one report; then, for each family built, its design text and two work items of about a day each |
| A look | Two builds of the interpreter for each board and strategy, each at the layout probe's variants, running both groups |
| A row that lands | Its interpreter text (196 to 432 bytes on the M55, by strategy), one opcode value, its rows and samples in `spec/isa`, and a rerun at each board checkpoint |
| The compiler | Nothing |

## The first version

It tests the method on rows that exist, so it builds nothing for a board and proposes no row.

**Inputs.** The tuning programs compiled with the compare-and-branch and add-constant switches off, which gives the sequence's image byte for byte (section 9); their listings and counts on a host; the table with those five rows withheld, the tool's one test input; the groups and clusters. For the last two verdicts, the board run that judges those two families, taken over both groups as "The objective" states.

**Verdicts.**

| # | Claim | Settled by |
|---|---|---|
| 1 | Both families are among the first five that the search ranks by left-out share | The tool's report |
| 2 | The estimate of each family's share of steps is within a quarter of the compiler's own count with the switch on, as a mean over the tuning group | The report against the compiler's counts |
| 3 | On each board measured, the two families' gain on the held-out group is at least half their gain on the tuning group | The first look |
| 4 | On each board measured, the counted share of steps orders the tuning programs as their measured gains do, with a rank correlation of at least 0.7 for each family | The same board run |

**Stopping rule.** One run of the tool and one look. The version ends when the four verdicts are in the tracker.

**Cost.** About 700 lines of Ruby and 300 of tests, in three work items of about a day each, and one short item for the look and its record: about four days of agent work. It needs no board time of its own beyond running the held-out group in a board run that is owed for the two families.

**What ends the idea.** Each of the first three deletes the tool's directory in the commit that records the verdict.

- Verdict 1 fails again after one correction of the grammar: the search misses what a person sees.
- Verdict 2 fails: the count on emitted code cannot be trusted. Its replacement, a compiler whose selection and slot assignment read forms as data so that the compiler itself counts, is a rewrite of both for one consumer.
- Verdict 3 fails on every board: gains found on the tuning group do not carry over, whoever finds them. The search waits for a larger set.
- After the two families, no admissible family is above the floor: there is nothing left for it to find. The list is recorded and no round follows; the tool stays, since counting again after a compiler pass costs minutes.

Verdict 4 failing ends nothing: it adds the table of step costs for that board.

## Alternatives considered

- *Chains in emitted code, with rows derived from existing columns*, chosen: one description gives the count, the admission and the test, and operand forms need no rules apart from fusions.
- *The most frequent neighboring pairs and triples*, the common method. Not chosen: the pairs of the measured programs are flat after two moves, a chain's members are not always neighbors, and a pair of opcodes says nothing about which operand becomes a constant.
- *Patterns over the SSA program, counted by the compiler itself.* Exact where the chosen count is an estimate. Not chosen: selection and slot assignment would read forms as data, a rewrite of both whose only consumer is the search. The first version's second verdict says whether the estimate is good enough.
- *E-graphs or anti-unification to find patterns that differ in form* (the research record, sections 2.2 and 2.3). Not chosen: machinery for equalities that a small instruction set does not have; families by equal columns give the parameters needed.
- *A generated step and selection for every candidate*, so that many are measured. Not chosen: a generated handler that is worse than a written one gives a false no, the selection cannot be generated without the rewrite above, and with two or three families measured in a round, building is not what limits the work.
- *A learned selector, a genetic search or reinforcement learning.* Rejected: "On machine learning" above.
- *A learned model of cycles.* Rejected: "Why no more than this" above.
- *One objective weighted across platforms.* Rejected: it pools the figures of two boards, which section 16 forbids, and hides a board that loses.
- *Raw run counts summed over programs.* Rejected: the longest program chooses the set.
- *Acceptance on a host, on QEMU or on the model.* Rejected: section 16, "Host performance".
- *An instruction set for each board.* Rejected: one image runs on every board.
- *Fusion inside the runtime with the image unchanged* (tracker `paid_run_superinstructions`). A separate mechanism with its own item, and no candidate here. It removes dispatches and no placement instruction; if it lands, the dispatch-only figure of each family is counted again.
- *A search of handler order for each board.* Outside this section: it changes no image, and it needs board runs in the thousands.

## Risks and open questions

- **The set is small.** A few tens of programs in two groups, the tuning group in a handful of clusters, make coarse left-out runs. The third verdict measures whether that is enough.
- **Benchmarks are not products.** A program of the set counts the same as any other; none stands for a class of firmware. The workloads of tier 5 are the nearest, and they are few.
- **The compiler moves.** A ranking is outdated by each pass. The two figures for each family and the rerun bound the damage; they do not remove it.
- **A band as wide as the gains.** On a configuration whose layout band exceeds a family's gain, there is no verdict, and the report says so.

One question is the owner's (tracker `instruction_search`), **what a row must earn**, because it trades speed against flash:

- (a) A family's gain on the held-out group, on at least one board, is at least 1% of cycles for each of its rows, and searched rows take at most 4 KiB of interpreter text on any device target: 9 rows under tail calls at the measured 432 bytes, 20 under `switch`. Recommended: the prior art puts most of the gain in the first few rows, and on the p620 host under tail calls the prototype's five compare-and-branch rows remove 7.3% of cycles and its add-constant row 4.6%, on the programs they were chosen on.
- (b) 0.5% a row and 8 KiB: more rows for less gain each.
- (c) 2% a row: only the strongest one or two families pass.
