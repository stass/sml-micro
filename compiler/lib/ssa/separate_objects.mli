(** Separate_objects: which refs, arrays and records of a program can never be
    one object, found once for the whole program.

    Two values of one type are one object only if both came from one
    allocation, over assignments, arguments, results and the places that they
    were stored in.  Each value has a class, and what flows into it has the
    same one, in either direction, so two values of different classes never
    refer to one object.  What a function value is called with and gives has
    one class for each type, since which function it is is not asked, and so
    has what enters a function that nothing calls by name.  Two refs that one
    line of the program makes, each time it runs, share a class.

    It takes a walk over the program, and as many steps more as there are
    classes to join. *)

type switch =
  | Tell_apart
  | By_type_alone  (** every two values of one type may be one object *)

type t

val of_program : switch -> Ssa_ir.program -> t

(** The number of the class of a value.  Constants share one, since nothing
    writes a constant object or what it holds. *)
val class_of : t -> Core_ir.operand -> int

(** [like t ~model var]: [var], a name that a pass makes, is of the class of
    [model]. *)
val like : t -> model:Core_name.var -> Core_name.var -> unit
