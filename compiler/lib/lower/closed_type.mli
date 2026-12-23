(** Closed_type: a type with no type variable, as the source has it, its seals
    and labels included: what a message type is settled to.  Leaves do not tell
    [bytes] from [bits], nor [int] from [{a : int}]; a closed type does. *)

type t

(** [unit]: what stands for a variable that no use fixes. *)
val unit : t

(** [close ~limit variable ty] is [ty] with [variable v] in the place of each
    variable [v] it has, or [None] where that has more than [limit] nodes
    written out, at which the walk stops. *)
val close : limit:int -> (Types.variable -> t) -> Types.t -> t option

val ty : t -> Types.t

(** The nodes of the type as it is written out. *)
val nodes : t -> int

(** A total order that tells two types apart by their type constructors, a seal
    being one, and by their labels, but not by the marks of a function type:
    a message holds none, and in the argument of an address they change nothing
    that is sent. *)
val compare : t -> t -> int

(** The type as diagnostics write it. *)
val text : t -> string
