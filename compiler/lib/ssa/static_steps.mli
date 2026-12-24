(** Static_steps: how many steps a function's text takes, before its slots
    are given and after.  It prices nothing and predicts no count of passes:
    a pass that has two forms of a function to choose from asks which takes
    fewer. *)

(** The steps that load a constant: one for each word below 2{^16}, two for
    any other. *)
val loads : Layout.t -> Core_ir.constant -> int

(** The steps of an operation in the form of fewest, each value that it
    copies copied but for a first operand that dies there; [None] for a
    call. *)
val operation :
  Layout.t -> Slots.additions -> live_after:Liveness.Var_set.t -> Ssa_ir.operation -> int option

(** The steps that load the constants a compare-and-branch reads; none for
    any other terminator. *)
val terminator_loads : Layout.t -> Ssa_ir.terminator -> int

(** The steps of a function's blocks in their slots, those of a block in a
    loop counted eight times for each of the loops it is in, the switches'
    tests left out. *)
val func : Layout.t -> Loops.loop list -> Ssa_ir.block array -> Slots_ir.func -> int
