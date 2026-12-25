(** Counters: what the jumps back of a loop do to the values that count its
    passes, and the tests for equality that end it.

    Two facts of a block's parameter follow from every edge into the block
    at once, with no pass over the loop until nothing changes:

    - a parameter that each jump back keeps, sets to a constant or raises by
      a checked sum never falls below what it began with, and one that each
      lowers never rises above it;
    - a parameter that is raised by one, and only where it was found unequal
      to a bound that it began at or below, is never above the bound.  So
      the test finds it equal exactly where it is not below the bound.

    The second needs no range of the bound: it holds for the length of an
    array and for an argument alike.  Pure. *)

type t

(** Of a function's blocks, their dominators and, for each block, the labels
    of the blocks that enter it. *)
val of_blocks : Ssa_ir.block array -> Dominators.t -> Ssa_ir.label list array -> t

(** An operand, as a number where it is always one calculated from
    constants. *)
val known : t -> Core_ir.operand -> Core_ir.operand

(** What an edge that is not walked yet passes for a parameter. *)
type passed =
  | Held  (** the parameter itself *)
  | Moved of Exact.t  (** the parameter and a constant, by a sum that faults on an overflow *)
  | Set of Exact.t
  | Unknown

val passed : t -> Core_name.var -> Core_ir.operand -> passed

(** The range of a parameter whose walked edges pass [entry], given what the
    others pass; [whole] is its type's. *)
val range : whole:Interval.t -> entry:Interval.t -> passed list -> Interval.t

type side =
  | Up_to  (** the parameter is never above the bound *)
  | Down_to  (** nor ever below it *)

(** Whether two operands are one variable or one number. *)
val same_operand : Core_ir.operand -> Core_ir.operand -> bool

(** An edge into the block of a parameter: one that is walked, by whether
    what it passes is on that side of a bound, or another. *)
type edge = Walked of (side -> Core_ir.operand -> bool) | Back of passed

(** [bounds t parameter ~block ~within edges]: the bounds, defined above the
    parameter's [block], that tests for equality compare [parameter] with and
    that it never passes, each with the side it comes from.  [edges] are those
    into the block, each with the label it leaves; [within side number bound]
    tells whether a constant is on that side of the bound. *)
val bounds :
  t ->
  Core_name.var ->
  block:Ssa_ir.label ->
  within:(side -> Exact.t -> Core_ir.operand -> bool) ->
  (Ssa_ir.label * edge) list ->
  (Core_ir.operand * side) list
