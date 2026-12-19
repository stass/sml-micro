(** Function_values_not_compiled: the refusal of every function type a
    core program names, alone or held by another type, at a position that
    uses it (Leaf_uses).  The core program carries function types so that
    Call_limits judges them and the core validator checks a function
    value's captures and calls, but no stage after it compiles a function
    value yet, so the driver runs this check right after Call_limits,
    before the conversion to SSA, and no function value is miscompiled.
    A stopgap: it goes when function values compile past the conversion
    to SSA. *)

(** The refusal, without its span. *)
val message : string

(** [check checked] is the first position, in the order of Leaf_uses, of
    a function type of [checked], alone or held by another type, or
    [Ok ()] if it names none. *)
val check : Core_check.t -> (unit, Span.t) result
