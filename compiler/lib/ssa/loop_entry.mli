(** Loop_entry: a constant that a loop is entered with and holds, and the
    entry it is passed at. *)

(** Whether every edge into the block is a jump, which can pass one more
    argument. *)
val only_jumps_enter : Ssa_ir.block array -> Ssa_ir.label -> bool

(** The blocks behind a new entry, which takes what the function is given and
    jumps to the old one, each old label one greater. *)
val behind_an_entry : Core_name.supply -> Ssa_ir.block array -> Ssa_ir.block array

(** [pass loop ~held constant blocks]: the header of [loop] takes [held]
    last; each jump into the loop passes [constant] and each jump back
    [held]. *)
val pass :
  Loops.loop -> held:Core_name.var -> Core_ir.operand -> Ssa_ir.block array -> Ssa_ir.block array
