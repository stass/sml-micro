(** Write_back: the evaluator's values written back into the typed tree
    (design 8, "Top-level values"), the tree monomorphization and lowering
    take.

    Each use of a top-level binder whose value the evaluator computed as a
    primitive becomes that primitive ([Typed_tree.Operation]) at the type
    and span of the use, so [U8.toInt x] is the primitive applied
    (design 8, "How the Basis names a primitive").  Every other value
    stays a use of its binder, which lowering reads as the evaluator's
    constants (tracker [lowering_value_constants_stopgap]). *)

(** [program bindings typed] is [typed] with the values of [bindings],
    Eval's answer for [typed], written back. *)
val program : Eval.binding list -> Typed_tree.program -> Typed_tree.program
