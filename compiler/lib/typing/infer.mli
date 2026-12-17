(** Infer: type inference for SMLMicro programs (design 4, "Static and
    dynamic rules"; design 8, step 2): Hindley-Milner with the value
    restriction and monomorphic recursion inside a recursive group, over
    the core forms of the syntax tree, giving the typed tree. *)

(** [program ast] is the typed tree of [ast], or the first type error in
    source order of declarations. *)
val program : Ast.program -> (Typed_tree.program, Type_error.t) result
