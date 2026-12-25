# spec/sched: the fuel scheduler

An executable model of the turn, round and period accounting of section 11 of the [design](../../docs/design/README.md), "Fuel and scheduling": weighted deficit round robin over apps with optional period caps, the books settled when an app's turn ends, the cursors over apps and process slots, the turn loop with its windows in the ordinary and the single-step mode, host cutoffs and their resumption. `sched.dl` derives every reachable scheduler state of a small configuration and forbids the states that would break progress, the turn loop, cut-invariance, the rotation, the books, the accounting, the cap, the balances, the weighted share or the host cutoff rule. It also holds the price of a halt tranche, and the units and the price of a step of each phase of a collection, figures of the cost profile that sections 6 and 11 give to this specification. Worked examples of the design's guarantees and the cases of its reviews are cases with the design's own numbers. M2's scheduler tests replay them.

```sh
ruby -I tools/strata/lib spec/sched/test_sched.rb
```

The test takes about three and a half minutes.

## Files

| File | Content |
|---|---|
| `sched.dl` | The names (closed domains), configuration relations, the transition rules (`reach`), the collector's steps, the prices of the timers' tranche, of the start of a reset, of a halt's tranche and of a unit of a cleanup, and 51 constraints under 44 labels. |
| `cases/explore_*.dl` | Explorations over scaled constants. In every case the facts of one app are a block under its `app` fact. |
| `cases/share_*.dl`, `cutoff_78.dl`, `cutoff_88.dl`, `period_144.dl`, `period_overshoot_q.dl`, `yield_112.dl`, `review_cap17.dl`, `books_in_flight.dl`, `collect_phase_price.dl`, `remainder_two_procs.dl`, `remainder_three_procs.dl` | Worked examples with the design's constants, and the cases of the external reviews. |
| `cases/uncapped_*.dl` | The books of an engine whose images state no weight and no cap, on the prices of a counting loop: the replay of processes that the interpreter runs (`runtime/test/test_processes.c`) reads their states. |
| `cases/cap_sweep.dl` | The base of the sweep over caps 16 to 32. |
| `variant_*.dl` | Twenty-three deliberately broken rule sets. |
| `test_sched.rb` | For every case: no finding, the exact number of states, the standings reached. For every variant: the constraints that fire. |

## State encoding

`reach` has one row per reachable state. The model has exactly two apps; the columns ending in `x` describe the app `me` and those ending in `y` the other app, so every rule is written once and moving the ring cursor swaps the two groups.

| Column | Meaning |
|---|---|
| `ph` | `:pick` no turn is in flight and the engine dispatches, starts a round or returns idle; `:run` a turn of `me` is in flight; `:end` that turn has ended and the observation that follows its units may find a later period; `:host` the host has control |
| `me`, `fst` | The app at the ring cursor, or the owner of the turn in flight or saved; the app that was first in this round |
| `dx`, `dy` | The deficit. While a turn of the app is in flight or saved, its credit is lent from it |
| `ax`, `ay` | The period allowance, lent from the same way for a turn of the current period. An app without a cap has Q here and is never charged |
| `mx`, `my` | The ready processes, a bit mask over at most three slots |
| `kx`, `ky` | The app's cursor over its slots |
| `px` | The worker of the turn |
| `cr`, `lf` | The credit left in the turn (in `:host`, a saved turn when above 0); the fuel left in the window of the worker's call, 0 where a call has not begun; the rest of the credit is the call's reserve |
| `nc` | The cost the pending unit was asked at before a host cutoff, 0 when none is held |
| `old` | 1 when the turn was dispatched in an earlier period |
| `lu` | Ghost: the fuel that would be left in the window had the host never cut this turn and the mode been the ordinary one |
| `ran` | Ghost: 0 the turn was dispatched and has run no unit; 2 it was resumed and has run no unit since; 1 it has run a unit since, so since the last observation |
| `lx`, `ly` | Ghost: the slot of the app's last unit |
| `bx`, `by` | Ghost: the round grant less what the app's units spent and what it gave up |
| `qx`, `qy` | Ghost: the period cap less what the units of the turns dispatched in this period spent, whichever period they ran in |
| `ex` | Ghost: what the units of a turn of an earlier period spent in this one |
| `ux`, `uy` | Ghost: what the app's units spent in this round, counted only under `observe(what: :rounds)`; -1 while the app is in no round |

The ghosts follow the units: a unit lowers `b` and `q` (or raises `ex`) by its cost, raises `u` and sets `l`. They are reset where the design starts a new account: a round sets `b` to the new deficit and `u` to 0, an observation of a later period sets `q` to the cap and `ex` to 0, and giving up a deficit sets `b` to 0 and `u` to -1. The scheduler's books (`d`, `a`, `cr`) and the slot cursors (`k`) are changed by the scheduling rules. The constraints compare the two, so a scheduling rule that lends, returns or gives up the wrong amount, or moves a slot cursor at the wrong moment, is caught; a round's refill amount is checked by the share constraints, not by `round_conservation`. The ghost `q` is also the period accounting of a host that never cuts a turn: such a host sees a boundary at the observation when the turn that straddles it ends.

No status is stored. What the books of an app that holds no turn say is the relation `verdict`, derived from its deficit, allowance and ready processes: `:eligible` (a ready process and an offer of at least `MAXSTEP`), `:retired` (a ready process, an allowance of at least `MAXSTEP` and a deficit below it), `:asleep` (a ready process and an allowance below `MAXSTEP`) or `:waiting` (no ready process). The other helper relations are derived from `reach` and joined by its rules: `give_back` (the return of a turn's credit), `offer_of`, `forfeits` (the settling), `refill` (rule 4), `pending` (the cost of a next unit), `runs` and `ends` (what the loop decides before a unit), `crosses` (a period boundary under a saved turn), `resume_credit`, and the views `idle_books`, `book`, `round_end`, `idle_resume`, `turn_end` and `crossing`.

## The books

The books are settled when an app's turn ends, after the observation that follows its units, and at no other time: the credit returns to the deficit, and to the allowance if the turn was dispatched in the current period; then an app whose books say `:asleep` or `:waiting` gives up its deficit. While a turn is in flight its owner's books say nothing: `verdict` is stated only of an app that holds no turn (`idle_books`) and of the owner after the return, and the owner's balances are constrained only to be non-negative and, with its credit, conserved. `unsettled_books` forbids an app that holds no turn, sleeps or waits, and keeps a deficit. It holds because a process stops being ready only by a unit of its own (`wake` only adds), so an app loses its last ready process only in its own turn, and an allowance falls only by its own app's dispatch.

`review_cap17` is the case of the external reviews: after the first turn the app has 112 and 1, and either the observation at the end of the turn finds the same period (it gives up 112 and sleeps) or it finds the next one (the allowance is 17 again and it keeps 112). `books_in_flight`: a turn saved with a deficit of 111, an allowance of 0 and a credit of 15 is no verdict, and after a boundary the turn ends in the new period with the deficit kept. `variant_verdict_at_cursor` gives up a sleeper's deficit only when the ring cursor next stands at it, and on `review_cap17` the run returns idle first with the app asleep on its deficit; `variant_waiting_keeps_deficit` keeps the deficit of an app whose last ready process waits.

## The turn loop and cut-invariance

A turn is one call of its worker, which pays every unit from a window. `runs(mode, cr, lf, c, nlf, polled)` and `ends(mode, cr, lf, c)` state it. In the ordinary mode a unit of cost `c` is paid from the window if `c <= lf`. Otherwise, if it fits the credit, which is all that the call has left, a poll falls (`polled` 1), the window becomes `min(cr, POLL)` and the unit is paid from it: the worker's draw, or, at the first unit of a call, whose window is empty, the engine's poll before the call. A unit that does not fit the credit ends the turn, and no poll is made for it. In the single-step mode (`stepping(mode: :single)`) every quantum is the cost of the pending unit, so a unit runs exactly when it fits the credit and each has the engine's poll before it. Dispatch, resumption and the passing of a remainder to the next process begin a call. A draw is a part of the unit's rule and no transition of its own: it moves no credit and no cursor. `turn_ends_early` forbids a turn that ends while the next unit fits its credit; `poll_distance` forbids a window above `POLL` and `unpolled_window` a unit that without a poll leaves the window other than lower by its cost, which together bound the fuel between two polls. The scheduler model (`spec/tla`, `PollDistance`) counts that fuel over a run, the mandatory queue's calls included.

Cut-invariance is checked with a twin. Every turn carries `lu`, the window position of the same turn had the host never cut it, in the ordinary mode. The twin has run the same units, so it holds the same credit; a resumption sets `lf` to 0 and leaves `lu` alone, and the single-step mode keeps `lf` at 0, which are the only ways the two come apart. At every reachable state and for every cost the next unit may have, `cut_invariance_less` forbids that the turn ends where its twin runs the unit, and `cut_invariance_more` the opposite. Unit costs are drawn anew at every unit, so this covers every sequence of costs, and cutoffs fall at every step boundary, any number of times per turn; if the two decide alike everywhere, a cut turn, or a turn in single-step mode, executes the units of the uncut one in the ordinary mode and spends the same fuel. `explore_cut` (a turn of four windows) runs through 28 pairs of different positions, and the test runs it again in the single-step mode. Two worked examples compare totals directly: `cutoff_88` (128 spent, cut after 88 or not, in either mode) and `cutoff_78`, whose rounds with the host cutting at every step boundary are those of the same case without cutoffs.

A turn ends in one of four ways, as the table of "The turn is judged when it is next" lists: its next unit costs more than the credit left; its worker yields (`yield_112`: a turn lent 128 that yields after a step of 16 returns 112); its worker waits, or finishes its cleanup, with no other ready process; or its worker waits and the next ready process at or after the cursor is handed the remainder, whose unit then does not fit. A process ended from outside while its turn is saved (`:kill`) keeps the turn: its slot stays ready, and only the cost of its pending unit changes.

## Rotation

Each app's cursor stands just past the slot of its last unit: the unit rule moves it, and nothing else does. The next worker of a turn, at dispatch and when a remainder passes, is the first ready process at or after the cursor. A process that was chosen and did not run keeps no place: the cursor stays where it is, so a process that becomes ready between the cursor and it goes first; and a process that becomes ready takes no place either. `cursor_past_last` compares the cursor with the ghost `l`, which only units set. The slot tables (`first_ready`, `past`, `leave`, `wake`) are derived from the facts of `slot`.

`remainder_two_procs` is a process behind a remainder, stated for two processes of one app: a process whose step of 16 waits with 1 left puts the cursor past itself, at the other process, whose step of 2 does not fit; the turn ends, and the other process is dispatched next even when the first is ready again. With two processes the worker chosen for a remainder is always the one at the cursor; `remainder_three_procs` is the case in which it is not, the three-worker case of the third external review of G2 (M1): A's step of 16 waits with 1 left while B is not ready, C is chosen and its step of 2 does not fit, the turn ends with the cursor at B, and once B is ready again the next turn goes to B, ahead of C. `variant_cursor_at_turn_end` moves the cursor at the end of the turn past the worker holding it then; `variant_first_in_line` puts it at a chosen worker that did not run, a reservation section 11 does not make, which is the same rotation with two processes and fires only on `remainder_three_procs`.

The ring cursor is the encoding (`me`): a unit of an app's turn puts it just past the app, which the model applies when the turn ends. The two are the same because every turn that ends has committed a unit: a turn with no unit yet still holds its dispatch credit of at least `MAXSTEP` (`dispatch_below_maxstep`, `no_progress`; a cutoff and a crossing keep the credit), and every unit fits that. No ghost checks the ring cursor itself (tracker `sched_ring_cursor_unchecked`). A round start sets the ring cursor one position further along than the last round's first.

## Period accounting

A turn belongs to the period in which it was dispatched. Its credit was lent from that period's allowance, its units are charged there (ghost `q`), and what it leaves unspent returns to the deficit and, only if no later period has been observed, to the allowance. A later period is observed at entry (`:host`) and at the end of a turn that committed a unit (`:end`). When it is observed while a turn is saved or at its end, the allowance becomes the cap and the turn is marked `old`: its units are counted in `ex`, not in `q`, and nothing of it returns to the new allowance. `period_cut_invariance` requires that an app whose turn crossed a boundary has its whole cap as allowance while that turn is in flight and at its end, before the return; `period_conservation` with the balance constraints that the turns dispatched in a period never spend more than the cap; `period_overspend` that a turn of an earlier period spends at most Q in the new one, so at most cap + Q is spent in a period; `allowance_over_cap` that nothing is banked. `period_overshoot_q` reaches exactly Q: the host cuts a turn of 128 before its first unit, a boundary passes, and the turn spends all 128 in the new period. `period_144` is the worked example: cap 144, a boundary inside the first 128-unit turn; cut with 18 left and resumed after the boundary or not cut, the books reach the same values.

## The halt

The processes of a halted app are ended by mandatory tranches in slot order, each visiting one slot at one price, whatever the visit finds, so the halt of an app of S slots takes S tranches. `sched.dl` states the price (`halt_tranche`, 4) as the price of the start of a reset and of a unit of a cleanup are stated: the dearest visit ends a live process in constant work and takes the deadline of its receive out of the order, as many matches as a unit of a cleanup plays. The last visit of a halt also looks for the next app that has halted, once over the app slots the host configured. Like every tranche price it is a hypothesis of the cost floor until a board measures it (`stop_interval_fits_target`). `config_halt_tranche` requires it to fit `MAXSTEP`, read from the case, so it relies on every case stating the design's `MAXSTEP` (tracker `cost_profile_in_specs`); `variant_halt_tranche_over_maxstep` fires it alone. Where the traversal stands, the halt of an app that has halted, and how many traversals do work in one period are not stated here: the first two are the scheduler model's and `spec/lifecycle`'s, the last `spec/budget`'s (H) with `spec/lifecycle`'s restart allowance.

## The collector

A collection runs in four phases, mark, compute, update and slide (section 6, "Collection"), and each phase's step has one price, read from the phase alone, so the price of a pending step is known without finding its work. `sched.dl` states, as facts the same in every case, the most units a step of each phase takes, a unit being the fixed work that section 6 lists and paid whether or not it finds what it looks for, with the step's price, which also covers the ending that the step ending mark or slide does (`collector_step`), the chunk of a move (8 words), the stretch of a payload without references (32 words) and the run of bitmap words cleared, or crossed without a mark (8), that bound one unit. Section 6 states the structure and leaves every figure here: the choice is 3 units for marking, 16 for computing, 4 for updating and 4 for the slide, so that a turn spent collecting is not many times as long as one spent computing; and a price of 16, `MAXSTEP`, for every phase. They were chosen by the collector's dearest steps measured on three boards (records:measurements/2026-12-25-collector-cost.md@b3e84a0). `config_collector_step` requires every price to fit `MAXSTEP`; `variant_collector_step_over_maxstep` (a slide step at 17) fires it alone. The turn model's `collecting` stands for the steps of any phase at one cost, which holds while every price fits `MAXSTEP`; `collect_phase_price` collects at the price, 96 units in six steps leaving 160 for the code, and the test requires a case collecting at each phase's price. A round whose steps mix phases of different prices is not explored; with every price at 16 there is none, and this is an argument, not a check. Whether a step stays within its units is a run-time check (design 6, Verification). The move chunk and the payload stretch are rows of `constant`, as named figures are in every specification. The phases and the figures make up the section `collector`, which needs no configuration: tools/gen/gen.rb reads it alone and renders it as `smlm_sched.h`, so the runtime takes every figure from here.

## Scaling

Every constant is a fact of the case (`quantum`, `maxstep`, `poll`); the carry limit is `MAXSTEP` - 1, derived. The largest offer is Q.

| | Design | Explorations | Worked examples and the cap sweep |
|---|---|---|---|
| Q | 512 | 32 (64 in `explore_cut`) | 128 (32 in `remainder_two_procs` and `remainder_three_procs`) |
| MAXSTEP | 16 | 16 | 16 |
| POLL | 32 | 32 (16 in `explore_cut`) | 32 |
| Weights | 1 to 8 | 1 and 2 | 1 and 2 |
| Period caps | for example 4,096 | 21, 24, 40 | 16 to 32, 17, 128, 144 |
| Unit costs | 1 to 16 | subsets of 1, 4, 5, 6, 8, 10, 16 | 1, 2, 5, 9, 16; 1, 6 and 16 in the sweep |

The scaling keeps: Q is a multiple of `MAXSTEP` and at least twice it, so a turn holds more than one largest unit; a cap is at least `MAXSTEP`; caps lie below, between and above one turn. It loses: Q = 16 x POLL (a scaled turn is one window, except in `explore_cut`, where it is four, with `POLL` = `MAXSTEP`); the worked examples keep a turn of 128, four windows, by choice, so that each is worked by hand in eight units of 16, and no rule reads how many windows a turn holds; weights above 2; caps of many turns.

## States explored

| Case | Reachable states | What varies |
|---|---|---|
| `explore_basic` | 8,194 | App a draws costs 1, 6, 16; app b only 16; cutoffs |
| `explore_mirror` | 19,934 | The same with the apps exchanged |
| `explore_both` | 25,868 | a draws 6 and 16, b 10 and 16; cutoffs |
| `explore_share` | 2,653 | Round count on; a draws 4 and 16, b 8 and 16 |
| `explore_caps` | 10,876 | Cap 21 on a; costs 5, 16; period boundaries; cutoffs |
| `explore_caps_both` | 9,149 | Caps 24 and 40; costs 8 and 16; period boundaries; cutoffs |
| `explore_procs` | 25,482 | Two processes in a (costs 6, 16); processes wait and wake; a saved turn's worker is ended; cutoffs |
| `explore_procs_cap` | 37,066 | The same under a cap of 40 with period boundaries, one app, costs 4 and 16 |
| `explore_cut` | 12,520 | One app, a turn of four windows, costs 5 and 16; cutoffs |
| `share_128_256`, `share_two_procs` | 789 each | None (deterministic) |
| `share_collect`, `share_collect_fragment`, `collect_phase_price` | 699, 1,277, 609 | None (deterministic) |
| `cutoff_78` | 1,462 | A cutoff with 78 left or none |
| `cutoff_88` | 333 | A cutoff with 40 left or none |
| `period_144` | 1,531 | Cap 144; a cutoff with 18 left or none; period boundaries |
| `period_overshoot_q` | 59 | Cap 128; a cutoff before the first unit or none; period boundaries |
| `yield_112` | 79 | A yield after any step |
| `review_cap17` | 89 | Period boundaries |
| `books_in_flight` | 5,654 | Cap 17; costs 2 and 16; a cutoff with 15 left or none; period boundaries |
| `remainder_two_procs` | 6,431 | Cap 17; two processes, costs 2 and 16; processes wait and wake; period boundaries |
| `remainder_three_procs` | 20,314 | The same with three processes |
| `uncapped_two_apps` | 6,703 | Three processes beside one of another app, cost 1; processes end |
| `uncapped_remainder` | 9,185 | Two processes, costs 1 and 2; processes end |
| `cap_sweep`, caps 16 to 32 | 3,077 in 17 runs | Costs 1, 6, 16; cutoffs |

That is 210,822 states under the rules of `sched.dl`, with no finding.

The test asserts each count. It also checks `cutoff_78` with the host cutting at every step boundary and with no cutoff, `period_144` with no cutoff, and `explore_cut` and `cutoff_88` in the single-step mode.

Bounds of the model, all stated as facts: two apps (`config_not_two_apps`); at most three processes per app (the facts of `slot`); the unit costs of a case; the host grants 8, 16 and 512. In every exploration with cutoffs the host may cut at every step boundary and resume, any number of times.

## Rules and the design

All of section 11, "Engine loop" and "Scheduling across apps".

| Design text | In `sched.dl` |
|---|---|
| Rule 1: the offer, eligibility, "A smaller offer is never dispatched" | `offer_of` (section `offer`), `verdict` (section `standing`), `dispatch_below_maxstep` |
| Rule 2 and "Dispatch": the first eligible app at or after the ring cursor; lent from the deficit and the allowance | The two dispatch rules of `:pick` |
| Rule 3: the books settled when an app's turn has ended, after the observation; no verdict while a turn is in flight | `give_back` (section `return`), `forfeits` (section `settle`), the settling rule of `:end`, `unsettled_books`, `negative_deficit`, `negative_allowance` |
| Rule 4: a round, Q x w, one position further along; nothing replenished on a wakeup | `refill` (section `replenish`), `round_pair`, the two round rules of `:pick`, the wakeup rules |
| "Every rotation is a cursor over a fixed order, and only a unit moves it"; "A holder that was chosen and did not run keeps no place" | `step_cursor`, `end_cursor` (section `cursor`), `first_ready`, `cursor_past_last`; `remainder_three_procs` |
| "A halt is one bounded change", its processes ended by tranches "each visiting one slot at one price": the price | `halt_tranche` (section `halt_figures`), `config_halt_tranche` |
| "A due entry is passed by nothing that was not due before it": the one price of the timers' tranche | `constant` row `timer_tranche` (section `timer_figures`), `config_timer_tranche` |
| "starting the reset of each device of an ended process, one bounded call for each": the one price of the tranche, a hypothesis like every tranche price until gate G7b settles it on a board (tracker `device_call_cost`); that nothing else of an end is mandatory, and that an unpaid start is kept, is the scheduler model's | `constant` row `reset_tranche` (section `reset_figures`), `config_reset_tranche` |
| "timers and the signals of devices" are ordinary service work: the one price of a tranche that delivers a device's signal, a hypothesis like the reset's; the order of the deliveries is `DeviceSource.tla`'s | `constant` row `watch_tranche` (section `watch_figures`), `config_watch_tranche` |
| "collection, the clearing of a frame stack and the cleanup of an ended process are charged per bounded step of the slot": the one price of a unit of a cleanup and the records of a ring that one unit takes, a hypothesis until a board measures it | `constant` rows `cleanup_step`, `cleanup_records` (section `cleanup_figures`), `config_cleanup_step` |
| Section 6, "A step pays for advancing its cursor", "The price of the next step comes from its phase": the units of each phase, one price per step covering its ending, the move chunk, the payload stretch and the run of bitmap words | `collector_phase`, `collector_step`, `constant` rows `move_chunk`, `payload_stretch` and `bitmap_stretch` (section `collector_figures` inside section `collector`), `config_collector_step` |
| The table of "The turn is judged when it is next": out of fuel, yielded, waiting, ended | The `:run` rules: unit, end (section `loop`), yield (section `yield`), the two waiting rules; section `kill` |
| "Polls"; "Single-step mode" | `runs`, `ends`, `run_mode`, `poll_distance`, `unpolled_window`, `turn_ends_early`, `negative_credit` |
| "Common prefix": every division of fuel commits a prefix, in either mode | `lu`, `twin`, `cut_invariance_less`, `cut_invariance_more` |
| "Progress": a dispatched turn holds at least `MAXSTEP` and commits a unit | `dispatch_below_maxstep`, `no_progress`; `idle_resume` only after a host call |
| "Conservation" | `round_conservation`, `period_conservation` (each is two constraints under one label: the app `me` and the other app) |
| "A host interrupt is not a new turn": the credit, worker, books and cursors saved; an ended worker's slot keeps the turn; charged to the dispatch period; at most Q more per period | The cutoff rule, `resume_credit` (section `resume`), `crosses` (section `period`), the column `old`, `resume_exceeds_saved`, `resume_depends_on_grant`, `saved_process_not_ready`, `running_process_not_ready`, `period_cut_invariance`, `period_overspend` |
| "Time and overload": the cap limits dispatch, no banking, a cap of at least `MAXSTEP` | `period_conservation`, `allowance_over_cap`, `config_cap_below_maxstep` |
| "Fuel share" of "What is guaranteed" | `round_end`, `share_below`, `share_disproportion` |

## Broken variants

A variant file begins with `# @replaces name`. The test builds its program from `sched.dl` without the rules between `# @section name` and `# @end name`, plus the variant's rules. A section holds only the rules some variant changes, so a variant restates no rule it leaves alone. Each breaks one rule; the table lists every constraint it fires, expectations included. Some invariants have no variant that fires them alone (tracker `sched_variants_not_isolated`). The test lists a label once for every constraint that fires, so a label that two constraints share appears twice when both do.

| Variant | What it breaks | Fires (on case) |
|---|---|---|
| `variant_old_loop` | An earlier turn loop: `while credit >= MAXSTEP`, so a turn ends at the first poll that finds less | `cut_invariance_less`, `turn_ends_early`, `round_not_expected` (`cutoff_88`: cut after 88 the turn stops at 8 of credit, 120 spent and 8 carried); also `cut_invariance_more` (`cutoff_78` with cutoffs everywhere) |
| `variant_wide_window` | A window holds the whole credit | `poll_distance` (`cutoff_88`: 127 after the first step) |
| `variant_window_unpolled` | A window is filled without a poll | `unpolled_window` (`cutoff_88`) |
| `variant_overdraw` | A window of `POLL` whatever the credit | `negative_credit`, `negative_allowance`, `verdict_not_reached` (`review_cap17`: a step of 16 on 1 of credit) |
| `variant_no_maxstep_rule` | An earlier rule 1: any offer above 0 is dispatched | `dispatch_below_maxstep`, `no_progress`, `verdict_not_reached`, `verdict_not_expected` (`review_cap17`, with deficit 112 and allowance 1); `dispatch_below_maxstep`, `no_progress` on every cap of `cap_sweep` |
| `variant_offer_ignores_deficit` | The offer ignores the deficit | `negative_deficit` (`explore_share`) |
| `variant_offer_ignores_cap` | The offer ignores the allowance | `negative_allowance`, `verdict_not_reached` (`review_cap17`) |
| `variant_unweighted` | A deficit of Q, not Q x w | `share_below`, `share_disproportion`, the round expectations (`share_128_256`) |
| `variant_deduct_offer` | The unspent credit of a turn is not returned | `round_conservation` (`explore_basic`); also `period_conservation`, `verdict_not_reached` (`review_cap17`) |
| `variant_period_return` | The unspent part of a turn of an earlier period returns to the new allowance | `allowance_over_cap`, `period_conservation` (`explore_caps_both`) |
| `variant_period_charge` | The earlier rule: a saved turn that crosses a boundary is charged to the new period | `period_cut_invariance`, `period_conservation` (`period_144`: the app is next offered 126, not 128) |
| `variant_resume_new_turn` | A resumption is a new turn sized by the host grant | `resume_exceeds_saved` (78 saved, 128 resumed), `resume_depends_on_grant`, `cut_invariance_less`, the resume expectations (`cutoff_78`); with `period_overspend` and `period_conservation` (`explore_caps_both` with app b alone) |
| `variant_yield_keeps_credit` | A yield drops the credit left | `round_conservation`, `share_below`, the round expectation (`yield_112`) |
| `variant_cursor_at_turn_end` | Only the end of a turn moves a cursor, past the worker holding the turn then | `cursor_past_last` (`remainder_two_procs`) |
| `variant_verdict_at_cursor` | A sleeper gives up its deficit when the ring cursor next stands at it | `unsettled_books`, its asleep half (`review_cap17`) |
| `variant_waiting_keeps_deficit` | An app whose last ready process waits keeps its deficit | `unsettled_books`, its waiting half (`explore_procs`) |
| `variant_kill_unready` | A worker ended from outside stops being ready while its slot holds the saved turn | `saved_process_not_ready`, `running_process_not_ready` (`explore_procs`) |
| `variant_first_in_line` | A worker chosen for a remainder that did not run is first in line: the end of the turn puts the cursor at it | `cursor_past_last` (`remainder_three_procs`; nothing on `remainder_two_procs`) |
| `variant_halt_tranche_over_maxstep` | A tranche of a halt priced at 17 | `config_halt_tranche` (`review_cap17`) |
| `variant_collector_step_over_maxstep` | A slide step priced at 17 | `config_collector_step` (`review_cap17`) |
| `variant_timer_tranche_over_maxstep` | A tranche of the source of timers priced at 17 | `config_timer_tranche` (`review_cap17`) |
| `variant_cleanup_step_over_maxstep` | A unit of a cleanup priced at 17 | `config_cleanup_step` (`review_cap17`) |
| `variant_clearing_step_over_maxstep` | A unit of the clearing of a stack priced at 17 | `config_clearing_step` (`review_cap17`) |
| `variant_reset_tranche_over_maxstep` | The start of a reset priced at 17 | `config_reset_tranche` (`review_cap17`) |
| `variant_watch_tranche_over_maxstep` | The delivery of a signal priced at 17 | `config_watch_tranche` (`review_cap17`) |

Every constraint of `sched.dl` fires in some variant or configuration test. A constraint that follows from others is not stated: an app's spending in a round is bounded by `round_conservation` with `negative_deficit` and `negative_credit`, and a period's by `period_conservation` with `negative_allowance` and `negative_credit`.

## Strata features used

- **Closed domains** (`phase`, `standing`, `event`, `observable`, `mode`) type every symbol column but an app's name. A rule, a constraint or a variant that misspells a name does not build (`ProgramError`), and a case that does has a `Dangling` finding. `test_names_are_checked` shows both.
- **Shared labels.** A constraint stated once for the app `me` and once for the other app has one label: `round_conservation`, `period_conservation`, `share_disproportion`, `cursor_past_last`. The two bounds of a cost share `config_step_cost` and `config_collect_cost`, and the two settled standings share `unsettled_books`. Labels that tell two invariants apart are kept (`cut_invariance_less` and `_more`, the `_not_reached` and `_not_expected` pairs).
- **Blocks.** A case states an app's `boot`, `cap`, `step_cost`, `collecting`, `blocks`, `yields`, `wakes` and expectations inside the block of its `app` fact.
- **Edits from text.** The cap sweep, the single-step runs and the configuration checks state the changed fact with `db.with(text:)`. Removing facts (`without`) and changing a keyed row (`replace`) stay row edits.

## Abstractions

- **Unit costs have no memory within a run.** Each unit draws its cost from the app's set. A cost asked before a host cutoff is kept (`nc`), because "a cost holds for the state it was asked in": a resumed turn runs that unit unless a host call (`:kill`) changed it. The reachable behaviors are a superset of the real ones.
- **Processes are interchangeable.** A process is ready or not. Waiting and finishing a cleanup are the same event, and so are waking and spawning. A process stops being ready only by a unit of its own; one ended from outside keeps its slot ready, so `:kill` changes only the pending unit.
- **Cutoffs fall at any step boundary** with a pending unit that fits the credit, and at `:pick`, where no turn is in flight, before a round or a dispatch: a stop seen at the poll, or a first unit that costs more than what is left, returns with nothing lent. This covers a stop request seen at a poll and a host grant of any size running out: whatever the grant, a run returns at a step boundary. The host grant is therefore not a column.
- **The grant is not a column.** A quantum is the smaller of the credit and what is left of the grant; here a grant shows only as the cutoff it causes, so a call's window is sized by the credit alone. A window that the grant makes smaller is the call's last, because it holds all that the call has left: no draw follows it, and the cutoff does. `spec/tla` has both (`WindowExact`).
- **Cutoffs also fall before the first unit of a dispatched turn**, which the engine never does: it prices the first unit before the round and the dispatch, and the hand-out that follows the dispatch in the same pass commits it. The wider set is kept because `period_overshoot_q` reaches the overshoot of exactly Q through it. It is also why this model admits a scheduler that dispatches, lends the credit and only then finds that the grant cannot pay the first unit: every state such a scheduler passes through is a state here. The scheduler test's own cases catch that order (`runtime/test/test_sched.c`, `test_grant_dispatches_nothing` and the three after it), as the G2 model's Select and HandOut state it. Narrowing the model: tracker `sched_spec_cut_before_first_unit`.
- **A period boundary is observed** at entry and at the end of a turn that committed a unit since the last observation, any number of times. Periods of every length are covered, including ones the real clock would never produce.
- **A process becomes ready only between turns** (`:pick`, `:host`), not by a unit of the turn in flight. The state after a unit wakes a sibling is reached by a dispatch with both processes ready and the cursor at the waking one, and a wakeup of the other app is the same as one at the next `:pick`; this is an argument, not a check.
- **The collector** takes the first units an app spends in each round, in steps of one fixed cost, which stands for the price of any phase ("The collector").
- **Not modeled:** service work (mandatory and ordinary, the service cap and alternation; of the halt only the tranches' figures are stated), the stop flag, deadlines, the grant's own arithmetic, quotas, the host CPU window, overload, rule 5, weights above 2, a third app, and the contents of a unit. They belong to the scheduler model planned in `spec/tla` (tracker `sched_tla_model`).

## Findings

No constraint fails under the rules of section 11 as it stands.

### Resolved

The findings written against design draft 0.4 and the gate G2 revisions are closed by the design sentences below.

| Finding | Decision | Design sentence (section 11) |
|---|---|---|
| Where the unspent part of a turn of an earlier period returns | To the deficit only; `variant_period_return` is the literal earlier reading | "what it leaves unspent returns to the deficit and not to a later period's allowance" |
| "less than Q" held only for a turn that had run a step before the boundary | At most Q; `period_overshoot_q` reaches it | "Within one period an app can therefore spend its cap plus the rest of one turn dispatched before it, and over all apps and sources that addition is at most Q." |
| Whether the host period is the period of the app caps, and whether service work at entry runs before a saved turn | One period for both caps; mandatory work first, then the turn in flight, then a new turn | "A period ... serves the app caps and the service cap alike." "Claims on a run's fuel are served in one order: mandatory work, the turn in flight, a new turn." |
| The verdict waited for the cursor's next visit (RV H5) | The books are settled when an app's turn ends; `variant_verdict_at_cursor` | Rule 3 |
| A remainder handed to a process whose unit does not fit it (RV H3) | It passes only if the unit fits; otherwise the turn ends and the cursor stays where it is | The table of "The turn is judged when it is next" |
| A worker chosen for a remainder that did not run was promised first place, which a worker becoming ready between the cursor and it takes (RV3 M1) | It keeps no place; `remainder_three_procs`, `variant_first_in_line` | "A holder that was chosen and did not run keeps no place: the cursor stays where it is, so a worker that becomes ready between the cursor and that holder goes first." |
| A halt tranche visited at most a bound of slots, so the tranches of a halt and their prices were not a function of the slot count (RV3 H1) | Every tranche visits one slot at one price, so a halt of S slots takes S of them | "each visiting one slot at one price" |
| A cursor moved at the end of a turn starves a holder behind a remainder (RV2 H3) | Only a unit moves a cursor; `variant_cursor_at_turn_end` | "Every rotation is a cursor over a fixed order, and only a unit moves it." |
| A saved turn whose process has ended | The slot keeps the turn for its cleanup; `variant_kill_unready` | "If the worker of a saved turn is ended meanwhile, its slot keeps the turn for its cleanup." |

### Open

None.
