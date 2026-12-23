(** App_gen: random messages over one shape of program (App_programs.echoes):
    a type of the kinds a message may have, nested, with its datatypes, and
    values of it.  A type past a bound of a message is among them, and a
    value past the message limit too. *)

val generate : Random.State.t -> string -> App_programs.t
