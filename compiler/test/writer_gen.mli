(** Writer_gen: random programs that append builds to a writer, each a [main]
    as {!Writer_programs} has it: the writer it is lent in, an [int] out, which
    tells the outcomes of its appends apart. *)

(** [program random] is the text of one program: up to four appends in
    a row or in a loop, of integer fields of every width behind any bit,
    both byte orders, views, zeros counted by the program, operands
    that append to the same writer themselves, and now and then a value that
    does not fit its field or a length of no whole byte.  An append takes at
    most 80 bytes. *)
val program : Random.State.t -> string
