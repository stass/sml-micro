(** The readable listing of a build: the
    program with its slots, each function's instructions with their PCs,
    bytes and source chains, the placement report (each allocation
    site's destination and size, each closure site's kind, by PC), the
    message descriptors, where there are any, the
    size report, where calls may be given copies of their callees, what that
    pass did, and, where functions may be given as code, the instances that
    makes.  Text for a reader, not an interface: no tool reads it
    back. *)

(** The choices that the program as written has no part in: what the pass that
    copies functions for calls did, where it ran; and the instances of the
    program with functions as code, as Mono.describe writes them, where one
    was made.  [in_guards] is what it did once match compilation had put the
    guards in place, in the build listed.  [refused] is the diagnostics of the
    builds these describe, each once, where all were refused and the one listed is of the
    program as written with every call kept; else none. *)
type choices = {
  report : Inlining.report option;
  in_guards : Inlining.report;
  instances : string option;
  refused : string list;
}

(** [text choices checked emitted sections ~messages] is the listing of the slot
    assignment [checked], the functions emission made of it, in their order,
    with the duplicate function bytes, [messages], what the listing says of the
    program's message descriptors (Message_listing), the [sections] written of
    those functions, and last [choices].  The
    same arguments give the same text.

    @raise Internal_error.Stop when the emitted code does not decode, or an
    instruction has no origin or an origin no instruction: defects of the
    compiler. *)
val text :
  choices ->
  Slots_check.t ->
  Emit.program ->
  Code_sections.t ->
  messages:string ->
  services:string list ->
  string
