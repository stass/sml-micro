(* expect-error: Cannot create values of the private type Ssa_region.exit *)
(* A pass that could change what an exit passes could hand the block that
   leaves a region a value of that region, which the leave then gives
   under a new name the region stack accepts after the exit.  An exit
   passes what SSA building took from the region block's result, which
   the locality verdict judged; a pass may only relabel it. *)

let rewritten (exit : Ssa_region.exit) arguments : Ssa_region.exit =
  { exit with arguments }
