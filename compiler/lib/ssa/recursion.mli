(** Recursion: the calls that may run the function that makes them again,
    while its activation waits.  A slot that such a call keeps is kept once
    for each activation, so it takes from the depth a program can reach. *)

type t

val of_functions : Ssa_ir.func list -> t

(** [comes_back t caller instruction]: whether [instruction], of [caller],
    makes such a call.  A call through a value may run any function. *)
val comes_back : t -> Core_name.func -> Ssa_ir.instruction -> bool

(** [called_values func] is the function values that the calls of [func] go
    through, tail calls among them. *)
val called_values : Ssa_ir.func -> Core_ir.operand list
