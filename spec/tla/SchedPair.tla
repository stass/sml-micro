------------------------------ MODULE SchedPair ------------------------------
(***************************************************************************)
(* The pair module: the two statements that compare two executions and     *)
(* so are not invariants of one (common prefix; decisions do not depend    *)
(* on the division of fuel, hand-out boundaries or mode).                  *)
(*                                                                         *)
(*   SameSequence     The units and decisions of one copy are a prefix of  *)
(*                    those of the other.                                  *)
(*   SameAtSameSpend  When both copies are at a return for want of fuel    *)
(*                    or for a stop, and have spent the same fuel, their   *)
(*                    saved states are equal.                              *)
(*                                                                         *)
(* Two copies of the engine run side by side, interleaved: copy A over    *)
(* Sched's own variables in the mode StepMode, copy B over the b_          *)
(* variables in the mode ModeB.  They start from one initial state and    *)
(* see the same publications.  Each takes any grants, so every pair of     *)
(* divisions of the fuel is compared.  The environment is the one of       *)
(* property 2: a clock that does not advance, no run deadline and no host  *)
(* call but smlm_run.  Where EnvStops is TRUE, copy A's runs are stopped   *)
(* too, anywhere after its first entry, and copy B's never: "a stop is a   *)
(* prefix".  Every unit's cost and effect is fixed                         *)
(* by the configuration and the shared initial state (each later choice    *)
(* is one unit, and no unit wakes or spawns), so both copies follow one    *)
(* script.  MaxFuel bounds the fuel each spends, and with it the logs.     *)
(***************************************************************************)
EXTENDS Sched

CONSTANTS
    ModeB,     \* copy B's mode: TRUE for single-step mode
    MaxFuel    \* no run is entered once this much fuel is spent

VARIABLES
    b_running, b_pc, b_grant, b_left, b_spent, b_callW, b_win, b_rsv, b_callSt,
    b_turn, b_def, b_alw, b_salw, b_ring, b_rstart, b_pcur, b_scur,
    b_lastKind, b_st, b_pend, b_marks, b_inset, b_srel, b_mq, b_halted,
    b_hvisit, b_sadm, b_spub, b_lag, b_prel, b_rrel, b_arel, b_alive,
    b_stop, b_wrel, b_need, b_owed, b_sinceUnit, b_lastPoll, b_stopAt,
    b_committed, b_oppEntry, b_oppPend, b_pspent, b_carry, b_clockPast,
    b_lastApp, b_lastProc, b_lastSrc, b_roundSince, b_quiet, b_needW,
    b_needArm, b_wakeArm, b_stopPre, b_reqd, b_act, b_bad, b_arg,
    totA, totB,     \* fuel each copy has spent over its runs
    logA, logB,     \* each copy's units and decisions
    entA, entB      \* each copy has been entered

B == INSTANCE Sched WITH
    StepMode <- ModeB,
    running <- b_running, pc <- b_pc, grant <- b_grant, left <- b_left,
    spent <- b_spent, callW <- b_callW, win <- b_win, rsv <- b_rsv,
    callSt <- b_callSt, turn <- b_turn, def <- b_def, alw <- b_alw,
    salw <- b_salw, ring <- b_ring, rstart <- b_rstart, pcur <- b_pcur,
    scur <- b_scur, lastKind <- b_lastKind, st <- b_st, pend <- b_pend,
    marks <- b_marks, inset <- b_inset, srel <- b_srel, mq <- b_mq,
    halted <- b_halted, hvisit <- b_hvisit, sadm <- b_sadm,
    spub <- b_spub, lag <- b_lag, prel <- b_prel, rrel <- b_rrel,
    arel <- b_arel, alive <- b_alive, stop <- b_stop, wrel <- b_wrel,
    need <- b_need, owed <- b_owed, sinceUnit <- b_sinceUnit,
    lastPoll <- b_lastPoll, stopAt <- b_stopAt,
    committed <- b_committed, oppEntry <- b_oppEntry,
    oppPend <- b_oppPend, pspent <- b_pspent, carry <- b_carry,
    clockPast <- b_clockPast, lastApp <- b_lastApp,
    lastProc <- b_lastProc, lastSrc <- b_lastSrc,
    roundSince <- b_roundSince, quiet <- b_quiet, needW <- b_needW,
    needArm <- b_needArm, wakeArm <- b_wakeArm, stopPre <- b_stopPre,
    reqd <- b_reqd, act <- b_act, bad <- b_bad, arg <- b_arg

pairV == <<totA, totB, logA, logB, entA, entB>>

\* Copy B's variables.  (TLC does not resolve UNCHANGED B!vars through the
\* substitution, so they are listed here.)
bVars ==
    <<b_running, b_pc, b_grant, b_left, b_spent, b_callW, b_win, b_rsv, b_callSt,
      b_turn, b_def, b_alw, b_salw, b_ring, b_rstart, b_pcur, b_scur,
      b_lastKind, b_st, b_pend, b_marks, b_inset, b_srel, b_mq, b_halted,
      b_hvisit, b_sadm, b_spub, b_lag, b_prel, b_rrel, b_arel, b_alive,
      b_stop, b_wrel, b_need, b_owed, b_sinceUnit, b_lastPoll, b_stopAt,
      b_committed, b_oppEntry, b_oppPend, b_pspent, b_carry, b_clockPast,
      b_lastApp, b_lastProc, b_lastSrc, b_roundSince, b_quiet, b_needW,
      b_needArm, b_wakeArm, b_stopPre, b_reqd, b_act, b_bad, b_arg>>

\* What the copies must agree on.  A turn end is logged without saying
\* whether it observed: an entry between the last unit and the turn end
\* makes that observation (which takes nothing new), and the turn end then
\* makes none.  A hand-out's quantum depends on what is left and is not
\* logged.  Each copy passes its own variables: a the action, w the worker
\* called, c the fuel the step spent, t the turn and p the pending units
\* after it.
Logged == UnitActs \cup {"Dispatch", "RoundDispatch", "Pass", "TurnEnd",
                         "TurnEndObs", "YieldEnd", "YieldEndObs"}
Norm(n) == CASE n = "TurnEndObs"  -> "TurnEnd"
             [] n = "YieldEndObs" -> "YieldEnd"
             [] OTHER             -> n
Entry(a, w, c, t, p) ==
    [n    |-> Norm(a),
     w    |-> IF a \in UnitActs THEN w ELSE t.w,
     cost |-> IF a \in UnitActs THEN c ELSE 0,
     turn |-> t,
     pend |-> p]
Spend(a, c) == IF a \in UnitActs THEN c ELSE 0

\* One step of a copy: the engine, or an entry while fuel remains.
\* Publications come before either copy is entered, to both at once.  A
\* copy enters a run only while the other is between runs: the copies share
\* nothing, so this removes interleavings, not pairs of states between runs.
StepA ==
    /\ \/ Checked(Engine) /\ UNCHANGED entA
       \/ /\ totA < MaxFuel /\ ~b_running
          /\ \E g \in Grants \cup (IF need > 0 THEN {need} ELSE {}) :
                Checked(Enter(g, NEVER))
          /\ entA' = TRUE
       \/ StopAt /\ entA /\ Checked(RequestStop) /\ UNCHANGED entA
    /\ totA' = totA + Spend(act', left - left')
    /\ logA' = IF act' \in Logged
               THEN Append(logA, Entry(act', callW, left - left', turn', pend'))
               ELSE logA
    /\ UNCHANGED <<arg, bVars, totB, logB, entB>>

StepB ==
    /\ \/ B!Checked(B!Engine) /\ UNCHANGED entB
       \/ /\ totB < MaxFuel /\ ~running
          /\ \E g \in Grants \cup (IF b_need > 0 THEN {b_need} ELSE {}) :
                B!Checked(B!Enter(g, NEVER))
          /\ entB' = TRUE
    /\ totB' = totB + Spend(b_act', b_left - b_left')
    /\ logB' = IF b_act' \in Logged
               THEN Append(logB, Entry(b_act', b_callW, b_left - b_left',
                                       b_turn', b_pend'))
               ELSE logB
    /\ UNCHANGED <<b_arg, vars, totA, logA, entA>>

PublishBoth ==
    /\ ~entA /\ ~entB
    /\ \E s \in Srcs : Checked(Publish(s)) /\ B!Checked(B!Publish(s))
    /\ UNCHANGED <<arg, b_arg, pairV>>

\* Both copies start from one initial state.
PInit == /\ Init /\ B!Init
         /\ b_pend = pend
         /\ totA = 0 /\ totB = 0 /\ logA = <<>> /\ logB = <<>>
         /\ entA = FALSE /\ entB = FALSE

PVars == <<vars, bVars, pairV>>
PNext == StepA \/ StepB \/ PublishBoth
PSpec == PInit /\ [][PNext]_PVars

IsPrefix(s, t) == Len(s) <= Len(t) /\ SubSeq(t, 1, Len(s)) = s

\* Property 2, "Common prefix": one sequence of units and decisions.
SameSequence == IsPrefix(logA, logB) \/ IsPrefix(logB, logA)

\* "At a return for want of fuel the state is a function of the fuel
\* spent, not of the fuel granted", and "stopped leaves the worker as a grant
\* that ends at the same fuel leaves it".  The saved state is everything a
\* later run reads.  A STOP return reports no fuel needed.
SameAtSameSpend ==
    (/\ act \in {"ReturnGRANT", "ReturnSTOP"} /\ b_act = "ReturnGRANT"
     /\ totA = totB)
        => /\ bookV = B!bookV /\ procV = B!procV /\ wrel = b_wrel
           /\ act = "ReturnGRANT" => need = b_need

\* The witness that the comparison is not empty: both copies at a return
\* for want of fuel at the same spend, after a different number of runs'
\* worth of decisions or in different modes.  Its row expects it to fail.
PairReached ==
    ~(act = "ReturnGRANT" /\ b_act = "ReturnGRANT" /\ totA = totB
      /\ totA >= 32 /\ logA # <<>>)

\* The witnesses of the stopped copy: a draw of A finds the flag set at a
\* spend at which B is at a return for want of fuel, in a call of a slot and
\* in a call of the mandatory queue behind a saved turn.
StoppedAt(W) == /\ pc = "call" /\ callSt = "stopped" /\ callW \in W
                /\ b_act = "ReturnGRANT" /\ totA = totB
PairStopReached     == ~StoppedAt(Procs)
PairMandStopReached == ~(StoppedAt({MW}) /\ turn.kind # "none")

\* RV2 H1 with the design's constants and a frozen clock.  App 1's P opens
\* a scope or not and then halts its app; a halt tranche ends app 1's other
\* slot and the mark is removed, with the turn left to P's slot and its
\* cleanup.  App 2's process steps by 10.  One source.  Mandatory tranches
\* cost 16, P's steps 10, a cleanup 9.
PrOwner == <<1, 2, 1>>
PrW     == <<1, 1>>
PrCap   == <<0, 0>>
PrCosts == <<{10}, {10}, {10}>>
PrEff   == <<{"open", "halt"}, {"more"}, {"more"}>>
PrInit  == <<"live", "live", "live">>

\* The stopped copy's script: the same with a third slot of app 1, so that the
\* halt's tranches and the mark's removal cost 48 and are more than a window.
PsOwner == <<1, 2, 1, 1>>
PsCosts == <<{10}, {10}, {10}, {10}>>
PsEff   == <<{"open", "halt"}, {"more"}, {"more"}, {"more"}>>
PsInit  == <<"live", "live", "live", "live">>

=============================================================================
