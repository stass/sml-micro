(** Driver: one program from its source text to the function table and
    the code section of its image (design 8, "Pipeline"), the
    stages in their one order, each refusal as its diagnostic.  The
    caller reads the source and writes the sections; the driver does no
    I/O. *)

(** Why no sections: the program is refused, with the diagnostic of the
    stage that refused it; or a check of the compiler's own output failed,
    a defect of the compiler rather than of the program.  Each text is one
    line without a newline, naming a place only through [Span.describe]. *)
type refusal = Refused of string | Internal of string

(** The longest source path [program] takes, in bytes.  The path is the
    user's text, which every diagnostic copies escaped (Span.describe), so
    a bound on it bounds each diagnostic. *)
val max_path_bytes : int

(** The name of the app's entry: a top-level [fun main ()] of type
    [unit -> t] (design 8, "Monomorphization"), until a manifest names an
    app's entries (tracker [interim_unit_entry]). *)
val entry : Ast.long_name

(** [program ~path text] is the sections of the program [text] spells,
    after the Basis, with [entry] as its one entry, or the first refusal.
    [path] names the file in every diagnostic.  [text] and [path] are
    untrusted: any strings get an answer.  The same strings give the same
    bytes. *)
val program : path:string -> string -> (Code_sections.t, refusal) result
