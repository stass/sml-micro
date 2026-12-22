(** Body_only_check: the Basis build's check that no name the Basis
    leaves visible reaches a body-only primitive (Primitive.body_only)
    except through a primitive with a body: the builders of arrays and
    vectors, and the concatenations of byte strings.

    From each value the environment the Basis leaves holds, the check
    follows every use of a top-level binder of the Basis to that binder's
    definition, a [fun]'s clauses or a [val]'s expression, and every
    nested declaration with it.  A use of a body-only primitive on such a
    path fails the check.  A use of any other primitive ends the path: a
    primitive reaches its body through monomorphization alone, never through
    the Basis's source, so a body is walked only if a
    visible name reaches its binder directly, which then fails the check
    as any other path does.  So an app, which can name only what that
    environment holds, reaches a body-only primitive by no path but a
    primitive with a body.

    A failure is a defect of the compiler's own Basis, never of a
    program: an internal error (Internal_error) that names the path from
    the visible name to the primitive. *)

(** [check basis leaves] walks the Basis's items [basis] from every value
    [leaves], the environment they leave, binds; it returns [()] or stops
    with the internal error. *)
val check : Typed_tree.program -> Env.binding list -> unit
