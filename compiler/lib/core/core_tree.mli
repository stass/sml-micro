(** Core_tree: the guard blocks a decision tree holds, and the bindings
    and operands a block holds, for the passes that look into every block
    of a function, and whether two operands are the same. *)

(** Every guard of the tree, in tree order. *)
val guards : Core_ir.tree -> Core_ir.block list

(** The tree with each guard block replaced by [f] of it. *)
val map_guards : (Core_ir.block -> Core_ir.block) -> Core_ir.tree -> Core_ir.tree

(** The blocks a rule runs: its guard, if any, then its body. *)
val rule_blocks : Core_ir.rule -> Core_ir.block list

(** Every operand [block] reads, nested blocks and trees included, each
    with whether it is the callee of a [Call_value]. *)
val uses : Core_ir.block -> (Core_ir.operand * bool) list

(** Every binding of [block], those of its nested blocks and trees
    included, each before the ones nested in it. *)
val bindings : Core_ir.block -> Core_ir.binding list

(** [rewrite ~keep f block]: [block] without the bindings [keep] refuses,
    at every depth, and with every operand it reads replaced by [f] of it,
    nested blocks and trees included. *)
val rewrite :
  keep:(Core_ir.binding -> bool) ->
  (Core_ir.operand -> Core_ir.operand) ->
  Core_ir.block ->
  Core_ir.block

(** [same_constant a b]: [a] and [b] are the same value: equal scalars
    of one type, or the constructor of one datatype at one index applied
    to the same constants, or the same constant object.  A constructor's
    name does not decide it: two datatypes can name constructors alike. *)
val same_constant : Core_ir.constant -> Core_ir.constant -> bool

(** [same_operand a b]: the same variable, or the same constant. *)
val same_operand : Core_ir.operand -> Core_ir.operand -> bool
