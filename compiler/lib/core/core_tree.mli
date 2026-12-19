(** Core_tree: the guard blocks a decision tree holds and the operands a
    block reads, for the passes that look into every block of a function. *)

(** Every guard of the tree, in tree order. *)
val guards : Core_ir.tree -> Core_ir.block list

(** The tree with each guard block replaced by [f] of it. *)
val map_guards : (Core_ir.block -> Core_ir.block) -> Core_ir.tree -> Core_ir.tree

(** The blocks a rule runs: its guard, if any, then its body. *)
val rule_blocks : Core_ir.rule -> Core_ir.block list

(** Every operand [block] reads, nested blocks and trees included, each
    with whether it is the callee of a [Call_value]. *)
val uses : Core_ir.block -> (Core_ir.operand * bool) list
