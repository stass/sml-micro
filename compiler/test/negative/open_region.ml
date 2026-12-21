(* expect-error: Cannot create values of the private type Ssa_region.enter *)
(* A pass that could open a region of its choosing around code already in
   that region would release what the code places there at its own exit,
   early; the region stack accepts it, since every placement names the
   innermost region open. *)

let reopened (region : Core_name.region) : Ssa_ir.operation =
  Enter_region { region; limit = Stated (Exact.of_int 64) }
