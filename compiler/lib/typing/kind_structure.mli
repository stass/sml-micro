(** Kind_structure: the structure that a program, or the Basis for a kind of its
    own, uses a kind of device by, made of its declaration as a declaration of the language, which typing then reads
    as one of the Basis.

    It binds the type of the devices of each kind under the kind's name; each
    operation as a function; and beside an operation that can fail a structure
    of its name, the first letter in upper case, with the type [error] and its
    cases in the order of their numbers.  The error of a fill has one parameter,
    the error of its callback, which its case [Callback] carries. *)

(** The name of the structure of primitives that the declaration names, which no
    program can write: Initial.kinds_primitives binds it. *)
val primitives : string

(** The case that every fill has beside the declared ones. *)
val callback_case : string

val declaration : Device_kind.structure -> Ast.dec
