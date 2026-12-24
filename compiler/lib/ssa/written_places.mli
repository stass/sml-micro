(** Written_places: which places of refs, arrays and flat refs code may write,
    so a pass knows which values read from them earlier are still there.

    A place is a leaf of the refs of one class (Separate_objects), the elements
    of the arrays of one, or a flat ref, by its field, of the objects of one: a
    write through a reference may be a write of any object of its class and
    of no other.  Nothing else changes a place: a send copies the message it is
    given, and a collection moves no value into another place. *)

type t

val none : t

val union : t -> t -> t

(** The places each function of a program may write, itself or through what it
    calls, and the classes of the program's values. *)
type functions

(** [of_program switch program]: the least sets that hold every write of each
    function and those of each function it calls by name; a call through a
    function value may write every place. *)
val of_program : Separate_objects.switch -> Ssa_ir.program -> functions

(** [of_operation functions operation]: what [operation] may write, a
    called function's writes among them. *)
val of_operation : functions -> Ssa_ir.operation -> t

(** [holds functions places read]: whether [places] hold what [read] reads, a
    read of a ref's leaf or of an array's element; false for any other
    computation. *)
val holds : functions -> t -> Core_ir.computation -> bool

(** [holds_flat functions places subject constructor field]: whether [places]
    hold the flat ref at [field] of [subject], which [constructor] built. *)
val holds_flat : functions -> t -> Core_name.var -> Core_ir.constructor -> int -> bool

(** [like functions ~model var]: [var], a name that a pass makes, may be the
    objects that [model] may be. *)
val like : functions -> model:Core_name.var -> Core_name.var -> unit
