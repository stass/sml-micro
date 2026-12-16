# spec/sched: the fuel scheduler

An executable model of section 11 of the [design](../../docs/design/README.md), "Fuel and scheduling", as it stands in design draft 0.4: weighted deficit round robin over apps, period caps, the engine loop of one turn, host cutoffs and their resumption. `sched.dl` derives every reachable scheduler state of a small configuration and forbids the states that would break progress, the turn loop, cut-invariance, the accounting, the cap, the balances, the weighted share or the host cutoff rule. The worked examples of the design are cases with the design's own numbers.

```sh
ruby -I tools/strata/lib spec/sched/test_sched.rb
```

The test takes about a minute.

## Files

| File | Content |
|---|---|
| `sched.dl` | The names (closed domains), configuration relations, the transition rules (`reach`), and 57 constraints under 49 labels. |
| `cases/explore_*.dl` | Explorations over scaled constants. In every case the facts of one app are a block under its `app` fact. |
| `cases/share_*.dl`, `cutoff_78.dl`, `cutoff_88.dl`, `period_144.dl`, `review_cap17.dl` | Worked examples with the design's constants. |
| `cases/cap_sweep.dl` | The base of the sweep over caps 16 to 32. |
| `variant_*.dl` | Eleven deliberately broken rule sets. |
| `test_sched.rb` | For every case: no finding, the exact number of states, what was reached. For every variant: the constraints that fire. |

## State encoding

`reach` has one row per reachable state. The model has exactly two apps; the columns ending in `x` describe the app under the ring cursor (`me`) and those ending in `y` the other app, so every rule is written once and moving the cursor swaps the two groups.

| Column | Meaning |
|---|---|
| `ph` | `:adv` the cursor moves past `me`; `:pick` the scheduler decides about `me`; `:run` a turn of `me` is in the engine; `:host` the host has control |
| `me`, `fst` | The app under the cursor; the app that was first in this round |
| `dx`, `dy` | The deficit not lent to a turn. While a turn is in the engine or saved, the app's deficit is `dx + cr` |
| `ax`, `ay` | The period allowance, kept the same way for a turn dispatched in the current period. An app without a cap has Q here and is never charged |
| `sx`, `sy` | `:in` in the ring; `:ret` retired for the round, `d` is the carried fragment; `:slp` asleep until the next period; `:out` waiting for a round boundary with zero carry, or without a ready process |
| `mx`, `my` | The ready processes, a bit mask over at most two |
| `px`, `py` | The process that has, or gets next, the app's turn |
| `cr`, `lf` | The credit left in the turn (in `:host`, a saved turn when above 0); the fuel left in the poll quantum |
| `pr` | 1 once the process `px` has run a step in this turn |
| `old` | 1 when the turn was dispatched in an earlier period: a boundary passed while it was saved. It stays until the cursor moves on |
| `lu` | Ghost: the fuel that would be left in the poll quantum had the host never cut this turn |
| `ran` | Ghost: 0 the turn was dispatched and has run no step; 2 it was resumed and has run no step since; 1 it has run a step since |
| `bx`, `by` | Ghost: the round grant less what the app's steps spent and what it forfeited |
| `qx`, `qy` | Ghost: the period cap less what the steps of the turns dispatched in this period spent, whichever period they ran in |
| `ex` | Ghost: what the steps of a turn of an earlier period spent in this one |
| `ux`, `uy` | Ghost: what the app's steps spent in this round, counted only under `observe(what: :rounds)` |

The ghosts `b` and `q` are changed only by the step rules. The scheduler's books (`d`, `a`, `cr`) are changed only by the scheduling rules. The conservation constraints compare the two, so a scheduling rule that lends, returns or forfeits the wrong amount is caught. The ghost `q` is also the period accounting of a host that never cuts a turn: such a host sees a boundary when the turn that straddles it has ended, and the whole turn is on the old period.

The helper relations are derived from `reach` and joined by its rules, and the constraints read them: `verdict` (rule 2), `refill` (rule 1), `pending` (the cost of a next step), `runs` and `ends` (what `run_turn` decides before a step), `after_turn` (the rotation of processes), `crosses` (a period boundary under a saved turn), `resume_credit`, and the views `idle_resume` and `crossing`.

## The turn loop and cut-invariance

`runs(cr, lf, c, nlf)` and `ends(cr, lf, c)` state `run_turn` as written: a step of cost `c` runs in the current quantum if `c <= lf`; otherwise the quantum ends, a stop poll falls there, the next quantum is `min(cr, POLL)`, and the step runs if it fits in that; otherwise the turn ends. Dispatch, resumption and the passing of a remainder to the next process enter the loop with `lf` = 0, so every quantum is sized by the loop. `turn_ends_early` forbids a turn that ends while the next step fits in its credit, `poll_distance` a quantum above `POLL`.

Cut-invariance is checked with a twin. Every turn carries `lu`, the quantum position of the same turn had the host never cut it. The twin has run the same steps, so it holds the same credit; a resumption sets `lf` to 0 and leaves `lu` alone, which is the only way the two come apart. At every reachable state and for every cost the next step may have, `cut_invariance_less` forbids that the turn ends where its twin runs the step, and `cut_invariance_more` the opposite. Step costs are drawn anew at every step, so this covers every sequence of step costs, and cutoffs fall at every step boundary, any number of times per turn; if the two decide alike everywhere, a cut turn executes the steps of the uncut one and spends the same fuel. `explore_cut` (a turn of four quanta) runs through 28 pairs of different quantum positions. Two worked examples compare totals directly: `cutoff_88` (128 spent, cut after 88 or not) and `cutoff_78`, whose rounds with the host cutting at every step boundary are those of the same case without cutoffs.

## Period accounting

A turn belongs to the period in which it was dispatched. Its credit was lent from that period's allowance, its steps are charged there (ghost `q`), and what it leaves unspent returns there. When a boundary passes while the turn is saved, the allowance becomes the cap and the turn is marked `old`: its steps are counted in `ex`, not in `q`, and nothing of it returns to the new allowance. `period_cut_invariance` requires that an app whose turn crossed a boundary has its whole cap as allowance while that turn is in flight and when it has ended, which is what a host that never cut has when it sees the boundary after the turn; `period_overdispatch` that the turns dispatched in a period never spend more than the cap; `period_overspend` that a turn of an earlier period spends less than Q in the new one, so less than cap + Q is spent in a period; `allowance_over_cap` that nothing is banked. `period_144` is the worked example: cap 144, a boundary inside the first 128-unit turn. Uncut or cut with 18 left and resumed after the boundary, the next offers are 128 and 16 and then the app sleeps (fuel count 272); the test checks that the decisions of rule 2 are the same set with and without the cutoff.

## Scaling

Every constant is a fact of the case (`quantum`, `maxstep`, `poll`, `carry_max`). The largest offer is Q.

| | Design | Explorations | Worked examples and the cap sweep |
|---|---|---|---|
| Q | 128 | 32 (64 in `explore_cut`) | 128 |
| MAXSTEP | 16 | 16 | 16 |
| Carry limit | 15 | 15 | 15 |
| POLL | 32 | 32 (16 in `explore_cut`) | 32 |
| Weights | 1 to 8 | 1 and 2 | 1 and 2 |
| Period caps | for example 4,096 | 21, 24, 40 | 16 to 32, 144 |
| Step costs | 1 to 16 | subsets of 1, 4, 5, 6, 8, 10, 16 | 1, 2, 5, 9, 16; 1, 6 and 16 in the sweep |

The scaling keeps: Q is a multiple of `MAXSTEP` and at least twice it, so a turn holds more than one largest step; the carry limit is `MAXSTEP` - 1; a cap is at least `MAXSTEP`; caps lie below, between and above one turn. It loses: Q = 4 x POLL (a scaled turn is one poll quantum, except in `explore_cut`, where it is four, with `POLL` = `MAXSTEP`); weights above 2; caps of many turns.

## States explored

| Case | Reachable states | What varies |
|---|---|---|
| `explore_basic` | 4,397 | App a draws costs 1, 6, 16; app b only 16; cutoffs |
| `explore_mirror` | 11,163 | The same with the apps exchanged |
| `explore_both` | 21,685 | a draws 6 and 16, b 10 and 16; cutoffs |
| `explore_share` | 3,481 | Round count on; a draws 4 and 16, b 8 and 16 |
| `explore_caps` | 11,322 | Cap 21 on a; costs 5, 16; period boundaries; cutoffs |
| `explore_caps_both` | 8,420 | Caps 24 and 40; costs 8 and 16; period boundaries; cutoffs |
| `explore_procs` | 19,387 | Two processes in a (costs 6, 16); processes wait, end and wake; a saved turn's process ends; cutoffs |
| `explore_procs_cap` | 16,492 | The same under a cap of 40 with period boundaries, one app, costs 4 and 16 |
| `explore_cut` | 9,797 | One app, a turn of four poll quanta, costs 5 and 16; cutoffs |
| `share_128_256`, `share_two_procs` | 795 each | None (deterministic) |
| `share_collect`, `share_collect_fragment` | 705, 1,301 | None (deterministic) |
| `cutoff_78` | 1,486 | A cutoff after 50 units or none |
| `cutoff_88` | 336 | A cutoff after 88 units or none |
| `period_144` | 1,559 | Cap 144; a cutoff with 18 left or none; period boundaries |
| `review_cap17` | 93 | Period boundaries |
| `cap_sweep`, caps 16 to 32 | 2,329 in 17 runs | Costs 1, 6, 16; cutoffs |

That is 115,543 states under the rules of `sched.dl`, with no finding. The test asserts each count. It also checks `cutoff_78` with the host cutting at every step boundary (5,812 states) and with no cutoff (974), and `period_144` with no cutoff (1,317).

Bounds of the model, all stated as facts or tables: two apps (`config_not_two_apps`); at most two processes per app (the tables `rot`, `leave`, `wake`); the step costs of a case; the host grants 8, 16 and 512. In every exploration with cutoffs the host may cut at every step boundary and resume, any number of times.

## Rules and the design

All of section 11.

| Design text | In `sched.dl` |
|---|---|
| Rule 1, a deficit of Q x w at the start of a round, the carried fragment, newly ready apps | `refill`, the two round-boundary rules of `:adv`, `carry_over_limit` |
| Rule 2, the offer; an offer below `MAXSTEP` is not dispatched; sleep or retire | `verdict` (section `offer`), the dispatch, retire and sleep rules of `:pick` |
| Rule 3, lent and returned, processes rotate, ring tail, forfeit, ring order | The dispatch rule, the turn-end rule (section `settle`), `after_turn` (section `rotate`), the first two rules of `:adv`, the forfeit rules, `fst` |
| Rule 3, "Nothing is replenished on a wakeup" | The period-boundary rule and the two wakeup rules |
| Rule 4, spawning and failed sends are charged | Not modeled apart from step costs |
| "the app's next ready process continues with the remainder, whatever its size"; such a process "keeps its place in the rotation" | The two rules guarded by `blocks`; `after_turn`, `process_passed_over` |
| "A process that is collecting spends its turns on the collector" | `collecting`, `code_from`, `pending` |
| Engine loop, `run_turn`; "A turn ends when the next step costs more than the credit that is left" | `runs`, `ends` (section `loop`), `loop_undecided`, `turn_ends_early` |
| "The distance between polls is at most POLL fuel" | `lf`, `poll_distance` |
| "a turn that is cut off and resumed executes exactly the steps of an uncut one" | `lu`, `twin`, `cut_invariance_less`, `cut_invariance_more` |
| "The engine gives run_turn the smaller of the turn's credit and what remains of the host's grant" | `cut_here`, the cutoff rule, the column `given` of `resume_credit` |
| "every iteration ... runs at least one step, changes the eligibility of an app, ends a saved turn, or returns to the host" | `dispatch_below_maxstep`, `no_progress`, `stall_cycle`, `retired_with_a_step_left`, `no_verdict`; `idle_resume` |
| "spent + remaining = grant always holds"; never more than the deficit | `round_conservation`, `period_conservation`, `round_overspend` (each is two constraints under one label: the app under the cursor and the other app) |
| "Budgets cannot wrap into credit" | `negative_deficit`, `negative_allowance`, `negative_credit`, `negative_quantum` |
| "A host interrupt is not a new turn"; a saved turn resumes with whatever credit it has; its process has ended | The cutoff rule, `resume_credit` (section `resume`), the two rules of `:kill`, `resume_exceeds_saved`, `resume_depends_on_grant`, `saved_process_not_ready` |
| "A turn is charged to the period in which it was dispatched ... so the accounting does not depend on where the host cut" | `crosses` (section `period`), the column `old`, `period_cut_invariance`, `period_conservation` |
| "The cap limits what is dispatched in a period; a turn already under way at the boundary can add less than Q"; "no banking"; "A cap is at least MAXSTEP" | `period_overdispatch`, `period_overspend`, `allowance_over_cap`, `config_cap_below_maxstep` |
| "Fuel share" of "What is guaranteed"; "within the 15 units that a turn can leave unspent" | `round_end`, `share_above`, `share_below`, `share_disproportion` |

Progress is stated per iteration, which is stronger than the absence of a cycle: `no_progress` forbids any dispatched turn that ends without a step (a resumed turn may end without one, `idle_resume`, and only the host phase leads to a resumption, so at most once per entry), `dispatch_below_maxstep` forbids dispatching less than `MAXSTEP`, and `retired_with_a_step_left` forbids a round in which an app took part without being able to run. `stall_cycle` matches the exact cycle of the review (dispatched, nothing run, put back unchanged, head again) as three reachable states. A remainder passed to a next process whose step does not fit cannot make a dispatched turn idle: the step in which the first process waits or ends has already run. `explore_procs` passes every even remainder from 0 to 26 with no finding.

## Broken variants

A variant file begins with `# @replaces name`. The test builds its program from `sched.dl` without the rules between `# @section name` and `# @end name`, plus the variant's rules. A section holds only the rules some variant changes, and one section may lie inside another (`offer_short`, the two rules of rule 2 for an offer below `MAXSTEP`, inside `offer`), so a variant restates no rule it leaves alone. Each fires the constraints of one invariant. The test lists a label once for every constraint that fires, so a label that two constraints share appears twice when both do.

| Variant | What it breaks | Fires (on case) |
|---|---|---|
| `variant_old_loop` | The turn loop before draft 0.4: `while credit >= MAXSTEP`, so a turn ends at the first poll that finds less | `cut_invariance_less`, `turn_ends_early` (`cutoff_88`: cut after 88 the turn stops at 8 of credit, 120 spent and 8 carried); also `cut_invariance_more` (`cutoff_78` with cutoffs everywhere: 125 spent where the uncut turn spends 120) |
| `variant_no_poll` | The interpreter is given the whole credit | `poll_distance` (`cutoff_88`: 127 after the first step) |
| `variant_rotate_always` | The rotation passes a process that got a remainder and ran nothing | `process_passed_over` (`explore_procs_cap`) |
| `variant_no_maxstep_rule` | The rule 2 before the review: retire only when the deficit cannot pay the next step, sleep only when the allowance is exactly 0 | `dispatch_below_maxstep`, `no_progress`, `stall_cycle` (`review_cap17`, with deficit 112 and allowance 1, and every cap of `cap_sweep`) |
| `variant_retire_on_cap` | An offer below `MAXSTEP` always retires | `carry_over_limit`, `retired_with_a_step_left` (`review_cap17`) |
| `variant_offer_ignores_deficit` | The offer ignores the deficit | `negative_deficit`, `round_overspend`, the share constraints (`explore_share`) |
| `variant_unweighted` | A deficit of Q, not Q x w | `share_below`, `share_disproportion`, the round expectations (`share_128_256`) |
| `variant_deduct_offer` | The unused credit of a turn is not returned | `round_conservation`, `period_conservation` (`explore_basic`, `review_cap17`) |
| `variant_resume_new_turn` | A resumption is a new turn sized by the host grant | `resume_exceeds_saved` (78 saved, 128 resumed), `resume_depends_on_grant`, `cut_invariance_less` (`cutoff_78`); `period_overspend` (`explore_caps_both` with app b alone: 64 spent in a new period by a turn of the old one, Q = 32) |
| `variant_period_charge` | The earlier rule: a saved turn that crosses a boundary is charged to the new period | `period_cut_invariance`, `period_conservation` (`period_144`: the app is next offered 126, not 128) |
| `variant_period_return` | The unspent part of a turn of an earlier period returns to the new allowance | `allowance_over_cap` (32 against a cap of 24), `period_overdispatch`, `period_cut_invariance`, `period_conservation` (`explore_caps_both`) |

Every group of constraints (progress, the turn loop, cut-invariance, rotation, conservation, the cap, balances, share, host cutoff) fires in some variant. Within the groups, the totality checks `no_verdict` and `loop_undecided` and some of the balance and process constraints fire in none.

## Strata features used

- **Closed domains** (`phase`, `status`, `decision`, `event`, `observable`) type every symbol column but an app's name. A rule, a constraint or a variant that misspells a name does not build (`ProgramError`), and a case that does has a `Dangling` finding; before, either was silently a rule that never matched or an event that was never taken. `test_names_are_checked` shows both.
- **Shared labels.** A constraint stated once for the app under the cursor and once for the other app has one label, not a second one ending in `_other`: `round_conservation`, `round_overspend`, `period_conservation`, `period_overdispatch`, `share_disproportion`. The two bounds of a cost share `config_step_cost` and `config_collect_cost` (were also `..._zero`), and `sleeper_keeps_deficit` and `outsider_keeps_deficit` are `carry_without_retiring`. These are the only findings whose form changed: the same violations, with the same bindings, under the shorter label. Labels that tell two invariants apart are kept (`cut_invariance_less` and `_more`, `share_above` and `_below`, the `_not_reached` and `_not_expected` pairs).
- **Blocks.** A case states an app's `boot`, `cap`, `step_cost`, `collecting`, `blocks`, `wakes` and expectations inside the block of its `app` fact, without the repeated `app:` column. The references to `app` were there already; no parent clause is needed, since `app` is the first column of each.
- **Edits from text.** The cap sweep and the configuration checks state the changed fact with `db.with(text:)`. Removing facts (`without`) and changing a keyed row (`replace`) stay row edits.
- Not used: parent clauses from the expectations to what they expect (`expect_round` in `round_end` and so on) in place of the `_not_reached` constraints. A dangling expectation would leave its relation unclean, and the `_not_expected` constraint that reads it would be skipped in the very variants that show it firing.

## Abstractions

- **Step costs have no memory.** Each step draws its cost from the app's set; a step that did not fit is not remembered as the next one. The reachable behaviors are a superset of the real ones.
- **Processes are interchangeable.** A process is ready or not. Waiting and ending are the same event, and so are waking and spawning. A process leaves only by a step of its own or, while its turn is saved, by `:kill`.
- **Cutoffs fall at any step boundary** after at least one step since the turn was dispatched or resumed, with credit left. This covers a stop request seen at a poll and a host grant of any size running out: `run_turn` is given the smaller of the credit and the grant, and returns at a step boundary either way. The host allowance is therefore not a column. A turn cut before its first step, and a grant too small for the next step, change no state that is explored. A turn with no credit left is over, not saved.
- **A period boundary can pass between any two turns** and while the host has control, any number of times. Periods of every length are covered, including ones the real clock would never produce. "The engine reads the clock between turns only": a boundary that passes while a turn is saved is acted on when that turn has ended. The model applies it at once and marks the turn (`old`); no decision falls in between, so no decision can tell the two apart. A boundary inside an uncut turn is a boundary after it.
- **A cutoff at the poll where a process waits** saves the turn with the next ready process, as if the remainder had passed first.
- **The collector** takes the first units an app spends in each round, in steps of one fixed cost.
- **Not modeled:** the service account, timers, events, quotas, the host CPU window, overload, rule 4, weights above 2, a third app, and the contents of a step.

## Findings

No constraint fails under the rules of the design as it stands. One place in the text puts the cap and the cut-invariance of the accounting at risk if read literally (open finding 1, with a trace).

### Resolved in design draft 0.4

The numbers 1 to 15 are those of the findings list written against the earlier text; A to D were found while modeling the first revision of the draft.

| Finding | Decision | Design sentence |
|---|---|---|
| 1. Who is replenished at a round boundary | Every ready app that is not asleep; only an app that retired carries | "At the start of a round every app that is ready and not sleeping for its period receives a deficit of Q x w. An app that retired in the previous round adds the fragment it carried, which is at most 15 units. A newly ready app has no carry and joins at the next round boundary." |
| 2. Two bookkeepings | Lend and return | "An offer is lent from the deficit and from the period allowance, and what the turn leaves unspent returns to both when the turn ends." |
| 3. What a sleeping app forfeits | The round deficit | "the app sleeps until the next period and forfeits its deficit for the round" |
| 4. Deficit and allowance both short | The app sleeps | "whether or not the deficit is short too. Otherwise the deficit is what is short, and the app retires for this round and carries the fragment." |
| 6. A remainder below `MAXSTEP` could not pass to the next process | It passes whatever its size | "the app's next ready process continues with the remainder, whatever its size, and the turn ends when that process's next step does not fit" |
| 7. A cutoff that leaves less than `MAXSTEP` | The turn is saved all the same | "A saved turn resumes with whatever credit it has, however small." |
| 8. A saved turn that crosses a period boundary | It stays on the period it was dispatched in; the cap bounds what is dispatched, and cap + Q what is spent | "A turn is charged to the period in which it was dispatched, also when it is cut off and resumed after the boundary: its credit was lent from the old allowance and is not charged again." "The price is that within one period an app can spend its cap and, in addition, the rest of one turn that began before it, which is less than Q." |
| 9. A saved turn whose process has ended | The turn is over; the credit returns to both balances | "If its process has ended in the meantime the turn is over, and its credit returns to the app's deficit and period allowance." |
| 10. A cut turn spent differently from an uncut one | The loop has no `MAXSTEP` test; quanta only place polls | "A turn ends when the next step costs more than the credit that is left, and for no other reason of fuel. Where the quanta fall does not change what a turn executes, so a turn that is cut off and resumed executes exactly the steps of an uncut one." |
| 11. "166 remain" was exact only when nothing was stranded | A tolerance is stated | "With steps of other costs these figures hold to within the 15 units that a turn can leave unspent." |
| 12. Constants given as numbers | The carry limit is a consequence; the largest offer is Q | "the fragment it carried, which is at most 15 units"; "the scheduler offers the smallest of Q, the app's remaining deficit and its remaining period allowance" |
| 13. The first app of a round | Admission order, one position further each round | "The ring is in admission order. Each round starts one position further along, and apps that are not ready are skipped." |
| 14. Where a grant ends a turn | The engine lends the turn the rest of the grant | "The engine gives `run_turn` the smaller of the turn's credit and what remains of the host's grant, and keeps the rest of the turn." |
| 15 and A. A resumed turn that holds less than its next step runs nothing | Ending a saved turn counts as progress | "every iteration of the scheduler runs at least one step, changes the eligibility of an app, ends a saved turn, or returns to the host. A saved turn can be resumed with less credit than its next step needs, and then it simply ends; that happens at most once for each entry into the engine." |
| B. Whether the rotation passes a process that got a remainder and ran nothing (it could starve) | It keeps its place | "A process that was handed a remainder too small for a single step keeps its place in the rotation." |
| C. The period a turn was charged to depended on where the host cut it | The dispatch period, cut or not | "An uncut turn that straddles the boundary is charged the same way, because the engine reads the clock between turns only, so the accounting does not depend on where the host cut." |
| D. "cut to that allowance if it is larger" never applied | The sentence is gone with the charge | (removed) |

With unit-cost code steps `share_collect_fragment` used to alternate between 241 and 271 per round; under the new loop it spends 256 in every round, so the case now uses code steps of 16, which do leave a fragment: rounds of 250 and 266, 160 and 176 for the code.

### Open

1. **Where the unspent part of a turn of an earlier period returns.** "what the turn leaves unspent returns to both when the turn ends" and, for a saved turn whose process has ended, "its credit returns to the app's deficit and period allowance" do not say which period's allowance. It must be the one the credit was lent from. If an engine takes the boundary when it is entered (the allowance becomes the cap) and then returns the unspent credit of the resumed turn to that allowance, the allowance stands above the cap and depends on the cut. Trace with the design's constants: one app, cap 144, 12-unit steps, a boundary inside the first turn. Uncut: 128 lent (allowance 16), ten steps, 8 returned (24), then the boundary is seen: 144. Cut after five steps with 68 left and resumed after the boundary: five steps, 8 left; returned to the new allowance they make 152, so 152 can be dispatched in a period capped at 144, against "no banking" and "the accounting does not depend on where the host cut". If the saved turn's process has ended, all 68 return: 212. Choice: nothing of a turn of an earlier period returns to the new allowance (the column `old`); this is what an engine that acts on a boundary only between turns does. `variant_period_return` is the literal reading and fires `allowance_over_cap`, `period_overdispatch` and `period_cut_invariance`. Smallest change to the text: "returns to the deficit and to the allowance it was lent from".
2. **"less than Q" holds only for a turn that has run a step before the boundary.** A boundary that falls after a turn is dispatched and before its first step leaves the whole turn, Q, to be spent in the new period: the bound is cap + Q inclusive. The model does not reach this: a turn is cut only after a step (`period_overspend` is strict).
3. **The service account is not modeled.** It has a budget per host period and runs when the engine is entered and between turns. Not said: whether the host period is the period of the app caps, and whether service work at entry runs before a saved turn resumes (the model lets a saved turn's process end while the host has control, which covers a teardown at entry). Service work charges no app; its effects (wakeups, an ended process) are observed between turns. An iteration that does only service work is outside the progress sentence.
4. **Bounds.** Two apps, two processes per app, weights 1 and 2, the step costs of each case. Processes of an app that is waiting in the ring do not end; only a saved turn's process does.
