------------------------------- MODULE Window -------------------------------
(***************************************************************************)
(* One call of a worker, paid step by step and paid run by run.            *)
(*                                                                         *)
(* The scheduler model (Sched.tla) pays every unit by its own price and    *)
(* knows no other way of paying.  This module shows that it need not: an   *)
(* interpreter that pays the advance of a run of steps at a check point    *)
(* polls at the same fuel counts, commits the same steps, and gives the    *)
(* same answer with the same fuel left.                                    *)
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
       /\ Fault \in {"none", "draw_by_run", "no_give_back", "wide_window",
                     "rest_lost", "pay_first"}

VARIABLES script, q, flagAt
vars == <<script, q, flagAt>>

\* What a step is to the runs of its code: "plain" goes on to the next step;
\* "fault" is plain to the code and faults when it runs; "turn" is the last
\* step of a run (a branch, a call, a return); "priced" has no fixed price, so
\* it belongs to no run.
Kinds == {"plain", "fault", "turn", "priced"}

Min(x, y) == IF x < y THEN x ELSE y

\* The advance at step i: the prices of the run that starts there.
RECURSIVE Advance(_)
Advance(i) ==
    IF i > LEN \/ script[i].k = "priced" THEN 0
    ELSE script[i].c + (IF script[i].k = "turn" THEN 0 ELSE Advance(i + 1))

(***************************************************************************)
(* The call.  Its state: the next step `i`, the window and the reserve,    *)
(* `held` (paid ahead, for the steps of the run not yet run), whether it   *)
(* stands at a check point, the fuel counts of its polls, and its answer   *)
(* ("" while it goes on).                                                  *)
(***************************************************************************)
Start(n, poll) ==
    [i |-> 1, win |-> Min(poll, n), rsv |-> n - Min(poll, n), held |-> 0,
     check |-> TRUE, polls |-> <<0>>, ans |-> ""]
Left(s)     == s.win + s.rsv
Spent(s, n) == n - Left(s) - s.held

Refill(s, poll) ==
    LET rest == IF Fault = "rest_lost" THEN s.rsv ELSE Left(s)
        w    == IF Fault = "wide_window" THEN rest ELSE Min(poll, rest)
    IN  [s EXCEPT !.win = w, !.rsv = rest - w, !.check = TRUE]

Draw(s, n, poll, flag) ==
    LET t == [s EXCEPT !.polls = Append(@, Spent(s, n))]
    IN  IF Spent(s, n) < flag THEN Refill(t, poll)
        ELSE IF Fault = "pay_first"
        THEN [t EXCEPT !.ans = "stopped", !.rsv = Left(s) - script[s.i].c, !.win = 0]
        ELSE [t EXCEPT !.ans = "stopped"]

\* The step runs; `win` and `held` are those after its payment.  A fault gives
\* back what is held ahead of the steps behind it.
Ran(s, win, held) ==
    LET k == script[s.i].k
        t == [s EXCEPT !.i = @ + 1, !.win = win, !.held = held]
    IN  IF k = "fault"
        THEN [t EXCEPT !.ans = "fault", !.held = 0,
                       !.win = IF Fault = "no_give_back" THEN win ELSE win + held]
        \* A check point stands behind a paid run, and behind no step that paid
        \* for itself.
        ELSE [t EXCEPT !.check = s.held > 0 /\ held = 0]

Move(byRun, s, n, poll, flag) ==
    LET c   == script[s.i].c
        adv == Advance(s.i)
    IN  IF s.held > 0 THEN Ran(s, s.win, s.held - c)
        ELSE IF byRun /\ s.check /\ adv > 0 /\ adv <= s.win
        THEN [s EXCEPT !.win = @ - adv, !.held = adv]
        ELSE IF /\ byRun /\ s.check /\ Fault = "draw_by_run"
                /\ adv > s.win /\ adv <= Left(s) /\ s.win < Min(poll, Left(s))
        THEN Draw(s, n, poll, flag)
        ELSE IF c <= s.win THEN Ran([s EXCEPT !.check = FALSE], s.win - c, 0)
        ELSE IF c <= Left(s) THEN Draw(s, n, poll, flag)
        ELSE [s EXCEPT !.ans = "out of fuel"]

RECURSIVE Go(_, _, _, _, _)
Go(byRun, s, n, poll, flag) ==
    IF s.ans # "" THEN s
    ELSE IF s.i > LEN THEN [s EXCEPT !.ans = "waiting"]
    ELSE Go(byRun, Move(byRun, s, n, poll, flag), n, poll, flag)

\* A call with quantum n under windows of `poll`.
Call(byRun, n, poll, flag) == Go(byRun, Start(n, poll), n, poll, flag)

Never  == MaxQ + 1            \* a flag that no poll of the call finds set
ByStep == Call(FALSE, q, POLL, flagAt)
ByRun  == Call(TRUE, q, POLL, flagAt)

(***************************************************************************)
(* Properties                                                              *)
(***************************************************************************)

Same(a, b) == a.i = b.i /\ a.ans = b.ans /\ Left(a) = Left(b)

\* "A draw falls at the same fuel count with it and without it."
SamePolls == ByRun.polls = ByStep.polls

\* Block fuel charging gives every answer that per-step charging gives, the
\* answer stopped included.
SameAnswer == Same(ByRun, ByStep)

\* "At most POLL fuel is spent between two polls", and no two polls stand at
\* one fuel count; the end of the call is within POLL of its last poll.
PollGap ==
    LET r == ByStep IN
    /\ \A j \in 1..(Len(r.polls) - 1) : r.polls[j + 1] - r.polls[j] \in 1..POLL
    /\ Spent(r, q) - r.polls[Len(r.polls)] <= POLL

\* "A call whose polls all find the flag clear gives the result of the same
\* call under one window as large as its quantum."
OneWindow ==
    ByStep.ans # "stopped" => Same(ByStep, Call(FALSE, q, q, Never))

\* "Stopped leaves the worker as a grant that ends at the same fuel leaves it."
StopIsPrefix ==
    LET r == ByStep IN
    r.ans = "stopped" =>
        LET g == Call(FALSE, Spent(r, q), POLL, Never)
        IN  g.i = r.i /\ Left(g) = 0

\* A witness that the comparison reaches what it is about: the call paid by
\* runs is stopped at its second draw, with a run paid at once in the window
\* before.  Its row expects it to fail.
StoppedAtSecondDraw ==
    ~(ByRun.ans = "stopped" /\ Len(ByRun.polls) = 3
      /\ Advance(1) \in (script[1].c + 1)..POLL)

Init == /\ script \in [1..LEN -> [c : 1..MAXSTEP, k : Kinds]]
        /\ q \in 1..MaxQ
        /\ flagAt \in 1..Never
        /\ flagAt <= q \/ flagAt = Never
Next == UNCHANGED vars
Spec == Init /\ [][Next]_vars

=============================================================================
