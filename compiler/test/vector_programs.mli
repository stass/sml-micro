(** Vector_programs: programs over the functions of the Basis that build a
    vector or an array from the elements of others or walk one, each with the
    type of its answer, for the differential test. *)

type program = { name : string; answer : Program_gen.ty; text : string }

(** [Vector.concat] over no part, one part, empty parts among full ones, one
    vector twice and many short parts, for every way the elements are held:
    each integer width, both floats, characters, truth values, references,
    records, texts, vectors and elements of no word; and the copies, folds
    and orders of vectors and arrays, with callbacks that write or fault. *)
val programs : program list

(** Concatenations longer than the largest vector of their element, which the
    runtime alone refuses, one with lengths that together leave [int]. *)
val past_the_limit : (string * string) list

(** A program that joins a list of vectors made as it runs, the last element
    of the last one 5, and allocates no other vector or array. *)
val moved_parts : string

(** [concatenation ~times ~parts ~elements]: a program that makes [parts]
    vectors of [elements] integers and joins them [times] times over. *)
val concatenation : times:int -> parts:int -> elements:int -> string
