(** Decide: the decisions typing finishes when a top-level declaration
    closes (design 8, step 2), written into its tree.  Infer builds the
    tree of a top-level declaration with each primitive as its name
    refers to it and each literal as written; once the declaration's
    overloads have settled (Types.settle_pending), every overloaded
    variable in it is fixed, and [dec] gives the tree every later stage
    reads: each primitive at the type of its use (Primitive.resolve), each
    literal its value at its type, converted here once. *)

(** [dec typed] is [typed], a top-level declaration whose overloads have
    settled, with every decision made; or a literal its type refuses (the
    first the walk meets, which is not always the first in source order:
    tracker typing_resolves_once): an integer or word literal outside its
    type's range, or a float literal that rounds to an infinity. *)
val dec :
  (Primitive.reference, Ast.literal) Typed_tree.dec_of ->
  (Typed_tree.dec, Type_error.t) result
