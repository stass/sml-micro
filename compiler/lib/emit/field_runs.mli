(** Neighboring field steps moved together. *)

(** [together instructions] is [instructions], which run one after another
    with nothing jumping between them, each with what the caller keeps of it,
    where the LDF, or the STF, that stand side by side on one reference in one
    slot under one shape move neighboring words between neighboring slots by
    LDF2, LDF3, STF2 or STF3.  Both leave the same words in the same slots and
    objects.  A step made of several keeps what the caller gave with the first
    of its run. *)
val together : ('a * Instruction.t) list -> ('a * Instruction.t) list
