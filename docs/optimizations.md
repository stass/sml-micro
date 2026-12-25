# Finding optimizations, and what each one gained

How to look for an optimization of the compiler or the interpreter, and every one that this tree holds with its measured gain. Nothing is measured for
this document: a figure is copied from a record or a commit, and some percentages are converted from ratios, and say so.

**Keeping it current.** A commit that adds, replaces or removes an optimization changes its row here in the same commit: what it does in plain words, the
figure, the best and the worst program, how it was found, the source. One that was built or measured and not kept gets a line in part 3 with the reason, in
words that can expire. A way of looking that is new gets a recipe in part 1. What is under way or planned is in the tracker (`docs/track/performance`), not
here.

**How to cite.** `file@commit` is a file of the records repository (`microml-records`, beside the checkout; `measurements/` unless a folder is named, dates left out where the name is plain). `tree abc1234` is a commit of the source tree.

**Words used below.**

* **Step**: one bytecode instruction executed by the interpreter.
* **Fuel**: the budget a step pays from, so that one program cannot hold the processor forever. A **turn** is how long a process runs before the scheduler chooses again.
* **Dispatch**: how the interpreter gets to the code of the next instruction. Three ways are built: a C `switch`, computed `goto`, and **tail calls** (one function for each instruction, each jumping to the next).
* **Alif**, **nRF54L15**, **RP2040**: three boards with Arm Cortex-M55, M33 and M0+ cores. A figure of one board says nothing about another.
* **Tuning programs**: benchmark programs that may be studied. **Held-out programs**: programs nobody looks at, run only to check that a gain carries over.
* **Placement** (layout): where code lands in memory. It can move timings by several percent with no change in the code.

# Part 1. How optimizations were found

## a. The limit study: which executed steps were needed

**Question.** Of all the steps a program ran, which did work that the result needed? What is the rest, and which of it could a compiler remove?

Source: `2026-12-23-limit-study.md@524845f`.

### Recipe

It works for any interpreter or compiler whose execution you can trace one instruction at a time.

1. **Pick the programs and freeze them.** 38 tuning programs, each at its smallest work count. Never a held-out program.
2. **Add one hook** in a counting build, called as each instruction starts. It sees the instruction, the registers or slots, the stack and the object memory.
   Keep it out of the normal build.
3. **Turn off what would confuse identity.** The heap was made large enough (128 MiB) that nothing is collected, so one reference always names one object.
4. **Number the values.** Each value gets a number, and equal numbers mean equal values:
   * a move keeps the number;
   * a pure operation (no side effect) on the same numbers gives the same number;
   * a load gives the number that was stored there.
5. **Walk the trace backward from what matters.** Branches, calls and the program's result are needed. Mark whatever fed them as needed, then whatever fed those.
   Everything else is dead. "Dead" is transitive: a sum that only feeds a dead sum is dead too.
6. **Put each step in exactly one class**, the first that fits in a fixed order, so the classes add up to 100%. Examples: dead; constant loaded again;
   test already settled; load of a value already held; move; jump; call and return; needed.
7. **Ask how near the earlier copy was** for a repeated value: in the same block, the same loop round, an earlier round, the caller, or elsewhere. Activations and
   loops are read from the code. The nearer, the easier for a compiler.
8. **Ask whether every execution came out so.** *Always* (every run of that instruction), *held* (all but the first of each loop entry), the same but with a call or a
   store in between, or only sometimes (*oracle*, meaning no compiler could know it). "Always" is a hint, not a proof.
9. **Weigh by cost.** Give each kind of step a price in cycles, multiply by its count, then scale the model to measured board cycles. Say how well the model fits.
10. **Rank and compare with the list of open work.** For each large class, name the mechanism that would remove it and look for an existing tracker item. Read the
    source lines that carry the class. "No item" is the new finding.

### How to check that it does not lie

* Equal value numbers must hold equal bits. Checked at every read and every result: 0 violations in 38 programs.
* Results and step counts must equal those of the ordinary counter.
* Work two small programs out by hand and compare each row with the listing. This caught three mistakes in the first version (a loop counter counted as constant, a
  stored `true` counted as settled by any other test of `true`, and a table read in an earlier pass counted as a value to keep).
* **Plant a fault:** switch off one pass the compiler already has and confirm the right class grows. With reuse of computed values off, steps rose 3.39 points, mostly
  as repeated values, and "needed" rose only 0.09.
* Report the model against measurement: Alif 0.92 to 1.09 of measured cycles for 34 of 35 programs (one program 0.58, unexplained). The nRF54L15 model is much weaker
  (down to 0.52).

### What it cannot see

* It gives **upper bounds**, not savings. Removing one class changes others (a value loaded once needs a slot, perhaps a move). Overlapping rows must not be added.
* A program that repeats work on the same data makes values look known that no compiler could know.
* It ranks steps that need not run. It does not see that two needed steps could be one instruction, or that one step is slow.
* It does not model instruction caches: each step costs the same wherever it lies.
* Message and bit-pattern steps are taken as needed.

### What it found

On the mean of 38 programs, **45.7% of steps (55.3% of modeled Alif cycles) fall in no class of waste**. The largest groups that no tracker item covered: fields the caller had
already loaded (4.3% of modeled Alif cycles), work done before the test that shows it is not needed (3.7%), a test whose outcome was already settled (2.3%), a new cell
made while one of the same shape is dead (1.7%), and words written that nothing reads (about 1.6%).

**Smallest useful form** (the study's recommendation): one hook, one file, six classes (dead; value already known; test settled; object tested again;
object that never leaves; constant loaded again), steps only, the ten source sites of each class, and a diff against the previous report. About 500 lines. Its weak
point: each memory instruction's meaning is written again in the tool, so a new one must make the tool stop, not be treated as unknown.

## b. Search for new instructions over runs of two or three steps

**Question.** Which short sequences of instructions are common enough to deserve one instruction?

Sources: tree `f4e96abb`, `docs/design/26-instruction-search.md`; `2026-12-22-instruction-search-first-report.md@6611bee`;
`2026-12-22-instruction-search-second-report.md@243d3e3`; background `research/2026-12-22-automated-instruction-set-design.md@654da5f`.

**Recipe.**

1. Count executed steps per instruction position in the tuning programs.
2. List runs of two or three neighboring instructions that share a slot (a slot is a numbered local variable). No branch may target the middle.
3. Rank by what could be removed at most. Give each program the same weight. Show how many program families hold the pattern, and its share without the largest one.
4. Before running it, write down what would count as finding something already known.
5. Read the top rows. Ask of each: could the compiler remove this with no new instruction?
6. Build a candidate on a trial interpreter, expected gain written first. Measure on two boards, then once on held-out programs.

**Checks.** Counts rank; only boards accept. A choice judged on the programs it was made on overstates its gain (1.4 to 4 times in published work), hence held-out.

**Cannot see.** Cycles; values that pass through the flow of a block rather than between neighbors (the second report counted those with extra scripts); long sequences.

**The trap: new rows cost programs that do not use them.** A "row" here is one instruction in the interpreter's table. With eight new rows and images that used none of
them, the nRF54L15 took **3.29% more cycles** on the mean (-5.1 to +11.2 by program). The best set gained 3.00% from its images and lost 3.17% from its rows: nothing.
The likely reason: the compiler builds the whole `switch` loop as one function of some 8,300 instructions and keeps more values on the stack
(`2026-12-22-instruction-search-second-report.md@243d3e3`). Later, moving rarely used steps out of that loop made unused rows free in the mean
(`2026-12-23-rows-under-switch.md@9213c5d`).

**Found here.** The report's rows showed an array and its index being copied side by side before element reads and writes: 4.44% of steps in the second report (`instruction-search-second-report@243d3e3`).
That led to element instructions that take the index from any slot (7.45% fewer cycles on the Alif, 13.75% on the nRF54L15, `2026-12-23-operand-forms.md@c4349ee`).

## c. Read the machine code of one step, split its cycles, measure with one part removed

**Question.** Where do the cycles inside one step go, and what is each part worth?

**Recipe.**

1. Disassemble the step on the real target. Count instructions and name each part: dispatch, operand decode, safety tests, fuel, the work itself.
2. Time the step on the board, or price it from small loops.
3. Build a throwaway version with **one** part removed or changed. Measure the whole set, not only the step.
4. Keep the change only if no program gets slower beyond what placement explains, and every check still exists.

**Checks.** Change one thing per experiment. Run two or more placements. Use a stand-in (the same code, moved) to learn how much of a change is mere placement.

**Cannot see.** Work that should not run at all (see a and d). Instruction counts are not cycles. A removed part may expose a cost somewhere else.

**Found here.**

* Fuel: stopping and entering the interpreter again every 32 units was the largest part (25% to 37% of host cycles, `2026-12-21-cost-of-fuel.md@ace6ca2`).
* Lean steps with no safety tests ran 2.04 times as fast on the Alif; most of the object test cost was the start-of-object map and range test, 11 cycles a field read
  (`2026-12-23-lean-steps.md@fe8ab38`).
* Writing the same tests shorter, with new element instructions: 5.85% fewer cycles on the Alif, 8.61% on the nRF54L15 under goto
  (`2026-12-23-cheaper-object-tests.md@250f118`).
* Code as bytes instead of 16-bit units: 1.280 times as fast on the Alif, 1.297 on the nRF54L15 (`2026-12-23-byte-form-against-the-baseline.md@d40a292`).

## d. Compare work, not time, with an optimizer of another kind (MLton)

**Question.** Does another compiler leave less work than ours in the same program?

Source: `2026-12-23-optimizer-against-mlton.md@703a87d`. MLton is a whole-program compiler for Standard ML that produces native code.

**Recipe.**

1. Compile the same sources with both. Give both the same library source where possible.
2. Define a unit of work that both have: calls, allocations, field and element accesses, tests, arithmetic. Count bounds and overflow tests and conversions apart.
3. Put a counter at each block of the other compiler's last internal form and multiply by what the block holds.
4. Rank programs and kinds by the ratio. Read the largest gaps in both forms.
5. Leave out one of the other compiler's passes at a time and see how much work returns. That prices each pass.

**Checks.** Two programs worked by hand; the counter gave the same numbers.

**Cannot see.** The other side's moves, spills and constants; what its C compiler does; step costs (a call and a load weigh alike). Some programs had to be rewritten.

**Found here.** Our work is 1.02 times MLton's (37 programs, 0.65 to 1.57). The best finding: we did not fold an operation whose result has only one possible value:
-2.01% steps, sha256 -17.5%. Copying a function for each function passed to it is worth more in MLton than all its other passes together; we already have it.

## e. Read other compilers' whole pass lists, with a verdict and a counted gain for each

**Question.** What do other optimizers do that we do not, and what would it be worth here?

Sources: `reviews/2026-12-23-mlton-optimizer-astra-max.md@c0fa5c7`, `reviews/2026-12-23-optimizers-otp-cp0-binaryen.md@633e06e`,
`reviews/2026-12-23-optimizers-art-r8.md@a1caa5b`, `reviews/2026-12-23-optimizers-flambda-ghc-mlkit.md` (not yet committed),
`2026-12-23-surplus-steps.md@ffa202c`.

**Recipe.**

1. Take the whole pass list from the other compiler's source, not from memory or a few famous passes.
2. For each pass give a verdict: already have it, cannot apply here (with the reason), or could apply.
3. For each that could apply, count on our programs, by a trial patch or by editing one program by hand.
4. Order by counted gain over cost.

**Checks.** Trial patches must give the same results as the base.

**Cannot see.** Gains only visible in cycles (most of these studies ran no board); ideas no compiler has.

**Found here.** The list in `surplus-steps` led to reusing values already computed: -3.13% steps, -2.75% Alif, -2.36% nRF54L15 (with one smaller change).
Android's optimizers led to lists stored as objects (-1.76% steps, needs a language decision). Others led to lists built front to back (-0.68%, boyer -7.2) and to
three small passes (-0.77% together). Those three are not yet built.

## f. Switch one of our own changes off, and measure what returns

**Question.** What is a pass of ours worth, and does it still pay?

Sources: `2026-12-23-limit-study.md@524845f`; `2026-12-22-inlining-and-code-on-boards.md@a7a4c60`; `2026-12-22-compare-branch-on-boards.md@bf4e36f`.

**Recipe.** Give every optional optimization an off switch. Build the programs with it on and off; compare steps, bytes and board cycles. Run the held-out group once,
after writing the pass or fail rule down.

**Checks.** With the switch off the images must be byte-identical to the old ones.

**Cannot see.** Gains that need two passes together. I found **no record of a sweep that leaves out each of our passes in turn to look for new work**. The switches were
used to judge changes as they landed, and once to test the limit study (a). The sweep would be a cheap experiment.

**Found here.** Inlining and functions-as-code, each judged alone and together (20.5% fewer Alif cycles together).

## g. Rewrite one program by hand before building the pass, cheapest refutation first

**Question.** Is this worth building at all?

**Recipe.**

1. Before any code, compute a ceiling from counts: the most the idea could remove. Drop it if the ceiling is too low.
2. Edit one program (or its listing) as the pass would, and count steps or time it.
3. Only then write a prototype, and only then the real pass.

**Cannot see.** The cost of the general pass: longer frames, moved values, code growth. A hand result can be far from the built one.

**Found here.**

* Loop rotation had a ceiling of 0.7% on five programs, so it was not built (`2026-12-20-loop-rotation-mac.md@90051b9`).
* A test made at the call, tried first: recursive -14.4%, permute -9.8% (`2026-12-23-cost-of-a-call.md@55452ab`). Built: -1.70% Alif on the mean, recursive -25.7%
  (`2026-12-23-first-test-at-the-call.md@99427b4`).
* By hand: a constant leaf object, binary-trees -10.9% steps (OTP review); a constant vector, math-cordic -10.6% (Android review); argument and result passed as
  fields, boyer -5.4% (Flambda review).

## h. Compare with other engines on the same programs

**Question.** Where is a program weak, and how far is the best interpreter ahead?

Sources: `2026-12-23-against-ocaml.md@b0db083`, `2026-12-22-interpreter-ceiling.md@37ea0aa`, `2026-12-23-engines-on-the-rp2040.md@276a350`.

**Recipe.** Run the same programs on other engines, on the same machine. Split the ratio into *number of steps* and *cost per step*. Compare also with the other engine
built by the same compiler, or the compiler gets the credit or the blame.

**Cannot see.** Why, without c. Engines differ in the checks they make and in preemption.

**Found here.** We take 0.91 of the cycles of OCaml's bytecode interpreter built by the same clang, with half the steps but each costing 1.76 times the cycles. So the
compiler is ahead and the step is behind. binary-trees (1.54) and md5 (1.30) are behind. On our boards a WebAssembly interpreter (Wasm3) was 2.46 and 2.16 times faster
on the Alif and nRF54L15 (four programs, 22 December).

## i. Judge rejected ideas again when their reason is gone

**Question.** Which "no" was true only under an old condition?

Source: `2026-12-23-limit-study.md@524845f`.

**Recipe.**

1. For each rejected idea, record *why* in words that can expire (which format, which dispatch, how many programs).
2. When one of those changes, list every idea that rested on it.
3. Name the cheapest new test for each.

The conditions that have gone: the 16-bit code form (long forms past slot 15, scarce opcodes), `switch` as the nRF54L15's default, and a set of only 5 to 23 programs
(now 38). The study lists nine ideas to test again.

**Found here.** An earlier rejected shape: bottom-tested loops (ceiling 0.7% on five programs). A different route to the same goal, writing the loop test after the
loop, later gave -2.40% steps (`tree ce65ac1f`).

## j. How a result is trusted

* **Tuning and held-out programs.** Judge a change on tuning programs; run held-out once, with the rule written first. Example: reuse of values gave -3.13% steps on
  tuning and -1.22% on held-out; one program carried much of it (`surplus-steps@ffa202c`).
* **Several placements of the code.** On the nRF54L15, programs whose images did not change still moved by -3.73 to +8.47% in one placement
  (`2026-12-22-ranges-and-loops.md@f66a337`). A single program's small difference there means nothing.
* **Check that the placement trick still moves the code.** With a profile-guided layout the padding used for placements stopped moving the interpreter
  (`2026-12-23-whole-set.md@7d92dad`).
* **Tell placement from a gain by the misses.** On the nRF54L15 put one pad before the interpreter and one after it, check that its address moved, and take five placements. Read the cache's own miss count
  beside the cycles: a change that is still there in the cycles less 7 for each miss is in the code, one that goes away is placement (`2026-12-24-goto-loop-in-ram.md@e4cf934`).
* **Never carry a figure from one platform to another.** One change lost 3.22% on the nRF54L15 and gained 2.65% on the Alif
  (`2026-12-22-object-fast-paths.md@16766b8`).
* **Model against measurement.** State how far a cycle model is from the boards (see a).
* **Planted faults.** Switch off a known pass, remove a bound, or write a wrong rule, and confirm the tool notices.
* **Load.** On a shared host, retired instruction counts repeat to four digits while cycles spread by 0.2% to 30% (tracker, `2026-12-21-host-bench-p620-counters.md@4a76cf9`).

# Part 2. What was applied, sorted by gain

**Read this first.** Gains were measured on different days against different baselines. **Do not add or multiply them.** Combined figures are listed separately below.

"Found by": a to j from Part 1. *counts* = reading plain counts of executed steps or host instructions. *plan* = a design or measurement planned in advance.

## A. Cycles on boards: share of cycles saved

Mean is the geometric mean over the tuning programs of that record (13 to 36 programs). "Best / worst" is by program; A = Alif, N = nRF54L15; + means slower.
Sorted by the larger of the Alif and nRF54L15 means; rows with neither are last.

| What it does | Where | Alif | nRF54L15 | RP2040 | Best program | Worst program | Found by | Source |
|---|---|---|---|---|---|---|---|---|
| Code stored as bytes, not 16-bit units | instruction, compiler | 21.9% (1.280x) | 22.9% (1.297x) | 1.33x with `switch`, 1.24x with goto | sha256, A 1.87x, N 1.90x | splay A 1.15x; grid N 1.158x | c | `byte-form-against-the-baseline@d40a292`; `programs-on-the-rp2040@05b8f3b`; tree e2efbf55. Percentages converted from the ratios |
| Small functions copied into callers; functions passed as values turned into direct code | compiler | 20.5% | 22.0% | not measured | life, A -63.1%, N -65.6% | tak A 0.0%; richards N +1.6% (+1.2% in its per-program table) | counts | `inlining-and-code-on-boards@a7a4c60`; tree 209aac6d |
| Interpreter's code laid out by a profile of real runs | interpreter build | 6.5% | 15.0% | 5.4%, all but the loop compiled for size (one layout) | permute N -21.5%; A -13.0% | A -1.4%; N -5.1% | c | `runtime-from-a-profile@a6bf4b6`; tree 87c56b41; RP2040 `code-in-ram-on-the-rp2040@4c6c9f0`: sha1 -7.7%, twenty-four -1.9% |
| Element reads and writes take the index from any slot; instructions for one-word elements | instruction, compiler | 7.45% | 13.75% | not measured | fannkuch, A -36.3%, N -50.9% | control-loop A +0.2%; charger N +1.5% | b | `operand-forms@c4349ee`; tree fdf55713 |
| No step tests for the long-operand prefix any more | interpreter | 11.2% (tail) | 6.0% (switch) | not measured | md5, A -17.8%, N -14.0% | splay A -6.1%; fannkuch N -2.8% | c | `dispatch@9fdcdde`; tree 9e767e3a |
| Compare-and-branch and add-a-constant as single instructions | instruction, compiler | 10.5% (branch 7.8, add 2.6) | 11.1% (branch 8.2, add 2.6) | not measured | tak, A -30.9%, N -30.3% | list, A -0.6%, N -0.9% | counts | `compare-branch-on-boards@bf4e36f`; tree d5208349, bab92c84, 3b87e396 |
| A step pays fuel with one subtraction and one branch | interpreter | 2.6% (tail) | 10.6% (switch) | not measured | not stated | richards A +0.3% | c | `cheaper-fuel-check@f7a1ea5`; tree 7553c5b6 |
| The computed-goto loop, holding the common steps alone, and its table run from RAM, away from the code cache | interpreter build | not applied there | 9.80% | not applied there | control-loop N -15.8% | astar N -2.8% | c | `goto-loop-in-ram-landed@1d0ec5a`; 9.8 KB of RAM, no more flash; a program's spread between placements 0.7% for 7.3% |
| Common cases of object lookup, allocation and tag test done inside the step | interpreter | 8.45% | 9.52% | not measured | not stated | not stated | c | `object-fast-paths@16766b8`; tree 626d81f6, e87467d3, 62c9293b (cumulative; the first alone lost 3.22% on N) |
| Object safety tests written shorter; instructions for two-word and byte elements | interpreter, instruction | 5.85% | 8.61% goto (7.53% in commit) | not measured | navier-stokes A -27.9%; oscillator N -43.7% | recursive, A +0.05%, N +3.6% | c | `cheaper-object-tests@250f118`; tree 22e6d582, 30422db5 |
| Computed goto made the default dispatch | interpreter build | not applicable (tail calls) | 8.0% | 10.3% (16.5% in another record) | crc32 N -14.2%; math-cordic RP2040 -32.4% | twenty-four N +1.9%; binary-trees RP2040 -4.4% | c, h | `goto-defaults-and-stop-bounds@62e9597` (ratios 0.920 and 0.897 converted); `programs-on-the-rp2040@05b8f3b`; tree eaf6407e |
| Tail calls made the Alif's default dispatch | interpreter build | 7.5% against switch | not changed | not available | all eight programs gained; per program not stated | not stated | plan | tree 47c4acfc; `boards-real-programs@eae9568` |
| Fuel charged by step only; the second copy of every step removed | interpreter | 2.1% | 7.4% | not measured | not stated | not stated | c | `one-way-of-charging@5cfa939`; tree 3d63df64 |
| Common element reads and writes done inside the step | interpreter | 7.32% | 4.13% | not measured | fannkuch A -21.3%; mpuz N -9.8% | charger A +0.33%; navier-stokes N +2.6% | c | `fast-paths-together@0e5f539`; tree 3f4f97a7 |
| Larger functions, and functions that loop, are copied into callers too (288 nodes for the copies of one, 128 for a loop) | compiler | 2.31% | 4.96% | not measured | richards, A -24.4%, N -24.8% | mpuz A +0.1%; charger N +5.9% (the same steps, so placement) | counts | `2026-12-24-inlining-after-held-constants@db76061`; tree "Inlining: a larger limit". Steps -2.16%, code +1.58%. The loops' part: steps -0.26%, Alif -0.2% |
| Elements of two bytes have loads and stores of their own, which extend the sign and add a constant to the index; so has a byte of a byte string at a known byte. The general element store left the one loop that some strategies run (N; switch not measured) to make room for them | instruction, compiler, interpreter | 3.29% with the next row (1.06% without the four light effects) | 4.43% with the next row (1.21%) | 5.11% with the next row (1.24%) | ripples, A -37.1%, N -52.4%, RP2040 -59.1% | list A +0.1%; math-cordic N +3.4%; fannkuch RP2040 +0.7% | c, g | `elements-of-two-bytes-and-counters@e5b7e78`; steps -1.60%. With that store left in the loop, programs without a new row took up to 4.5% more on N, 1.06% in the mean |
| A loop that ends where its counter equals its bound tests their order, so its test can be written last; the range of a loop's counter is known | compiler | in the row above | in the row above | in the row above | sparks, steps -12.0% | none longer | a, i | `elements-of-two-bytes-and-counters@e5b7e78`; steps -1.35% alone, held-out steps with the row above -3.63% (21 of 28 programs, the others not run) |
| A process that is alone goes on into its next turn without leaving the interpreter; the clock, the queues and the stop flag are looked at as before. Measured under the engine, one app | scheduler | 3.36% | 4.23% | 3.06% (12 programs, one placement) | recursive A -4.33%; frame-decoder N -6.80% (partly placement) | ethernet-udp A -2.29%; rows N -1.88% | c | `2026-12-24-turns-in-place@5d53ef7`; tree "Turns in place". Held-out, one mean: A -2.95%, N -3.83%. Two apps that both compute: A +0.34%, N -0.69% |
| Rarely used steps moved out of the switch loop | interpreter | not applicable | 3.06% (switch) | not measured | bounce N -8.1% | control-loop N +3.2% | b (the trap), c | `rows-under-switch@9213c5d`; tree 350eeb5d |
| A value the program already has is used again; a jump passing a known constant goes to its case | compiler | 2.75% | 2.36% | not measured | richards, A -10.9%, N -10.1% | A 0.0%; navier-stokes N +2.3% (placement) | e | `surplus-steps@ffa202c`; tree 133fa26a, aa9881ce |
| A node changed in place through a `ref` is an object of its own, held by one word (step counts: -1.69% over 41 programs; the means here take the 36 whose image did not change as 0 and were measured on the other 5) | compiler | 2.3% | 2.7% | not measured | towers, A -37.7%, N -56.9% | A 0.0%, 36 of 41 programs keep their image; rows N +12.1% (its collections fall when the page is full) | e | `node-objects-landed@9d19688` |
| An array's or a vector's length is read once, before the loop that asks for it on every pass, and not at all where it is constant | compiler | 2.60% | 1.52% | not measured | math-cordic A -17.9%; frame-decoder N -15.0% | binary-trees A +0.3%; sha1 N +9.4% (the same steps, so placement) | a, others | `2026-12-24-inlining-after-held-constants@db76061`; tree "Known lengths". Steps -0.68%, code -0.27%; held-out with the row on larger functions, one mean: steps -2.46%, code +3.21%. The step that reads a length costs 77 to 129 cycles on the Alif, which is part of the gain |
| A step pays before it reads its operands | interpreter | 2.59% (tail) | 0.69% tail; 0 switch | not measured | A -4.43%; towers N -4.73% | A -1.05%; N +7.86% | c | `pay-before-decode@c599925`; tree a6af539e |
| A constant that every pass of a loop loads is loaded once before the loop and held | compiler | 2.40% | 2.52% (six placements) | not measured | crc32, A -18.0%, N -18.9% | storage A 0.0%; life N +8.6% (the old image at that address as slow, so placement) | a, i | `sinking-beside-neighbors-and-constants-held@c217ff46`; tree "Loop constants: loaded before the loop". Steps -4.85%, code -0.64%; held-out with sinking, steps -8.22% |
| End of a turn and start of the next made cheaper | scheduler | 0.99% | 2.13% | not measured | A -1.13%; N -3.98% | A -0.76%; N +0.02% | c | `end-of-a-turn@bfcefe9`; tree 5639894d |
| Two or three neighboring fields of one object are read or written in one step, which tests the object once | instruction, compiler | 2.07% | 1.79% | 2.34% (6 programs) | towers, A -17.2%, N -16.3%, RP2040 -11.9% | permute N +6.0% (its code is the same, so placement) | b, i | `field-runs@3db8590`; tree c2d00404. The Alif's computed goto, not its default, is 5.1% slower |
| An arithmetic shift of a word is one machine instruction, not three; of 64 bits, a few fewer | interpreter | 0.07% (tail) | 2.02% goto; the 27 programs that run no such shift gain 1.71%, so most of it is the place of the code | not measured | control-loop A -1.6%; oscillator N -13.0% (place) | none slower on A; bounce N +3.7% (place) | g | `step-table-in-a-register@325567d` |
| Quotients and remainders by a power of two are a shift and an and | compiler | 1.82% | 2.01% (3.23% over the images it changed) | with the next two: fannkuch -3.8%, permute -6.7% | control-loop, A -35.9%, N -39.4% | A +0.1%; N none by its own code (an unchanged image +13.2%: placement) | g | `arithmetic-by-constants@d0b07e2`; tree "Known ranges: division by a power of two". Steps -0.68% |
| A load of a matched field, and other work that cannot fail, is done only on the paths that need it, beside a neighboring field that is loaded anyway; a branch to a jump goes where the jump goes | compiler | 0.72% | 1.78% (six placements) | not measured | math-cordic A -6.6%; twenty-four N -8.0% | todo A +1.0%; sensor-filter N +1.9% (the old image at that address as slow, so placement) | a | `sinking-beside-neighbors-and-constants-held@c217ff46`; tree "Sinking: all work that cannot fault". Steps -1.04%, code -0.44%; held-out steps -0.56% |
| Array kept beside its index; element written from its own slot | compiler | 1.70% | 1.23% | not measured | crypto, A -7.67%, N -5.73% | richards, A +1.0%, N +0.99% | b | `copies-and-constants@c9f356a`; tree fc8128d1, f5e26711 |
| A called function's first test is made at the call | compiler | 1.70% | not measured | not measured | recursive A -25.7% | none slower (A) | c | `first-test-at-the-call@99427b4`; tree cd2fc57e |
| Reading whole bytes from a byte string is one load after one range test | interpreter | 0.5% | 1.7% | not measured | ethernet-udp, A -9.6%, N -9.9% | frame-decoder N +3.5% | h | tree 28e67647 (commit). `window-load@a2c79fc` gives 11.2% and 11.5% for ethernet-udp on an earlier base |
| A small array or region object is made in one step | interpreter | 1.69% | 0.81% (noise) | not measured | storage A -26.8% | control-loop A +0.33%; mpuz N +1.5% | c | `small-allocations@fda815a`; tree 0b662b16 |
| A loop's test is written after the loop | compiler | 1.56% | 1.55% | not measured | A -8.07%; N -7.40% | A 0.00%; N +0.66% | i | `ranges-and-loops@f66a337`; tree ce65ac1f, 20533883 |
| The address of the table of steps is handed from step to step in a register | interpreter | 1.37% (tail) | not its default: 2.43% slower under tail calls, goto not touched | not available (no tail calls) | recursive A -3.8% | control-loop A +1.1%; charger N (tail) +8.2% | g | `step-table-in-a-register@325567d`; the stack bound follows the table through the arguments |
| A `ref` that only the object holding it is used through is stored in that object, not as an object of its own (step counts: -0.54% over 40 programs, held-out -0.95%; 33 of the 40 keep their image and count as 0) | compiler | 1.03% | 1.35% | not measured | rows, A -11.8%; astar, N -18.0% | none slower | g | `flat-refs@44c4994d`; tree 02d9419b |
| A read of 1, 2 or 4 whole bytes of a byte string in the heap or the image tests its owner as a field load does, with 32-bit numbers and no call; other reads go out of line | interpreter | 0.67% (35 programs) | 1.11% (31 programs) | not measured | ethernet-udp, A -6.5%, N -5.9% | A +0.04%; twenty-four N +1.6% (it has no such read: placement) | b, h | `bytes-of-packets@c37ea1b`; tree "Interpreter: a window load of whole bytes reads a near byte string in the step". Steps and bytes unchanged |
| Adding a small constant to a field of a cell (`r := !r + 1`) is one step, not a load, an addition and a store | instruction, compiler | 0.85% | 1.07% | not measured | permute A -8.8%, N -8.6% | astar A +0.6%; ethernet-udp N +0.5% | b | `added-field-landed@ce4bd77`; steps -0.79%, held-out steps -0.12%; 6 of 41 programs take it; 248 bytes of the loop's RAM on the nRF54L15, where the step gains only inside the loop (0.12% outside it) |
| What a `ref` holds is followed over joins and rounds of loops and not loaded again, and refs that no one line of the program made are told apart (steps -0.58%, code -0.19%; held-out steps -0.20%; 9 of 35 images change, -3.9% (Alif) and -2.7% (nRF54L15) over them) | compiler | 1.02% | not visible: -0.17%, with placement alone at -1.4% | not measured | bounce, A -19.7%, N -15.8%; queens, A -10.6% | binary-trees, A +0.3% (same image); charger, N +10.4% (same image) | a, g | `stores-forwarded@a6495f7` |
| Range checks and conversions that ranges prove needless are left out | compiler | 1.02% | 0.90% | not measured | ethernet-udp, A -12.5%, N -11.8% | A +0.01%; N +2.20% (within N's noise) | counts | `ranges-and-loops@f66a337`; tree 940a0359 |
| A product that cannot overflow is not tested; the high word of a 64-bit number is read where it lies | compiler | 0.16% | 0.57% over the 5 images it changed (+0.23% over all: placement) | not measured alone | control-loop, A -4.0%, N -4.3% | aes A +0.1%; N placement | g | `arithmetic-by-constants@d0b07e2`; tree "Known ranges: products that need no test". Steps -0.03% |
| A product by a constant, or one divided by a constant, takes its shortest form; a wide calculation of ints is made at int | compiler | 0.48% | 0.46% (1.62% over the images it changed) | not measured alone | control-loop, A -15.6%, N -16.2% | binary-trees A +0.3%; N placement | g | `arithmetic-by-constants@d0b07e2`; tree "Known ranges: scaling by constants". Steps -0.42% |
| Only code that no running program reaches stays in flash; the accessors of admitted code moved to RAM with the rest (done for memory: 29 KB more for programs) | RP2040 build | not applied there | not applied there | 0.1% | binary-trees -0.36% | richards, list 0.00% | c | tracker `rp2040_code_accessors_in_flash` |
| Code that neither a run of the engine nor an interrupt reaches, and constants that no running code names, stay in flash (done for memory, with the profile and code for size: 17 KB more for programs) | RP2040 build | not applied there | not applied there | with the profile's row | | | c | `code-in-ram-on-the-rp2040@4c6c9f0`. The 5.4% there is both changes against the build before them; against a build by the profile with all code in RAM, this one is 0.25% slower, and placement without the profile cost cycles (part 3) |

## B. Executed steps only: share of steps removed

Mean is over the programs stated. A step saved is not a cycle saved. Sorted by mean; rows with no mean are last.

| What it does | Where | Mean | Over | Best | Worst | Found by | Source |
|---|---|---|---|---|---|---|---|
| A value is put straight where its one move would take it | compiler | 9.7% | 8 programs | queens -18.6% | binary-trees 0.0% | counts | `moves-by-slot-assignment@65f1439`; tree 0ba2cf09 |
| A branch on a negated condition tests the condition itself | compiler | 6.70% | 5 programs | tak -19.57% | not stated | counts | `negated-branch-mac@da0cdc2`; tree e397b971. Host time: tak -18.8 to -21.6% |
| A field of a matched value is loaded only on the path that uses it | compiler | 3.1% | 19 programs | richards -17.2% | list +576 steps in 18 million | counts | `field-loads-at-first-use@ad624aa`; tree 3b73ebc2. Held-out: 0.4% less host time |
| A mutable cell that never leaves its function becomes a plain value | compiler | 3.02% | 41 programs (3 written for it) | thermostat -32.3% | none slower | e | tracker `local_refs_as_values`; tree 16217767. Without the three: 0.55% |
| An operation whose result can only be one value becomes that constant | compiler | 2.01% | 38 programs | sha256 -17.5% | none slower | d | `optimizer-against-mlton@703a87d`; tree 7ead9cac |
| Comparing a text with itself answers without reading it | compiler | 0.89% | 38 programs | todo -16.68% | none slower | d | tree dcb51f60 |
| A value built of constants alone lies ready in the image and is not built at run time | compiler | 0.41% | 41 programs | binary-trees -10.9%, half its allocations | none slower | e | tree 8a4a68a7 |
| A number widened and narrowed again is read as it was | compiler | 0.24% | 41 programs | frame-decoder -5.6% | none slower | e | tree e94e64e1 |
| Calls inside pattern guards are inlined too | compiler | 0.22% | 38 programs | grid -3.40% | none slower | d | tree 0b97e78c |
| A match on a value just built takes its case at once; an object nobody reads is not built | compiler | 0.10% | 41 programs | boyer -1.8% | none slower | e | tree 6c8b84ad |
| Code blocks ordered so none jumps back without need | compiler | not given | 5 programs | binary-trees -4.54% | four unchanged | counts | tracker `emission_block_order`; tree 319be7ab |
| Library functions that take a function apply it in a local loop | compiler (library) | not given | tuning set | boyer -0.19% | none slower | counts | `basis-loops-apply-only@ee51ee4`; tree 8f3cd363 |

## C. Host instruction counts (desktop or server processors)

Instructions executed per unit of work; `p620` is the x86-64 server. Not board figures. Rows with a single overall figure first, then by best program.

| What it does | Where | Mean or overall | Best program | Worst program | Found by | Source |
|---|---|---|---|---|---|---|
| A step's price is a constant again (only builds without a profile) | interpreter | switch -75.8%, goto -80.3%, tail -20.2% | not stated | not stated | c | tree 497d0f97; Alif with profile: +0.08% |
| Tail calls made the default on desktop hosts | interpreter build | 34% fewer (Mac), 31% (server) against switch | not stated | not stated | plan | tree 493d565b; 29% and 36% fewer cycles |
| A turn is one call of the worker | scheduler | 20.9% fewer (8 programs); QEMU 15.4 to 25.9% | list -25.9% (QEMU) | binary-trees -15.4% (QEMU) | plan | `one-call-per-turn@27d1642`; tree 5ee116a6. Host cycles about -19% |
| Field loads and stores keep their rare case out of line | interpreter | not given | richards -16.8% (tail) | not stated | c | `field-access-leaf-path@e77f7bd`; tree a8af8426 |
| The operand reader tests for the long prefix once | interpreter | not given | -13.0% (tail) | -8.1% (tail) | c | `operand-reader-one-test@65f4899`; tree b745589a. Later replaced |
| Step functions save no registers | interpreter | not given | richards -9.7% | storage -6.5% | c | `callee-inline-preserve-none@5505de6`; tree a9fa8f02 |
| A call reads the callee's entry word inside the step | interpreter | not given | list -9.3% | richards unchanged | c | `callee-inline-preserve-none@5505de6`; tree d5345109 |
| Step functions that call nothing set up no frame pointer | interpreter | not given | list, towers -8.0% | storage -4.6% (richards cycles +12.2%, placement) | c | `leaf-steps-no-frame-pointer@82f9622`; tree e41d1816 |
| Constant state of the interpreter is read where it lies | interpreter | not given | richards -6.2% | others -2.5% | c | `tail-call-constants-in-place@9a589b7`; tree dd98fd90 |
| The rare path of field access gets its own step function | interpreter | not given | richards -5.6% | -1.2% | c | `cold-resolution-own-step@33f9cff`; tree 942b3ebd |

## D. Host run time (Mac)

Mean is the geometric mean over small benchmark programs (2 to 5 of them) and all three dispatch ways unless stated.

| What it does | Where | Mean | Best | Worst | Found by | Source |
|---|---|---|---|---|---|---|
| One jump-and-branch replaces a branch over a jump | compiler | 8.1% | not stated | not stated | counts | `branch-over-jump-mac@d6f50a1`; tree ed98d96e. Steps: bounce -15.6% to storage -2.8% |
| Check points test for a pending collection in line | collector, interpreter | 6.7% tail, 2.9% switch | tak -11.5% (tail) | storage +0.4% (switch) | c | `check-point-pending-mac@ee007e2`; tree 2e649f8a |
| Element access done in line | interpreter | 5.5% (queens, storage) | queens -8.0% (tail) | not stated | c | `element-access-inline-mac@058c74b` |
| Operands are decoded after dispatch, not before | interpreter | 5.4% | binary-trees -8.5% | queens -0.8% | c | `decode-after-dispatch-mac@fec6632` |
| One inline fast path for object access, checked by shape | interpreter | not given | bounce -37% (goto) | binary-trees -5% (switch) | c | `object-access-fast-path-mac@f30752d` |

## E. Scheduler and turn costs

These are not program speedups. "Overhead" is the engine's cycles over an interpreter without fuel; Alif unless stated.

| What it does | Figure | Found by | Source |
|---|---|---|---|
| A collection reads an object's shape once, not at each word, crosses empty stretches 8 bitmap words at a time, and stops after fewer units | collections of 24 synthetic heaps: KB2040 -37%, nRF54L15 -30%, Alif -31% cycles; longest step 17,157 to 2,341 (KB2040); binary-trees, the one benchmark program that collects, -0.6% cycles (KB2040, 2.9% more fuel) and -1.1% (Alif); a 1 ms tick beside a process that allocates: 1.51 to 0.71 ms late at most, no tick lost | c | `collector-cost@b3e84a0` |
| Fuel spent in windows inside one call, instead of returning to the engine every 32 units | overhead at turns of 128: 119.0% to 59.4% | c | `alif-turns@56b4966`; tree 57e7ba51, 5ee116a6 |
| Turn length raised from 128 to 512 fuel (a setting) | overhead by step: 39.9% to 17.1% | plan | `turn-size-alif@8be4130`; tree 3216b93d |
| A new fuel window is taken inside the step that needs it (tail calls) | overhead at turns of 512: 37.0% to 29.9%; at 128: 59.4% to 53.9% | c | `cheap-draw@3129ea5`; tree 95a57842. Costs 19 KB of code; mixed on N under tail calls |
| Trace records are built only when someone reads them | turn end 1802 to 1412 cycles | c | `unread-records-and-periods@2e89c74`; tree c8289d57 |
| The end of a time period is kept, not divided out each turn | turn end with 1 ms period: 1476 to 1408; 1931 to 1421 late in a run | c | same record; tree 29a81aae |
| The scheduler decides once after each answer | decisions at a turn end: 5 to 2; cycles not measured | counts | `one-decision-per-answer@befd5f8`; tree 6c620c1f |
| A turn that ends while nothing else is ready goes on inside its call | turn end, by difference: 972 to 657 cycles; nRF54L15 1302 to 827 | c | `2026-12-24-turns-in-place@5d53ef7`; tree "Turns in place" |

## F. Messages between processes (cycles of one operation, greatest sample)

Found by c. Board figures per message, not program means.

| What it does | Where | Alif | nRF54L15 | Loses | Source |
|---|---|---|---|---|---|
| A message's runs of numbers and tags are walked one column at a time | runtime | sizing 63 pairs 9396 to 666; that send 22943 to 2830 | not stated here | short messages up to 28% slower on N | `message-visits@bbb026b`; tree bfce612d |
| A send checks and copies in one pass | runtime | 62 values 30943 to 14506; an int 812 to 422 | 62 values 37791 to 18238; an int 2021 to 1373 | not stated | `send-in-one-walk@b998fa6`; tree 0e93a0a9 |
| Memory copy and fill by words instead of bytes | port (nRF54L15) | not applicable | send of nothing 2883 to 1717; of an int 3129 to 2021 | none stated | `send-in-one-walk@b998fa6`; tree 74d64283 |

## Combined figures (old tree against new as a whole)

Do not add these to the rows above; they contain them.

| Comparison | Alif | nRF54L15 | Held-out | Source |
|---|---|---|---|---|
| Whole tree of 4dc1c2b7 against 9b53cad6 (21 and 19 programs) | 20.36% fewer cycles | 19.23% fewer | A 15.63%, N 15.24% | `whole-set@7d92dad` |
| Same start against a later tree, Alif only | 21.90% fewer | left out (a known fault) | not stated | `whole-set@7d92dad` |
| Tree 4bb62a36 against the object fast paths | 23.48% fewer | 20.33% fewer | not stated | `fast-paths-together@0e5f539` |
| Engine against an earlier tree (db59d90b at turns of 128), at turns of 512 | 27.2% fewer | not stated here | not stated | `turn-size-alif@8be4130` |
| Against OCaml's bytecode, FreeBSD host, 10 programs | we take 0.785 of its cycles (tail calls) | | | `whole-set@7d92dad` |

## Not measured (no figure in any source found)

* Field access tests the heap's range once (tree 35124868).
* One scheduler decision per answer: cycles.
* The first test at the call: nRF54L15 and RP2040.
* Per-program best and worst for: fuel paying by one subtraction (best), object fast paths, fuel by step only, Alif tail-call default.
* RP2040 figures for most changes. In part 2 only the byte code form, computed goto, the layout by a profile, the code kept in flash, turns in place, field steps, elements of two bytes with counted loops, and the collector have one.

# Part 3. Tried and not applied, largest first

Figures are in different units, so the order is rough.

* Steps with no object safety tests (prototype): 2.04 times as fast on Alif, 2.00 on nRF54L15. Removing tests needs a proof first. `lean-steps@fe8ab38`
* Testing fuel only at jumps: overhead 17.8 to 13.8% (Alif), 22.3 to 9.7% (nRF54L15). Needs a bound on straight code; stops take longer. `fuel-tested-at-jumps@38ac03c`
* Code decoded into RAM: 6% (Alif), 11 to 14% (nRF54L15). Takes 2.0 to 2.6 times the code, in RAM. `lean-steps@fe8ab38`
* Step functions that never return: 3.52% (Alif), 7.38% (nRF54L15 tail). Needs a compiler warning silenced, against project rules. `steps-without-a-frame@803ed17`
* The length of an array read in the step, without a call: Alif 0.20% (mpuz 3.75%, storage 2.74%), nRF54L15 0.01% for 224 bytes more RAM. A patch without tests; worth another look for the Alif alone. `goto-loop-in-ram-landed@1d0ec5a`
* The next turn asked for inside the goto loop, not by its caller: it changes the loop's layout, which alone takes 1.24% more on the nRF54L15. The caller asks instead (part 2, A). `2026-12-24-turns-in-place@5d53ef7`
* The goto loop's steps laid by how often they run: nRF54L15 1.47%, and no less spread between placements. `goto-loop-in-ram@e4cf934`
* A branch on zero of its own: not built. It removes at most 0.17% of steps; the test against 0 is one step already (1.94% of steps). `branch-on-zero-and-added-field@375fb18`
* Only hot code in the RP2040's RAM, by the profile: 198 to 204 KB for programs instead of 175 at the same speed (-5.4% to -4.8%), but a stop while messages pass takes up to 589 us, not 163. The owner may choose it. `code-in-ram-on-the-rp2040@4c6c9f0`
* Placing the RP2040's code with no profile: only the goto loop in RAM takes 2.8% more cycles than all running code there (astar +24%). Compiling the loop for size too, with the profile: 4 KB less code and 5.3% more cycles than by the profile alone. `code-in-ram-on-the-rp2040@4c6c9f0`
* The goto loop with the common steps alone on the RP2040: 2.8% more cycles, and no memory won where all its steps stay in RAM. `code-in-ram-on-the-rp2040@4c6c9f0`
* Whole interpreter in RAM on nRF54L15 (tail calls): 8.3% fewer cycles, 72 KB of RAM. `nrf54l15-interpreter-in-ram@580a75c`
* Three new instructions from the search: steps -7.00% tuning, -6.50% held-out; Alif -3.86%; nRF54L15 -3.00% cancelled by +3.17% from the rows. One was later built in another form. `instruction-search-second-report@243d3e3`
* One byte per word to mark object starts: -4.76% (Alif), -1.18% (nRF54L15, sha1 +16.5%), 20% more memory. `cheaper-object-tests@250f118`
* Direct calls that name their argument slots: -3.52% steps; no board run. `candidate-instructions-first-table@33054d6`
* Shorter call and return: -0.50 to -0.58% (Alif), -2.60 to -3.65% (nRF54L15); each form slowed some program. `leaner-call@005c0f5`
* A writable copy of the table of steps in the interpreter's context: -2.97% (Alif); the stack bound cannot prove what a copy holds. The constant table's address as an argument was applied instead (part 2, A). `cheaper-object-tests@250f118`
* Copying every non-recursive call: -2.14% steps, +24.7% code. `optimizer-against-mlton@703a87d`
* A still larger inlining budget: 320 nodes give 0.26% more of the steps for 0.8% more code, nearly all in mpuz; 1,024 nodes -3.60% steps for 7.73% more code. (192 nodes were refused once for oscillator, +10.07% steps; since loops hold their constants it is no slower.) `2026-12-24-inlining-after-held-constants@db76061`
* Loops copied with the larger limit too: ethernet-udp +11.1% steps at 256 nodes. `2026-12-24-inlining-after-held-constants@db76061`
* The last level of a recursion run in the level above where it calls what is copied into it: -0.30% steps, storage -8.6% of the Alif's cycles, but rows +4.6% and the mean 0.0%. A second program like storage would reopen it. `2026-12-24-inlining-after-held-constants@db76061`
* Functions that build an object of a ref they are given copied at any size, so that the ref can be a field: no tuning program has one that is not copied already. `2026-12-24-inlining-after-held-constants@db76061`
* Count, test and jump as one instruction: -0.66% steps; no board. `candidate-instructions-first-table@33054d6`
* "Branch if not equal" instructions: -0.63% steps, -0.34% Alif, -0.20% nRF54L15; works, earns little. tracker `emission_block_order`
* A case of its own for narrowing 64 bits to 32 (`FITS64`): -0.02% (Alif), control-loop -0.9%, more code. Only control-loop runs it often; a second such program would reopen it. `step-table-in-a-register@325567d`
* Jump threading: -0.45% instructions, no time gain. `jump-threading-mac@6b50fe6` (part of it is in: a branch to a jump goes on to the jump's target, section A)
* Bottom-tested loops: ceiling 0.7%; not built. `loop-rotation-mac@90051b9`
* What an unchanged ref holds passed to a function in place of the ref: steps -0.34%, bytes -0.17%; queens -9.0%, permute -4.3%, no other over 0.1%. Under the bar set for it: 0.4%, or 5% in two programs. A third program that hands such a ref down a recursion would reopen it. `fields-as-arguments@c4b91bc`
* Object shape lookups in line: no gain. `interp-shape-lookups-mac` (tree bda78324)
* Stores that a later one overwrites unread, left out: 0.36% of the steps are such stores, only towers has more than 1.1% that could be proved. A second such program would reopen it. `stores-forwarded@a6495f7`
* Elements of arrays followed over joins like refs: -0.01% steps. `stores-forwarded@a6495f7`
* Immutable fields passed in place of their object: -0.04% steps. Only 0.30% of the steps load such a field that the direct caller knew, and objects made only to be passed are 0.08%, nearly all given to unknown functions. A program whose recursion takes objects of one constructor apart would reopen it. `fields-as-arguments@c4b91bc`
* Arguments that nobody reads left out: -0.04% steps, queens -1.1%. Either pass above would bring it along. `fields-as-arguments@c4b91bc`
* Threaded compaction in place of the block table (prototype, whole and not in steps): a collection 12 to 15% cheaper on three boards and 1/32 of the heap less memory. Bounded steps inside a chain are unproven. `collector-cost@b3e84a0`
