(** Eval: the reference evaluator (design 8, "Reference evaluator"), the
    oracle the compiled program is tested against.  It runs the typed tree
    of a program that typing and the match check have accepted, by design
    4's dynamic rules: call by value, operands and fields left to right, a
    match subject evaluated once and its first matching rule taken, and
    integers exact with the width of their type applied to every result
    (Integer_arithmetic).  It has no resource limits (design 5).

    What it does not run yet it refuses by name ([Unsupported]) when
    evaluation reaches it, and never answers instead: a float operation
    and a function value inside a tuple, record, list or constructor (the plan's
    first-order code; tracker [eval_first_order_reading]).  A branch not taken refuses nothing.

    Its own nesting is bounded: [max_depth] evaluations may be open at
    once, so a deep recursion in the program stops with [Too_deep] instead
    of exhausting the host stack.  An expression in tail position, as SML
    has it (the body of a function, of [let] and of a [case] rule, a branch
    of [if], the right operand of [andalso] and [orelse], the last
    expression of a sequence), opens no new evaluation, so a loop written
    as tail recursion runs in constant depth however long it runs. *)

(** How many evaluations may be open at once. *)
val max_depth : int

type unsupported = Eval_types.unsupported

type stop = Eval_types.stop

type stopped = Eval_types.stopped

type binding = Eval_types.binding

type outcome = Eval_types.outcome

(** [program typed] evaluates the top-level declarations of [typed] in
    source order, each seeing the values of those before it, and stops at
    the first stop.  The Basis is code of the program like any other: its
    declarations come first, and the bindings answered include its. *)
val program : Typed_tree.program -> outcome

(** [describe_stop stopped] is one line that says why and where evaluation
    stopped: printable ASCII, without a newline. *)
val describe_stop : stopped -> string
