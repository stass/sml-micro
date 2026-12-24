(** The addition of a constant to a field, in one step. *)

(** [together instructions] is [instructions], which run one after another
    with nothing jumping between them, each with what the caller keeps of it,
    where an LDF, the ADDOI of a constant of one byte to its value and the STF
    of the sum to the same field, all in one slot, are one ADDOF.  Both leave
    the same words in the same slots and objects, and fault alike.  The step
    keeps what the caller gave with the addition, the only one of the three
    that faults in a program that a compiler wrote. *)
val together : ('a * Instruction.t) list -> ('a * Instruction.t) list
