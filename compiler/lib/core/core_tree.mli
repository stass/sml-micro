(** Core_tree: where a computation holds nested blocks and which operands
    it reads, the walks over every block of a function built on them, and
    whether two operands are the same.

    [sub_blocks], with Core_ir.map_sub_blocks for rebuilding their bindings (Core_ir
    rebuilds every computation, since only it may rebuild one that holds a
    region operand), is the one place that knows where nested code lives; a
    walk that must look into every block of a function recurses through
    them, so a new place holding a block is handled once, there.  A walk
    that needs more than the blocks (the variables a pattern or a join
    binds, a scope, an order of its own) still matches the computations it
    treats itself and says why. *)

(** How a nested block's result is used.  A match's guard gives one [bool]
    leaf, which decides whether its rule is taken, and then the leaves it
    computed for that rule.  Match compilation puts a copy of it wherever
    the tree tries its rule, so what it holds can come to stand in several
    places; a block of a decision's tree, such a copy or a step, stands in
    the one place it runs in.  The tree reads the leaves of either, so
    neither is ever in tail position.  A body gives the leaves of the computation that holds it.  A
    region body gives them too, but only once the region it runs in is
    left, so nothing at its end is in tail position. *)
type role = Guard | Tree_block | Body | Region_body

(** The blocks [c] holds one level down, each with its role: for a match,
    the guard, if any, then the body of each rule in turn; for a decision,
    the blocks of its tree in tree order, then the body of each join; for
    a region block, its body.  A guard is its test; a step is its block.  Every other computation holds none. *)
val sub_blocks : Core_ir.computation -> (role * Core_ir.block) list

(** The bit patterns among [patterns], at any depth, in the order they are
    written. *)
val bit_patterns : Core_ir.pattern list -> Core_ir.bit_pattern list

(** The operand a region's limit reads: none for a stated limit. *)
val limit_operands : Core_ir.limit -> Core_ir.operand list

(** Every operand [block] reads, nested blocks and trees included, each
    with whether it is the callee of a [Call_value]. *)
val uses : Core_ir.block -> (Core_ir.operand * bool) list

(** Every binding of [block], those of its nested blocks included, each
    before the ones nested in it, nested ones in [sub_blocks] order. *)
val bindings : Core_ir.block -> Core_ir.binding list

(** [opens_region block]: [block], or a block nested in it, holds a
    [Region_block]. *)
val opens_region : Core_ir.block -> bool

(** A total order of constructors, by datatype and number, and one of
    constants, whose equality is [same_constant]. *)
val compare_constructor : Core_ir.constructor -> Core_ir.constructor -> int

val compare_constant : Core_ir.constant -> Core_ir.constant -> int

(** [same_constant a b]: [a] and [b] are the same value: equal scalars
    of one type, or the constructor of one datatype at one index applied
    to the same constants, or the same constant object.  A constructor's
    name does not decide it: two datatypes can name constructors alike. *)
val same_constant : Core_ir.constant -> Core_ir.constant -> bool

(** [same_operand a b]: the same variable, or the same constant. *)
val same_operand : Core_ir.operand -> Core_ir.operand -> bool
