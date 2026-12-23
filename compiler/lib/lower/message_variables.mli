(** Message_variables: the type variables of a program that a message reaches.
    A variable is one when a message operation of its declaration sends a type
    that holds it, or when a use in its declaration, of a function or of a
    polymorphic value, gives a type that holds it to a variable that is one, or
    is of a top-level value that may send and has a type that holds it.
    An instance is settled by the closed type at such a variable and by the
    leaves at every other. *)

type t

(** [of_program ~max_nodes program]: [program] is the whole typed program, the
    Basis included.  A type of more than [max_nodes] nodes is not read: a use at
    one, or a message of one, counts as if it held every variable in scope. *)
val of_program : max_nodes:int -> Typed_tree.program -> t

(** [reaches t binder variable]: a message reaches [variable], one that the
    declaration of [binder] quantifies. *)
val reaches : t -> Value_var.t -> Types.variable -> bool
