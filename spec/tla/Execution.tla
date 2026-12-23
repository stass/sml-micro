------------------------------ MODULE Execution -----------------------------
(***************************************************************************)
(* The vocabulary of a model whose executions are written out: `Do` names  *)
(* a step and its parameters.  A check with a script admits only the       *)
(* script's next step, so the model accepts an execution exactly when      *)
(* `Unfinished` fails, and the counterexample is the execution, which      *)
(* export_trace.rb writes out.  Without a script the variables stay as     *)
(* they are and cost no states.                                            *)
(***************************************************************************)
EXTENDS Naturals, Sequences

CONSTANT Script     \* <<name, parameters>> of each step, or <<>>

VARIABLES
    act, arg,       \* the step taken last, and its parameters
    step            \* the steps of the script that are taken

NoScript == <<>>

ExecutionInit(params) == act = "Init" /\ arg = params /\ step = 0

Do(name, params) ==
    IF Script = <<>> THEN UNCHANGED <<act, arg, step>>
    ELSE /\ step < Len(Script)
         /\ Script[step + 1][1] = name /\ Script[step + 1][2] = params
         /\ act' = name /\ arg' = params /\ step' = step + 1

Unfinished == Script = <<>> \/ step < Len(Script)
=============================================================================
