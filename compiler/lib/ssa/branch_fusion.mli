(** A comparison and the switch on its result, one terminator.

    A block that ends in a switch on the [bool] of a comparison made in the
    same block, whose result nothing else reads, ends instead in a
    [Compare_branch] of that comparison, and the comparison is no longer an
    instruction, where the compare-and-branch instructions compute it
    (Select.fuses).  A comparison cannot fault and writes nothing but its
    result, so comparing its operands at the end of the block gives the
    same answer.  The operands are then what the terminator reads, so
    liveness keeps them to the end of the block, in every root map between,
    with no rule of its own.

    The program it gives is checked again: a result something still read
    would be a use with no definition. *)

(** [target_of value cases default]: the block that a switch on a [bool] with
    these cases and this default goes to for [value]. *)
val target_of : bool -> Ssa_ir.case list -> Ssa_ir.label option -> Ssa_ir.label option

(** [program branches layout checked]: under [Compare_and_branch], the
    program [checked] holds with its tests and branches fused as above,
    checked again, or the first invariant it breaks (a compiler error);
    under [Compare_then_branch], [checked] itself.  Pure. *)
val program :
  Slots_ir.branches ->
  Layout.t ->
  Ssa_check.t ->
  (Ssa_check.t, Ssa_check.failure) result
