(** Locality_diagnostic: the findings of Locality_check as diagnostics for
    the programmer.  Each is placed at the operation that retains a value
    (the object, closure, call or write that keeps it, the region block
    whose result borrows from its region, the function held to a type it
    breaks) and names the value by where it is defined, the origin it
    borrows from, and where to copy it so that the program keeps no
    reference that outlives its origin.

    Every place a diagnostic names comes from the sources of the facts'
    symbols, which the walk that prints the rows records as it names them
    (Locality_facts.t), so the program is not walked again.  A place in
    the file the diagnostic stands in is its line and column; one in
    another file is Span.describe's, which escapes the file's name.  A
    diagnostic holds no name from the source: the core program names its
    temporaries too. *)

(** [diagnostics facts findings]: one diagnostic for each finding the
    checker reported on [facts.rows], as the span it stands at and its
    text without that span, ordered by where they stand, each once.
    Raises Internal_error when a finding names a symbol the facts give no
    source, which the rows of one walk never do. *)
val diagnostics : Locality_facts.t -> Locality_check.finding list -> (Span.t * string) list
