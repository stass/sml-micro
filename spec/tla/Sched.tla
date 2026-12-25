------------------------------- MODULE Sched -------------------------------
(***************************************************************************)
(* The scheduler model: the engine loop, scheduling across apps and        *)
(* service work as a transition system, with the host, the clock, the      *)
(* alarm and the producers as its environment.                             *)
(*                                                                         *)
(* Layout of the module:                                                   *)
(*   1. Constants and the conditions the design puts on them.              *)
(*   2. State.                                                             *)
(*   3. Derived predicates and the rule (Pending): pure functions of the   *)
(*      saved state.                                                       *)
(*   4. The engine's actions.  Exactly one is enabled in a running engine  *)
(*      (the loop's phase `pc` selects it), so the engine is deterministic *)
(*      up to the environment's choices made inside an action (the next    *)
(*      pending unit of a worker, the phase after a long absence).         *)
(*   5. The environment's actions: the host's calls, the clock, the        *)
(*      alarm, stop requests, producers.                                   *)
(*   6. Environment assumptions, kept apart from the properties.           *)
(*   7. Properties.  Each names the design rule it checks.  A property     *)
(*      about one step (an "action property") is evaluated on every step  *)
(*      by StepOK and recorded in the ghost `bad`; the invariant of the    *)
(*      same name says the set does not hold it.                           *)
(*   8. Specifications and the scenario constants the configs use.         *)
(*                                                                         *)
(* Abstractions (see README.md, "Scheduler model"):                        *)
(*   - Time is kept relative to the engine's clock value: `lag` is the     *)
(*     true clock minus the engine's value and saturates at LagMax; every  *)
(*     deadline and the next period boundary are distances from the        *)
(*     engine's value.  Tick moves only `lag`; an observation subtracts    *)
(*     `lag` from every distance.  Nothing counts up.                      *)
(*   - A device is a count: what a reset does is Device.tla's subject.     *)
(*   - A halt tranche visits one slot.                                     *)
(*   - A call pays unit by unit.  How an interpreter pays a run of steps   *)
(*     at once is Window.tla's subject, which shows that its polls fall at *)
(*     the fuel counts of a call that pays unit by unit.                   *)
(*   - Units carry an effect chosen by the environment when the worker     *)
(*     becomes ready or commits a unit; the cost of a unit is a constant   *)
(*     of the configuration's choice set.                                  *)
(***************************************************************************)
EXTENDS Integers, Sequences, FiniteSets, TLC

(***************************************************************************)
(* 1. Constants                                                            *)
(***************************************************************************)
CONSTANTS
    NA, NP, NS,        \* apps 1..NA, process slots 1..NP, sources 1..NS
    Owner,             \* [1..NP -> 1..NA]: the app of each process slot
    MAXSTEP, POLL, Q,  \* spec/isa holds the design's values
    Weight,            \* [Apps -> Nat \ {0}]
    Cap,               \* [Apps -> Nat]: fuel cap per period, 0 = no cap
    SvcCap,            \* service cap per period, 0 = no cap
    PERIOD,            \* ticks per period
    StepCosts,         \* [Procs -> SUBSET 1..MAXSTEP]
    Eff,               \* [Procs -> SUBSET StepEffects]: what a step may do
    InitSt,            \* [Procs -> {"live", "wait", "free"}]
    CleanCosts,        \* costs of a cleanup unit of an ended slot
    CleanEffs,         \* SUBSET {"cmore", "cdone"}
    TrCosts,           \* costs of an ordinary service tranche
    TrEffs,            \* SUBSET {"tmore", "tlast"}
    SrcWakes,          \* processes a released record may wake
    HaltCost, ResetCost,   \* mandatory tranches (spec/sched)
    Devs,              \* [Procs -> Nat]: the devices each slot holds
    Grants,            \* grants the host passes to smlm_run
    RunDls,            \* run deadlines, in ticks from the call; -1 = never
    RingCap,           \* records a ring holds
    StepMode,          \* single-step mode
    Stoppable,         \* apps the host may stop with smlm_stop
    Changeable,        \* processes whose pending unit a host call may change
    Busy,              \* processes that never wait and never end (EnvBusy)
    EnvStops,          \* whether the environment requests stops
    Fault              \* "none", or the one fault a broken config selects

Apps    == 1..NA
Procs   == 1..NP
Srcs    == (NP + 1)..(NP + NS)
Workers == 1..(NP + NS)
MW      == 0           \* the mandatory queue, as a worker
NoW     == -1          \* no worker
NEVER   == -1          \* no time

StepEffects == {"more", "yield", "wait", "end", "halt", "spawn",
                "send", "withdraw"}

Faults == {"none", "keep_fragment", "overdraw", "grant_fits", "turn_first",
           "halt_lazy", "ack_at_entry",
           "observe_every_end", "credit_only", "period_return",
           "need_shortfall", "wake_no_period", "mand_credit", "keep_queue",
           "quantum_poll", "rest_lost", "fill_unpolled", "draw_unpaid",
           "keep_nofit", "pass_unfit", "arm_unset", "step_wide",
           "stop_ends_turn",
           "pcur_stuck", "scur_stuck", "reset_lazy", "reset_once",
           "reset_at_return", "end_unqueued", "halt_unqueued",
           "end_in_front",
           "halt_goes_on", "entry_unobserved", "keep_stop",
           "poll_once", "credit_by_left",
           "entry_acts", "withdraw_kept",
           "alone_source", "alone_app", "alone_mandatory", "alone_quota",
           "alone_round", "alone_sibling"}

Min(x, y) == IF x < y THEN x ELSE y
Max(x, y) == IF x < y THEN y ELSE x
MinS(S)   == CHOOSE x \in S : \A y \in S : x <= y
MaxS(S)   == CHOOSE x \in S : \A y \in S : x >= y

\* The rules' conditions on the constants.
ASSUME /\ NA >= 1 /\ NP >= 1 /\ NS >= 0
       /\ Owner \in [Procs -> Apps]
       /\ MAXSTEP >= 1 /\ POLL >= MAXSTEP
       /\ Q >= MAXSTEP     \* else no offer reaches MAXSTEP: no turn at all
       /\ DOMAIN Weight = Apps /\ \A a \in Apps : Weight[a] >= 1
       /\ \A a \in Apps : Cap[a] = 0 \/ Cap[a] >= MAXSTEP
       /\ SvcCap = 0 \/ SvcCap >= MAXSTEP
       /\ \A p \in Procs : StepCosts[p] \subseteq 1..MAXSTEP
       /\ \A p \in Procs : Eff[p] \subseteq StepEffects
       /\ CleanCosts \cup TrCosts \cup {HaltCost, ResetCost}
            \subseteq 1..MAXSTEP
       /\ CleanEffs # {} /\ CleanEffs \subseteq {"cmore", "cdone"}
       /\ TrEffs # {} /\ TrEffs \subseteq {"tmore", "tlast"}
       /\ Devs \in [Procs -> Nat]
       /\ PERIOD >= 1
       /\ Fault \in Faults

\* Saturation point of `lag`: past it every distance the model holds has
\* been reached, so a longer absence of the host adds no state.
LagMax == MaxS({PERIOD} \cup {Max(d, 0) : d \in RunDls})

(***************************************************************************)
(* 2. State                                                                *)
(***************************************************************************)
VARIABLES
    \* The run in progress.
    running, pc,           \* pc: "settle", "poll", "select", "call"
    grant, left, spent,
    callW, win, rsv,       \* the call of a worker: the worker, the rest of
                           \* its window, and the reserve behind the window
    callSt,                \* "go", "yield", "stop", or "stopped" once a
                           \* poll of the worker has found the flag set
    \* Turns, books and rotations.
    turn,                  \* [kind, own, w, credit, lent, dper]
    def, alw, salw,        \* deficits, app allowances, service allowance
    ring, rstart,          \* ring cursor, first position of the next round
    pcur, scur,            \* process cursor per app, source cursor
    lastKind,              \* the kind of the last turn that committed a unit
    \* Workers.
    st, pend,              \* process state; pending unit of every worker
    rowed,                 \* devices of the slot's ended process whose reset
                           \* is not started
    mq,                    \* mandatory queue: ended processes with such
                           \* devices
    halted, hvisit,        \* app halted; slots its halt has still to visit
    sadm, spub,            \* records admitted at observations, published
    \* Time, alarm, stop.
    lag, prel,             \* true clock minus engine clock; ticks from the
                           \* engine clock to the next period boundary
    rrel, arel, alive,     \* run deadline and armed alarm (relative to the
                           \* engine clock); whether the port's alarm is set
    stop,                  \* the stop flag
    \* Host side.
    wrel,                  \* the last return's wake time: 0, NEVER or a
                           \* distance (its reason is in `act`)
    need,                  \* the fuel needed the last GRANT return reported;
                           \* 0 after any other return
    owed,                  \* the host owes a call
    \* Ghosts, for the properties only.
    sinceUnit,             \* a unit has committed since the last observation
    lastPoll, stopAt,      \* spent at the last poll; at an unconsumed request
    committed, oppEntry, oppPend,
    pspent, carry,         \* period spending of capped owners (PeriodCap)
    lastApp, lastProc, lastSrc, roundSince,   \* last committers (cursors)
    quiet,                 \* no host call, smlm_stop or publication since
                           \* the last return (NeedExact, WakeAhead)
    needW,                 \* the worker of the unit a GRANT return priced
    needArm,               \* this run was entered with exactly the fuel
                           \* needed and nothing new (NeedExact)
    wakeArm,               \* this run was entered before the wake time with
                           \* nothing new (WakeAhead)
    stopPre,               \* a stop request was pending at entry
    reqd,                  \* a stop was requested since the last return
    act,                   \* the name of the last action
    bad,                   \* action properties a step has violated
    arg                    \* the last action's parameters (SpecTrace only)

runV  == <<running, pc, grant, left, spent, callW, win, rsv, callSt>>
bookV  == <<turn, def, alw, salw, ring, rstart, pcur, scur, lastKind>>
procV  == <<st, pend, rowed, mq, halted, hvisit, sadm, spub>>
timeV  == <<lag, prel, rrel, arel, alive, stop>>
hostV  == <<wrel, need, owed>>
ghostV == <<sinceUnit, lastPoll, stopAt, committed, oppEntry, oppPend,
            pspent, carry, lastApp, lastProc, lastSrc, roundSince>>
\* Ghosts that only a return, an entry, the host's calls and stop requests
\* change.  (`reqd` is stopAt # -1 but for a request while a stale flag is
\* set, which only the fault keep_stop leaves.)
entryV == <<quiet, needW, needArm, wakeArm, stopPre, reqd>>
vars   == <<runV, bookV, procV, timeV, hostV, ghostV, entryV, act, bad, arg>>

NoUnit == [c |-> 0, e |-> "none"]
NoTurn == [kind |-> "none", own |-> 0, w |-> NoW, credit |-> 0, lent |-> 0,
           dper |-> FALSE]

LiveUnits(p) == {[c |-> x, e |-> y] : x \in StepCosts[p], y \in Eff[p]}
CleanUnits == {[c |-> x, e |-> y] : x \in CleanCosts, y \in CleanEffs}
TrUnits    == {[c |-> x, e |-> y] : x \in TrCosts, y \in TrEffs}

(***************************************************************************)
(* 3. Derived predicates and the rule                                      *)
(***************************************************************************)
Succ(x, lo, hi) == IF x = hi THEN lo ELSE x + 1
CycD(c, x, lo, hi) == (x - c + (hi - lo + 1)) % (hi - lo + 1)
\* The first element of S at or after cursor c in the cyclic order lo..hi.
CycFirst(S, c, lo, hi) ==
    IF S = {} THEN NoW
    ELSE CHOOSE x \in S : \A y \in S : CycD(c, x, lo, hi) <= CycD(c, y, lo, hi)

AppProcs(a)   == {p \in Procs : Owner[p] = a}
Ready(w)      == pend[w] # NoUnit
ReadyProcs(a) == {p \in AppProcs(a) : Ready(p)}
ReadySrcs     == {s \in Srcs : Ready(s)}
HasReady(a)   == ReadyProcs(a) # {}

\* Books (rule 1). An app with no cap has an allowance no offer can reach
\* below Q.
Alw(a)      == IF Cap[a] > 0 THEN alw[a] ELSE Q
OfferOf(d, a) == Min(Q, Min(d, Alw(a)))
Eligible(a) == HasReady(a) /\ OfferOf(def[a], a) >= MAXSTEP
SvcOffer    == Min(Q, IF SvcCap > 0 THEN salw ELSE Q)

\* Mandatory work. MandWorkTrue is what the design calls "the mandatory queue
\* has work"; MandWork is what the engine acts on, which differs only under
\* the faults halt_lazy and reset_lazy and those that lose a process from the
\* queue.
HaltWorkTrue == \E a \in Apps : hvisit[a] # {}
HaltWork     == IF Fault = "halt_lazy" THEN FALSE ELSE HaltWorkTrue
MandWorkTrue == HaltWorkTrue \/ \E p \in Procs : rowed[p] > 0
MandWork     == HaltWork \/ (Fault # "reset_lazy" /\ mq # <<>>)
MandNext ==
    IF HaltWork
    THEN LET a == MinS({x \in Apps : hvisit[x] # {}})
         IN  [k |-> "EndHalted", a |-> a, p |-> MinS(hvisit[a]),
              c |-> HaltCost]
    ELSE [k |-> "StartReset", a |-> 0, p |-> Head(mq), c |-> ResetCost]

\* Dispatch (rules 2 and 4).
AppCan   == (\E a \in Apps : Eligible(a))
            \/ (\E a \in Apps : HasReady(a) /\ Alw(a) >= MAXSTEP)
SvcCan   == ReadySrcs # {} /\ SvcOffer >= MAXSTEP
NeedRound == ~\E a \in Apps : Eligible(a)
RoundDef == [a \in Apps |->
                IF HasReady(a) /\ Alw(a) >= MAXSTEP
                THEN def[a] + Q * Weight[a] ELSE def[a]]
DPlan ==
    IF SvcCan /\ (lastKind = "app" \/ ~AppCan)
    THEN [kind |-> "svc", own |-> 0,
          w |-> CycFirst(ReadySrcs, scur, NP + 1, NP + NS),
          offer |-> SvcOffer, round |-> FALSE]
    ELSE IF AppCan
    THEN LET rnd == NeedRound
             d1  == IF rnd THEN RoundDef ELSE def
             r1  == IF rnd THEN rstart ELSE ring
             el  == {x \in Apps : HasReady(x) /\ OfferOf(d1[x], x) >= MAXSTEP}
             a   == CycFirst(el, r1, 1, NA)
         IN  [kind |-> "app", own |-> a,
              w |-> CycFirst(ReadyProcs(a), pcur[a], 1, NP),
              offer |-> OfferOf(d1[a], a), round |-> rnd]
    ELSE [kind |-> "none", own |-> 0, w |-> NoW, offer |-> 0, round |-> FALSE]

\* The rule: the next unit, from the saved state alone. It reads no grant,
\* quantum or mode. Where a turn is in flight it assumes the turn has been
\* judged in this pass (Settled checks that).
PendC(w) == IF w = NoW THEN 0 ELSE pend[w].c
Pending ==
    IF Fault = "turn_first" /\ turn.kind # "none" /\ Ready(turn.w)
    THEN [w |-> turn.w, c |-> PendC(turn.w)]
    ELSE IF MandWork THEN [w |-> MW, c |-> MandNext.c]
    ELSE IF turn.kind # "none" THEN [w |-> turn.w, c |-> PendC(turn.w)]
    ELSE IF DPlan.kind # "none" THEN [w |-> DPlan.w, c |-> PendC(DPlan.w)]
    ELSE [w |-> NoW, c |-> 0]

\* The question that a worker's call asks between two turns: is slot p the one
\* worker with a pending unit, and can its app take a turn? A fault leaves out
\* one thing that could be next instead.
AloneAsked(p) ==
    /\ Fault = "alone_mandatory" \/ ~MandWork
    /\ Fault = "alone_source" \/ ReadySrcs = {}
    /\ {x \in Procs : /\ Ready(x)
                      /\ Fault = "alone_app" => Owner[x] = Owner[p]
                      /\ Fault = "alone_sibling" => x = p \/ Owner[x] # Owner[p]}
           = {p}
    /\ Fault = "alone_quota" \/ Alw(Owner[p]) >= MAXSTEP

\* The turn that the call then begins without asking the rule.
AloneTurn(p) ==
    LET a   == Owner[p]
        rnd == Fault # "alone_round" /\ def[a] < MAXSTEP
        d   == IF rnd THEN def[a] + Q * Weight[a] ELSE def[a]
    IN  [kind |-> "app", own |-> a, w |-> p, offer |-> OfferOf(d, a),
         round |-> rnd]

\* Runnable as the scheduler defines it.
Runnable == MandWork \/ turn.kind # "none" \/ DPlan.kind # "none"

\* Judging the turn in flight.
OwnerReady == IF turn.kind = "app" THEN ReadyProcs(turn.own) ELSE ReadySrcs
NextHolder ==
    IF turn.kind = "app"
    THEN CycFirst(OwnerReady, pcur[turn.own], 1, NP)
    ELSE CycFirst(OwnerReady, scur, NP + 1, NP + NS)
Verdict ==
    IF Ready(turn.w)
    THEN IF pend[turn.w].c <= turn.credit \/ Fault = "keep_nofit"
         THEN "keep" ELSE "nofit"
    ELSE IF OwnerReady = {} THEN "noready"
    ELSE IF pend[NextHolder].c <= turn.credit \/ Fault = "pass_unfit"
         THEN "pass" ELSE "nofit"

\* The wake time when nothing is runnable: the next period boundary for an
\* owner that has work and waits on its cap.
CapWait == \/ \E a \in Apps : HasReady(a) /\ Cap[a] > 0 /\ alw[a] < MAXSTEP
           \/ ReadySrcs # {} /\ SvcCap > 0 /\ salw < MAXSTEP
WakeTime == IF CapWait /\ Fault # "wake_no_period" THEN prel ELSE NEVER

\* The observation.
Crossed == lag >= prel
Shift(x) == IF x = NEVER THEN NEVER ELSE Max(0, x - lag)

\* An entry observation that "takes nothing new": no period boundary reached
\* since the last return. Records published since then are tracked by `quiet`.
NothingNew == ~Crossed

(***************************************************************************)
(* 4. The engine                                                           *)
(***************************************************************************)

\* An observation: reads the clock once (lag back to 0, every distance
\* shifted), restores the allowances in a later period (callers apply it to
\* the books they change), and reads how far each queue was published.  A
\* source that has records from it has its first tranche pending.  It acts
\* on nothing else.  The run deadline and the alarm are left to the caller.
Observe ==
    /\ lag'  = 0
    /\ prel' \in (IF ~Crossed THEN {prel - lag}
                  ELSE IF lag = LagMax THEN 1..PERIOD
                  ELSE {PERIOD - ((lag - prel) % PERIOD)})
    /\ sadm' = [s \in Srcs |-> sadm[s] + spub[s]]
    /\ spub' = [s \in Srcs |-> 0]
    /\ LET new == {s \in Srcs : pend[s] = NoUnit /\ sadm[s] + spub[s] > 0}
       IN  \E f \in [new -> TrUnits] :
              pend' = [w \in Workers |-> IF w \in new THEN f[w] ELSE pend[w]]
    /\ pspent' = IF Crossed THEN [x \in 0..NA |-> 0] ELSE pspent
    /\ carry'  = IF Crossed THEN 0 ELSE carry
    /\ sinceUnit' = FALSE

ObsVars == <<lag, prel, sadm, spub, pend, pspent, carry, sinceUnit>>

\* The end of a turn: an observation first if a unit has committed since the
\* last one; the unspent credit returns, to the allowance only if the turn was
\* dispatched in the current period; after an app's turn its books are
\* settled.
TurnEnd(nm) ==
    LET obs   == sinceUnit \/ Fault = "observe_every_end"
        cr    == obs /\ Crossed
        alw1  == IF cr THEN [x \in Apps |-> Cap[x]] ELSE alw
        salw1 == IF cr THEN SvcCap ELSE salw
        back  == (turn.dper /\ ~cr) \/ Fault = "period_return"
        r     == turn.credit
        a     == turn.own
    IN
    /\ turn' = NoTurn
    /\ IF turn.kind = "app"
       THEN LET al     == IF Cap[a] > 0 /\ back THEN alw1[a] + r ELSE alw1[a]
                giveUp == ~HasReady(a) \/ (Cap[a] > 0 /\ al < MAXSTEP)
            IN  /\ alw'  = [alw1 EXCEPT ![a] = al]
                /\ def'  = [def EXCEPT ![a] = IF giveUp THEN 0 ELSE @ + r]
                /\ salw' = salw1
       ELSE /\ alw'  = alw1
            /\ def'  = def
            /\ salw' = IF SvcCap > 0 /\ back THEN salw1 + r ELSE salw1
    /\ IF obs
       THEN /\ Observe
            /\ rrel' = Shift(rrel)
            /\ arel' = Shift(arel)
       ELSE UNCHANGED <<ObsVars, rrel, arel>>
    /\ act' = nm \o (IF obs THEN "Obs" ELSE "")

\* A return of smlm_run: disarms the alarm, exchanges the stop flag, reports
\* the reason (in the action's name), the fuel spent and needed and the wake
\* time.  The fuel needed is the cost of the rule's unit (NeedExact checks
\* that a grant of it commits that unit).  What only the run used is reset,
\* so that states between runs do not differ in dead values.
Return(r) ==
    /\ need' = IF r # "GRANT" THEN 0
               ELSE IF Fault = "need_shortfall" THEN Pending.c - left
               ELSE Pending.c
    /\ needW' = IF r = "GRANT" THEN Pending.w ELSE NoW
    \* A record published during the run and not admitted by it is news to
    \* the next entry, so the return starts quiet only without one.
    /\ quiet' = \A s \in Srcs : spub[s] = 0
    /\ needArm' = FALSE /\ wakeArm' = FALSE /\ stopPre' = FALSE
    /\ reqd' = FALSE
    /\ running' = FALSE
    /\ pc' = "settle"
    /\ grant' = 0 /\ spent' = 0
    /\ left' = IF Fault = "keep_fragment" THEN left ELSE 0
    /\ callW' = NoW /\ win' = 0 /\ rsv' = 0 /\ callSt' = "stop"
    /\ arel' = NEVER /\ alive' = FALSE
    \* Every return consumes the request.
    /\ stop' = IF Fault = "keep_stop" /\ r # "STOP" THEN stop ELSE FALSE
    /\ stopAt' = -1 /\ lastPoll' = -1
    /\ committed' = FALSE /\ oppEntry' = FALSE /\ oppPend' = FALSE
    /\ wrel' = IF Runnable THEN 0 ELSE WakeTime
    /\ owed' = (owed \/ Runnable \/ (WakeTime # NEVER /\ lag >= WakeTime))
    /\ act' = "Return" \o r
    /\ rrel' = NEVER
    \* What the mandatory queue has not paid yet is kept.
    /\ mq' = IF Fault = "reset_at_return" THEN <<>> ELSE mq
    /\ UNCHANGED <<bookV, st, pend, rowed, halted, hvisit, sadm, spub, lag,
                   prel, sinceUnit, pspent, carry, lastApp, lastProc,
                   lastSrc, roundSince>>

\* Settle: at the top of a pass in which the mandatory queue has no work,
\* before the poll and whatever the grant.
Settle ==
    /\ running /\ pc = "settle"
    /\ pc' = "poll"
    /\ IF turn.kind = "none" \/ MandWork
       THEN /\ act' = "NoSettle"
            /\ UNCHANGED <<grant, left, spent, callW, win, rsv, callSt, running,
                           bookV, procV, timeV, hostV, ghostV, entryV>>
       ELSE CASE Verdict = "keep" ->
                   /\ act' = "Settle"
                   /\ UNCHANGED <<grant, left, spent, callW, win, rsv, callSt,
                                  running, bookV, procV, timeV, hostV, ghostV,
                                  entryV>>
              [] Verdict = "pass" ->
                   /\ turn' = [turn EXCEPT !.w = NextHolder]
                   /\ act' = "Pass"
                   /\ UNCHANGED <<grant, left, spent, callW, win, rsv, callSt,
                                  running, def, alw, salw, ring, rstart, pcur,
                                  scur, lastKind, procV, timeV, hostV, ghostV,
                                  entryV>>
              [] OTHER ->
                   /\ TurnEnd("TurnEnd")
                   /\ UNCHANGED <<grant, left, spent, callW, win, rsv, callSt,
                                  running, ring, rstart, pcur, scur, lastKind,
                                  st, rowed, mq, halted, hvisit,
                                  alive, stop, hostV, lastPoll, stopAt,
                                  committed, oppEntry, oppPend, lastApp,
                                  lastProc, lastSrc, roundSince, entryV>>

\* What a load of the stop flag finds, the engine's or a worker's.
FlagSet == stop /\ ~(Fault = "poll_once" /\ lastPoll # -1)

\* Poll: the engine's load of the stop flag, before every hand-out.
Poll ==
    /\ running /\ pc = "poll"
    /\ IF FlagSet
       THEN Return("STOP")
       ELSE /\ pc' = "select"
            /\ lastPoll' = spent
            /\ act' = "Poll"
            \* An opportunity discharges what was owed at its entry; a record
            \* published since the entry observation is not admitted by this
            \* run unless a turn end observes, so its call stays owed.
            /\ IF lastPoll = -1 /\ oppEntry
               THEN /\ owed' = (\E s \in Srcs : spub[s] > 0)
                    /\ oppPend' = (Pending.w # NoW)
               ELSE UNCHANGED <<owed, oppPend>>
            /\ UNCHANGED <<running, grant, left, spent, callW, win, rsv, callSt,
                           bookV, procV, timeV, wrel, need, sinceUnit, stopAt,
                           committed, oppEntry, pspent, carry,
                           lastApp, lastProc, lastSrc, roundSince, entryV>>

\* A hand-out: dispatch when no turn is in flight and no mandatory work is
\* pending, arm the alarm, and call the worker with its quantum: all that it
\* may spend, the smaller of the credit and what is left, and for the
\* mandatory queue, which holds no credit, what is left (single-step mode:
\* the unit's cost).  The call begins with a window of at most POLL, which
\* the engine's poll just before covers; the rest waits in the reserve.
HandOut(P) ==
    LET D    == DPlan
        disp == P.w # MW /\ turn.kind = "none"
        \* The fault credit_by_left lends no more than the grant has left.
        off  == IF Fault = "credit_by_left" THEN Min(D.offer, left) ELSE D.offer
        cr   == IF disp THEN off ELSE turn.credit
    IN
    /\ IF disp
       THEN /\ turn' = [kind |-> D.kind, own |-> D.own, w |-> D.w,
                        credit |-> off, lent |-> off, dper |-> TRUE]
            /\ IF D.kind = "app"
               THEN /\ def' = [(IF D.round THEN RoundDef ELSE def)
                                  EXCEPT ![D.own] = @ - off]
                    /\ alw' = IF Cap[D.own] > 0
                              THEN [alw EXCEPT ![D.own] = @ - off]
                              ELSE alw
                    /\ ring'   = IF D.round THEN rstart ELSE ring
                    /\ rstart' = IF D.round THEN Succ(rstart, 1, NA) ELSE rstart
                    /\ roundSince' = (D.round \/ roundSince)
                    /\ salw' = salw
               ELSE /\ salw' = IF SvcCap > 0 THEN salw - off ELSE salw
                    /\ UNCHANGED <<def, alw, ring, rstart, roundSince>>
            /\ act' = IF D.round THEN "RoundDispatch" ELSE "Dispatch"
       ELSE /\ UNCHANGED <<turn, def, alw, salw, ring, rstart, roundSince>>
            /\ act' = "HandOut"
    /\ arel'  = rrel
    /\ alive' = IF rrel # arel THEN Fault # "arm_unset" ELSE alive
    /\ callW' = P.w
    /\ LET all == IF StepMode /\ Fault = "step_wide" THEN Min(MAXSTEP, Min(cr, left))
                  ELSE IF StepMode \/ (Fault = "overdraw" /\ P.w = MW /\ P.c > left)
                  THEN P.c
                  ELSE IF P.w = MW THEN left ELSE Min(cr, left)
           q   == IF Fault = "quantum_poll" THEN Min(all, POLL) ELSE all
       IN  win' = Min(POLL, q) /\ rsv' = q - Min(POLL, q)
    /\ callSt' = "go"
    /\ pc' = "call"
    /\ UNCHANGED <<running, grant, left, spent, pcur, scur, lastKind, procV,
                   lag, prel, rrel, stop, hostV, sinceUnit, lastPoll, stopAt,
                   committed, oppEntry, oppPend, pspent, carry,
                   lastApp, lastProc, lastSrc, entryV>>

\* Select: the deadline test, then the rule, then GRANT or a hand-out.
Select ==
    /\ running /\ pc = "select"
    /\ LET P == Pending
           short == IF Fault = "grant_fits" THEN P.c >= left ELSE P.c > left
       IN  IF rrel # NEVER /\ rrel <= 0 THEN Return("DEADLINE")
           ELSE IF P.w = NoW THEN Return("IDLE")
           ELSE IF short /\ ~(Fault = "overdraw" /\ P.w = MW)
                THEN Return("GRANT")
           ELSE HandOut(P)

\* The worker has a next unit in this call, and its price.  What the call has
\* left is the window and the reserve together.
Wants    == callSt = "go" /\ (IF callW = MW THEN MandWork ELSE Ready(callW))
WantC    == IF callW = MW THEN MandNext.c ELSE pend[callW].c
CallLeft == win + rsv

\* The call goes on with a unit that the window holds.  A unit that does not
\* fit the window and fits what the call has left makes the worker draw.  For
\* any other the call ends, out of fuel.
GoOn  == Wants /\ WantC <= win
Draws == /\ Wants /\ WantC > win
         /\ WantC <= CallLeft \/ Fault = "draw_unpaid"

\* A draw: the worker's poll.  If it finds the flag clear, the window becomes
\* the smaller of POLL and what the call has left; if it finds the flag set,
\* the call ends with the answer stopped.  It pays nothing.
Draw ==
    /\ running /\ pc = "call" /\ Draws
    /\ IF Fault = "fill_unpolled" THEN UNCHANGED lastPoll ELSE lastPoll' = spent
    /\ IF FlagSet /\ Fault # "fill_unpolled"
       THEN /\ callSt' = "stopped"
            /\ act' = "Stopped"
            /\ UNCHANGED <<win, rsv>>
       ELSE /\ LET rest == IF Fault = "rest_lost" THEN rsv ELSE CallLeft
               IN  win' = Min(POLL, rest) /\ rsv' = rest - Min(POLL, rest)
            /\ callSt' = IF WantC > CallLeft THEN "stop" ELSE "go"
            /\ act' = "Draw"
    /\ UNCHANGED <<running, pc, grant, left, spent, callW, bookV, procV, timeV,
                   hostV, sinceUnit, stopAt, committed, oppEntry, oppPend,
                   pspent, carry, lastApp, lastProc, lastSrc,
                   roundSince>>

\* The answer stopped: the run returns with the units of the call committed
\* and nothing else done, no settling, observation or selection.
Stopped ==
    /\ running /\ pc = "call" /\ callSt = "stopped"
    /\ Fault # "stop_ends_turn"
    /\ Return("STOP")

\* Every unit is paid from the window.
Pay(c) ==
    /\ left'  = left - c
    /\ spent' = spent + c
    /\ win' = win - c /\ rsv' = rsv
    /\ committed' = TRUE
    /\ sinceUnit' = TRUE

\* A unit of a turn is lent from the turn's credit; a capped owner's spending
\* is counted for PeriodCap against the period of the turn's dispatch.
TurnPay(c) ==
    /\ turn' = [turn EXCEPT !.credit = @ - c]
    /\ LET k      == IF turn.kind = "app" THEN turn.own ELSE 0
           capped == IF k = 0 THEN SvcCap > 0 ELSE Cap[k] > 0
       IN  IF ~capped THEN UNCHANGED <<pspent, carry>>
           ELSE IF turn.dper
           THEN pspent' = [pspent EXCEPT ![k] = @ + c] /\ carry' = carry
           ELSE carry' = carry + c /\ pspent' = pspent

\* A unit of a process slot moves the app's cursor just past the slot and the
\* ring cursor just past the app.
SlotUnitBooks(p) ==
    LET a == Owner[p] IN
    /\ pcur' = IF Fault = "pcur_stuck" THEN pcur
               ELSE [pcur EXCEPT ![a] = Succ(p, 1, NP)]
    /\ ring' = Succ(a, 1, NA)
    /\ lastKind' = "app"
    /\ lastApp' = a
    /\ lastProc' = [lastProc EXCEPT ![a] = p]
    /\ roundSince' = FALSE

\* What an end owes, whatever ended the process: the reset of each of its
\* devices, with the process at the back of the mandatory queue once, so that
\* the resets of several ended processes start in the order of their ends.
OweResets(p) ==
    /\ rowed' = [rowed EXCEPT ![p] = Devs[p]]
    /\ mq' = IF Devs[p] = 0 THEN mq
             ELSE IF Fault = "end_in_front" THEN <<p>> \o mq
             ELSE Append(mq, p)

\* A step of a live process.
StepUnit ==
    LET p == callW
        a == Owner[p]
        u == pend[p]
    IN
    /\ running /\ pc = "call" /\ callW \in Procs /\ st[p] = "live" /\ GoOn
    /\ Pay(u.c) /\ TurnPay(u.c) /\ SlotUnitBooks(p)
    /\ act' = "Step"
    /\ CASE u.e \in {"more", "yield"} ->
              /\ \E v \in LiveUnits(p) : pend' = [pend EXCEPT ![p] = v]
              /\ callSt' = IF u.e = "yield" THEN "yield" ELSE "go"
              /\ UNCHANGED <<st, rowed, mq, halted, hvisit, sadm>>
         [] u.e = "send" ->
              \* A message to a waiting process makes it ready, or to none.
              /\ \E q \in {x \in Procs : st[x] = "wait"} \cup {0} :
                   \E v \in LiveUnits(p) :
                     \E v2 \in (IF q = 0 THEN {NoUnit} ELSE LiveUnits(q)) :
                       /\ pend' = [w \in Workers |-> IF w = p THEN v
                                                     ELSE IF w = q THEN v2
                                                     ELSE pend[w]]
                       /\ st' = IF q = 0 THEN st ELSE [st EXCEPT ![q] = "live"]
              /\ callSt' = "go"
              /\ UNCHANGED <<rowed, mq, halted, hvisit, sadm>>
         [] u.e = "withdraw" ->
              \* A step takes a due entry out of a source, the source of
              \* timers', or finds none: a source left with none is no longer
              \* ready.
              /\ \E s \in {x \in Srcs : sadm[x] > 0} \cup {0} :
                   \E v \in LiveUnits(p) :
                     /\ sadm' = [x \in Srcs |-> IF x = s THEN sadm[x] - 1
                                               ELSE sadm[x]]
                     /\ pend' = [w \in Workers |->
                          IF w = p THEN v
                          ELSE IF w \in Srcs /\ w = s /\ sadm[w] = 1
                                  /\ Fault # "withdraw_kept" THEN NoUnit
                          ELSE pend[w]]
              /\ callSt' = "go"
              /\ UNCHANGED <<st, rowed, mq, halted, hvisit>>
         [] u.e = "spawn" ->
              \* A spawn into a free slot of the app, or NoSlot.  The new
              \* process starts by clearing its stack, in units of its slot
              \* drawn from the cleanup's costs, in its app's turns; it runs
              \* no instruction before the clearing is paid (StepUnit needs
              \* "live").
              /\ \E q \in {x \in AppProcs(a) : st[x] = "free"} \cup {0} :
                   \E v \in LiveUnits(p) :
                     \E v2 \in (IF q = 0 THEN {NoUnit} ELSE CleanUnits) :
                       /\ pend' = [w \in Workers |-> IF w = p THEN v
                                                     ELSE IF w = q THEN v2
                                                     ELSE pend[w]]
                       /\ st' = IF q = 0 THEN st ELSE [st EXCEPT ![q] = "start"]
              /\ callSt' = "go"
              /\ UNCHANGED <<rowed, mq, halted, hvisit, sadm>>
         [] u.e = "wait" ->
              /\ st'   = [st EXCEPT ![p] = "wait"]
              /\ pend' = [pend EXCEPT ![p] = NoUnit]
              /\ callSt' = "stop"
              /\ UNCHANGED <<rowed, mq, halted, hvisit, sadm>>
         [] u.e \in {"end", "halt"} ->
              \* The process ends by its own step: detached, its slot ready
              \* with its cleanup pending, in the mandatory queue once if it
              \* has devices.  A halt changes the app's state and nothing per
              \* process; its other slots are visited by mandatory tranches.
              /\ st' = [st EXCEPT ![p] = "ended"]
              /\ \E v \in CleanUnits : pend' = [pend EXCEPT ![p] = v]
              /\ IF Fault = "end_unqueued" THEN UNCHANGED <<rowed, mq>>
                 ELSE OweResets(p)
              /\ halted' = IF u.e = "halt" THEN [halted EXCEPT ![a] = TRUE]
                           ELSE halted
              /\ hvisit' = IF u.e = "halt"
                           THEN [hvisit EXCEPT ![a] = AppProcs(a) \ {p}]
                           ELSE hvisit
              /\ callSt' = IF Fault = "halt_goes_on" THEN "go" ELSE "stop"
              /\ UNCHANGED sadm
    /\ UNCHANGED <<running, pc, grant, callW, def, alw, salw, rstart, scur,
                   spub, timeV, hostV, lastPoll, stopAt, oppEntry, oppPend,
                   lastSrc>>

\* A unit of the cleanup of an ended process, or of the clearing that starts a
\* spawned one: a unit of its slot, in its app's turns. The last cleanup unit
\* frees the slot; the last clearing unit makes the process live with its
\* first step pending.
CleanUnit ==
    LET p == callW
        u == pend[p]
        clr == st[p] = "start"
    IN
    /\ running /\ pc = "call" /\ callW \in Procs /\ st[p] \in {"ended", "start"}
    /\ GoOn
    /\ Pay(u.c) /\ TurnPay(u.c) /\ SlotUnitBooks(p)
    /\ act' = IF clr THEN "Clear" ELSE "Cleanup"
    /\ IF u.e = "cdone"
       THEN /\ st' = [st EXCEPT ![p] = IF clr THEN "live" ELSE "free"]
            /\ IF clr THEN \E v \in LiveUnits(p) : pend' = [pend EXCEPT ![p] = v]
               ELSE pend' = [pend EXCEPT ![p] = NoUnit]
            /\ callSt' = IF clr THEN "go" ELSE "stop"
       ELSE /\ \E v \in CleanUnits : pend' = [pend EXCEPT ![p] = v]
            /\ callSt' = "go"
            /\ UNCHANGED st
    /\ UNCHANGED <<running, pc, grant, callW, def, alw, salw, rstart, scur,
                   rowed, mq, halted, hvisit, sadm, spub, timeV,
                   hostV, lastPoll, stopAt, oppEntry, oppPend,
                   lastSrc>>

\* A tranche of ordinary service work, in a service turn.  The last tranche
\* of a record releases it and may wake a process.
SrcUnit ==
    LET s == callW
        u == pend[s]
    IN
    /\ running /\ pc = "call" /\ callW \in Srcs /\ GoOn
    /\ Pay(u.c) /\ TurnPay(u.c)
    /\ scur' = IF Fault = "scur_stuck" THEN scur ELSE Succ(s, NP + 1, NP + NS)
    /\ lastKind' = "svc"
    /\ lastSrc' = s
    /\ IF u.e = "tmore"
       THEN /\ \E v \in TrUnits : pend' = [pend EXCEPT ![s] = v]
            /\ callSt' = "go"
            /\ act' = "Tranche"
            /\ UNCHANGED <<sadm, st>>
       ELSE /\ sadm' = [sadm EXCEPT ![s] = @ - 1]
            /\ \E q \in {x \in SrcWakes : st[x] = "wait"} \cup {0} :
                 \E v \in (IF sadm[s] > 1 THEN TrUnits ELSE {NoUnit}) :
                   \E v2 \in (IF q = 0 THEN {NoUnit} ELSE LiveUnits(q)) :
                     /\ pend' = [w \in Workers |-> IF w = s THEN v
                                                   ELSE IF w = q THEN v2
                                                   ELSE pend[w]]
                     /\ st' = IF q = 0 THEN st ELSE [st EXCEPT ![q] = "live"]
            /\ callSt' = IF sadm[s] > 1 THEN "go" ELSE "stop"
            /\ act' = "Release"
    /\ UNCHANGED <<running, pc, grant, callW, def, alw, salw, ring, rstart,
                   pcur, rowed, mq, halted, hvisit, spub, timeV,
                   hostV, lastPoll, stopAt, oppEntry, oppPend,
                   lastApp, lastProc, roundSince>>

\* A tranche of mandatory work: paid from the grant alone, no credit, no
\* cursor.  Each discharges one thing that exists.
MandUnit ==
    LET m == MandNext
        p == m.p
    IN
    /\ running /\ pc = "call" /\ callW = MW /\ GoOn
    /\ Pay(m.c)
    /\ act' = m.k
    /\ callSt' = "go"
    /\ IF m.k = "EndHalted"
       THEN /\ hvisit' = [hvisit EXCEPT ![m.a] = @ \ {p}]
            /\ IF st[p] \in {"live", "wait", "start"}
               THEN /\ st' = [st EXCEPT ![p] = "ended"]
                    /\ \E v \in CleanUnits : pend' = [pend EXCEPT ![p] = v]
                    /\ IF Fault = "halt_unqueued" THEN UNCHANGED <<rowed, mq>>
                       ELSE OweResets(p)
               ELSE UNCHANGED <<st, pend, rowed, mq>>
       ELSE \* The start of one device's reset, which nothing follows.
            /\ rowed' = [rowed EXCEPT ![p] = Max(0, @ - 1)]
            /\ mq' = IF Fault = "keep_queue" THEN mq
                     ELSE IF rowed[p] > 1 /\ Fault # "reset_once" THEN mq
                     ELSE Tail(mq)
            /\ UNCHANGED <<st, pend, hvisit>>
    /\ turn' = IF Fault = "mand_credit" /\ turn.kind # "none"
               THEN [turn EXCEPT !.credit = @ - m.c] ELSE turn
    /\ UNCHANGED <<running, pc, grant, callW, def, alw, salw, ring, rstart,
                   pcur, scur, lastKind, halted, sadm, spub, timeV, hostV,
                   lastPoll, stopAt, oppEntry, oppPend, pspent,
                   carry, lastApp, lastProc, lastSrc, roundSince>>

\* The end of a call with an answer other than stopped.  A turn whose last
\* unit yielded ends here.
EndCall ==
    /\ running /\ pc = "call" /\ ~GoOn /\ ~Draws
    /\ callSt # "stopped" \/ Fault = "stop_ends_turn"
    /\ pc' = "settle"
    /\ callW' = NoW /\ win' = 0 /\ rsv' = 0 /\ callSt' = "stop"
    /\ IF \/ callSt = "yield"
          \/ (Fault = "credit_only" /\ CallLeft = 0 /\ callW # MW
              /\ turn.kind # "none")
          \/ (callSt = "stopped" /\ callW # MW)
       THEN /\ TurnEnd(IF callSt = "yield" THEN "YieldEnd" ELSE "TurnEnd")
            /\ UNCHANGED <<running, grant, left, spent, ring, rstart, pcur,
                           scur, lastKind, st, rowed, mq, halted,
                           hvisit, alive, stop, hostV, lastPoll, stopAt,
                           committed, oppEntry, oppPend, lastApp, lastProc,
                           lastSrc, roundSince>>
       ELSE /\ act' = "EndCall"
            /\ UNCHANGED <<running, grant, left, spent, bookV, procV, timeV,
                           hostV, ghostV>>

\* The units, the draws and the end of a call change none of the entry
\* ghosts.
InCall == StepUnit \/ CleanUnit \/ SrcUnit \/ MandUnit \/ Draw \/ EndCall
Engine == Settle \/ Poll \/ Select \/ Stopped \/ (InCall /\ UNCHANGED entryV)

(***************************************************************************)
(* 5. The environment                                                      *)
(***************************************************************************)

\* smlm_run(grant, deadline): the entry observation.  The deadline is given
\* in ticks from the call, which is the reading the observation takes.
Enter(g, d) ==
    /\ ~running
    /\ running' = TRUE /\ pc' = "settle"
    /\ grant' = g
    /\ left'  = IF Fault = "keep_fragment" THEN g + left ELSE g
    /\ spent' = 0
    /\ callW' = NoW /\ win' = 0 /\ rsv' = 0 /\ callSt' = "stop"
    /\ arel' = NEVER /\ alive' = FALSE
    /\ IF Fault = "entry_unobserved" /\ turn.kind # "none"
       THEN /\ rrel' = IF d = NEVER THEN NEVER ELSE d + lag
            /\ UNCHANGED <<ObsVars, turn, alw, salw>>
       ELSE /\ Observe
            /\ rrel' = d
            /\ turn' = IF turn.kind # "none" /\ Crossed
                       THEN [turn EXCEPT !.dper = FALSE] ELSE turn
            /\ alw'  = IF Crossed THEN [a \in Apps |-> Cap[a]] ELSE alw
            /\ salw' = IF Crossed THEN SvcCap ELSE salw
    /\ stop' = IF Fault = "ack_at_entry" THEN FALSE ELSE stop
    /\ stopAt' = IF stopAt # -1 \/ stop THEN 0 ELSE -1
    /\ lastPoll' = -1 /\ committed' = FALSE /\ oppPend' = FALSE
    /\ oppEntry' = (g >= MAXSTEP /\ (d = NEVER \/ d > 0))
    /\ stopPre' = stop
    /\ needArm' = (quiet /\ need > 0 /\ g = need /\ NothingNew
                   /\ (d = NEVER \/ d > 0))
    /\ wakeArm' = (quiet /\ wrel # 0 /\ (wrel = NEVER \/ lag < wrel))
    /\ act' = "Enter"
    /\ wrel' = NEVER   \* the last wake time is spent; the return sets the next
    \* The fault entry_acts: an entry adds 1 to app 1's deficit, so an entry
    \* observation that takes nothing new changes the state.
    /\ def' = IF Fault = "entry_acts" THEN [def EXCEPT ![1] = @ + 1] ELSE def
    /\ UNCHANGED <<ring, rstart, pcur, scur, lastKind, st, rowed, mq, halted,
                   hvisit, need, owed, lastApp, lastProc, lastSrc,
                   roundSince, quiet, needW, reqd>>

EnvKeep == <<pcur, scur, lastKind, def, ring, rstart, turn, alw, salw>>

\* smlm_request_stop, from any context.
RequestStop ==
    /\ EnvStops /\ ~stop
    /\ stop' = TRUE
    /\ stopAt' = IF stopAt # -1 THEN stopAt ELSE IF running THEN spent ELSE 0
    /\ reqd' = TRUE
    /\ act' = "RequestStop"
    /\ UNCHANGED <<runV, bookV, procV, lag, prel, rrel, arel, alive, hostV,
                   sinceUnit, lastPoll, committed, oppEntry, oppPend, pspent,
                   carry, lastApp, lastProc, lastSrc, roundSince,
                   quiet, needW, needArm, wakeArm, stopPre>>

\* The port's alarm: once the true clock reaches the armed time it requests
\* a stop, once.
AlarmFire ==
    /\ alive /\ arel # NEVER /\ lag >= arel
    /\ alive' = FALSE
    /\ stop' = TRUE
    /\ stopAt' = IF stop \/ stopAt # -1 THEN stopAt ELSE spent
    /\ reqd' = TRUE
    /\ act' = "AlarmFire"
    /\ UNCHANGED <<runV, bookV, procV, lag, prel, rrel, arel, hostV,
                   sinceUnit, lastPoll, committed, oppEntry, oppPend, pspent,
                   carry, lastApp, lastProc, lastSrc, roundSince,
                   quiet, needW, needArm, wakeArm, stopPre>>

\* The true clock advances.  Reaching the last wake time makes a call owed.
Tick ==
    /\ lag' = Min(lag + 1, LagMax)
    /\ owed' = (owed \/ (~running /\ wrel # NEVER /\ lag' >= wrel))
    /\ act' = "Tick"
    /\ UNCHANGED <<runV, bookV, procV, prel, rrel, arel, alive, stop,
                   wrel, need, ghostV, entryV>>

\* smlm_post_isr: a producer publishes a record; the doorbell makes a call
\* owed.
Publish(s) ==
    /\ sadm[s] + spub[s] < RingCap
    /\ spub' = [spub EXCEPT ![s] = @ + 1]
    /\ owed' = TRUE
    /\ act' = "Publish"
    /\ quiet' = FALSE
    /\ UNCHANGED <<runV, bookV, st, pend, rowed, mq, halted,
                   hvisit, sadm, timeV, wrel, need, ghostV, needW, needArm,
                   wakeArm, stopPre, reqd>>

\* smlm_stop: one bounded change between runs; ends no turn, reads no clock.
StopApp(a) ==
    /\ ~running /\ a \in Stoppable /\ ~halted[a]
    /\ halted' = [halted EXCEPT ![a] = TRUE]
    /\ hvisit' = [hvisit EXCEPT ![a] = AppProcs(a)]
    /\ owed' = TRUE
    /\ act' = "StopApp"
    /\ quiet' = FALSE
    /\ UNCHANGED <<runV, bookV, st, pend, rowed, mq, sadm, spub,
                   timeV, wrel, need, ghostV, needW, needArm, wakeArm,
                   stopPre, reqd>>

\* A host call between runs (a post or a take) that changes what a process has
\* pending, or makes a waiting process ready. It never makes a ready worker
\* unready (a slot stops being ready only by its own unit).
Change(p) ==
    /\ ~running /\ p \in Changeable /\ st[p] \in {"live", "wait"}
    /\ ~halted[Owner[p]]
    /\ \E v \in LiveUnits(p) \ {pend[p]} :
         pend' = [pend EXCEPT ![p] = v]
    /\ st' = [st EXCEPT ![p] = "live"]
    /\ owed' = TRUE
    /\ act' = "Change"
    /\ quiet' = FALSE
    /\ UNCHANGED <<runV, bookV, rowed, mq, halted, hvisit, sadm,
                   spub, timeV, wrel, need, ghostV, needW, needArm, wakeArm,
                   stopPre, reqd>>

\* Inside a run, the clock and the producers are read only at observations,
\* and the zero-fuel phases between settling and the hand-out read neither.  A
\* tick or a publication between the settling and the hand-out is therefore
\* indistinguishable from one at the start of the call, so those are taken
\* only between runs, before a settling and during a call.  A stop request
\* is also taken after the poll (pc = "select"), where a request after the
\* last poll is consumed by a return other than STOP.  A call whose poll has
\* found the flag set reads nothing more, so nothing is taken between its
\* answer and the return, which consumes a request made there as it does one
\* made before the poll.  One behavior is left out with the interleavings: an
\* alarm that fires between a settling that observed and the poll.  It is a stop
\* request at that poll, which RequestStop makes where EnvStops is TRUE.
EnvAt   == ~running \/ (pc \in {"settle", "call"} /\ callSt # "stopped")
StopAt  == EnvAt \/ pc = "select"

\* The host may grant exactly the fuel the last GRANT return reported.
Env == \/ \E g \in Grants \cup (IF need > 0 THEN {need} ELSE {}),
             d \in RunDls : Enter(g, d)
       \/ StopAt /\ (RequestStop \/ AlarmFire)
       \/ EnvAt /\ Tick
       \/ EnvAt /\ \E s \in Srcs : Publish(s)
       \/ \E a \in Apps : StopApp(a)
       \/ \E p \in Procs : Change(p)

(***************************************************************************)
(* 6. Environment assumptions                                              *)
(***************************************************************************)

\* EnvOpportunity: whenever the host owes a call, an opportunity follows: a
\* run with at least MAXSTEP, a deadline later than the clock, and no stop at
\* its first poll. `owed` is set while the last wake time is zero, once the
\* clock reaches it, after smlm_stop, a post, a take and a producer's post;
\* only the first poll of an opportunity clears it.
EnvOpportunity == []<>(~owed)

\* EnvTime: the clock keeps advancing: `lag` grows again and again, or stays
\* at its saturation point, where further ticks change nothing.  (A state
\* whose last action was a tick may stutter, so "a tick again and again"
\* would not say that time passes.)
EnvTime == []<><<lag' > lag>>_lag \/ <>[](lag = LagMax)

\* EnvBusy: a busy process never waits or ends, and its app is never halted.
\* Stated over the constants, which is where the configurations choose the
\* environment's behaviors.
EnvBusy ==
    \A p \in Busy :
        /\ Eff[p] \cap {"wait", "end", "halt"} = {}
        /\ InitSt[p] = "live"
        /\ Owner[p] \notin Stoppable
        /\ \A q \in AppProcs(Owner[p]) : "halt" \notin Eff[q]
ASSUME EnvBusy

(***************************************************************************)
(* 7. Properties                                                           *)
(***************************************************************************)

UnitActs == {"Step", "Cleanup", "Clear", "Tranche", "Release",
             "EndHalted", "StartReset"}
MandActs == {"EndHalted", "StartReset"}
ReturnActs == {"ReturnSTOP", "ReturnDEADLINE", "ReturnIDLE", "ReturnGRANT"}

\* The books of an app that holds no turn (rule 3).
Books ==
    /\ \A a \in Apps :
          \/ (turn.kind = "app" /\ turn.own = a)
          \/ ((~HasReady(a) \/ (Cap[a] > 0 /\ alw[a] < MAXSTEP)) => def[a] = 0)
    /\ turn.credit <= turn.lent

\* Action properties, evaluated on every step (unprimed: before; primed:
\* after).
StepOK(n) ==
  CASE
    \* Invariants table, "spent + left = grant": a unit lowers left, and in a
    \* turn the credit, by its cost, which is 1 to MAXSTEP; no other step of
    \* a run changes them; mandatory tranches take no credit.
    n = "EveryUnitPaid" ->
      IF act' \in UnitActs
      THEN LET c == left - left' IN
           /\ c \in 1..MAXSTEP
           /\ spent' = spent + c
           /\ act' \in MandActs => (turn' = turn /\ c = MandNext.c)
           /\ act' \notin MandActs =>
                 (turn'.credit = turn.credit - c /\ c = pend[callW].c)
      ELSE /\ (running /\ running') => (left' = left /\ spent' = spent)
           /\ (turn.kind # "none" /\ turn'.kind # "none")
                 => turn'.credit = turn.credit
    \* "Mandatory work goes first": no step, no ordinary tranche and no
    \* settling while the mandatory queue has work.
 [] n = "MandatoryFirst" ->
      act' \in {"Step", "Cleanup", "Clear", "Tranche", "Release", "Settle",
                "Pass", "TurnEnd", "TurnEndObs"} => ~MandWorkTrue
    \* A stop request is consumed by the return of its
    \* run, so a STOP return answers a request made since the last return.
 [] n = "StopAnswers" ->
      act' = "ReturnSTOP" => reqd
    \* Every mandatory tranche discharges one thing that exists.
 [] n = "MandatoryAnswers" ->
      act' \in MandActs =>
        LET m == MandNext IN
        /\ act' = m.k
        /\ IF m.k = "EndHalted"
           THEN m.p \in hvisit[m.a] /\ m.p \notin hvisit'[m.a]
           ELSE rowed[m.p] > 0 /\ rowed'[m.p] = rowed[m.p] - 1
    \* Every reset owed for an ended holder is started before anything else
    \* runs, across returns too.
 [] n = "ResetsStarted" ->
      act' \in UnitActs \ MandActs => \A p \in Procs : rowed[p] = 0
    \* An end owes the reset of each device of its slot, whatever ended the
    \* process, and queues it once if there is one.  Stated over the end, not
    \* over what the engine has noted as owed.
 [] n = "EndOwes" ->
      \A p \in Procs : (st[p] # "ended" /\ st'[p] = "ended") =>
        /\ rowed'[p] = Devs[p]
        /\ Cardinality({i \in DOMAIN mq' : mq'[i] = p})
             = (IF Devs[p] > 0 THEN 1 ELSE 0)
    \* The resets of ended processes start in the order of the ends: an end goes
    \* behind every process that still owes one, a process leaves the queue only
    \* from its front, and a reset is of the process at the front.
 [] n = "ResetsInOrder" ->
      /\ \/ mq' = mq
         \/ mq # <<>> /\ mq' = Tail(mq)
         \/ \E p \in Procs :
              st[p] # "ended" /\ st'[p] = "ended" /\ mq' = Append(mq, p)
      /\ \A p \in Procs : rowed'[p] < rowed[p] => mq # <<>> /\ p = Head(mq)
    \* Every entry observes, a turn in flight or not: it reads the clock and
    \* what each queue was published.
 [] n = "EntryObserves" ->
      act' = "Enter" => lag' = 0 /\ \A s \in Srcs : spub'[s] = 0
    \* "A halt is one bounded change": no process of a halted app runs.
 [] n = "HaltedNeverRuns" ->
      act' = "Step" => ~halted[Owner[callW]]
    \* The table of the turn's judgment: a turn ends only at a yield, by a
    \* unit above its credit, or with no ready worker.
 [] n = "TurnEndCause" ->
      /\ act' \in {"TurnEnd", "TurnEndObs"} => Verdict \in {"nofit", "noready"}
      /\ act' \in {"YieldEnd", "YieldEndObs"} => callSt = "yield"
    \* "Two polls of one run never fall at one fuel count", the engine's and
    \* the workers' together.
 [] n = "PollsApart" ->
      (/\ act' \in {"Poll", "Draw", "Stopped"}
             \/ (act' = "ReturnSTOP" /\ pc = "poll")
       /\ lastPoll # -1) => spent > lastPoll
    \* "A run that returns for want of fuel leaves less than MAXSTEP": the
    \* rule's unit costs 1 to MAXSTEP and more than what is left.  The
    \* figure the return reports as needed is checked by NeedExact.
 [] n = "FragmentBound" ->
      act' = "ReturnGRANT"
          => (Pending.w # NoW /\ left < Pending.c /\ Pending.c <= MAXSTEP)
    \* "A grant of exactly the fuel needed commits the unit it was reported
    \* for when no host call came between and the entry observation takes
    \* nothing new": in a run so entered, the first unit is that worker's
    \* at that cost, and only a stop request returns before it.
 [] n = "NeedExact" ->
      (needArm /\ ~committed) =>
        /\ act' \in UnitActs =>
             /\ (IF act' \in MandActs THEN MW ELSE callW) = needW
             /\ left - left' = need
        /\ act' \in ReturnActs => act' = "ReturnSTOP"
    \* "Progress": an opportunity commits a unit when anything is runnable
    \* at its first poll.
 [] n = "OpportunityCommits" ->
      act' \in ReturnActs => (oppPend => committed)
    \* "An observation follows units, not bookkeeping."
 [] n = "ObserveAfterUnit" ->
      act' \in {"TurnEndObs", "YieldEndObs"} => sinceUnit
    \* A wake time other than zero is "the earliest time at which something
    \* can become runnable": a run entered before it, with no host call or
    \* publication since the return, finds nothing runnable at its first poll.
    \* The wake time is zero exactly when something is
    \* runnable.
 [] n = "WakeAhead" ->
      /\ (wakeArm /\ lastPoll = -1 /\ act' \in {"Poll", "ReturnSTOP"})
            => ~Runnable
      /\ act' \in ReturnActs => ((wrel' = 0) = Runnable)
    \* "After settling, a turn in flight holds a ready worker whose unit
    \* fits its credit"; the books of every app that holds no turn are
    \* settled at every poll and return; a round finds every carried
    \* deficit below MAXSTEP.
 [] n = "Settled" ->
      /\ (act' \in {"HandOut", "Dispatch", "RoundDispatch"} /\ callW' # MW)
            => (turn'.w = callW' /\ Ready(callW')
                /\ pend[callW'].c <= turn'.credit)
      /\ (act' \in ReturnActs /\ ~MandWorkTrue /\ turn.kind # "none")
            => (Ready(turn.w) /\ pend[turn.w].c <= turn.credit)
      /\ act' \in {"Poll"} \cup ReturnActs => Books
      /\ act' = "RoundDispatch" => \A a \in Apps : def[a] < MAXSTEP
 [] OTHER -> TRUE

StepProps == {"EveryUnitPaid", "MandatoryFirst", "MandatoryAnswers",
              "HaltedNeverRuns", "ResetsStarted", "EndOwes",
              "ResetsInOrder",
              "EntryObserves", "TurnEndCause",
              "PollsApart", "FragmentBound", "NeedExact",
              "OpportunityCommits", "ObserveAfterUnit", "WakeAhead",
              "Settled", "StopAnswers"}

\* State invariants.

TypeOK ==
    /\ running \in BOOLEAN
    /\ pc \in {"settle", "poll", "select", "call"}
    /\ callSt \in {"go", "yield", "stop", "stopped"}
    /\ turn.kind \in {"none", "app", "svc"}
    /\ \A p \in Procs : st[p] \in {"live", "wait", "ended", "free", "start"}
    /\ \A p \in Procs : rowed[p] \in 0..Devs[p]
    /\ lag \in 0..LagMax
    /\ bad \subseteq StepProps

\* "spent + left = grant holds at every return" and during the run.
Conservation == left + spent = grant /\ spent >= 0

\* "Fuel exists only in a grant; a credit, a deficit and an allowance are
\* limits on spending": none is negative, no allowance exceeds its cap.
NoOverdraw ==
    /\ left >= 0
    /\ turn.credit >= 0
    /\ \A a \in Apps : def[a] >= 0
    /\ \A a \in Apps : Cap[a] > 0 => alw[a] \in 0..Cap[a]
    /\ SvcCap > 0 => salw \in 0..SvcCap

\* The window and the reserve hold exactly what the worker may spend, at the
\* hand-out, after every unit and after every draw: a call is cut only by the
\* grant, a stop or the worker's own answer, a draw moves fuel between the
\* two counts and makes none, and the window never holds more than POLL.  In
\* single-step mode the quantum is the pending unit's cost, so that it is the
\* call's only unit, and the reserve is empty.
WindowExact ==
    (running /\ pc = "call") =>
        /\ win \in 0..POLL /\ rsv >= 0
        /\ IF StepMode THEN rsv = 0 /\ (win = 0 \/ (Wants /\ win = WantC))
           ELSE win + rsv = IF callW = MW THEN left ELSE Min(turn.credit, left)

\* "Three rules make a hand-out of several units the same sequence as one
\* unit at a time": inside a call, after a unit whose worker goes on and
\* whose next unit fits what the call has left, the rule selects that worker.
HandOutStraight ==
    (running /\ pc = "call" /\ callW \in Workers /\ Wants /\ WantC <= CallLeft)
        => Pending.w = callW

\* "A request visible during a run makes it return after at most POLL more
\* fuel, and one visible before a run makes it return by its first poll with
\* nothing spent."  In the model a request is visible when it is made.
StopWithinPoll ==
    /\ (running /\ stopAt # -1) => spent - stopAt <= POLL
    /\ (running /\ stopPre) => spent = 0

\* "At most POLL fuel is spent between two polls on every path", the
\* engine's and the workers' polls together.  Stated over the polls made and
\* the fuel spent, not over the window.
PollDistance == (running /\ lastPoll # -1) => spent - lastPoll <= POLL

\* At every call of a worker and after every unit of it the alarm is armed for
\* the run's deadline, and set at the port until it has requested the stop
\* that no poll has answered yet.
AlarmArmed ==
    (running /\ pc = "call") =>
        arel = rrel /\ (rrel # NEVER => alive \/ stop)

\* "A unit of a turn puts its owner's cursor just past its worker and, in an
\* app's turn, the ring cursor just past the app; nothing else moves a
\* cursor but the start of a round."
CursorPastLast ==
    /\ (lastApp # 0 /\ ~roundSince) => ring = Succ(lastApp, 1, NA)
    /\ roundSince => rstart = Succ(ring, 1, NA)
    /\ \A a \in Apps : lastProc[a] # 0 => pcur[a] = Succ(lastProc[a], 1, NP)
    /\ (NS > 0 /\ lastSrc # 0) => scur = Succ(lastSrc, NP + 1, NP + NS)

\* "A call that goes on into its worker's next turn begins the turn that the
\* rule names": wherever no turn is in flight, a slot of which the question is
\* true has the next unit, in the turn, round and credit that a dispatch gives.
AloneIsNext ==
    turn.kind = "none" =>
        \A p \in Procs : AloneAsked(p) =>
            Pending.w = p /\ DPlan = AloneTurn(p)

\* "Within one period an app can spend its cap plus the rest of one turn
\* dispatched before it, and over all apps and sources that addition is at
\* most Q."
\* A source is ready exactly while it holds work, whoever took the work.
SourceHasWork == \A s \in Srcs : Ready(s) <=> sadm[s] > 0

PeriodCap ==
    /\ \A a \in Apps : Cap[a] > 0 => pspent[a] <= Cap[a]
    /\ SvcCap > 0 => pspent[0] <= SvcCap
    /\ carry <= Q

EveryUnitPaid          == "EveryUnitPaid" \notin bad
MandatoryFirst         == "MandatoryFirst" \notin bad
MandatoryAnswers       == "MandatoryAnswers" \notin bad
HaltedNeverRuns        == "HaltedNeverRuns" \notin bad
ResetsStarted          == "ResetsStarted" \notin bad
EndOwes                == "EndOwes" \notin bad
ResetsInOrder          == "ResetsInOrder" \notin bad
EntryObserves          == "EntryObserves" \notin bad
TurnEndCause           == "TurnEndCause" \notin bad
PollsApart             == "PollsApart" \notin bad
FragmentBound          == "FragmentBound" \notin bad
NeedExact              == "NeedExact" \notin bad
OpportunityCommits     == "OpportunityCommits" \notin bad
ObserveAfterUnit       == "ObserveAfterUnit" \notin bad
WakeAhead              == "WakeAhead" \notin bad
Settled                == "Settled" \notin bad
StopAnswers            == "StopAnswers" \notin bad

\* Liveness.  Each is checked under the assumptions it names; the engine's
\* own steps are weakly fair.

\* "Mandatory work is never skipped": every reset owed is started, however the
\* host divides its grants. Measure: slots halts have to visit, processes ahead
\* in the queue, devices of this one.
ResetsAllStarted == \A p \in Procs : (rowed[p] > 0) ~> (rowed[p] = 0)

\* "A worker that stays ready commits a unit within as many of its owner's
\* turns as the owner has workers": a busy process commits steps again and
\* again, whatever its app's other slots, the other apps and the sources do.
AppProgress ==
    \A p \in Busy :
        []<>(act = "Step" /\ lastApp = Owner[p] /\ lastProc[Owner[p]] = p)

\* "A source that stays ready commits a tranche within as many service turns
\* as there are sources": a published record is eventually released.
SourceProgress ==
    \A s \in Srcs : (sadm[s] + spub[s] > 0) ~> (act = "Release" /\ lastSrc = s)

LiveResetsStarted   == EnvOpportunity => ResetsAllStarted
LiveAppProgress     == (EnvOpportunity /\ EnvTime) => AppProgress
LiveSourceProgress  == (EnvOpportunity /\ EnvTime) => SourceProgress

\* Witnesses that each liveness property's assumptions are satisfiable. Each
\* is the negation of "the assumptions hold and the progress in question
\* happens again and again"; its row expects it to fail, and the
\* counterexample is such a behavior. So no Live... property passes because
\* its assumptions exclude every behavior or because its premise never occurs.
WitnessResetsStarted ==
    ~(EnvOpportunity /\ []<>(act = "StartReset"))
WitnessAppProgress ==
    ~(EnvOpportunity /\ EnvTime /\ Busy # {} /\ AppProgress)
WitnessSourceProgress ==
    ~(EnvOpportunity /\ EnvTime /\ NS > 0
      /\ \A s \in Srcs : []<>(act = "Release" /\ lastSrc = s))

(***************************************************************************)
(* 8. Specifications                                                       *)
(***************************************************************************)

\* The parameters of each action, as a test of the engine observes them
\* (the retired G2 note's table "Actions and how the engine shows each").
\* A unit is written "cost:effect"; the pending units of every worker after
\* the step, in worker order, show the script's choices (the next unit of a
\* worker, a process woken or spawned).
UnitStr(u) == ToString(u.c) \o ":" \o u.e
RECURSIVE PendStr(_, _)
PendStr(f, i) ==
    IF i > NP + NS THEN ""
    ELSE UnitStr(f[i]) \o (IF i < NP + NS THEN "," ELSE "") \o PendStr(f, i + 1)
\* The cost of the mandatory queue's next tranche, 0 while it has no work.
MandCost == IF MandWork THEN MandNext.c ELSE 0
TraceArg ==
    LET n == act' IN
    \* Every action that draws a choice records it: `pend` after any action
    \* that can change a pending unit, `mand` after any that can change the
    \* mandatory queue's work, `phase` (ticks to the next period
    \* boundary) after an observation, and
    \* for a stop request whether it came in a run and the fuel spent.
    CASE n = "Enter" -> [grant |-> grant', deadline |-> rrel', phase |-> prel',
                         pend |-> PendStr(pend', 1)]
      [] n \in {"Step", "Cleanup", "Clear", "Tranche", "Release"} ->
           [w |-> callW, cost |-> pend[callW].c, effect |-> pend[callW].e,
            pend |-> PendStr(pend', 1), mand |-> MandCost']
      [] n \in MandActs ->
           [p |-> MandNext.p, cost |-> MandNext.c, pend |-> PendStr(pend', 1),
            mand |-> MandCost']
      [] n \in {"RequestStop", "AlarmFire"} ->
           [inrun |-> IF running THEN 1 ELSE 0, spent |-> spent]
      [] n \in {"Dispatch", "RoundDispatch"} ->
           [kind |-> turn'.kind, own |-> turn'.own, w |-> turn'.w,
            credit |-> turn'.credit, quantum |-> win' + rsv']
      [] n = "HandOut" -> [w |-> callW', quantum |-> win' + rsv']
      [] n \in {"Draw", "Stopped"} -> [w |-> callW, spent |-> spent]
      [] n = "Pass" -> [w |-> turn'.w]
      [] n \in {"TurnEnd", "TurnEndObs", "YieldEnd", "YieldEndObs"} ->
           [kind |-> turn.kind, own |-> turn.own, back |-> turn.credit,
            phase |-> prel', pend |-> PendStr(pend', 1)]
      [] n = "Poll" -> [spent |-> spent]
      [] n \in {"ReturnSTOP", "ReturnDEADLINE", "ReturnIDLE", "ReturnGRANT"} ->
           [spent |-> spent, need |-> need', wake |-> wrel']
      [] n = "Publish" -> [s |-> CHOOSE s \in Srcs : spub'[s] # spub[s]]
      [] n = "StopApp" -> [app |-> CHOOSE x \in Apps : halted'[x] # halted[x],
                           mand |-> MandCost']
      [] n = "Change" -> [p |-> CHOOSE p \in Procs : pend'[p] # pend[p],
                          pend |-> PendStr(pend', 1)]
      [] OTHER -> <<>>   \* no parameters

InitState ==
    /\ running = FALSE /\ pc = "settle"
    /\ grant = 0 /\ left = 0 /\ spent = 0
    /\ callW = NoW /\ win = 0 /\ rsv = 0 /\ callSt = "stop"
    /\ turn = NoTurn
    /\ def = [a \in Apps |-> 0]
    /\ alw = [a \in Apps |-> Cap[a]]
    /\ salw = SvcCap
    /\ ring = 1 /\ rstart = 1
    /\ pcur = [a \in Apps |-> 1]
    /\ scur = NP + 1
    /\ lastKind = "app"
    /\ st = InitSt
    /\ pend \in {f \in [Workers -> {NoUnit} \cup UNION {LiveUnits(p) : p \in Procs}] :
                   \A w \in Workers :
                     IF w \in Procs /\ InitSt[w] = "live"
                     THEN f[w] \in LiveUnits(w) ELSE f[w] = NoUnit}
    /\ rowed = [p \in Procs |-> 0]
    /\ mq = <<>>
    /\ halted = [a \in Apps |-> FALSE]
    /\ hvisit = [a \in Apps |-> {}]
    /\ sadm = [s \in Srcs |-> 0]
    /\ spub = [s \in Srcs |-> 0]
    /\ lag = 0 /\ prel = PERIOD /\ rrel = NEVER /\ arel = NEVER
    /\ alive = FALSE /\ stop = FALSE
    /\ wrel = NEVER /\ need = 0
    /\ owed = TRUE
    /\ quiet = FALSE /\ needW = NoW /\ needArm = FALSE /\ wakeArm = FALSE
    /\ stopPre = FALSE
    /\ sinceUnit = FALSE /\ lastPoll = -1 /\ stopAt = -1
    /\ committed = FALSE /\ oppEntry = FALSE /\ oppPend = FALSE
    /\ pspent = [x \in 0..NA |-> 0] /\ carry = 0
    /\ lastApp = 0 /\ lastProc = [a \in Apps |-> 0] /\ lastSrc = 0
    /\ roundSince = FALSE
    /\ reqd = FALSE
    /\ act = "Init"
    /\ bad = {}

\* Under Spec `arg` stays empty, so it splits no state; SpecTrace's
\* TraceInit records in it instead the initial pending units and the
\* constants a test of the engine sets up: the cost profile, the mode, the
\* period, the number of sources, each slot's owner, each app's weight and
\* cap, and the service cap.
Init == InitState /\ arg = <<>>

RECURSIVE NumStr(_, _, _)
NumStr(f, i, n) ==
    IF i > n THEN ""
    ELSE ToString(f[i]) \o (IF i < n THEN "," ELSE "") \o NumStr(f, i + 1, n)
TraceConfig ==
    [pend |-> PendStr(pend, 1), q |-> Q, poll |-> POLL, maxstep |-> MAXSTEP,
     step |-> IF StepMode THEN 1 ELSE 0, period |-> PERIOD, sources |-> NS,
     owner |-> NumStr(Owner, 1, NP), weight |-> NumStr(Weight, 1, NA),
     cap |-> NumStr(Cap, 1, NA), svccap |-> SvcCap]

\* Every step records the action properties it violates.
Checked(A) == A /\ bad' = bad \cup {n \in StepProps : ~StepOK(n)}

Next == Checked(Engine \/ Env) /\ UNCHANGED arg

Spec == Init /\ [][Next]_vars /\ WF_vars(Checked(Engine) /\ UNCHANGED arg)

\* The exported traces (README, "Exported traces"): the same behaviors, with
\* each action's parameters recorded in `arg`, as the engine's tests see
\* them.  A trace row checks SpecTrace without a VIEW, so that the
\* counterexample TLC prints carries `arg` as the step set it.
Traced(A) == Checked(A) /\ arg' = TraceArg
TraceInit == InitState /\ arg = TraceConfig
SpecTrace == TraceInit /\ [][Traced(Engine \/ Env)]_vars
                       /\ WF_vars(Traced(Engine))

\* No action reads `act`: the step checks read it primed, from the step that
\* sets it, and only the liveness properties read it in a state.  States
\* that differ only in `act` have the same successors and the same verdicts,
\* so the safety configs identify them (VIEW).  The liveness configs do not
\* use the view.
SafetyView == <<runV, bookV, procV, timeV, hostV, ghostV, entryV, bad>>

(***************************************************************************)
(* Scenario constants, selected by the configs with `<-`.                  *)
(***************************************************************************)

\* Sched.cfg, Sched_step.cfg: turns, books, rounds, caps, alternation,
\* grants, deadlines and stops.  Two apps, one slot each; app 1's process
\* yields; app 2's process has a cap, waits and is woken by the source or
\* the host.  A host call may change either process's pending unit.
MainOwner == <<1, 2>>
MainW     == <<1, 1>>
MainCap   == <<0, 3>>
MainCosts == <<{1, 2}, {2}>>
MainEff   == <<{"more", "yield"}, {"more", "wait"}>>
MainInit  == <<"live", "live">>
MainDls   == {NEVER, 1}
NoDevs    == [p \in Procs |-> 0]

\* Sched_ends.cfg: ends, the mandatory queue and halts.  App 1's process holds
\* two devices and may end by its own last paid step; app 2's holds one, and
\* may fault and halt its app, or be stopped by the host.
ScOwner == <<1, 2>>
ScW     == <<1, 1>>
ScCap   == <<0, 0>>
ScCosts == <<{1, 2}, {2}>>
ScEff   == <<{"more", "end"}, {"more", "halt"}>>
ScDevs  == <<2, 1>>
ScInit  == <<"live", "live">>

\* Sched_halt.cfg: the halt of an app of two processes, each with devices, and
\* another app that goes on.  Two ended processes owe resets at once.
HaOwner == <<1, 1, 2>>
HaW     == <<1, 1>>
HaCap   == <<0, 0>>
HaCosts == <<{2}, {1}, {2}>>
HaEff   == <<{"more", "end"}, {"more"}, {"more"}>>
HaDevs  == <<1, 2, 0>>
HaInit  == <<"live", "wait", "live">>

\* Sched_progress.cfg: a busy app beside one whose process waits, one
\* source.
ProgOwner == <<1, 2>>
ProgW     == <<1, 1>>
ProgCap   == <<2, 0>>
ProgCosts == <<{2}, {1}>>
ProgEff   == <<{"more", "yield"}, {"more", "wait"}>>
ProgInit  == <<"live", "live">>

\* Sched_slots.cfg: one app with two busy slots (AppProgress per worker).
SlOwner == <<1, 1>>
SlW     == <<1>>
SlCap   == <<0>>
SlCosts == <<{2}, {2}>>
SlEff   == <<{"more", "yield"}, {"more", "yield"}>>
SlInit  == <<"live", "live">>

\* Sched_sources.cfg: one busy process and two sources (SourceProgress
\* with more than one source).
SrOwner == <<1>>
SrW     == <<1>>
SrCap   == <<0>>
SrCosts == <<{2}>>
SrEff   == <<{"more", "yield"}>>
SrInit  == <<"live">>

\* Sched_withdraw.cfg: the process of Sched_sources, some of whose steps
\* take a due entry from a source, as a step that takes a message does with
\* its deadline.
WdEff   == <<{"more", "yield", "wait", "withdraw"}>>

\* Sched_grants.cfg, with the design's constants: one app
\* with a cap of 16 whose step costs 16, one source whose tranche costs 1,
\* grants of 16.
GrOwner == <<1>>
GrW     == <<1>>
GrCap   == <<16>>
GrCosts == <<{16}>>
GrEff   == <<{"more"}>>
GrInit  == <<"live">>

\* Sched_deadline.cfg: a process with two devices and no scope open whose last
\* step uses up a grant of 16 and ends it; tranches of 4.
DlOwner == <<1>>
DlW     == <<1>>
DlCap   == <<0>>
DlCosts == <<{16}>>
DlEff   == <<{"more", "end"}>>
DlDevs  == <<2>>
DlInit  == <<"live">>

\* Sched_alarm.cfg: a run deadline and stops from the alarm.
AlOwner == <<1>>
AlW     == <<1>>
AlCap   == <<0>>
AlCosts == <<{16}>>
AlEff   == <<{"more"}>>
AlInit  == <<"live">>
AlDls   == {2}

NeverDls == {NEVER}

\* Sched_reset_tail.cfg: an app of three slots with a device each that one of
\* them halts or not: more than POLL of mandatory work in one call of the
\* queue, with run deadlines.  Every process then waits, so the scripts end.
TlOwner == <<1, 1, 1>>
TlW     == <<1>>
TlCap   == <<0>>
TlCosts == <<{1}, {1}, {1}>>
TlEff   == <<{"halt", "wait"}, {"wait"}, {"wait"}>>
TlDevs  == <<1, 1, 1>>
TlInit  == <<"live", "live", "live">>
TlDls   == {1, 3}

\* Sched_remainder.cfg: a remainder that fits the next ready worker of the app
\* and one that does not, with a stop at the poll behind the settling, grants
\* too short for the unit, and a host call that wakes the first worker.  A
\* turn of 3 leaves 2 or 1 when process 1 waits, and process 2's steps cost 2.
RmOwner == <<1, 1>>
RmW     == <<1>>
RmCap   == <<0>>
RmCosts == <<{1, 2}, {2}>>
RmEff   == <<{"wait"}, {"more"}>>
RmInit  == <<"live", "live">>

\* Sched_broken_slot_passed_over_16.cfg: Sched_slots in the design's
\* constants.
SlCosts16 == <<{16}, {16}>>

\* Sched_churn.cfg, Sched_churn_reset.cfg (the churn case): app 1's parent
\* spawns into slot 2 again and again and the child returns at once, with no
\* device or with one (one reset a life, as a slot that is started again has).
\* Its clearing and cleanup are units of its slot in app 1's turns. App 2's
\* process is busy.
ChOwner   == <<1, 1, 2>>
ChW       == <<1, 1>>
ChCap     == <<0, 0>>
ChCosts   == <<{1}, {1}, {2}>>
ChEff     == <<{"spawn"}, {"end"}, {"more", "yield"}>>
ChDevs    == <<0, 1, 0>>
ChInit    == <<"live", "free", "live">>

\* Sched_cleanup.cfg (G6's cleanup case): a capped app whose process spawns
\* and ends, with cleanups and clearings of several units that meet the
\* exhausted period allowance; the host may stop the app.
CuOwner == <<1, 1>>
CuW     == <<1>>
CuCap   == <<2>>
CuCosts == <<{2}, {2}>>
CuEff   == <<{"spawn", "end"}, {"end"}>>
CuInit  == <<"live", "free">>

\* Scenario ends.  A witness trace config lists the negation as its only
\* invariant, so TLC's counterexample is the shortest behavior of the
\* script that reaches the end (README, "Exported traces").
\* grants: the app steps, and then the source releases its record.
ScenarioGrants == ~(act = "Release" /\ lastApp = 1)
\* deadline: every reset that an ended holder owes is started.
ScenarioResets == ~(act = "StartReset" /\ mq = <<>>)
\* alarm: a run is stopped by the alarm (the config makes no other stop).
ScenarioAlarmStop == ~(act = "ReturnSTOP")
\* window: a turn that a worker's own poll cut off is completed by a later
\* run.  Every grant is a whole turn's fuel, so a turn that ends with less
\* spent in its run was cut before by a stop, and one that spent something in
\* the run it was cut in was cut at a draw.
ScenarioResumed == ~(act = "TurnEndObs" /\ spent \in 1..(Q - 1))
\* Sched_draws.cfg: every kind of a turn's worker in calls of four windows: a
\* process that steps on or ends, its cleanup of several units, and a source
\* whose record takes several tranches, with stops anywhere.
DrOwner == <<1>>
DrW     == <<1>>
DrCap   == <<0>>
DrCosts == <<{2}>>
DrEff   == <<{"more", "end"}>>
DrInit  == <<"live">>

\* Witnesses that the good configurations reach what they are about.  A call
\* that has drawn twice and pays from its third window.
WitnessTwoDraws  == ~(running /\ pc = "call" /\ lastPoll > POLL /\ callW = turn.w
                      /\ turn.credit + spent = Q /\ turn.lent = Q)
\* A second draw of a cleanup, and one of a source's call, finds the flag set.
WitnessCleanStop == ~(callSt = "stopped" /\ callW \in Procs /\ st[callW] = "ended"
                      /\ spent > POLL)
WitnessSourceStop == ~(callSt = "stopped" /\ callW \in Srcs /\ spent > POLL)
\* A draw of the mandatory queue finds the flag set, behind a saved turn and
\* with a reset still owed.
WitnessMandStop  == ~(callSt = "stopped" /\ callW = MW /\ turn.kind # "none"
                      /\ mq # <<>>)
\* A run is stopped at the poll behind the passing of a remainder.
WitnessPassStop  == ~(act = "ReturnSTOP" /\ turn.kind # "none"
                      /\ lastApp = 1 /\ turn.w # lastProc[1] /\ st[lastProc[1]] = "wait")

\* A host that calls again and again but breaks EnvOpportunity (the owes
\* trace): AppProgress fails, and every return says what is owed.
OwedAppProgress == []<>(act = "Enter") => AppProgress

=============================================================================
