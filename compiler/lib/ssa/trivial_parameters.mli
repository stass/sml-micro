(** Trivial_parameters: the removal of trivial block parameters, the one
    implementation that SSA construction runs on each function it builds
    and every SSA pass that edits edges or operands runs on its result.

    A block parameter whose incoming operands, other than itself, are one
    operand, a variable or a constant, is a second name of that operand: a
    loop's variable passed back unchanged, a join point passed the operand
    its variable is bound to, a continuation reached by one join body, or a
    join that a pass left with one incoming edge.  The entry's parameters
    are the function's, and a switch's target is passed nothing or the
    payload leaves it reads, so neither is a candidate.  Nor is a block
    that begins by leaving a region: its parameters rename the values the
    region's body gives, so no use after the exit names a value defined
    while the region was open.  A chain resolves
    to the operand at its root.  A cycle of parameters that are all copies
    of one value, none of them trivial, stays. *)

(** [removed blocks] are a function's [blocks], in order and with their
    labels, without their trivial parameters: each removed parameter
    leaves its block's parameters and every jump's arguments, and each use
    names the operand it stood for.  Pure.  A jump to a label [blocks]
    does not have, or passing other than its target's parameters, is an
    internal error. *)
val removed : Ssa_ir.block list -> Ssa_ir.block list
