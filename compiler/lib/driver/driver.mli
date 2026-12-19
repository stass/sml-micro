(** Driver: one program from its source text to the function table and
    the code section of its image, and the image around them (design 8,
    "Pipeline"), the stages in their one order, each refusal as its
    diagnostic.  The caller reads the source and writes the image; the driver does no
    I/O. *)

(** Why no sections: the program is refused, with the diagnostics of the
    stage that refused it, at least one, in source order (the match check
    gives one for each match the program gets wrong, up to
    Match_check.max_refusals and a last one if it stops there; every
    other stage one); or a check of the compiler's own output failed, a
    defect of the compiler rather than of the program.  Each text is one
    line without a newline, naming a place only through [Span.describe]. *)
type refusal = Refused of string list | Internal of string

(** The longest source path [program] takes, in bytes.  The path is the
    user's text, which every diagnostic copies escaped (Span.describe), so
    a bound on it bounds each diagnostic, and with the bound on their
    count, all of them. *)
val max_path_bytes : int

(** The name of the app's entry: a top-level [fun main ()] of type
    [unit -> t] (design 8, "Monomorphization"), until a manifest names an
    app's entries (tracker [interim_unit_entry]). *)
val entry : Ast.long_name

(** A compiled program: its sections, and what its listing is made of. *)
type t

(** [program search ~path text] is the program [text] spells, compiled
    after the Basis with [entry] as its one entry, or its refusal.
    [search] is how a switch that compares decides: [Search_tree], the
    compiler's choice, or its off switch [Compare_chain], which the
    differential test also runs.  [path] names the file in every
    diagnostic.  [text] and [path] are untrusted: any strings get an
    answer.  The same arguments give the same bytes. *)
val program :
  Emit.switch_search -> path:string -> string -> (t, refusal) result

(** [sections t] is the function table and the code section of [t]. *)
val sections : t -> Code_sections.t

(** [shapes t] is the shape section of [t]: the shapes of the objects its
    code creates and reads, empty when it names none. *)
val shapes : t -> Shape_section.t

(** [constants t] is the constant section of [t]: its constant objects,
    empty when it has none. *)
val constants : t -> string

(** [image t] is the image of [t]: its sections in their container
    (Container.write), the bytes [smlmc build] writes. *)
val image : t -> (string, refusal) result

(** [listing t] is the listing of [t] (Listing), its text made only when
    asked for; or [Internal] when a
    check of the listing finds the compiler's output inconsistent.  The
    same [t] gives the same text, and making it changes no byte of
    [sections t]. *)
val listing : t -> (string, refusal) result
