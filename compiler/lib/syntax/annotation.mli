(** The effect annotations of SMLMicro (design 4, "Effect annotations").

    An annotation is [@] written directly before one of these names, and
    the names are reserved words.  The set is closed: SML has no
    annotation syntax, and every other [@] is list append. *)

type t =
  | Noheap  (** [@noheap]: no collected allocation *)
  | Noalloc  (** [@noalloc]: no allocation of any kind *)
  | Nosuspend  (** [@nosuspend]: no [receive] *)

(** [name annotation] is the reserved word, such as ["noheap"]. *)
val name : t -> string

(** [spelling annotation] is the annotation as written, such as
    ["@noheap"]. *)
val spelling : t -> string

(** [of_name word] is the annotation whose reserved word is [word], if
    there is one. *)
val of_name : string -> t option

(** Every annotation, in the order of the type. *)
val all : t list
