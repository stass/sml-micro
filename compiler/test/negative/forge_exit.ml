(* expect-error: Cannot create values of the private type Ssa_region.exit *)
(* A pass that could make an exit of its own could pass any value to the
   block that leaves a region.  Only a core region block, which lowering
   alone makes, makes an exit. *)

let forged target arguments : Ssa_ir.terminator = Exit { target; arguments }
