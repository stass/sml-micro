(* expect-error: but an expression was expected of type Slots_check.t *)
(* An assignment that Slots_check has not accepted could reach emission
   with a live value clobbered or a root map missing a reference. *)

let checked : Slots_check.t = { Slots_ir.functions = [] }
