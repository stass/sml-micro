(** Type_gen: random programs of message types, for the sendable check. *)

(** [program state] is the text of a program of a few datatypes, each built
    from numbers, byte strings, texts, vectors, options, tuples, records and
    the datatypes before it, with one function for each datatype and for a
    few types of other forms, which takes a message of that type.  A type
    may be past a bound of a message, and holds nothing else that a message
    cannot. *)
val program : Random.State.t -> string
