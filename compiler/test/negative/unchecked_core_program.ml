(* expect-error: but an expression was expected of type Core_check.t *)
(* A core program that Core_check has not accepted could reach what reads
   a validated program (the locality check and the printer of its facts)
   with an invariant broken. *)

let validated : Core_check.t =
  { Core_ir.datatypes = []; functions = []; entries = [] }
