----------------------------- MODULE DeviceRuns -----------------------------
(***************************************************************************)
(* Executions of Device that the engine's tests replay against a driver    *)
(* they control.  Each is a script of steps with their answers, which the  *)
(* model accepts or refuses whole.                                         *)
(***************************************************************************)
EXTENDS Device

Opens(d, ans)  == <<"OpenFill", [d |-> d, ans |-> ans]>>
Sends(d)       == <<"CloseFill", [d |-> d, send |-> 1]>>
Takes(d, ans)  == <<"OpenTake", [d |-> d, ans |-> ans]>>
Taken(d)       == <<"CloseTake", [d |-> d]>>
Ended(p, n)    == <<"End", [p |-> p, open |-> n]>>
Resets(d)      == <<"Reset", [d |-> d]>>
Restarts(p)    == <<"Restart", [p |-> p]>>
Reports(c, was) == <<"Report", [c |-> c, was |-> was]>>
Passes(c)      == <<"Expire", [c |-> c]>>
Fires(c, hit)  == <<"TimerRuns", [c |-> c, hit |-> hit]>>
Flags(d)       == <<"SetFlag", [d |-> d]>>
NativeSends    == <<"NativeStart", [c |-> N]>>

\* A holder ended in a fill's callback, which sends nothing; just after the
\* commit, with the operation at the hardware; and in a take's callback.
EndsInACall == <<
    Opens(1, "Room"), Ended(1, 1), Resets(1), Restarts(1),
    Opens(1, "Room"), Sends(1), Ended(1, 0), Resets(1), Restarts(1),
    Opens(1, "Busy"), Reports(1, "leaving"), Flags(1),
    Opens(1, "Room"), Sends(1), Reports(1, "running"), Flags(1),
    Takes(1, "Reply"), Ended(1, 1), Resets(1), Restarts(1),
    Takes(1, "Empty"), Opens(1, "Room")>>

\* A holder ended while it builds a frame inside the callback of a reply,
\* with an earlier frame on its way: each device is reset, the frame begun
\* is not sent, and the earlier one drains.
EndsInNested == <<
    Opens(1, "Room"), Sends(1), Reports(1, "running"), Flags(1),
    Opens(4, "Room"), Sends(4),
    Takes(1, "Reply"), Opens(4, "Room"), Ended(1, 2),
    Resets(1), Resets(4), Restarts(1),
    Opens(1, "Room"), Opens(4, "Busy"),
    <<"Sent", [left |-> 0]>>, Flags(4), Opens(4, "Room")>>

\* A holder ended in a callback beside another's, which keeps its scope and
\* closes it once the first is reset, before the first begins again.
EndsBeside == <<
    Opens(1, "Room"), Opens(2, "Room"), Ended(1, 1), Resets(1),
    Sends(2), Restarts(1), Opens(1, "Room"), Reports(2, "running"), Flags(2),
    Takes(2, "Reply"), Ended(1, 1), Resets(1), Taken(2), Restarts(1),
    Opens(1, "Room")>>

\* A timeout taken, a restart, a start refused, the old completion, and a
\* start accepted.
OldWorkFirst == <<
    Opens(1, "Room"), Sends(1), Passes(1), Fires(1, 1), Flags(1),
    Takes(1, "Timeout"), Opens(1, "Busy"),
    Ended(1, 0), Resets(1), Restarts(1),
    Opens(1, "Busy"), Reports(1, "leaving"), Flags(1),
    Opens(1, "Room"), Sends(1), Reports(1, "running"), Flags(1),
    Takes(1, "Reply"), Taken(1)>>

\* The same, where the start behind the timeout is accepted: the old report
\* is taken for the reply of the new operation.
AcceptedEarly == <<
    Opens(1, "Room"), Sends(1), Passes(1), Fires(1, 1), Flags(1),
    Takes(1, "Timeout"), Opens(1, "Room"), Sends(1), Reports(1, "running")>>

\* A callback kept while the other device and native code use the bus.
CallbackKept == <<
    Opens(1, "Room"), Opens(2, "Room"), Sends(2), NativeSends,
    Reports(2, "running"), Flags(2), Reports(3, "running"),
    Takes(2, "Reply"), Taken(2), Opens(2, "Room"), Sends(2),
    Sends(1), Reports(2, "running"), Reports(1, "running")>>

\* A timeout at the hardware while the other device waits: the bus passes on
\* at the late report, and an expiry left behind answers nothing.
LateReport == <<
    Opens(1, "Room"), Sends(1), Opens(2, "Room"), Sends(2),
    Passes(1), Fires(1, 1), Flags(1), Takes(1, "Timeout"),
    Opens(1, "Busy"), Reports(1, "leaving"), Flags(1),
    Passes(2), Reports(2, "running"), Flags(2), Takes(2, "Reply"), Taken(2),
    Opens(2, "Room"), Sends(2), Fires(2, 0), Reports(2, "running")>>

\* A holder ended with its operation at the hardware and the other device's behind
\* it: the bus passes on at the report of the old one, to nobody but the other.
EndsAtWork == <<
    Opens(1, "Room"), Sends(1), Opens(2, "Room"), Sends(2),
    Ended(1, 0), Resets(1), Restarts(1), Opens(1, "Busy"),
    Reports(1, "leaving"), Flags(1), Takes(1, "Empty"),
    Opens(1, "Room"), Sends(1), Reports(2, "running"), Flags(2),
    Takes(2, "Reply"), Taken(2), Reports(1, "running"), Flags(1),
    Takes(1, "Reply"), Taken(1)>>

\* A fault with an outcome not taken; a restart, and a second end, while a
\* reset is at work.
EndsTwice == <<
    Opens(1, "Room"), Sends(1), Passes(1), Fires(1, 1), Flags(1),
    Ended(1, 0), Resets(1), Restarts(1), Takes(1, "Empty"), Opens(1, "Busy"),
    Ended(1, 0), Resets(1), Restarts(1), Opens(1, "Busy"),
    Reports(1, "leaving"), Flags(1), Opens(1, "Room")>>

\* The engine given up with a scope open, a device not quiet and native
\* code's operation behind it.
GivenUp == <<
    Opens(1, "Room"), Opens(2, "Room"), Sends(2), NativeSends,
    <<"GiveUp", [owed |-> 0]>>, Resets(1), Resets(2),
    Reports(2, "leaving"), Flags(2), Reports(3, "running"), Flags(3),
    <<"Reuse", [on |-> 1]>>, Opens(1, "Room"), Opens(2, "Room")>>
=============================================================================
