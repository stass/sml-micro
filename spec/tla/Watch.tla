------------------------------- MODULE Watch --------------------------------
(***************************************************************************)
(* How a program that waits is told, in the finest steps that matter: a    *)
(* driver's context publishes, sets the ready flag and rings the doorbell; *)
(* the host clears the doorbell, runs the engine and sleeps; an            *)
(* observation clears the flag and owes the watch's message; the program   *)
(* receives it and attempts its operation.                                 *)
(*                                                                         *)
(* One stream: a reader whose program takes frames of `Frame` bytes, a     *)
(* loss reported before the bytes that follow it, or a writer whose        *)
(* program sends such frames into the room there is.                       *)
(***************************************************************************)
EXTENDS Execution, Integers

CONSTANTS
    Kind,           \* "take": a reader; "send": a writer
    Cap,            \* the bytes, or the room, that the driver's storage holds
    Changes,        \* changes the driver publishes, 0 for no limit
    Ends,           \* TRUE: the holder may end and be started again
    Fault           \* "none", or the one fault a broken config selects

Frame == 2

ASSUME /\ Kind \in {"take", "send"} /\ Cap >= Frame /\ Changes >= 0
       /\ Fault \in {"none", "flag_before_publication", "cleared_after_look",
                     "flag_counts",
                     "install_owes_nothing", "told_after_busy_only",
                     "more_untold", "loss_not_input", "cut_untold",
                     "owes_what_remains",
                     "bell_cleared_after_run"}

VARIABLES
    have,           \* published: bytes received, or room
    gap,            \* published: a loss behind that many of them, or -1
    left,           \* changes the driver may still publish
    context,        \* the driver's: "idle", or its next act
    flag,           \* the device's ready flag
    bell,           \* the host's doorbell
    host,           \* "clear" the bell, "observe", "run", or "idle"
    seen,           \* the faulty observation has read the flag as clear
    watch,          \* the watch is installed
    msg,            \* its message is owed or in the mailbox
    prog,           \* "awake": it will attempt; "waits": in its receive
    refused         \* room there was at the last refusal, or -1

vars == <<have, gap, left, context, flag, bell, host, seen, watch, msg,
          prog, refused, act, arg, step>>
driverV == <<have, gap, left, context>>
hostV   == <<bell, host, seen>>
programV == <<watch, msg, prog, refused>>

(***************************************************************************)
(* The driver's context, an interrupt handler or a thread of the port      *)
(***************************************************************************)

\* One change: a byte arrived, was lost for want of storage, or was sent.
CanChange == /\ Changes > 0 => left > 0
             /\ have < Cap \/ (Kind = "take" /\ gap = -1)
FlagFirst == Fault = "flag_before_publication"
Silent == Fault = "told_after_busy_only" /\ refused # 0

Publish ==
    /\ context = (IF FlagFirst THEN "publish" ELSE "idle") /\ CanChange
    /\ Do("Publish", [lost |-> IF have = Cap THEN 1 ELSE 0])
    /\ have' = (IF have < Cap THEN have + 1 ELSE have)
    /\ gap' = (IF have < Cap THEN gap ELSE Cap)
    /\ left' = (IF Changes > 0 THEN left - 1 ELSE left)
    /\ context' = (IF FlagFirst THEN "ring"
                   ELSE IF Silent THEN "idle" ELSE "flag")
    /\ UNCHANGED <<flag, hostV, programV>>

SetFlag ==
    /\ \/ context = "flag" /\ context' = "ring"
       \/ FlagFirst /\ context = "idle" /\ CanChange /\ context' = "publish"
    /\ Do("SetFlag", [set |-> IF flag THEN 1 ELSE 0])
    \* `flag_counts`: a count of signals, so short that two of them wrap it.
    /\ flag' = (Fault = "flag_counts" => ~flag)
    /\ UNCHANGED <<have, gap, left, hostV, programV>>

Ring ==
    /\ context = "ring" /\ Do("Ring", [set |-> IF bell THEN 1 ELSE 0])
    /\ context' = "idle" /\ bell' = TRUE
    /\ UNCHANGED <<have, gap, left, flag, host, seen, programV>>

(***************************************************************************)
(* The host's loop and the engine's observation                            *)
(***************************************************************************)
ClearBell ==
    /\ host = "clear" /\ Do("ClearBell", [set |-> IF bell THEN 1 ELSE 0])
    /\ host' = "observe"
    /\ bell' = IF Fault = "bell_cleared_after_run" THEN bell ELSE FALSE
    /\ UNCHANGED <<driverV, flag, seen, programV>>

\* A set flag is cleared and then the message owed; a clear one is left.
Observe ==
    /\ host = "observe" /\ Do("Observe", [set |-> IF flag THEN 1 ELSE 0])
    /\ IF Fault = "cleared_after_look" /\ ~flag /\ ~seen
       THEN seen' = TRUE /\ UNCHANGED <<flag, host, msg>>
       ELSE /\ flag' = FALSE /\ seen' = FALSE /\ host' = "run"
            /\ msg' = (msg \/ (flag /\ watch /\ ~seen))
    /\ UNCHANGED <<driverV, bell, watch, prog, refused>>

\* The run returns: for want of fuel, or because nothing is runnable.
Return ==
    /\ host = "run"
    /\ LET idle == ~msg /\ prog = "waits" /\ watch
       IN  /\ Do("Return", [idle |-> IF idle THEN 1 ELSE 0])
           /\ host' = IF idle THEN "idle" ELSE "clear"
    /\ bell' = IF Fault = "bell_cleared_after_run" THEN FALSE ELSE bell
    /\ UNCHANGED <<driverV, flag, seen, programV>>

\* The idle primitive tests the bell and sleeps in one act.
Wake ==
    /\ host = "idle" /\ bell /\ Do("Wake", [bell |-> 1]) /\ host' = "clear"
    /\ UNCHANGED <<driverV, flag, bell, seen, programV>>

(***************************************************************************)
(* The program, and the driver's functions that its operations call        *)
(***************************************************************************)

\* What one operation can use: bytes in front of a loss, or all there are.
Front == IF gap >= 0 THEN gap ELSE have
Useful == gap >= 0 \/ have >= Frame

Install ==
    /\ host = "run" /\ ~watch /\ Do("Install", [installed |-> 1])
    /\ watch' = TRUE /\ prog' = "waits"
    /\ msg' = (Fault # "install_owes_nothing")
    /\ UNCHANGED <<driverV, flag, hostV, refused>>

Receive ==
    /\ host = "run" /\ prog = "waits" /\ msg /\ Do("Receive", [msg |-> 1])
    /\ msg' = FALSE /\ prog' = "awake"
    /\ UNCHANGED <<driverV, flag, hostV, watch, refused>>

\* A driver's function signals as its handler does, in one act on the
\* engine's thread.
OwesItself(yes) == flag' = (flag \/ yes) /\ bell' = (bell \/ yes)

\* A loss is reported before the bytes that arrived behind it, once those in
\* front of it are taken.  What is left of them fills no frame: the attempt that
\* takes nothing of it drops it, and the next reports the loss.
Attempt ==
    /\ host = "run" /\ prog = "awake" /\ watch
    /\ \/ /\ Front >= Frame /\ Do("Attempt", [ans |-> "Frame"])
          /\ have' = have - Frame
          /\ gap' = (IF gap >= 0 THEN gap - Frame ELSE gap)
          /\ UNCHANGED <<left, context>>
          /\ OwesItself(Kind = "take" /\ Fault # "more_untold"
                        /\ (have' > 0 \/ gap >= 0))
          /\ refused' = -1
          \* A writer's program may have another frame; a reader's waits.
          /\ prog' \in (IF Kind = "send" THEN {"awake", "waits"} ELSE {"waits"})
       \/ /\ Front < Frame /\ gap > 0 /\ Do("Attempt", [ans |-> "TooLittle"])
          /\ have' = have - gap /\ gap' = 0 /\ UNCHANGED <<left, context>>
          /\ OwesItself(Fault # "cut_untold")
          /\ refused' = -1 /\ prog' = "waits"
       \/ /\ gap = 0 /\ Do("Attempt", [ans |-> "Lost"])
          /\ gap' = -1 /\ UNCHANGED <<have, left, context>>
          /\ OwesItself(Fault # "loss_not_input" /\ have > 0)
          /\ refused' = -1 /\ prog' = "waits"
       \/ /\ ~Useful
          /\ Do("Attempt",
                [ans |-> IF have = 0 THEN "Nothing" ELSE "TooLittle"])
          /\ OwesItself(Fault = "owes_what_remains" /\ have > 0)
          /\ refused' = have /\ prog' = "waits"
          /\ UNCHANGED driverV
    /\ UNCHANGED <<host, seen, watch, msg>>

\* The holder ends; its cleanup clears the watch, the reset what it had not
\* taken, and it is started again.
Restart ==
    /\ Ends /\ host = "run" /\ watch /\ Do("Restart", [installed |-> 0])
    /\ watch' = FALSE /\ msg' = FALSE /\ prog' = "awake" /\ refused' = -1
    /\ have' = (IF Kind = "take" THEN 0 ELSE have) /\ gap' = -1
    /\ UNCHANGED <<left, context, flag, hostV>>

(***************************************************************************)
Init ==
    /\ have = 0 /\ gap = -1 /\ left = Changes /\ context = "idle"
    /\ flag = FALSE /\ bell = FALSE /\ host = "clear" /\ seen = FALSE
    /\ watch = FALSE /\ msg = FALSE /\ prog = "awake" /\ refused = -1
    /\ ExecutionInit([kind |-> Kind, cap |-> Cap, frame |-> Frame])

HostStep == ClearBell \/ Observe \/ Return \/ Wake
ProgramStep == Install \/ Receive \/ Attempt
Next == Publish \/ SetFlag \/ Ring \/ HostStep \/ ProgramStep \/ Restart

Spec == Init /\ [][Next]_vars
\* The assumptions of progress: a context that has published finishes, the
\* host goes round its loop, and a program that is awake attempts.
SpecProgress ==
    Spec /\ WF_vars(context # "idle" /\ (SetFlag \/ Ring)) /\ WF_vars(HostStep)
         /\ SF_vars(ProgramStep)

(***************************************************************************)
(* Properties                                                              *)
(***************************************************************************)

\* A reader's program awaits what comes; a writer's only when it was refused.
Awaits == watch /\ prog = "waits" /\ (Kind = "take" \/ refused >= 0)

\* When its operation would be answered, a signal is on its way.
Told == Awaits /\ Useful => context = "flag" \/ flag \/ msg

\* The host does not sleep through a signal.
Awake == host = "idle" /\ ~bell /\ (flag \/ msg) => context = "ring"

\* It attempts again.
Attempts == (Awaits /\ Useful) ~> (prog = "awake")

\* When the driver has published its last change, everything comes to rest:
\* what remains and is of no use wakes nobody.
ComesToRest == <>[](host = "idle" /\ ~bell)
=============================================================================
