(** Leaf_uses: every leaf type a core program names, each with a source
    position that uses it, for the checks that judge types wherever the
    program names them (design 8, "Lowering": the element bound).

    A program names a leaf type in a constructor's payload, at its
    datatype's declaration; in a function's results, at the function's
    declaration; in the type of each variable, at its definition (a
    parameter, a binding's leaf, a pattern's, a join point's parameter or
    a case's field); and in the type an operation or a conversion is at,
    at its binding.  A constant names only datatype and scalar types,
    which a payload or a variable names too, so it adds none.  Leaves
    held by a ref, an array or a vector are not visited apart from the
    leaf that holds them. *)

(** [iter program visit] calls [visit leaf span] for each leaf type
    [program] names, in the order of its datatypes, then of its functions
    and of their bodies. *)
val iter : Core_ir.program -> (Core_type.leaf -> Span.t -> unit) -> unit
