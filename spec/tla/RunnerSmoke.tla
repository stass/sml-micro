---------------------------- MODULE RunnerSmoke ----------------------------
(***************************************************************************)
(* Smoke model for run.sh.  It models nothing in SMLMicro.  It exists so   *)
(* that every expectation form the runner understands is exercised by a    *)
(* row that takes about a second:                                          *)
(*                                                                         *)
(*   RunnerSmoke.cfg                  PASS                                 *)
(*   RunnerSmoke_broken_bound.cfg     VIOLATION:Bounded                    *)
(*   RunnerSmoke_broken_fairness.cfg  LIVENESS:ReachesMax                  *)
(*                                                                         *)
(* A counter climbs from 0 to Max and wraps.  Each broken config selects a *)
(* specification with one fault, and fails on the one property that fault  *)
(* is meant to expose.                                                     *)
(***************************************************************************)
EXTENDS Naturals

CONSTANT Max

VARIABLE x

Init == x = 0

Incr  == x < Max /\ x' = x + 1
Reset == x = Max /\ x' = 0
Next  == Incr \/ Reset

\* Fault: the increment has lost its guard, so the counter passes Max.
UnguardedIncr == x' = x + 1
NextUnbounded == UnguardedIncr \/ Reset

\* The good specification.  Weak fairness is what makes the counter move.
Spec == Init /\ [][Next]_x /\ WF_x(Next)

\* Fault: the unguarded increment.  Violates Bounded.
SpecUnbounded == Init /\ [][NextUnbounded]_x /\ WF_x(NextUnbounded)

\* Fault: no fairness, so the counter may stutter for ever.  Every state is
\* still a good one; only the temporal property ReachesMax fails.
SpecUnfair == Init /\ [][Next]_x

TypeOK  == x \in Nat
Bounded == x <= Max

ReachesMax == (x = 0) ~> (x = Max)

=============================================================================
