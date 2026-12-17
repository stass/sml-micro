(** Decide: the decisions typing finishes when a top-level declaration
    closes (design 8, step 2), written into its tree.  Infer builds the
    tree of a top-level declaration with each primitive as its name
    refers to it; once the declaration has closed, every overloaded
    variable in it is fixed, and [dec] gives the tree every later stage
    reads, each primitive at the type of its use (Primitive.resolve). *)

(** [dec typed] is [typed], a top-level declaration whose close has
    run, with every decision made. *)
val dec : Primitive.reference Typed_tree.dec_of -> Typed_tree.dec
