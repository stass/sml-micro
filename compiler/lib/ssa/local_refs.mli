(** Local_refs: the refs that never leave their function, as plain values.

    A ref that its function only reads and writes has no use for an object:
    each read gives the value last written, which the SSA form names.  This
    pass takes the refs whose every use is a read or a write of them, puts
    the value written last in place of each read, passes it as a parameter
    where paths that wrote different values join, and leaves out the ref, its
    reads and its writes.

    Four kinds of ref keep their object: one that is used in any other way,
    since whoever is handed it can read and write it; one that the program
    places in a region, since it takes some of the region's limit, which
    decides whether a later allocation there faults; one that is written
    while a region is open that was not open where the ref was made, since an
    exit passes only what its region block gives and so cannot carry the
    value written out; and one with a read that an exit passes, since no pass
    changes what an exit passes. *)

type switch =
  | Hold_values  (** a ref that never leaves its function is a value *)
  | Keep_refs  (** every ref is an object *)

(** [program switch names checked]: [checked] with its local refs as values,
    checked again; the values that joins pass are named from [names]. *)
val program :
  switch -> Core_name.supply -> Ssa_check.t -> (Ssa_check.t, Ssa_check.failure) result
