# 26 Instruction search

Decisions every reader needs:

- **The search writes a report and nothing else.** `tools/isa-search` ranks short instruction patterns that may be worth making one instruction, so that a person need not find them by reading profiles. A wrong report wastes that person's time. An instruction enters the table only as section 9, "Instructions that a sequence already gives", says: its own design text, its facts in `spec/isa`, review, the gate and a board's measurement.
- **A pattern is a short run of the code the compiler emits:** two or three consecutive instructions that share slots. One notion covers a test fused with its branch, a constant taken into an instruction and a result written where it is wanted, because the compiler emits each of them as instructions of their own.
- **Rows are independent.** Each row says how often its pattern runs and what it could remove at most. Rows overlap and are never added up. The search chooses no set.
- **Counts rank and boards accept.** A count orders what a person looks at first. It accepts nothing and says nothing about a platform.
- **The benchmark set's rule is the rule.** The search counts tuning programs only, and an instruction family built from a report is judged as every change is, by both groups' means (`bench/README.md`, "Tuning and held-out programs").
- **No learned selector.** Counting is the known method and is enough for a few tens of programs.

## Context and requirements

**How instructions are found without it.** A person reads the counts of executed steps, builds a prototype and measures it. The study behind section 9, "Compare and branch, add a constant" (`records:measurements/2026-12-21-more-work-per-step.md@12187e4`, eight programs), counted each started step in a scratch build and read the counts against the code by hand. Moves and constant loads were 40.4% of the executed steps. Its prototype removes 28.7% of the steps and 13.8% to 16.2% of the p620 host's instructions, by dispatch strategy. No board has run it.

**What others found** (`records:research/2026-12-22-automated-instruction-set-design.md@654da5f`), and what this section takes from it:

- Instructions have been chosen from counts of sample programs since 1988 [V16], and the first few carry the gain: 50 are about as fast as 200 [V19]. The report is short.
- Steps saved are not speed, and more fused instructions can lose speed [V19], [V20]. A count never accepts.
- A choice judged on the programs it was made on overstates its gain, by 1.4 to 4 times where measured [V18], [V21]. The benchmark set's two groups answer this.
- With few programs, how often a sequence occurs in the code predicts unseen programs better than how often it runs, and long sequences recur rarely elsewhere [V17], [V18]. A row gives both counts, and a pattern has at most three instructions.

**The compiler competes with instructions.** In the hand study the compiler's own rule, a value written where its one move would put it, takes no opcode and removes 2.7% of the steps. Work removed at compile time comes before fetch and dispatch (section 16), and every pass the compiler gains changes the counts.

**Requirements.** The report shows what a person found by hand and what to look at next, and does not fool its reader about either.

## Overview

**A pattern** is two or three consecutive instructions of one function, each of which shares a slot with another of them. None but the first is a branch target, and none but the last transfers control, so every entry runs all of it. Its name is its opcodes in order with the slots renamed in order of first appearance. The name therefore says which operand reads an earlier result and which two instructions read the same slot, and it does not depend on slot numbers or on the values of constants. The loop test `i < 8` is a constant load, a less-than that reads it and a branch that reads the comparison. Two loads of fields of one object are a pattern. Two unrelated moves are not.

**A row** of the report is one pattern, with:

- its *share*: how often it starts, over the program's instruction starts, as a mean over the tuning programs. A program without the pattern counts as zero. Every program weighs the same, since a share is a mean of shares and never a sum of counts;
- what it could remove at most: its length less one for each time it starts, where a start that overlaps an earlier one that counts does not count, since one instruction cannot stand in place of both. That is a bound: a word written inside the pattern may be read afterwards, and then its instruction stays;
- the share of the code's instructions that it holds;
- the number of program families that hold it, and its share with the family that contributes most left out. A row that falls out of the report without that family is marked as resting on one family;
- how many of its instructions are moves and constant loads. Slot assignment and constant placement in the compiler may remove those with no opcode, and the reader weighs that first;
- the least and greatest constant seen where a constant load is a member, and one place where the pattern occurs, by program and PC.

Rows are ordered by what they could remove, and the report holds a stated number of them. Its head names the commit, the compiler's switches, the programs counted with the starts of each, and any program that could not be counted.

**The recount is the compiler's.** A pair and the triple that holds it are two rows, and the search does not work out what a set of rows would save together. A person builds one instruction family at a time under an off switch (section 9). The search is then run with the switch on, and counts the code the compiler emits with the instruction in it. The fall in a program's starts between the two runs is what the family removes in fact, and it stands beside the bound that the family's rows gave.

**What the search does not find:** anything that is not a run of consecutive instructions joined by slots. Steps that need not run at all are section 27's. That leaves out a compiler pass, moves of unrelated values, a check moved from each step to admission and a sequence spread over a call.

**From a report to an instruction.** A person reads the report and decides what is worth a row's complexity. That person writes the proposal down before anything is built: its patterns and the report they came from. From there the instruction family takes section 9's path with nothing shortened. Its switch is compared off and on, and both images run on the build that holds the rows, so the layout of the interpreter's code is the same on both sides. The record of the comparison gives the tuning and the held-out means side by side, and a gain on the tuning group alone is named so (`bench/README.md`). A board's figure counts for that board (section 16, "Own figures and shared figures").

In this section a *program family* is the benchmark set's: programs that share an algorithm or a source, kept in one group. An *instruction family* is section 9's: the rows that one switch of the compiler selects.

## Invariants

| Invariant | Why it holds | What would break it | How it is checked |
|---|---|---|---|
| Nothing that an image or a build depends on changes | The tool writes one report outside the tree, and no build step reads it | A build step or a generator that reads the report | Review |
| No held-out program is counted | The tool takes its programs from the benchmark set's one table and refuses any other name | A second list of programs in the tool | Test 5 |
| A count is of the code that ran | The runner writes each instruction as it decoded it, beside its starts, in the run that counted it | Instructions decoded from one image and counts taken from another | Tests 6 and 7 |

## Interfaces

`tools/isa-search` is in Ruby, the language of reports and harnesses. Its one job is to rank patterns over the tuning group. It times nothing. It is run by hand, and its tests run in the gate. The same tree gives the same report, byte for byte.

| Input | From |
|---|---|
| The tuning programs, their program families, and each program's image, work and check value | The table of `bench/README.md` and the benchmark harness, through the code that `bench/run.rb` uses |
| The instructions of an image's code with their starts | A counting build of the benchmark runner in the host test build. It counts with the interpreter's own counter of instruction starts and writes, when the program has ended, one line for each instruction: its PC, its opcode, its operands and its starts. The harness keeps them only when the result is the check value and the starts add up to the steps of the run |
| Which operand of an opcode is a slot read, a slot written or a branch delta | The checked model of `spec/isa`, through the reader that `tools/gen` uses. The tool has no instruction table of its own |

The counting build is the one thing built for the search. The runner's timing builds carry no counter and do not change, and neither does the compiler. The listing is not an input, since section 17 keeps it for readers. The report goes to the records repository.

## Failure handling

The tool stops, says what is wrong and writes no report when a named program is not a tuning program, when a line of the runner's output is malformed or names an opcode the model lacks, or when a run fails its check. A listed tuning program that is not ported is named in the report's head as not counted; one that is ported and does not run stops the tool, since every ported program runs. What was not measured is reported as such, never as zero.

There is no concurrency.

## Security

The tool is on no trust boundary. It reads what this tree's test runner writes, in the tool's own invocation, about this tree's tuning programs, so it parses no untrusted input, and nothing reads its report but a person. Whether a pattern is safe, encodable or cheap to admit is the judgment of whoever writes the row, under the rules that make every instruction safe against a hostile image.

## Verification

Tests 1 to 6 use small hand-made inputs. Each test has a seeded failure it must catch.

| # | Case | Passes when | Seeded failure |
|---|---|---|---|
| 1 | The loop test `i < 8` with a back edge to its first instruction; the same three instructions with a branch target on the second | The first is one occurrence of the triple; the second is none | Branch targets ignored: the second is counted |
| 2 | Two sequences of the same opcodes, the later instruction reading the earlier one's result in one and an unrelated slot in the other | Only the first is a pattern | Patterns named by opcodes alone: one row holds both |
| 3 | The same work repeated ten times in one program | The order of the rows does not change | Raw counts summed across programs |
| 4 | A pattern that one program family alone holds | The row is marked as resting on one family | The column taken over all families |
| 5 | A held-out program's name; a name in no group | The tool stops before it builds anything | The group not read |
| 6 | A malformed line; a run whose check value is wrong | The tool stops and names the program | Lines taken as they come |
| 7 | A counting program of section 9 through the counting runner and the tool | The rows hold its known sequences with their known starts | A reader that takes a trailing unit for an instruction |

**The method's test** is run on rows that exist, with the compare-and-branch and add-constant switches. What counts as yes is fixed before the run.

- *Does counting show what was found by hand?* Yes when, with both switches off, each of the two instruction families has a pattern among the first ten rows. The families were known when the notion of a pattern was written, so a yes shows only that the report surfaces what a person recognizes.
- *How loose is the bound?* For each switch, the fall in starts when it is turned on, beside the bound of the family's largest row. This is recorded, with no threshold.

The rows that belong to neither family are what counting suggests next. A no, or a loose bound, is a fact about one compiler and one set of programs, and a change to the notion of a pattern made after the answer is a new claim with a test of its own.

## Costs

A run takes one build and one counted run of each tuning program for each setting of the switches: minutes on a host. The compiler, the runtime and the timing builds pay nothing.

## Alternatives considered

- *Independent rows of short consecutive runs, named by their opcodes and shared slots*, chosen: it is what the hand study read, and it needs no rule for which of two overlapping patterns wins.
- *A chosen set*: a greedy choice that replaces each pattern picked and counts again. Not chosen: it must decide what a replacement consumes, and the compiler's switch gives the true recount for the family that is built.
- *A candidate instruction for each pattern*, with a proof that the words between its members are dead and with operand roles that the table admits. Not chosen: these guard the meaning and the admission of an instruction, which the search does not define and a report cannot weaken.
- *An acceptance procedure of the search's own*: a build for each table, several layouts of each, a held-out group used once. Rejected: section 9 and the benchmark set say how a family is judged, and rows that a tool found get the same rule as rows that a person found.
- *Patterns over the SSA program, counted by the compiler.* Exact where this count is a bound. Not chosen: selection and slot assignment would read patterns as data, a rewrite of both for one consumer.
- *A learned selector, a genetic search or reinforcement learning*, which the owner's question asked about. Rejected at this size: the data is a few tens of programs, since the steps of one program are not independent samples; the patterns are few enough to count each one; a limited search of prior art found no work that chooses a bytecode's instructions this way; and what limits the work is a board run and a review for each row.

## Risks and open questions

- **The count is a bound, and rows overlap.** A reader who adds rows up, or takes a bound for a saving, is misled. The report says both on its face.
- **The set is small, and its programs are benchmarks,** not firmware.
- **The compiler moves.** A report is of one compiler and is taken again after a pass lands.

**What a searched row must earn**, in gain for each row and in interpreter text for all of them, trades speed against flash and is the owner's. It is asked when a pattern from a report is first proposed as an instruction family, with that report's figures. The search needs no answer, since it builds no row (tracker `instruction_search`).
