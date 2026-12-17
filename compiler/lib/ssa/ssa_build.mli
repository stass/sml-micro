(** Ssa_build: construction of the SSA form (design 8, "SSA and slots")
    from a validated core program that match compilation left, with tail
    calls selected as it walks.

    A binding of an operation, an integer operation, a conversion, a call
    or a constructor is one instruction; a fault ends its block, and
    nothing after it in its core block is built.  A decision's join
    points become blocks, in join order, with their parameters, so each
    join body is built once; its tree becomes switches and jumps, a case
    that jumps to a join point passing exactly the payload leaves it
    reads, in their order, or nothing when it reads none, going straight
    to that join point's block.  A decision that is the
    last binding of its block and defines exactly the leaves the block
    gives continues where that block continues; any other decision
    continues in a block whose parameters are the leaves it defines, made
    only if a join body reaches it.  A call in tail position is a tail
    call, and a tail call of the function itself is a jump to its entry
    unless the switch below is off.

    A loop function (Core_ir.func's [loop]) is no function of the SSA
    program: it is built as blocks of the function holding its one call
    outside itself (contification), that call a jump to its entry block,
    its self tail calls jumps back there, and its result going where the
    call's would.  So a [while] makes no call and runs in its function's
    frame.  Contification has no off switch, and the switch below does not
    touch it: a loop whose variables pass the limits of a call has no
    other way to run.  A call of a loop function inside itself that is not
    its self tail call cannot be built in place: a compiler error, raised
    as [Internal_error.Stop] at the call.

    No block parameter of the result is trivial: one whose incoming
    operands, other than itself, are one operand, such as a loop's
    variable the loop passes back unchanged, a join point passed the
    operand its variable is bound to, or a continuation reached by one
    join body.  Each is removed with the argument every jump passes it,
    and its uses name that operand, a variable or a constant; a chain of
    them resolves to the operand at its root, defined outside it.  The
    entry's parameters, which are the function's, and a switch target's,
    which are payload reads or none, stay.

    Its result is not validated: Ssa_check is the only way to a validated
    SSA program, and a program it refuses is a compiler error. *)

(** What a tail call of the function itself becomes: a jump to its entry
    block ([Jump_to_entry]), or a tail call like any other ([Tail_call]),
    the off switch of the optimization.  Both run the same. *)
type self_tail_call = Jump_to_entry | Tail_call

(** [program self checked] is the SSA form of [checked].  [checked] must
    hold no match, as match compilation leaves it: a match is a compiler
    error, raised as [Invalid_argument]. *)
val program : self_tail_call -> Core_check.t -> Ssa_ir.program
