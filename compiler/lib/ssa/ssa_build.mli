(** Ssa_build: construction of the SSA form from a validated core program that
    match compilation left, with tail calls selected as it walks.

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
    only if a join body reaches it.

    How each function is built is One_continuation's verdict, derived on
    [checked].  A function the root alone dominates ([Own]) is a function of
    the SSA program.  A function with one continuation ([In_place]) is not: it
    is built as blocks of its host, the function its calls return to, where
    the walk of the host's body first reaches a call of it (contification),
    and every call of it, from the host, from itself or from its group, is a
    jump to its entry block, its result going to its continuation, the block
    after the call or the host's return.  So a [while] or a local loop makes
    no call and runs in its host's frame.  A function that never runs
    ([Unreached]) is not built.  Contification has no off switch, and the
    switch below does not touch it: it is part of the language, which accepts
    such a function over the limits of a call because it is no call.  Any
    other call is a tail call only when it is in tail position in the function
    as written and its block's result returns from the host; otherwise it
    returns to the point after it.  A tail call of the function itself is a
    jump to its entry unless the switch below is off.  A call of an [In_place]
    function that does not return to its one continuation contradicts the
    verdict: a compiler error, raised as [Internal_error.Stop] at the call.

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

(** A scoped call of [operation], at [span]. *)
type not_compiled = { operation : Device_kind.call; span : Span.t }

(** [program self names checked] is the SSA form of [checked], whose
    values [names] numbered; the new values it makes come from [names].
    [checked] must hold no match, as match compilation leaves it: a match
    is a compiler error, raised as [Invalid_argument].

    A region block enters its region, and every way out of its body jumps
    to a block whose parameters, new values, take the leaves the body
    gives; that block leaves the region, which defines the region block's
    own leaves from those parameters.  Those parameters are removed when
    trivial, as any block's are, so an exit reached one way gives the
    body's own operands.

    Each function keeps its role in [checked] (Core_check.role).  Closure
    code takes its own parameters in its entry block and its captured ones
    from its closure ([Ssa_ir.Closure]); a [Fn] is an instruction, and so
    are a call through a function value and a direct call with an
    environment, except in tail position, where each is a tail call
    ([Tail_call_value], [Tail_call_with_environment]) as a call of a
    function of its own is.  A plain call of closure code breaks the
    core checker's one-entry rule: a compiler error, raised as
    [Internal_error.Stop] at the call and never repaired.  The error
    is the first scoped call, which has no SSA form. *)
val program :
  self_tail_call -> Core_name.supply -> Core_check.t -> (Ssa_ir.program, not_compiled) result
