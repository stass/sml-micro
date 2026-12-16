# spec/ownership

An executable model of how asynchronous I/O requests, physical transfers, pool blocks, loans and process restarts interact. It explores every interleaving of their transitions over small bounds and checks the ownership invariants in every reachable state. Section 13 of the [design](../../docs/design.md), "Races that must have one outcome", names this specification.

The model follows draft 0.4 of the design, and draft 0.5 for the block quota, which the second review corrected. It violates no invariant in any explored configuration. The ten findings of the previous version are decided in the design text, and the model now states those decisions as rules. So is the extent of the block quota. Five points are still open. The lists are under [Findings](#findings).

## Files

| File | Content |
|---|---|
| `ownership.dl` | The model: bounds, component states, transitions and the eight invariants. |
| `cases/small.dl`, `cases/quota.dl`, `cases/loans.dl`, `cases/pair.dl`, `cases/full.dl`, `cases/deep.dl` | Bounds of six configurations. |
| `variant_*.dl` | Nine broken variants. Each replaces one rule of `ownership.dl`. |
| `test_ownership.rb` | The test. |

```sh
ruby -I tools/strata/lib spec/ownership/test_ownership.rb
```

The test takes about one minute. With `OWNERSHIP_DEEP=1` it also explores `cases/full.dl` and `cases/deep.dl`, which takes about three and a half minutes more. With `OWNERSHIP_STATS=1` it prints the counts in the table under [States explored](#states-explored).

## What is modelled

The world is one app with one process slot, up to two request slots, one driver adapter with up to two transfer records and a receive queue, and a pool of up to two blocks. The process can hold one loan, and the app has a block quota.

### State encoding

One row of the relation `reach` is one state of the world.

| Column | Meaning | Values |
|---|---|---|
| `p`, `pg` | Process slot: state and generation | `live`, `dead`, `exhausted`; 0..3 |
| `r0`, `r1` | Request slots | a row of `rval`: state, generation and, for a completed input request, its block |
| `x0`, `x1` | Transfer records | a row of `xval`: state, stored identity (process generation, request slot, request generation) and block |
| `bf` | The pool's record of both blocks | a row of `bval`: one state per block |
| `lb` | The block the process views through a loan | 0, 1, or -1 for no loan |

A component value is a string that spells its fields, for example `"abandoned p0 s0 g1 b1"` for a transfer record, `"submitted_in g1"` or `"completed g1 b0"` for a request slot and `"device,free"` for the pool. A state therefore reads without decoding in a finding or a dump. The tables `rval`, `xval` and `bval` hold the fields of every value, and the rules read fields through them.

| Component | States |
|---|---|
| Request slot | `free`, `reserved`, `submitted_in`, `submitted_out`, `completed`, `timed_out`, `cancelled`, `observed`, and the error states `double` and `misdelivered` |
| Transfer record | `free`, `reserved`, `active`, `done`, `abandoned`, `late` |
| Block | `free`, `held` (Writer or Sealed, with a reserved transfer), `device` (DeviceRx or DeviceTx), `ready` (with a completed input request), `borrowed` (on loan from that request), `owned`, `queued` (in the driver's receive queue), `lent` (on loan from that queue) |

A component the case does not have is `absent`.

Five points of the encoding need explanation.

- **Direction.** A submitted request records whether it is input or output, because the direction decides where the block goes on completion. `reserved` is always output: it is the state in which the writer callback runs.
- **`late`.** A transfer is `late` when it is both abandoned and done: its request went first and its interrupt came afterwards. The engine cannot tell `late` from `done`. It sees a done flag and a stored identity. The model keeps the two apart so that it can say whether a publication reached the right request.
- **No retired state.** The design's table has a row Retired and a row "Record reusable". The text says the engine "retires the transfer and frees the record" in the step that processes it, so the model has one step and no state between the two rows. It does the same when the driver confirms quiet.
- **Error states.** When the engine publishes a completion, the table `outcome` gives the request's next state from the state it was in and from whether the transfer still belonged to it. A submitted request that receives the completion of a `done` transfer becomes `completed`. Every other combination gives `double` or `misdelivered`. The engine's test `matched` decides whether to publish. It is separate from `outcome`, so a wrong test produces an error state instead of being impossible to express.
- **Order of transfer records.** Nothing refers to a transfer record by its position. A state lists the two record values in string order, so exchanging the records gives the same state and each state is counted once. The table `xsel` lets a transition or a constraint name either record. The previous version of this specification counted both orders, so its state counts are not comparable with the ones below.

### Bounds

A case file states the bounds as facts.

| Fact | Meaning |
|---|---|
| `request_slot(id:)` | A request slot of the app that exists (0, 1) |
| `buffer(id:)` | A pool block that exists (0, 1) |
| `transfer_records(n:)` | Number of transfer records (1, 2) |
| `proc_gen_max(n:)` | Last process generation (0..3). The process slot is retired instead of wrapping. |
| `req_gen_modulus(n:)` | Number of request generations (1..4). They are 0..n-1 and wrap. |
| `loan_quota(n:)` | Loans the process may hold (0, 1) |
| `block_quota(n:)` | Blocks the app may hold (0..2) |
| `rx_queue_depth(n:)` | Receive queue depth of the driver (0..2) |

Three constraints check the bounds themselves. `records_not_covered` and `blocks_not_covered` are the two checks of admission (13 "Quarantine is not a separate pool"): the transfer records cover the request slots, and the blocks cover the block quota together with the receive queue. `generations_too_few` requires more request generations than transfer records, so that the skip rule always finds a value. With 32 bits it always does.

### States explored

| Case | Request slots | Process generations | Request generations | Loan | Block quota | Receive queue | Reachable states | Derived rows | Steps |
|---|---|---|---|---|---|---|---|---|---|
| `small.dl` | 1 | 0..1 | 0..2 | 1 | 2 | 0 | 2,718 | 12,484 | 554,619 |
| `quota.dl` | 1 | 0..1 | 0..2 | 1 | 1 | 0 | 336 | 10,102 | 84,160 |
| `loans.dl` | 1 | 0..3 | 0..3 | 1 | 1 | 1 | 3,008 | 38,450 | 1,034,779 |
| `pair.dl` | 2 | 0 | 0..2 | 1 | 2 | 0 | 40,257 | 51,390 | 8,928,319 |
| `full.dl` | 2 | 0..1 | 0..2 | 1 | 2 | 0 | 111,618 | 134,621 | 31,701,070 |
| `deep.dl` | 2 | 0..2 | 0..2 | 0 | 2 | 0 | 192,231 | 234,304 | 62,596,558 |

Every case has two transfer records and two blocks. With a block quota of one (`quota.dl`, `loans.dl`) the app never has two transfers outstanding, which is why those two cases are small; with a quota of two and two blocks the quota never refuses what the pool would grant, so the state counts of `pair.dl`, `full.dl` and `deep.dl` are the same as before the block of an abandoned transfer was charged. All cases stay inside Strata's default limits of 2,097,152 derived rows and 100,000,000 steps. The test asserts each state count.

One model covers everything, and the cases divide the depth. `small.dl` is the smallest world in which every transition of a request can happen, and the broken variants run on it. Its block quota is two, because the ABA case needs two transfers outstanding at once and the block of an abandoned transfer counts against the quota. `quota.dl` is `small.dl` with a block quota of one: the app never has two blocks out of the pool, and the two variants about the quota run on it. `loans.dl` has one request slot in depth: a loan, the receive queue, four process generations and four request generations. `pair.dl` has two request slots and two requests in flight, with one process generation, so the process ends and does not restart. These four are the default test. `full.dl` adds a restart to `pair.dl`, and `deep.dl` has two request slots and three generations at both levels without loans. Those two run only with `OWNERSHIP_DEEP=1`. The receive queue together with two request slots, and a loan together with two request slots and three process generations, were not explored.

## Transitions

Each rule with the head `reach` is one atomic transition. A transition whose condition does not hold has no rule instance and changes nothing, which is how a submission that returns `Busy` is modelled.

| Transition | Effect | Design source |
|---|---|---|
| begin | Takes a free request slot, a free transfer record and a free block together, within the block quota. For output the request and the record are `reserved` and the block is `held`. For input the request is `submitted_in`, the record `active` and the block `device`, in the same step. The record stores the submission's identity. | 13 "Requests and transfers": "The reserved state lasts only while the writer callback"; "Identity" |
| start | The writer callback returns `Ok`: request `reserved` to `submitted_out`, transfer to `active`, block to `device`. | 13 "Scoped resources", Output |
| unreserve | The writer callback returns `Err`: block and record are free, the slot is released. | 13 "Scoped resources", Output |
| interrupt | `active` to `done`, or `abandoned` to `late`. Reads no request and no process state, so it can come at any later time. | 13 "Completion storage"; "Streams and DMA", reset during a transfer |
| complete | For a `done` or `late` transfer that passes the test `matched`: publishes the result and frees the record. The block of an input request becomes `ready` and stays with the request. The block of an output request is free. | 13 "Requests and transfers": "The engine processes a done transfer in one step" |
| advance | For a `done` or `late` transfer that fails the test: publishes nothing, frees the record, returns the block. | same paragraph: "In every case"; 13 "Races": "only advances the transfer" |
| timeout, cancel | A submitted request becomes `timed_out` or `cancelled`. Its transfer becomes `abandoned`, or `late` if the interrupt had already come. The block stays with the transfer. | 13 "Races"; "Requests and transfers" |
| quiet | The driver confirms quiet for an `abandoned` transfer: the record is free and its block returns to the pool. | 13 "Requests and transfers": "confirms that the hardware is quiet" |
| fill | The driver moves a free block into its receive queue, up to the queue depth. | 13 "Requests and transfers": "up to the queue depth" |
| observe | A request with a result becomes `observed`. For a completed input request this opens a loan: its block becomes `borrowed` and the process views it. | 13 "Requests and transfers": "Observing is a scoped call" |
| release | An `observed` slot becomes `free` with the next generation. The generation wraps and skips every value that an in-use transfer record of the slot names. | 13 "Identity" |
| take, drop | A free block becomes `owned` within the block quota, and back. | 13 "Scoped resources", slotted; "Buffers and loans" |
| take received | A `queued` block becomes `lent` and the process views it. | 19: `Rx.take` |
| return | The loan ends: a `borrowed` or `lent` block is free. | 13 "Scoped resources"; "Buffers and loans" |
| end | Possible in every state with a live process, for an exit, a fault or an expired loan. The process generation advances, or the process slot becomes `exhausted`. Every request slot that is not free is released, with the generation rule of release applied to the records as they are after the end. `reserved` transfers are free, `active` ones `abandoned`, `done` ones `late`. `held`, `ready`, `borrowed`, `lent` and `owned` blocks are free. The loan is gone. | 12 "Failure and supervision"; 13 "Requests and transfers": "ends in the reserved state", "if the process ends first"; "Loan expiry does not depend on the borrower running" |
| restart | `dead` to `live`. | 12 "Failure and supervision" |

The engine's test `matched` holds when the process slot is live with the stored process generation, the request slot named by the record has the stored request generation, and that request is submitted.

The block quota counts every block taken for the app from the moment it is taken until it is back in the pool (13 "Requests and transfers"). The engine's count, which the guards of begin and take use, is a `held`, `ready`, `borrowed` or `owned` block by the pool's record (`bcharge`), and the block of an `active`, `done`, `abandoned` or `late` transfer by its record (`xcharge`). The charge of a transfer is read from the record alone, so it outlives the release of the request slot and the end of the process, and it ends in the step that retires the transfer. The receive queue depth counts `queued` and `lent` blocks.

## Invariants

| Constraint | Statement |
|---|---|
| `double_delivery` | No request is in the state `double`: no request has two results published. |
| `misdelivery` | No request is in the state `misdelivered`: no completion is published to a request other than the one its transfer was submitted for. |
| `identity_not_unique` | No request that is reserved or submitted has the process generation, slot and request generation that an `abandoned` or `late` transfer record stores. |
| `use_after_release` | While a transfer is `active` or `abandoned`, the pool records its block as `device`. While the process views a block through a loan, the pool records it as `borrowed` or `lent`. |
| `not_one_owner` | Every block has exactly one claimant: the pool's free list, the driver's receive queue, one transfer record in use, one request (its completed input block), the loan, or the live process (an `owned` block). |
| `leak_at_quiescence` | With no live process, no loan, no `active` or `abandoned` transfer and no completion waiting for the engine, every block is free or in the driver's receive queue, and no record is `reserved`. |
| `capacity_not_reserved` | In every state in which a process can end, the transfers that are or would become abandoned fit in the capacity that holds abandoned transfers. In the faithful model this capacity is the transfer records themselves. |
| `over_quota` | The blocks taken for the app and not back in the pool never exceed the block quota. The count is the ledger: the blocks that the pool records as `held`, `device`, `ready`, `borrowed` or `owned`. It is taken from the block states alone and shares nothing with the count that the submission guard uses (`bcharge`, `xcharge`), so an error in that count is not hidden by the invariant. `device` is the app's because the model has no block that a receiving driver is still filling. |

The test also checks, in Ruby over every state of `pair.dl` and `loans.dl`:

- A request in `reserved` or a submitted state has exactly one transfer record that still belongs to it, with the request's identity, and no other record belongs to a request.
- The block of a completed input request is `ready` in the pool's record, and no other block is.
- No request waits for a transfer unless the process is live.
- The blocks charged to the app, counted in Ruby as the design states the charge, never exceed the block quota. With room in the quota a free block exists, whatever is abandoned ("a free quota always finds a block"). With a free request slot as well and no `abandoned` or `late` transfer, a free transfer record exists. This is what the two checks of admission promise.

## Broken variants

Each variant file states `replaced(rule: ...)` for one guarded rule of `ownership.dl` and gives a wrong rule in its place. The test runs each one on `cases/small.dl`, and the two about the quota on `cases/quota.dl`, and asserts which constraints fire.

| Variant | Change | Constraints that fire |
|---|---|---|
| `variant_drop_late.dl` | A completion that is not published is dropped and its record goes straight to `free`. | `leak_at_quiescence`, `not_one_owner` |
| `variant_release_on_timeout.dl` | The timeout returns the block to the pool. | `use_after_release`, `not_one_owner` |
| `variant_slot_identity.dl` | The engine matches by request slot only, without generations. | `misdelivery` |
| `variant_resume_after_expiry.dl` | Loan expiry reclaims the block and leaves the borrower live with its view. | `use_after_release`, `not_one_owner` |
| `variant_publish_twice.dl` | The engine matches by identity and does not check that the request is still submitted. | `double_delivery` |
| `variant_gen_wrap.dl` | A request generation wraps without skipping. | `identity_not_unique`, `misdelivery` |
| `variant_quarantine_pool.dl` | Quarantine is a separate pool with room for one transfer. | `capacity_not_reserved` |
| `variant_ready_uncharged.dl` | A completed input block does not count against the block quota. | `over_quota` |
| `variant_abandoned_uncharged.dl` | The block of an `abandoned` or `late` transfer does not count against the block quota. This was the model's rule before the second review. | `over_quota` |

The shortest trace of each:

- **drop_late.** Submit, timeout, interrupt, then the engine drops the completion: the record is free and block 0 is still `device`. The process ends. Nothing is pending and block 0 is not free.
- **release_on_timeout.** Submit, timeout: block 0 is free while its transfer is abandoned. After observe and release, a second submission takes block 0 again, and two records hold it.
- **slot_identity.** This is the ABA case. Submit, timeout: the transfer of (process generation 0, slot 0, request generation 0) is abandoned. Observe, release and submit again: slot 0 holds a submitted request of generation 1. The interrupt of the first transfer arrives, and the engine publishes it to the new request.
- **resume_after_expiry.** Submit input, interrupt, complete, observe, then the loan expires: block 0 is free and the process still views it.
- **publish_twice.** Submit, timeout, interrupt: the request is `timed_out` and still has its identity, so the completion is published as a second result.
- **gen_wrap.** With request generations 0..2: a request of generation 0 times out and its transfer stays abandoned. The slot is released and used at generations 1 and 2, and the third release takes it back to 0. A new request of generation 0 is submitted. It has the identity that the abandoned transfer stores, and the interrupt of that transfer completes it. The faithful rule releases the slot to generation 1 instead.
- **quarantine_pool.** Submit, timeout, observe, release, submit: one transfer is abandoned and one is active. Ending the process now needs two places.
- **ready_uncharged.** Submit input, interrupt, complete: block 0 is `ready` and counts as nothing. The process takes block 1 as an owned block, and holds two blocks with a quota of one.
- **abandoned_uncharged.** Submit with block 0, timeout: the transfer is abandoned and its block counts as nothing. Observe, release and submit again with block 1: two blocks are the device's with a quota of one.

## Strata features used

- **Closed domains (R62) and intervals (R30).** The state names (`pstate`, `rstate`, `xstate`, `bstate`) and the guarded design rules (`design_rule`) are relations whose rows `ownership.dl` states and no rule derives. A rule, a constraint or a variant rule that names a state or a design rule outside them, or an integer outside its column's interval, is refused when the program is built. `test_misspelt_names_are_refused` asserts it for each domain. A misspelt name in a fact, such as the `replaced(rule: ...)` of a variant or a row of a table like `submitted`, is a `Dangling` finding when a case is checked. Two comparisons are outside the check, because their variable is bound only by the domain's own first column, which is a plain symbol: `st != :absent` in the rule of `rval` and `p != :live` in a rule of `bclaim`.
- **Shared labels (R47).** `use_after_release` is two constraints with one label, one for the hardware and one for the borrower, and `leak_at_quiescence` is two, one for a block and one for a record. Each was one constraint over a helper relation (`stale_use`, `leaked`) that joined the two bodies and told them apart by a column `user` or `what`. The form of these findings changed with it: they have no `user` or `what` binding, and each carries the variables of its own constraint instead, the record `xa` and its state `st` for the hardware, the pool's record `o` of the block for the hardware, the borrower and a leaked block, and `xa` for a leaked record. The location of a finding says which constraint it is. No verdict changed, and the state counts, derived rows and steps are the same.
- **Not used.** A case is one complete list of bounds with no repeated column, and a variant replaces a rule, so blocks, parent clauses and edits from text would shorten nothing here. The state names stay as they are because the component values spell them.

## Abstractions

- **One app, one process slot, one driver.** The app slot, the app generation and the process slot of the identity are not modelled. A process slot whose generation would wrap therefore stays `exhausted`, because no app level exists to re-admit it. A request slot records the process that holds it. With one process slot the holder of a slot in use is always the live process in its current generation, so the model stores no holder. Messages, registrations, routes and `InMailbox` blocks are outside the model.
- **Time.** A timeout, a loan deadline, the stop poll and a restart backoff are transitions that may happen whenever their condition holds. No duration is modelled.
- **Status and data.** A completion carries no status, length or payload. Partial completion, truncation and a DMA error are all the transition interrupt.
- **Block states.** Writer and Sealed are one state, `held`. A sealed block that a process owns cannot be submitted for output; submission always takes a free block.
- **Scoped calls.** A writer callback, an observing call and `Rx.take` nest in the VM, and the inner one returns first. The model does not keep that order: while a callback runs, every other transition of the process is possible, including the release of the request that is being observed. The model therefore allows more interleavings than the VM does, which is safe for the invariants. A writer callback needs none of the granted loans in the model.
- **Receive queue.** The driver fills a queue block in one step, and a queued block stays queued until a process takes it. A block that the driver is still filling, and a frame it drops or overwrites, are not modelled.
- **Streams.** Circular DMA rings, spans lent directly from a ring and samples that own no resource are not modelled.
- **Loan expiry.** A running borrower and a borrower inside a native import are not separate states. Until the engine ends such a borrower it is an ordinary live process, and the transition end is possible in every live state. A loan that has been returned leaves nothing for a passed deadline to act on.
- **Supervision policy.** A dead process may restart or stay dead. Restart limits, escalation to stopping the app and the three-stage board policy for a driver that never confirms quiet are not modelled.
- **The doorbell.** The event ring and its overflow flag are not modelled. The engine may process any transfer whose done flag is set.

## Findings

No invariant fails in the model.

### Resolved in design draft 0.4

Each entry gives the finding of the previous version of this specification, the decision, and the design sentence that states it. All quotations are from section 13.

1. **Is Reserved a state or half of an atomic submit?** It is a state for output only. "The reserved state lasts only while the writer callback of `Tx.send` runs: the slot, the record and the block are taken before the callback, and the transfer is submitted when it returns. An input request is reserved and submitted in one step. A process that ends in the reserved state frees the record and the block at once, because the hardware never saw them." The model's transitions begin, start, unreserve and end follow this.
2. **What moves a transfer from Done to Retired, and what does an interrupt do to an abandoned transfer?** The engine's step does, always. "The engine processes a done transfer in one step. [...] In every case it then retires the transfer and frees the record. An abandoned transfer is retired when its completion interrupt arrives, or when the driver has cancelled it and confirms that the hardware is quiet." The model drops the state `retired` and the transition recycle. Open point 1 is about the second sentence.
3. **Where does an input block go on completion, and who owns a Ready block?** The request does. "The block of a completed input request stays with the request until the process observes it. Observing is a scoped call that lends the block and returns it to the pool afterwards. [...] it returns to the pool if the process ends first." The request value carries the block, and `not_one_owner` counts the request as its claimant.
4. **The completion test is a conjunction that no subsection states whole.** Now stated. "It publishes a result only if three things hold together: the identity in the record equals the current identity of the request slot, the request is still submitted, and its process is alive." In the model the third condition follows from the second: ending a process releases its request slots in the same step, so no request is submitted without a live process. The test checks this over every state of `pair.dl` and `loans.dl`.
5. **A Ready block has no slot and no quota.** It has both. It stays with its request slot (point 3), and "The block counts against the app's quota from submission until then". The constraint `over_quota` and `variant_ready_uncharged.dl` are new. Point 11 is about the extent of the charge.
6. **Admission does not guarantee that a granted request can be submitted.** Accepted and named. "A submission that finds no free transfer record takes nothing and returns `Busy`." and "It does not make every submission succeed: a record held by an abandoned transfer is unavailable until it is retired, and a submission returns `Busy` meanwhile." The test `test_submission_can_be_busy` reaches the state. Point 12 is the same question for blocks.
7. **The design does not say when a request generation advances.** "A request generation advances when its slot is released. It is 32 bits and it wraps [...] When it advances it skips every value still named by an outstanding transfer record of that slot". This replaces the earlier rule that retired a request slot whose generation would wrap. Request slots are also per app now ("requests and owned blocks per app. Each slot records the process that holds it"), so the model no longer resets them to generation 0 when the process restarts. `misdelivery` and the new `identity_not_unique` hold across the wrap in every case, and both fire in `variant_gen_wrap.dl`, which wraps without skipping. Process generations still do not wrap: "a process slot whose generation would wrap is retired until its app is re-admitted".
8. **"Quiet" has to exclude a later interrupt for the same record.** It is the driver's obligation. "That confirmation is the driver's promise that no later interrupt will write to the record. A driver that cannot make the promise resets the device first." The model has no interrupt transition for a free record. Open point 2 is the opposite order.
9. **A running borrower that returns the loan after the deadline and before the stop poll.** "If the callback has already returned the loan by then, nothing happens." In the model the end for an expired loan is possible only while the loan is open.
10. **"Every buffer returned once the hardware is quiet" needs one more condition.** Added: "every buffer returned once the hardware is quiet and the engine has processed the pending completions". This is the constraint `leak_at_quiescence` as it was.

### Resolved in design draft 0.5

Two points that were open against draft 0.4. Both quotations are from the paragraph of 13 "Requests and transfers" that begins "A block that a request holds counts against the app's quota".

11. **Which blocks the quota counts, and until when.** Draft 0.4 charged "the block of a completed input request" and said nothing about an output block or about the block of a request that timed out or was cancelled. Now stated: "A block that a request holds counts against the app's quota from the moment it is taken until it is back in the pool: through the writer callback and the transfer for output, through the transfer and the observation for input, and through the abandoned state if the request goes away." The model had ended the charge when the request timed out or was cancelled. It now charges the block of an `abandoned` or `late` transfer until the transfer is retired, also after the slot is released and after the process has ended. `variant_abandoned_uncharged.dl` is the earlier rule, and `over_quota` fires in it.
12. **A submission could find the pool empty although a request slot, a transfer record and the quota were all available.** It cannot. "Since admission covers every quota with real blocks, a free quota always finds a block. An app whose quota is taken up by abandoned transfers gets `Busy`." The state came from the earlier rule of point 11, in which an abandoned transfer held a block that no quota counted. The submission now fails on the quota instead of on the pool. The tests `test_abandoned_transfer_fills_the_quota` and `test_the_charge_outlives_the_request_and_the_process` replace `test_pool_can_be_empty_within_quota`: in `quota.dl`, after submit, timeout, observe and release, the request slot, a transfer record and block 1 are free, and no state has a second transfer or a second block out of the pool. The test also checks over every state of `pair.dl` and `loans.dl` that room in the quota implies a free block.

### Second review

- **F06** (this specification disagreed with the design on when a block stops counting against the quota, and `over_quota` used the same count as the submission guard): fixed as points 11 and 12 above, and `over_quota` now reads the ledger of block states instead of `xcharge`.
- The other parts of F06 (two processes of one app, app generations, scopes) are not attempted here; they are scheduled for a later design gate.

### Open

Each entry is a place where the design is still ambiguous or silent, or something this specification does not explore, with the choice the model makes.

1. **"An abandoned transfer is retired when its completion interrupt arrives."** 13 "Completion storage" says the handler only writes the status and sets the done flag. The record and the block can be freed only on the engine thread. *Choice:* the interrupt makes an abandoned transfer a done one, and the engine's step retires it. Until that step the record is in use and the block is the device's.
2. **A confirmation of quiet that arrives after the interrupt path has retired the transfer.** The driver cancels an abandoned transfer, the hardware completes it first, the engine processes the completion and frees the record, and a new submission takes the record. If the driver's confirmation then names the record, it retires the new transfer while the hardware owns its block. The design gives the promise for one order only (no interrupt after the confirmation). *Choice:* the transition quiet applies to an `abandoned` transfer only, and the model assumes that a confirmation never refers to a later transfer in the same record. The port contract should say that the confirmation names the transfer, or that the driver checks the done flag and confirms on the engine thread. The model cannot show this failure, because it has no state for a confirmation in flight.
3. **Is the end of a process a release?** 12 "Failure and supervision" says the engine "cancels the process's registrations and requests". 13 "Identity" says a generation "advances when its slot is released". *Choice:* a slot that the process held advances and skips when the process ends, and a free slot keeps its generation. Not advancing would also be safe, because the process generation in the identity differs afterwards.
4. **A block on loan from a receive queue.** The queue depth covers blocks "that nobody has taken yet", and the design does not say what a block counts against after `Rx.take` has lent it. *Choice:* it counts against the queue depth until its loan returns, and never against the app's quota.
5. **Not explored.**
   - Two processes of one app that share its request slots and its block quota. The holder that a slot records, and the return of one process's blocks while another lives, have no counterpart in the model. Nothing in the model distinguishes a quota per app from a quota per process.
   - Which loan an expiry refers to. "If the callback has already returned the loan by then, nothing happens" needs the engine to tell the expired loan from one that the process opened after returning it and before the stop poll. Ending the process is safe for ownership in every state, so the model cannot tell the two readings apart.
   - Whether a writer callback uses one of the granted loans and has a deadline. 13 "Scoped resources" says "Loans and writers work this way" and bounds nesting by "the number of loans the manifest grants". The model gives a writer neither.
   - Releasing a request slot before its result is observed. The table goes from Observed to "Slot reusable" and no text describes an earlier explicit release. The model releases only an observed slot, and ends the process for everything else.
   - The product of two request slots, a loan and more than two process generations beyond the bounds of the cases above.
