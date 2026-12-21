(** Arity_raising: each full application of a function that only builds a
    closure made one direct call of a clone of that closure's code.

    [fun add a = fn b => a + b] is a function [add] whose whole body is
    one [Fn] of the code of [fn b => ...], capturing [a].  Written
    [add 1 2], it is a plain [Call] of [add] whose answer is applied by a
    [Call_value] once: a closure built per call, then a call through it.
    Where the answer of such a call is used once, and that use is the
    callee of a [Call_value], the two become one plain [Call] of the
    clone, and the closure is not built.

    The clone of a code is direct code: the code's parameters, its own
    then its captured ones, its captures' records, its results, and a copy
    of its body with every variable new.  The call passes the value's
    arguments, then the [Fn]'s captures, each parameter of the function
    replaced by the argument the removed call gave it.  The removed call
    computed nothing but the closure, a heap object in no region, whose
    allocation is the one effect the pass may leave out, so making the rest
    of it later, where the value is applied, changes no other effect.  The clone of a code whose
    body is again one [Fn] is such a function too, so [f a b c] over two
    nested [fn]s becomes one call.

    The function and its code are left as they are, for the uses of the
    function as a value; a closure keeps the identity of its [fn].  A code
    is cloned at most once, only when a call is rewritten to call the
    clone, so the program grows by at most one copy of each closure code.

    A clone is a second place each function its body calls, at any depth,
    is entered from, so a function built in place, whose limits were
    never judged, can become a call of its own.  The output is judged
    whole by the functions over the limits of a call
    (Call_limits.over_limits); the codes whose clones reach one are not
    cloned and the pass is made again, until none is, or, with nothing
    left to decline, [p] is kept.  So the verdict on the limits of a call,
    taken before, is the only one. *)

(** The compiler's choice, [Raise], or the off switch, [Keep_arity], which
    leaves the program as it is. *)
type switch = Raise | Keep_arity

(** [program switch names layout p]: [p] with the full applications
    above rewritten, each clone made after the functions of [p], in the
    order the walk first calls it; new names from [names]; validated, or
    the first invariant it breaks, a compiler error.  The validation that
    judged the attempt kept is the one returned, so a caller validates
    nothing again; under [Keep_arity] it is [p]'s.  The clone's known
    captures are its code's: a call passes for each the value the removed
    call passed the function for it, which Known_closures already found to
    be a closure of that code.  Pure but for [names] and Core_check's
    count of validations. *)
val program :
  switch ->
  Core_name.supply ->
  Layout.t ->
  Core_ir.program ->
  (Core_check.t, Core_check.failure) result
