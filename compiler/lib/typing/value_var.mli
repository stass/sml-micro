(** Value_var: the identity of a value binder.  Every binding of a value
    name in a program (a pattern variable, a function of a [fun] group)
    gets its own, and every use of the name refers to the binder's. *)

type t

(** A source of binders whose identities differ from each other. *)
type supply

val supply : unit -> supply

(** [fresh supply name] is a new binder for the source name [name].  The
    name is source text: it is kept for listings, never shown in a
    diagnostic. *)
val fresh : supply -> string -> t

val equal : t -> t -> bool

val compare : t -> t -> int

val name : t -> string
