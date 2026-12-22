(** The operands an instruction or a terminator of the SSA form reads.
    Replacing each is the one substitution of the passes that rename a value
    or name the operand it stands for.  Pure. *)

(** The operands [terminator] reads, the arguments a jump or an exit
    passes among them. *)
val of_terminator : Ssa_ir.terminator -> Core_ir.operand list

(** [instruction f i]: [i] with each operand it reads replaced by [f] of
    it.  A region's leave reads its block's parameters, which it does not
    name, so it is unchanged.  The object a field load reads must stay a
    variable. *)
val instruction :
  (Core_ir.operand -> Core_ir.operand) -> Ssa_ir.instruction -> Ssa_ir.instruction

(** [terminator f t]: [t] with each operand it reads replaced by [f] of
    it, but for an exit, whose arguments no pass changes. *)
val terminator :
  (Core_ir.operand -> Core_ir.operand) -> Ssa_ir.terminator -> Ssa_ir.terminator
