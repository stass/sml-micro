(** Core_tree: where a computation holds nested blocks and which operands
    it reads, the walks over every block of a function built on them, and
    whether two operands are the same.

    [sub_blocks] and [map_sub_blocks] are the one place that knows where
    nested code lives; a walk that must look into every block of a
    function recurses through them, so a new place holding a block is
    handled once, here.  A walk that needs more than the blocks (the
    variables a pattern or a join binds, a scope, an order of its own)
    still matches the computations it treats itself and says why. *)

(** How a nested block's result is used.  A guard gives one [bool] leaf,
    which decides whether its rule, or the [pass] path of its tree, is
    taken.  A body gives the leaves of the computation that holds it.  A
    region body gives them too, but only once the region it runs in is
    left, so nothing at its end is in tail position. *)
type role = Guard | Body | Region_body

(** The blocks [c] holds one level down, each with its role: for a match,
    the guard, if any, then the body of each rule in turn; for a decision,
    the guards of its tree in tree order, then the body of each join; for
    a region block, its body.  Every other computation holds none. *)
val sub_blocks : Core_ir.computation -> (role * Core_ir.block) list

(** [map_sub_blocks f c]: [c] with each block [sub_blocks c] lists
    replaced by [f] of it; everything else of [c], operands included,
    unchanged.  [f] is applied in the order [sub_blocks] lists the blocks
    but for a rule, whose body it is applied to before its guard: an [f]
    that draws fresh names names them in this order. *)
val map_sub_blocks :
  (Core_ir.block -> Core_ir.block) -> Core_ir.computation -> Core_ir.computation

(** The operand a region's limit reads: none for a stated limit. *)
val limit_operands : Core_ir.limit -> Core_ir.operand list

(** [map_limit f limit]: [limit] with the operand it reads replaced by [f]
    of it. *)
val map_limit :
  (Core_ir.operand -> Core_ir.operand) -> Core_ir.limit -> Core_ir.limit

(** [map_operands f c]: [c] with each operand it reads itself replaced by
    [f] of it, the switch subjects and jump arguments of a decision's
    tree included; the operands of its nested blocks unchanged. *)
val map_operands :
  (Core_ir.operand -> Core_ir.operand) -> Core_ir.computation -> Core_ir.computation

(** [map_regions f c]: [c] with each region it places an object in or
    passes to a callee replaced by [f] of it; a region block's own region
    and the regions of its nested blocks unchanged. *)
val map_regions :
  (Core_name.region -> Core_name.region) ->
  Core_ir.computation ->
  Core_ir.computation

(** Every operand [block] reads, nested blocks and trees included, each
    with whether it is the callee of a [Call_value]. *)
val uses : Core_ir.block -> (Core_ir.operand * bool) list

(** Every binding of [block], those of its nested blocks included, each
    before the ones nested in it, nested ones in [sub_blocks] order. *)
val bindings : Core_ir.block -> Core_ir.binding list

(** [opens_region block]: [block], or a block nested in it, holds a
    [Region_block]. *)
val opens_region : Core_ir.block -> bool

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
