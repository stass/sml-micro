(** Dead_values: what gives only values that nothing reads, left out.

    A block parameter that is dead goes with the arguments passed to it, so
    passing a value there is no use of it: a loop's that is only passed back
    to itself is one.  A read of a ref goes, which has no effect and no
    fault, and so does an object built in the heap, which no program can see
    missing.  What such a value alone is read from or built of goes with it.
    An object built in a region stays, since it takes some of the region's
    memory. *)

(** [left_out blocks] are a function's [blocks], by label, without those.
    Pure. *)
val left_out : Ssa_ir.block array -> Ssa_ir.block array

(** The value that an instruction builds in the heap, its constructor and the
    payload, where the instruction is a construction placed there. *)
val built_in_heap :
  Ssa_ir.instruction ->
  (Core_name.var * Core_ir.constructor * Core_ir.operand list) option
