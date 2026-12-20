(** Value_var: the identity of a value binder.  Every binding of a value
    name in a program (a pattern variable, a function of a [fun] group)
    gets its own, and every use of the name refers to the binder's. *)

type t

(** A source of binders whose identities differ from each other. *)
type supply

val supply : unit -> supply

(** [fresh supply name span] is a new binder for the source name [name],
    bound at [span].  The name is source text: it is kept for listings,
    never shown in a diagnostic. *)
val fresh : supply -> string -> Span.t -> t

(** [as_specified binder]: [binder] as a client of an opaque signature names
    it, where the binder is a function declared with [fun] and the
    signature specifies it: the same binder to [equal] and [compare], whose
    calls read the specification as their contract.  Only the matching of
    a structure with its signature makes one.  [specification] is the
    type the signature specifies. *)
val as_specified : t -> specification:Types.t -> t

(** [specified binder]: [binder] was made by [as_specified]. *)
val specified : t -> bool

(** [specification binder]: the type the signature specifies, if [binder]
    was made by [as_specified]. *)
val specification : t -> Types.t option

(** [equal] and [compare] read the identity alone, so a binder and the
    same binder [as_specified] are one. *)
val equal : t -> t -> bool

val compare : t -> t -> int

val name : t -> string

(** Where the binder is bound. *)
val span : t -> Span.t
