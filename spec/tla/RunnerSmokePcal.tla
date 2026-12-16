-------------------------- MODULE RunnerSmokePcal --------------------------
(***************************************************************************)
(* PlusCal smoke model for run.sh.  It models nothing in SMLMicro.  It     *)
(* exists so that the `pcal' path of the runner (translation regenerated   *)
(* in place, then checked) is exercised by one row:                        *)
(*                                                                         *)
(*   RunnerSmokePcal.cfg              PASS                                 *)
(*                                                                         *)
(* Two processes pass one token back and forth.  A process is at Hold only *)
(* while the token is its own.                                             *)
(***************************************************************************)
EXTENDS Naturals

(* --algorithm RunnerSmokePcal
variable token = 0;

process Proc \in {0, 1}
begin
Wait:
    while TRUE do
        await token = self;
Hold:
        token := 1 - self;
    end while;
end process;
end algorithm; *)
\* BEGIN TRANSLATION
VARIABLES token, pc

vars == << token, pc >>

ProcSet == ({0, 1})

Init == (* Global variables *)
        /\ token = 0
        /\ pc = [self \in ProcSet |-> "Wait"]

Wait(self) == /\ pc[self] = "Wait"
              /\ token = self
              /\ pc' = [pc EXCEPT ![self] = "Hold"]
              /\ token' = token

Hold(self) == /\ pc[self] = "Hold"
              /\ token' = 1 - self
              /\ pc' = [pc EXCEPT ![self] = "Wait"]

Proc(self) == Wait(self) \/ Hold(self)

Next == (\E self \in {0, 1}: Proc(self))

Spec == Init /\ [][Next]_vars

\* END TRANSLATION

TypeOK == token \in {0, 1}

\* A process at Hold has the token.
HolderHasToken == \A p \in {0, 1} : pc[p] = "Hold" => token = p

=============================================================================
