(** The readable listing of a build: the
    program with its slots, each function's instructions with their PCs,
    code units and source chains, the placement report (each allocation
    site's destination and size, each closure site's kind, by PC), the
    size report, and, where calls may be given copies of their callees,
    what that pass did.  Text for a reader, not an interface: no tool reads it
    back. *)

(** What the pass that copies functions for calls did, and, where the
    build with those copies was refused and the one listed keeps every
    call, the diagnostics of the refusal; else none. *)
type inlining = { report : Inlining.report; copies_refused : string list }

(** [text inlining checked emitted sections] is the listing of the slot
    assignment [checked], the functions emission made of it, in their
    order, with the duplicate function bytes, and the [sections] written of those functions, and
    last [inlining], where the pass ran.  The
    same arguments give the same text.

    @raise Internal_error.Stop when the emitted code does not decode, or an
    instruction has no origin or an origin no instruction: defects of the
    compiler. *)
val text : inlining option -> Slots_check.t -> Emit.program -> Code_sections.t -> string
