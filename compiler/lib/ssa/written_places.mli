(** Written_places: which places of refs and arrays code may write, so a pass
    knows which values read from them earlier are still there.

    A place is a leaf of the refs of one type, or the elements of the arrays
    of one type: two objects of different types are never one object, and a
    ref and an array never are.  A write through one reference may be a write
    of any object of its type.  Nothing else changes a place: a send copies
    the message it is given, and a collection moves no value into another
    place. *)

type t

val none : t

val union : t -> t -> t

(** [holds places read]: whether [places] hold what [read] reads, a read of
    a ref's leaf or of an array's element; false for any other
    computation. *)
val holds : t -> Core_ir.computation -> bool

(** The places each function of a program may write, itself or through what it
    calls. *)
type functions

(** [of_program program]: the least sets that hold every write of each
    function and those of each function it calls by name; a call through a
    function value may write every place. *)
val of_program : Ssa_ir.program -> functions

(** [of_operation functions operation]: what [operation] may write, a
    called function's writes among them. *)
val of_operation : functions -> Ssa_ir.operation -> t
