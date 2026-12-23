------------------------------- MODULE Device -------------------------------
(***************************************************************************)
(* Who owns what a device works with, when things end at the wrong moment. *)
(*                                                                         *)
(* Two process slots of two apps each hold a device of one transaction     *)
(* unit, and native code is a client of the same unit.  Slot 1 may hold an *)
(* output stream too, so that its callbacks nest.  A holder ends at any    *)
(* point and the engine starts the reset of each of its devices and keeps  *)
(* nothing of it; the host may give the engine up and use the storage      *)
(* again.                                                                  *)
(*                                                                         *)
(* No report and no expiry carries an identity the unit could read: a      *)
(* report counts for whichever operation has the turn.  The identities in  *)
(* `live` and `tick` belong to the environment, and the properties compare *)
(* them with what the unit made of the report.                             *)
(*                                                                         *)
(* A step is one crossing of the engine, one tranche, or one context of    *)
(* the driver: the driver serializes its contexts, so each acts whole.     *)
(***************************************************************************)
EXTENDS Execution, Integers, FiniteSets

CONSTANTS
    Slots,          \* process slots, a subset of {1, 2}; slot p holds device p
    Stream,         \* TRUE: slot 1 holds the stream too
    Native,         \* TRUE: native code is a client of the unit
    Timed,          \* TRUE: the time from acceptance can pass
    GiveUps,        \* TRUE: the host may give the engine up
    Watched,        \* devices whose signals and program are followed
    Counted,        \* clients whose wait for a turn is counted
    Fault           \* "none", or the one fault a broken config selects

N == 3              \* the native client
S == 4              \* the stream
Room == 2           \* frames the stream's storage holds

Devices == Slots \cup (IF Stream THEN {S} ELSE {})
Clients == Slots \cup (IF Native THEN {N} ELSE {})
SlotOf(d) == IF d = S THEN 1 ELSE d
Held(p) == {d \in Devices : SlotOf(d) = p}

ASSUME /\ Slots \subseteq {1, 2} /\ (Stream => 1 \in Slots)
       /\ Watched \subseteq Devices /\ Counted \subseteq Clients
       /\ Fault \in {"none",
            "unit_freed_at_timeout", "reports_twice", "expiry_trusted",
            "late_reply_kept", "outcome_over_reset", "span_over_reset",
            "reset_dropped",
            "reset_with_scope_only", "abort_forgotten", "drain_failure_kept",
            "turn_at_opening", "lends_unit_storage", "hint_is_answer",
            "bound_from_turn", "fixed_order", "quiet_unsignaled",
            "own_change_awaited",
            "reuse_at_once", "reuse_native", "reuse_signal", "reuse_expiry"}

VARIABLES
    engine,         \* "on", or "given": the host has given it up
    proc,           \* slot -> "run" or "ended"
    open,           \* slot -> its open scopes' devices, the outermost first
    owed,           \* devices whose reset is not started yet
    lent,           \* device -> "no", "fill" or "take": the driver's record
    unit,           \* the transaction unit, below
    stream,         \* the stream's driver and its hardware, below
    live,           \* transfers that can still act and report
    tick,           \* expiries whose timer handler has not run yet
    pend,           \* devices, and N, whose driver has published and has not
                    \* yet signaled or told native code
    msg,            \* watched devices with a signal or message on its way
    want,           \* watched device -> what its program was last refused
    late            \* the storage was used again while something could act

engineV == <<engine, proc, open, owed>>
signalV == <<pend, msg, want>>
vars    == <<engine, proc, open, owed, lent, unit, stream, live, tick,
             pend, msg, want, late, act, arg, step>>

(***************************************************************************)
(* The transaction unit: a pure state and its functions.                   *)
(*   op[c]     "none", "waiting" for the turn, "running", or "leaving":    *)
(*             answered or discarded, aborted, and not yet quiet           *)
(*   out[c]    "none", or the outcome kept: "reply" or "timeout"           *)
(*   turn      the client the hardware works for, or 0                     *)
(*   last      the client that had the turn last                           *)
(* and for the properties alone:                                           *)
(*   id[c]     tells an operation of c from an older one still about       *)
(*   mine[c]   the operation or outcome is of the present incarnation      *)
(*   given[c]  the outcomes the operation has had                          *)
(*   true[c]   the outcome came from the operation it is given as          *)
(*   passed[c] the clients that had the turn while c waited; `twice` when  *)
(*             one of them had it twice                                    *)
(***************************************************************************)
Unit0 == [op     |-> [c \in Clients |-> "none"],
          out    |-> [c \in Clients |-> "none"],
          turn   |-> 0, last |-> 0,
          id     |-> [c \in Clients |-> 0],
          mine   |-> [c \in Clients |-> TRUE],
          given  |-> [c \in Clients |-> 0],
          true   |-> [c \in Clients |-> TRUE],
          passed |-> [c \in Clients |-> {}], twice |-> FALSE]

Transfer(u, c) == [c |-> c, id |-> u.id[c]]

\* A slot with nothing in it is the same slot whatever it held before.
Tidy(u, c) ==
    IF u.op[c] = "none" /\ u.out[c] = "none"
    THEN [u EXCEPT !.id[c] = 0, !.mine[c] = TRUE,
                   !.given[c] = 0, !.true[c] = TRUE]
    ELSE u

\* Clients take turns in one cyclic order, from the one after the last.
Distance(c, last) == (c - last + 2) % 3
NextClient(u) ==
    LET W == {c \in Clients : u.op[c] = "waiting"}
    IN  IF Fault = "fixed_order"
        THEN CHOOSE c \in W : \A x \in W : c >= x
        ELSE CHOOSE c \in W : \A x \in W :
                 Distance(c, u.last) <= Distance(x, u.last)

Waits(u) == {c \in Counted : u.op[c] = "waiting"}

\* The turn, when it is free, goes to the next waiting client.
GiveTurn(u) ==
    IF u.turn # 0 \/ \A c \in Clients : u.op[c] # "waiting" THEN u
    ELSE LET c == NextClient(u)
             others == Waits(u) \ {c}
         IN  [u EXCEPT !.turn = c, !.last = c, !.op[c] = "running",
                       !.passed = [x \in Clients |->
                           IF x \in others THEN @[x] \cup {c}
                           ELSE IF x = c THEN {} ELSE @[x]],
                       !.twice = @ \/ \E x \in others : c \in u.passed[x]]

\* The transfer that the step to u gave the turn and started, if any.
Started(u) ==
    IF u.turn # 0 /\ u.op[u.turn] = "running"
       /\ ~(unit.turn = u.turn /\ unit.op[u.turn] = "running")
    THEN {Transfer(u, u.turn)} ELSE {}

Accept(u, c) ==
    LET used == {x.id : x \in {y \in live \cup tick : y.c = c}}
    IN  GiveTurn([u EXCEPT !.op[c] = "waiting",
                           !.id[c] = IF 0 \in used THEN 1 ELSE 0,
                           !.passed[c] = IF c \in Counted /\ u.turn # 0
                                         THEN {u.turn} ELSE {}])

\* An outcome for the operation of c, caused by the transfer or expiry x.
\* Native code is told in the call, so its slot keeps none.
Deposit(u, c, res, x) ==
    [u EXCEPT !.out[c] = IF c = N THEN "none" ELSE res,
              !.true[c] = c = N \/ x = Transfer(u, c),
              !.given[c] = @ + 1]

Free(u) == [u EXCEPT !.turn = 0]

\* The hardware reports that it has finished or that an abort is done.
Reported(u, x) ==
    LET c == u.turn
        quiet == [Free(u) EXCEPT !.op[c] = "none"]
    IN  CASE c = 0 -> u
          [] c # 0 /\ u.op[c] = "running" ->
               GiveTurn(Tidy(Deposit(quiet, c, "reply", x), c))
          [] c # 0 /\ u.op[c] = "leaving" ->
               IF /\ Fault = "late_reply_kept"
                  /\ u.given[c] = 1 /\ u.out[c] = "none"
               THEN GiveTurn(Deposit(quiet, c, "reply", x))
               ELSE GiveTurn(Tidy(quiet, c))
          [] OTHER -> u

\* The time of an operation has passed, and it is answered.
Expired(u, x) ==
    LET c == x.c
        told == Deposit(u, c, "timeout", x)
    IN  IF u.op[c] = "waiting" THEN Tidy([told EXCEPT !.op[c] = "none"], c)
        ELSE IF Fault = "unit_freed_at_timeout"
        THEN GiveTurn([Free(told) EXCEPT !.op[c] = "none"])
        ELSE [told EXCEPT !.op[c] = "leaving"]

\* The reset of a client: the outcome is discarded, a waiting operation
\* never starts, and one at the hardware is aborted, once.  What is left is
\* the state behind a timeout that was taken, so the unit has no state for a
\* reset at work, and a second reset finds nothing to do.
Cleared(u, c) ==
    Tidy([u EXCEPT !.out[c] = IF Fault = "outcome_over_reset" THEN @
                              ELSE "none",
                   !.op[c] = CASE @ = "waiting" -> "none"
                               [] @ = "running" -> "leaving"
                               [] OTHER -> @], c)

(***************************************************************************)
(* The stream: frames accepted and not yet sent, whether sending failed,   *)
(* and whether a reset is draining it.  `mine`: a failure is of frames     *)
(* that the present incarnation sent.                                      *)
(***************************************************************************)
Stream0 == [frames |-> 0, failed |-> FALSE, draining |-> FALSE, mine |-> TRUE]

StreamCleared(s) ==
    IF s.failed THEN Stream0 ELSE [s EXCEPT !.draining = s.frames > 0]

(***************************************************************************)
(* What a device answers                                                   *)
(***************************************************************************)

\* Quiet, with nothing left for a holder to take.
Usable(d) ==
    IF d = S THEN ~stream.failed /\ ~stream.draining
    ELSE unit.op[d] = "none" /\ unit.out[d] = "none"

\* A fill is refused as Busy unless its device lends room.
CanFill(d) ==
    /\ lent[d] = "no" /\ Usable(d)
    /\ d = S => stream.frames < Room
    /\ Fault = "turn_at_opening" /\ d # S => unit.turn = 0

\* What the program was refused would now be answered.
Useful(d) == \/ want[d] = "fill" /\ CanFill(d)
             \/ want[d] = "answer" /\ d # S /\ unit.out[d] # "none"

(***************************************************************************)
(* The programs.  Mandatory work goes first, so no process runs a step     *)
(* while a reset is owed; it can still be ended then, by the host.         *)
(***************************************************************************)
Runs(p) == engine = "on" /\ owed = {} /\ proc[p] = "run"
Top(p) == IF open[p] = <<>> THEN 0 ELSE open[p][Len(open[p])]
Pushed(p, d) == [open EXCEPT ![p] = Append(@, d)]
Popped(p) == [open EXCEPT ![p] = SubSeq(@, 1, Len(@) - 1)]

\* A refused attempt leaves the program waiting; a change it made itself
\* leaves it awake.
Refused(d, what) ==
    want' = IF d \in Watched THEN [want EXCEPT ![d] = what] ELSE want
OwnChange(d) ==
    want' = IF d \in Watched /\ Fault # "own_change_awaited"
            THEN [want EXCEPT ![d] = "none"] ELSE want
Signal(D) == pend' = pend \cup D

\* A fill's opening: the driver lends room, or declines.
OpenFill(p, d) ==
    /\ Runs(p) /\ d \in Held(p)
    /\ \/ /\ CanFill(d) /\ Do("OpenFill", [d |-> d, ans |-> "Room"])
          /\ lent' = [lent EXCEPT ![d] = "fill"] /\ open' = Pushed(p, d)
          /\ unit' = IF Fault = "turn_at_opening" /\ d # S
                     THEN [unit EXCEPT !.turn = d] ELSE unit
          /\ OwnChange(d)
       \/ /\ ~CanFill(d) /\ Do("OpenFill", [d |-> d, ans |-> "Busy"])
          /\ Refused(d, "fill")
          /\ UNCHANGED <<lent, open, unit>>
    /\ UNCHANGED <<engine, proc, owed, stream, live, tick, pend, msg, late>>

\* Its closing instruction: what was built is accepted, or nothing is sent.
CloseFill(p, d, send) ==
    /\ Runs(p) /\ Top(p) = d /\ lent[d] = "fill"
    /\ Do("CloseFill", [d |-> d, send |-> IF send THEN 1 ELSE 0])
    /\ lent' = [lent EXCEPT ![d] = "no"] /\ open' = Popped(p)
    /\ LET free == IF Fault = "turn_at_opening" /\ d # S
                   THEN Free(unit) ELSE unit
       IN  unit' = IF send /\ d # S THEN Accept(free, d) ELSE free
    /\ live' = live \cup Started(unit')
    /\ stream' = IF send /\ d = S
                 THEN [stream EXCEPT !.frames = @ + 1] ELSE stream
    /\ OwnChange(d)
    /\ UNCHANGED <<engine, proc, owed, tick, pend, msg, late>>

\* The take of an outcome.  A reply is lent to a callback; an error needs
\* none and is taken at the opening.
OpenTake(p, d) ==
    /\ Runs(p) /\ d \in Held(p) \ {S}
    /\ LET ans == CASE lent[d] # "no" -> "Busy"
                    [] lent[d] = "no" /\ unit.out[d] = "reply" -> "Reply"
                    [] lent[d] = "no" /\ unit.out[d] = "timeout" -> "Timeout"
                    [] OTHER -> IF Fault = "hint_is_answer" THEN "Reply"
                                ELSE "Empty"
       IN  /\ Do("OpenTake", [d |-> d, ans |-> ans])
           /\ CASE ans = "Reply" ->
                     /\ lent' = [lent EXCEPT ![d] = "take"]
                     /\ open' = Pushed(p, d)
                     /\ OwnChange(d) /\ UNCHANGED unit
                [] ans = "Timeout" ->
                     /\ unit' = Tidy([unit EXCEPT !.out[d] = "none"], d)
                     /\ OwnChange(d) /\ UNCHANGED <<lent, open>>
                [] ans = "Empty" ->
                     /\ Refused(d, IF unit.op[d] = "none" THEN "none"
                                   ELSE "answer")
                     /\ UNCHANGED <<lent, open, unit>>
                [] OTHER -> UNCHANGED <<lent, open, unit, want>>
    /\ UNCHANGED <<engine, proc, owed, stream, live, tick, pend, msg, late>>

CloseTake(p, d) ==
    /\ Runs(p) /\ Top(p) = d /\ lent[d] = "take" /\ Do("CloseTake", [d |-> d])
    /\ lent' = [lent EXCEPT ![d] = "no"] /\ open' = Popped(p)
    /\ unit' = Tidy([unit EXCEPT !.out[d] = "none"], d)
    /\ OwnChange(d)
    /\ UNCHANGED <<engine, proc, owed, stream, live, tick, pend, msg, late>>

\* The message says only that an attempt may pay: the program is awake.
Receive(p, d) ==
    /\ Runs(p) /\ open[p] = <<>> /\ d \in Held(p) \cap msg
    /\ Do("Receive", [d |-> d])
    /\ msg' = msg \ {d} /\ want' = [want EXCEPT ![d] = "none"]
    /\ UNCHANGED <<engineV, lent, unit, stream, live, tick, pend, late>>

(***************************************************************************)
(* Ends                                                                    *)
(***************************************************************************)

\* What the slots P leave behind: no step of theirs runs again, their scopes
\* are dropped with no walk, and what their devices hold is an earlier
\* holder's.
Leave(P) ==
    LET D == {d \in Devices : SlotOf(d) \in P}
    IN  /\ proc' = [p \in Slots |-> IF p \in P THEN "ended" ELSE proc[p]]
        /\ open' = [p \in Slots |-> IF p \in P THEN <<>> ELSE open[p]]
        /\ owed' = owed \cup D
        /\ unit' = [unit EXCEPT !.mine = [c \in Clients |->
                       @[c] /\ (c \in D => /\ unit.op[c] = "none"
                                           /\ unit.out[c] = "none")]]
        /\ stream' = [stream EXCEPT !.mine = @ /\ ~(S \in D /\ stream.failed)]
        /\ msg' = msg \ D
        /\ want' = [d \in Watched |-> IF d \in D THEN "none" ELSE want[d]]

End(p) ==
    /\ engine = "on" /\ proc[p] = "run"
    /\ Do("End", [p |-> p, open |-> Len(open[p])])
    /\ Leave({p})
    /\ UNCHANGED <<engine, lent, live, tick, pend, late>>

GiveUp ==
    /\ GiveUps /\ engine = "on" /\ Do("GiveUp", [owed |-> Cardinality(owed)])
    /\ engine' = "given" /\ Leave(Slots)
    /\ UNCHANGED <<lent, live, tick, pend, late>>

\* The faults that lose a reset: while another of the unit's is at work, or
\* where no scope is open.
Drops(d) ==
    \/ /\ Fault = "reset_dropped" /\ d # S
       /\ \E c \in Slots \ {d} : unit.op[c] = "leaving" /\ ~unit.mine[c]
    \/ Fault = "reset_with_scope_only" /\ lent[d] = "no"

\* One reset is started, by a tranche of the engine or by the host in its
\* place, in any order, and nothing of it is kept.
Reset ==
    /\ \E d \in owed :
           /\ Do("Reset", [d |-> d])
           /\ owed' = owed \ {d}
           /\ IF Drops(d) THEN UNCHANGED <<lent, unit, stream>>
              ELSE /\ lent' = IF Fault = "span_over_reset" THEN lent
                              ELSE [lent EXCEPT ![d] = "no"]
                   /\ unit' = IF d = S THEN unit ELSE Cleared(unit, d)
                   /\ stream' = IF d = S THEN StreamCleared(stream) ELSE stream
    /\ UNCHANGED <<engine, proc, open, live, tick, signalV, late>>

\* A slot is started again once its resets are started, whether or not they
\* are done.  The new holder installs its watches, which owes an attempt.
Restart(p) ==
    /\ engine = "on" /\ owed = {} /\ proc[p] = "ended"
    /\ Do("Restart", [p |-> p])
    /\ proc' = [proc EXCEPT ![p] = "run"]
    /\ msg' = msg \cup (Held(p) \cap Watched)
    /\ UNCHANGED <<engine, open, owed, lent, unit, stream, live, tick, pend,
                   want, late>>

\* The host uses the storage again for another engine.  Quiet is a fact of
\* the whole unit: no device's work, no native client's, no timer set or
\* its handler behind, no context still to signal.
NativeQuiet == \A c \in Clients : unit.op[c] = "none"
CanReuse ==
    \/ Fault = "reuse_at_once"
    \/ /\ \A d \in Devices : Usable(d)
       /\ Fault = "reuse_native" \/ NativeQuiet
       /\ Fault = "reuse_signal" \/ pend = {}
       /\ Fault = "reuse_expiry" \/ tick = {}

Reuse ==
    /\ engine = "given" /\ owed = {} /\ CanReuse /\ Do("Reuse", [on |-> 1])
    /\ late' = (live \cup tick \cup pend # {} \/ stream.frames > 0)
    /\ engine' = "on" /\ proc' = [p \in Slots |-> "run"]
    /\ lent' = [d \in Devices |-> "no"]
    /\ unit' = Unit0 /\ stream' = Stream0
    /\ msg' = Watched
    /\ UNCHANGED <<open, owed, live, tick, pend, want>>

(***************************************************************************)
(* The environment: native code, the hardware, the timer, and the last     *)
(* act of a driver's context, its signal.                                  *)
(***************************************************************************)
NativeStart ==
    /\ Native /\ unit.op[N] = "none" /\ Do("NativeStart", [c |-> N])
    /\ unit' = Accept(unit, N)
    /\ live' = live \cup Started(unit')
    /\ UNCHANGED <<engineV, lent, stream, tick, signalV, late>>

\* A transfer reports, by itself or because it was aborted.
Report(x) ==
    /\ x \in live
    /\ LET c == unit.turn
           next == Reported(unit, x)
           rest == IF Fault = "reports_twice" /\ unit.op[x.c] = "leaving"
                   THEN live ELSE live \ {x}
       IN  /\ Do("Report", [c |-> x.c, was |-> unit.op[x.c]])
           /\ unit' = next
           /\ live' = rest \cup Started(next)
           /\ LET silent == Fault = "quiet_unsignaled" /\ unit.op[c] = "leaving"
              IN  Signal(IF c = 0 \/ silent THEN {} ELSE {c})
    /\ UNCHANGED <<engineV, lent, stream, tick, msg, want, late>>

\* The bound from acceptance passes, the wait for the turn included.  A
\* client has one timer, so a new expiry takes the place of an older one
\* whose handler has not run.
Expire(c) ==
    /\ Timed /\ unit.op[c] \in {"running"} \cup
                (IF Fault = "bound_from_turn" THEN {} ELSE {"waiting"})
    /\ Transfer(unit, c) \notin tick /\ Do("Expire", [c |-> c])
    /\ tick' = {x \in tick : x.c # c} \cup {Transfer(unit, c)}
    /\ UNCHANGED <<engineV, lent, unit, stream, live, signalV, late>>

\* The timer's handler, perhaps long after.  The unit looks whether the time
\* of the operation it finds has passed; an expiry left from an earlier one
\* finds that it has not.
TimerRuns(x) ==
    /\ x \in tick /\ tick' = tick \ {x}
    /\ LET c == x.c
           hit == /\ unit.op[c] \in {"waiting", "running"}
                  /\ Fault = "expiry_trusted" \/ x = Transfer(unit, c)
       IN  /\ Do("TimerRuns", [c |-> c, hit |-> IF hit THEN 1 ELSE 0])
           /\ unit' = IF hit THEN Expired(unit, x) ELSE unit
           /\ live' = live \cup Started(unit')
           /\ Signal(IF hit THEN {c} ELSE {})
    /\ UNCHANGED <<engineV, lent, stream, msg, want, late>>

\* The stream's hardware sends a frame, or fails with the frames behind it.
\* A failure while a reset drains ends the drain: it is no later holder's.
Sent ==
    /\ stream.frames > 0 /\ ~stream.failed
    /\ Do("Sent", [left |-> stream.frames - 1])
    /\ stream' = IF stream.frames = 1 THEN Stream0
                 ELSE [stream EXCEPT !.frames = @ - 1]
    /\ Signal({S})
    /\ UNCHANGED <<engineV, lent, unit, live, tick, msg, want, late>>
SendFails ==
    /\ stream.frames > 0 /\ ~stream.failed
    /\ Do("SendFails", [draining |-> IF stream.draining THEN 1 ELSE 0])
    /\ stream' = IF stream.draining /\ Fault # "drain_failure_kept" THEN Stream0
                 ELSE [frames |-> 0, failed |-> TRUE, draining |-> FALSE,
                       mine |-> ~stream.draining /\ proc[1] = "run"]
    /\ Signal({S})
    /\ UNCHANGED <<engineV, lent, unit, live, tick, msg, want, late>>

\* The context that published sets the ready flag, and an observation turns
\* it into the watch's message; the two are one step here.  For native code
\* it is the end of the context that tells it.
SetFlag(d) ==
    /\ d \in pend /\ Do("SetFlag", [d |-> d]) /\ pend' = pend \ {d}
    /\ msg' = IF d \in Watched /\ engine = "on" /\ proc[SlotOf(d)] = "run"
              THEN msg \cup {d} ELSE msg
    /\ UNCHANGED <<engineV, lent, unit, stream, live, tick, want, late>>

(***************************************************************************)
(* The behavior                                                            *)
(***************************************************************************)
Init ==
    /\ engine = "on" /\ proc = [p \in Slots |-> "run"]
    /\ open = [p \in Slots |-> <<>>] /\ owed = {}
    /\ lent = [d \in Devices |-> "no"]
    /\ unit = Unit0 /\ stream = Stream0 /\ live = {} /\ tick = {}
    /\ pend = {} /\ msg = Watched /\ want = [d \in Watched |-> "none"]
    /\ late = FALSE
    /\ ExecutionInit([slots |-> Cardinality(Slots),
                      stream |-> IF Stream THEN 1 ELSE 0,
                      native |-> IF Native THEN 1 ELSE 0])

Program ==
    \E p \in Slots : \E d \in Held(p) :
        \/ OpenFill(p, d)
        \/ \E send \in BOOLEAN : CloseFill(p, d, send)
        \/ OpenTake(p, d) \/ CloseTake(p, d) \/ Receive(p, d)
Ends == (\E p \in Slots : End(p) \/ Restart(p)) \/ GiveUp \/ Reset \/ Reuse
AnyId == [c : Clients, id : {0, 1}]
Hardware == (\E x \in AnyId : Report(x)) \/ Sent \/ SendFails
Clock == (\E c \in Clients : Expire(c)) \/ (\E x \in AnyId : TimerRuns(x))
Others == Program \/ Ends \/ Hardware \/ Clock
          \/ \E d \in Devices \cup Clients : SetFlag(d)
Next == Others \/ NativeStart

Spec == Init /\ [][Next]_vars

(***************************************************************************)
(* The assumptions of progress, apart from the properties: the host goes   *)
(* on running the engine, or on giving it up; time passes; a driver's      *)
(* context finishes; an aborted transfer reports in the end; a stream's    *)
(* hardware sends or fails; and a host that gives the engine up starts no  *)
(* more native work on the unit.  Nothing is assumed of a transfer that    *)
(* was not aborted, or of a program.                                       *)
(***************************************************************************)
HostGoesOn == WF_vars(Reset) /\ WF_vars(Reuse)
TimePasses == /\ \A c \in Clients : WF_vars(Expire(c))
              /\ \A x \in AnyId : WF_vars(TimerRuns(x))
ContextsFinish == \A d \in Devices \cup Clients : WF_vars(SetFlag(d))
\* `abort_forgotten`: a reset that starts no abort leaves the hardware silent.
Aborted(x) == unit.op[x.c] = "leaving"
              /\ (Fault = "abort_forgotten" => unit.given[x.c] = 1)
AbortsFinish == \A x \in AnyId : WF_vars(Aborted(x) /\ Report(x))
StreamGoesOn == WF_vars(Sent \/ SendFails)

HostRetires == Others \/ (engine = "on" /\ NativeStart)
SpecProgress == Init /\ [][HostRetires]_vars /\ HostGoesOn /\ TimePasses
                /\ ContextsFinish /\ AbortsFinish /\ StreamGoesOn
\* The timer alone answers: nothing is assumed of the hardware.
SpecTimer == Spec /\ TimePasses
\* A bus with no timer whose transfers all finish.
SpecTurns == Spec /\ \A x \in AnyId : WF_vars(Report(x))

(***************************************************************************)
(* Safety                                                                  *)
(***************************************************************************)

\* Whatever can still act for the unit is the operation that has the turn,
\* so an old one finds no later one's storage, records or hardware.
OnlyTheTurnActs ==
    /\ \A x \in live : /\ unit.turn = x.c /\ x = Transfer(unit, x.c)
                       /\ unit.op[x.c] \in {"running", "leaving"}
    /\ unit.turn # 0 /\ unit.op[unit.turn] \in {"running", "leaving"}
           => live # {}

\* The model's own bound: an idle client has an identity that nothing old
\* still carries, so an old one is never taken for a new one.
IdentitiesSuffice ==
    \A c \in Clients : unit.op[c] = "none" =>
        \E i \in {0, 1} : [c |-> c, id |-> i] \notin live \cup tick

\* An accepted operation has at most one outcome, and an outcome is that of
\* the operation it is given as.
OneOutcome == \A c \in Clients : unit.given[c] <= 1
OutcomeIsOwn == \A c \in Clients : unit.true[c]

\* A program that runs finds nothing an earlier holder left: no outcome, no
\* failure.  What is still leaving is the unit's, behind Busy.
NothingInherited ==
    \A d \in Devices : proc[SlotOf(d)] = "run" =>
        IF d = S THEN stream.failed => stream.mine
        ELSE unit.out[d] # "none" => unit.mine[d]

\* The driver holds a span lent exactly while a scope of a running process
\* is open on it, or the reset that takes it back is owed.
LentIsOpen ==
    \A d \in Devices :
        LET scoped == \E i \in DOMAIN open[SlotOf(d)] : open[SlotOf(d)][i] = d
        IN  /\ scoped => lent[d] # "no"
            /\ lent[d] # "no" => scoped \/ d \in owed

\* Nothing else uses bytes while they are lent: room is lent only by a
\* device with no work about, a reply only from the device's own storage.
\* The unit's storage is 0.
Span(d) == IF Fault = "lends_unit_storage" /\ lent[d] = "take" THEN 0 ELSE d
Reaches(x) == {0, x.c}
LentIsPrivate ==
    \A d \in Slots : lent[d] # "no" =>
        \A x \in live : Span(d) \notin Reaches(x)

\* A lent reply is there: no message was taken for one.
LentIsThere == \A d \in Slots : lent[d] = "take" => unit.out[d] = "reply"

\* The bus is held by an accepted operation, never by a callback.
TurnIsAccepted == unit.turn # 0 => unit.op[unit.turn] \in {"running", "leaving"}

\* A waiting client waits for at most one operation of each other client.
OneTurnEach == ~unit.twice

\* The storage was used again only when nothing could touch it.
ReuseAfterQuiet == ~late

\* A program that was refused, and is not awake, has a signal on its way
\* once what it was refused would be answered.
Told == \A d \in Watched :
            proc[SlotOf(d)] = "run" /\ owed = {} /\ engine = "on" /\ Useful(d)
                => d \in pend \cup msg

(***************************************************************************)
(* Progress                                                                *)
(***************************************************************************)

\* Each device whose holder ended accepts work again.
Recovers == \A d \in Devices : d \in owed ~> (d \notin owed /\ CanFill(d))
\* An engine given up leaves storage that is used again.
Retires == engine = "given" ~> engine = "on"
\* An accepted operation is answered or discarded.
Pending(c) == unit.op[c] \in {"waiting", "running"}
Answered == \A c \in Clients : Pending(c) ~> ~Pending(c)
\* An accepted operation gets its turn, whatever callbacks stay open.
Served == \A c \in Clients : unit.op[c] = "waiting" ~> unit.op[c] # "waiting"
=============================================================================
