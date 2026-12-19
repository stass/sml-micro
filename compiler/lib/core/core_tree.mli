(** Core_tree: the guard blocks a decision tree holds, for the passes that
    look into every block of a function. *)

(** Every guard of the tree, in tree order. *)
val guards : Core_ir.tree -> Core_ir.block list

(** The tree with each guard block replaced by [f] of it. *)
val map_guards : (Core_ir.block -> Core_ir.block) -> Core_ir.tree -> Core_ir.tree
