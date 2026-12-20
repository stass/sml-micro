(** The readable listing of a build: the
    program with its slots, each function's instructions with their PCs,
    code units and source chains, the placement report (each allocation
    site's destination and size, each closure site's kind, by PC), and the
    size report.  Text for a reader, not an interface: no tool reads it
    back. *)

(** [text checked emitted sections] is the listing of the slot
    assignment [checked], the functions emission made of it, in their
    order, with the duplicate function bytes, and the [sections] written of those functions.  The
    same arguments give the same text.

    @raise Internal_error.Stop when the emitted code does not decode, or an
    instruction has no origin or an origin no instruction: defects of the
    compiler. *)
val text : Slots_check.t -> Emit.program -> Code_sections.t -> string
