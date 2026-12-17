(** Syntax trees without their spans, for comparing trees. *)

(** [program declarations] is [declarations] with every span replaced by
    the same fixed span. *)
val program : Ast.program -> Ast.program
