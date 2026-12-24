(** Liveness of an SSA function's values, which slot assignment places
    them by and Load_sinking moves loads by.  It follows only the edges
    the code can take and counts a jump's argument as a use only where the
    parameter it is passed to is live (Select.flow).  Slots_check has a
    computation of its own. *)

module Var_set : Set.S with type elt = Core_name.var

(** By block label: [entry], live on entry, the block's own parameters
    included; [out], live after its terminator; and [after], live after
    each of its instructions, in order. *)
type t = {
  entry : Var_set.t array;
  out : Var_set.t array;
  after : Var_set.t array array;
}

(** [of_blocks layout ~constructor_of blocks]: [blocks] are a validated
    function's, and [constructor_of] as Select.flow takes it. *)
val of_blocks :
  Layout.t ->
  constructor_of:(int -> Core_ir.constructor) ->
  Ssa_ir.block array ->
  t

(** [of_named_edges blocks] is liveness along every edge a terminator
    names, those a known case never lets run among them: where a value must
    be defined, not only where the code reads it. *)
val of_named_edges : Ssa_ir.block array -> t

(** The variables among operands. *)
val var_set : Core_ir.operand list -> Var_set.t

(** [operands span ~parameters operation]: what [operation] reads, in an
    instruction at [span] of the block whose parameters are [parameters],
    which a leave gives. *)
val operands :
  Span.t -> parameters:Core_name.var list -> Ssa_ir.operation -> Core_ir.operand list

(** What the exits of [blocks] pass, whose names every pass keeps. *)
val passed_by_exits : Ssa_ir.block array -> Var_set.t

(** The blocks a terminator names, whether or not its code can go there. *)
val successors : Ssa_ir.terminator -> Ssa_ir.label list

(** The labels of the blocks in reverse postorder from the entry, so a
    block follows its dominator.  Every block a terminator names is in it,
    even one a switch whose case is known never goes to. *)
val reverse_postorder : Ssa_ir.block array -> Ssa_ir.label list
