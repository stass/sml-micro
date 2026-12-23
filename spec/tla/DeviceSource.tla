---------------------------- MODULE DeviceSource ----------------------------
(***************************************************************************)
(* The order in which the devices' service source serves its deliveries.   *)
(*                                                                         *)
(* A driver sets its device's flag at any time.  An observation clears the *)
(* flags it finds set and owes each a delivery, so signals merge.  A       *)
(* tranche serves one owed delivery: that of the first device after the    *)
(* one served last, in the order of the table of devices, round and round. *)
(***************************************************************************)
EXTENDS Integers

CONSTANTS
    ND,        \* devices of the table, 1..ND
    Fault      \* "none", or "first": the first owed device of the table

Devices == 1..ND
ASSUME ND >= 1 /\ Fault \in {"none", "first"}

VARIABLES
    flag,      \* devices whose driver has signaled since the last look
    owed,      \* devices with a delivery owed
    last,      \* the device served last
    passed,    \* device -> those served since it was first owed
    twice      \* a device was served twice while another was owed
vars == <<flag, owed, last, passed, twice>>

Distance(d) == (d - last - 1 + ND) % ND
NextOwed == IF Fault = "first" THEN CHOOSE d \in owed : \A x \in owed : d <= x
            ELSE CHOOSE d \in owed : \A x \in owed : Distance(d) <= Distance(x)

Signal(d) == flag' = flag \cup {d} /\ UNCHANGED <<owed, last, passed, twice>>
Observe ==
    /\ flag # {} /\ flag' = {} /\ owed' = owed \cup flag
    /\ UNCHANGED <<last, passed, twice>>
Serve ==
    /\ owed # {}
    /\ LET d == NextOwed IN
       /\ owed' = owed \ {d} /\ last' = d
       /\ twice' = (twice \/ \E x \in owed \ {d} : d \in passed[x])
       /\ passed' = [x \in Devices |->
                        IF x \in owed \ {d} THEN passed[x] \cup {d} ELSE {}]
    /\ UNCHANGED flag

Init == /\ flag = {} /\ owed = {} /\ last = ND /\ twice = FALSE
        /\ passed = [d \in Devices |-> {}]
Next == Observe \/ Serve \/ \E d \in Devices : Signal(d)

\* The engine observes and the source's turns come, whatever the drivers do.
Spec == Init /\ [][Next]_vars /\ WF_vars(Observe) /\ WF_vars(Serve)

\* An owed delivery waits for at most one of each other device.
OnceEach == ~twice

\* Every signal is owed a delivery and every one owed is served: a device that
\* keeps signaling holds back no other.
Delivered == \A d \in Devices : /\ (d \in flag) ~> (d \in owed /\ d \notin flag)
                              /\ (d \in owed) ~> (d \notin owed)
=============================================================================
