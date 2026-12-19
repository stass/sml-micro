(** Unguarded: the type variables that annotations name in a value
    declaration outside the value declarations nested in it.  SML binds
    such a type variable at the outermost [val] or [fun] in which it occurs
    so; a declaration inside a [let] guards the type variables in it: a
    [val] or [fun] binds its own, and a type declaration names only its
    parameters. *)

(** Each type variable, by its name without the quote, with the span of
    its first occurrence, in order of first occurrence. *)
type t = (string * Span.t) list

(** [pat p] is the type variables the annotations of [p] name. *)
val pat : Ast.pat -> t

(** [exp e] is those [e] names unguarded. *)
val exp : Ast.exp -> t

(** [ty t] is those the type expression [t] names. *)
val ty : Ast.ty -> t

(** [union parts] is the type variables of all [parts], in order of first
    occurrence. *)
val union : t list -> t
