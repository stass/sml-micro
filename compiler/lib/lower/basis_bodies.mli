(** Basis_bodies: the body of each primitive that lowering compiles as
    Basis code (Primitive_lowering.Body), resolved once in the Basis's
    source, and the Basis build's check that the body is the one function
    of its name there, at the primitive's type scheme.

    A body is the function that a [fun] of the name lowering's fact gives
    declares in the Basis's source, at top level, in a structure or in a
    [local].  Its type scheme must be the primitive's
    (Initial.primitive_scheme, or Initial.text_comparison_scheme for an
    operator on texts), its variables renamed, so a use of the
    primitive at a type is a use of the body at that type.  A body
    declared twice or of another scheme fails [resolve]; a primitive
    whose body the Basis does not declare fails at its first use, so that
    a test elaborated without the Basis, which names no primitive, needs
    none.  Each failure is a defect of the compiler's own Basis, never of
    a program: an internal error (Internal_error) that names the
    primitive. *)

type t

(** [resolve basis] is the body of every such primitive among the
    Basis's items [basis], or stops with the internal error. *)
val resolve : Typed_tree.program -> t

(** [body t primitive] is the binder of [primitive]'s body, if lowering
    compiles it as one; the internal error if the Basis declares none. *)
val body : t -> Primitive.t -> Value_var.t option
