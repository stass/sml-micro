(** Decide: the decisions typing finishes when a top-level declaration
    closes (design 8, step 2), written into its tree.  Infer builds the
    tree of a top-level declaration with each primitive as its name
    refers to it, each literal as written and each field by its label;
    once the declaration's overloads and record types have settled
    (Types.settle_pending), every overloaded variable in it is fixed and
    every record type it selects from is known, and [dec] gives the tree
    every later stage reads: each primitive at the type of its use
    (Primitive.resolve), each literal its value at its type, converted
    here once, and each field its position in its record type. *)

(** [dec typed] is [typed], a top-level declaration whose overloads have
    settled, with every decision made; or the first literal in source
    order its type refuses: an integer or word literal outside its type's
    range, or a float literal that rounds to an infinity. *)
val dec :
  (Primitive.reference, Ast.literal, Ast.label) Typed_tree.dec_of ->
  (Typed_tree.dec, Type_error.t) result
