------------------------------- MODULE Window -------------------------------
(***************************************************************************)
(* One call of a worker, paid step by step from windows of its quantum.    *)
(*                                                                         *)
(* A step is paid from the window; one that the window does not hold, but  *)
(* the call does, draws: it polls the stop flag and fills the window       *)
(* again.  This module shows where the polls stand, and that neither the   *)
(* windows nor a stop change what the steps do.                            *)
(*                                                                         *)
(* A call is a function of its script, its quantum and the fuel count from *)
(* which its polls find the stop flag set.  Every initial state is one     *)
(* such call, no step changes it, and each property compares results of    *)
(* the function.  The engine's poll before the call stands at fuel 0 and   *)
(* finds the flag clear.                                                   *)
(***************************************************************************)
EXTENDS Integers, Sequences

CONSTANTS
    MAXSTEP, POLL,
    LEN,            \* steps of a script
    MaxQ,           \* the largest quantum
    Fault           \* "none", or the one fault a broken config selects

ASSUME /\ MAXSTEP >= 1 /\ POLL >= MAXSTEP
       /\ Fault \in {"none", "wide_window", "rest_lost", "pay_first"}

VARIABLES script, q, flagAt     \* script: the price of each step
vars == <<script, q, flagAt>>

Min(x, y) == IF x < y THEN x ELSE y

(***************************************************************************)
(* The call.  Its state: the next step `i`, the window and the reserve,    *)
(* the fuel counts of its polls, and its answer ("" while it goes on).     *)
(***************************************************************************)
Start(n, poll) ==
    [i |-> 1, win |-> Min(poll, n), rsv |-> n - Min(poll, n),
     polls |-> <<0>>, ans |-> ""]
Left(s)     == s.win + s.rsv
Spent(s, n) == n - Left(s)

Refill(s, poll) ==
    LET rest == IF Fault = "rest_lost" THEN s.rsv ELSE Left(s)
        w    == IF Fault = "wide_window" THEN rest ELSE Min(poll, rest)
    IN  [s EXCEPT !.win = w, !.rsv = rest - w]

Draw(s, n, poll, flag) ==
    LET t == [s EXCEPT !.polls = Append(@, Spent(s, n))]
    IN  IF Spent(s, n) < flag THEN Refill(t, poll)
        ELSE IF Fault = "pay_first"
        THEN [t EXCEPT !.ans = "stopped", !.rsv = Left(s) - script[s.i], !.win = 0]
        ELSE [t EXCEPT !.ans = "stopped"]

Move(s, n, poll, flag) ==
    LET c == script[s.i]
    IN  IF c <= s.win THEN [s EXCEPT !.i = @ + 1, !.win = @ - c]
        ELSE IF c <= Left(s) THEN Draw(s, n, poll, flag)
        ELSE [s EXCEPT !.ans = "out of fuel"]

RECURSIVE Go(_, _, _, _)
Go(s, n, poll, flag) ==
    IF s.ans # "" THEN s
    ELSE IF s.i > LEN THEN [s EXCEPT !.ans = "waiting"]
    ELSE Go(Move(s, n, poll, flag), n, poll, flag)

\* A call with quantum n under windows of `poll`.
Call(n, poll, flag) == Go(Start(n, poll), n, poll, flag)

Never  == MaxQ + 1            \* a flag that no poll of the call finds set
Result == Call(q, POLL, flagAt)

(***************************************************************************)
(* Properties                                                              *)
(***************************************************************************)

\* "At most POLL fuel is spent between two polls", and no two polls stand at
\* one fuel count; the end of the call is within POLL of its last poll.
PollGap ==
    LET r == Result IN
    /\ \A j \in 1..(Len(r.polls) - 1) : r.polls[j + 1] - r.polls[j] \in 1..POLL
    /\ Spent(r, q) - r.polls[Len(r.polls)] <= POLL

\* "A call whose polls all find the flag clear gives the result of the same
\* call under one window as large as its quantum."
OneWindow ==
    LET r == Result
        w == Call(q, q, Never)
    IN  r.ans # "stopped" => r.i = w.i /\ r.ans = w.ans /\ Left(r) = Left(w)

\* "Stopped leaves the worker as a grant that ends at the same fuel leaves it."
StopIsPrefix ==
    LET r == Result IN
    r.ans = "stopped" =>
        LET g == Call(Spent(r, q), POLL, Never)
        IN  g.i = r.i /\ Left(g) = 0

\* A witness that a call goes on behind a draw and is stopped at the next: its
\* polls are the entry's, one that finds the flag clear and one that finds it
\* set.  Its row expects it to fail.
StoppedAtSecondDraw ==
    LET r == Result IN ~(r.ans = "stopped" /\ Len(r.polls) = 3)

Init == /\ script \in [1..LEN -> 1..MAXSTEP]
        /\ q \in 1..MaxQ
        /\ flagAt \in 1..Never
        /\ flagAt <= q \/ flagAt = Never
Next == UNCHANGED vars
Spec == Init /\ [][Next]_vars

=============================================================================
