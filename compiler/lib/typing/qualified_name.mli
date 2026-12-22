(** The name of a declaration inside structures: the names of the
    structures around it, outermost first, then its own.  Names in one
    structure share that structure's name, so a name costs one cell
    whatever its depth and the length of its parts; its text is made
    where a message prints it ([spelled]).  Pure.  Callers: Infer, Types. *)

type t

(** The structure that holds every name: the program, or a signature's
    own specifications. *)
val root : t

val is_root : t -> bool

(** [inside outer name] is [name] declared in the structure [outer]. *)
val inside : t -> string -> t

(** [spelled t] is the parts of [t] joined by dots, as source writes it. *)
val spelled : t -> string
