----------------------------- MODULE WatchRuns ------------------------------
(***************************************************************************)
(* Executions of Watch that the engine's tests replay against a driver     *)
(* they control.                                                           *)
(***************************************************************************)
EXTENDS Watch

Publishes(l)   == <<"Publish", [lost |-> l]>>
Flags(was)     == <<"SetFlag", [set |-> was]>>
Rings(was)     == <<"Ring", [set |-> was]>>
Changed(f, b)  == <<Publishes(0), Flags(f), Rings(b)>>
Attempted(ans) == <<"Attempt", [ans |-> ans]>>
Received       == <<"Receive", [msg |-> 1]>>

\* The host's loop: a run ends with nothing to do, the bell wakes the host,
\* and the next run observes the flag.
Sleeps  == <<"Return", [idle |-> 1]>>
Woken   == << <<"Wake", [bell |-> 1]>>, <<"ClearBell", [set |-> 1]>>,
              <<"Observe", [set |-> 1]>>, Received >>
Again   == << <<"Return", [idle |-> 1]>> >> \o Woken
Installed == << <<"ClearBell", [set |-> 0]>>, <<"Observe", [set |-> 0]>>,
                <<"Install", [installed |-> 1]>>, Received >>

\* Two changes merge into one message; a frame; an attempt that takes
\* nothing and owes nothing; then a loss with a frame behind it, and in front of
\* it a byte that no other can follow, which the attempt before the report drops.
MergedThenLoss ==
    Installed \o <<Attempted("Nothing"), Sleeps>>
    \o Changed(0, 0) \o Changed(1, 1) \o Changed(1, 1)
    \o Woken \o <<Attempted("Frame")>>
    \o Again \o <<Attempted("TooLittle"), Sleeps>>
    \o Changed(0, 0) \o Changed(1, 1) \o <<Publishes(1), Flags(1), Rings(1)>>
    \o Woken \o <<Attempted("Frame")>> \o Changed(1, 1) \o Changed(1, 1)
    \o Again \o <<Attempted("TooLittle")>>
    \o Again \o <<Attempted("Lost")>>
    \o Again \o <<Attempted("Frame"), Sleeps>>

\* A frame that finds some room, but too little, and room that grows.
RoomGrows ==
    Installed \o <<Attempted("Nothing"), Sleeps>> \o Changed(0, 0)
    \o Woken \o <<Attempted("TooLittle"), Sleeps>> \o Changed(0, 0)
    \o Woken \o <<Attempted("Frame"), Sleeps>>

\* A holder that ends and is started again. The signal that comes between the
\* two is observed while there is no watch: it reaches neither process, and
\* the new one has the message of its own watch and no other. The byte that
\* came is still there, and the next signal is the new process's.
SignalBetween ==
    Installed \o <<Attempted("Nothing"), <<"Restart", [installed |-> 0]>> >>
    \o Changed(0, 0)
    \o << <<"Return", [idle |-> 0]>>, <<"ClearBell", [set |-> 1]>>,
          <<"Observe", [set |-> 1]>>, <<"Install", [installed |-> 1]>>,
          Received, Attempted("TooLittle"), Sleeps>>
    \o Changed(0, 0) \o Woken \o <<Attempted("Frame"), Sleeps>>
=============================================================================
