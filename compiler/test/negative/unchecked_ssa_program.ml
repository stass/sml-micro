(* expect-error: but an expression was expected of type Ssa_check.t *)
(* An SSA program that Ssa_check has not accepted could reach slot
   assignment with a use its definition does not dominate. *)

let validated : Ssa_check.t = { Ssa_ir.datatypes = []; functions = []; objects = [] }
