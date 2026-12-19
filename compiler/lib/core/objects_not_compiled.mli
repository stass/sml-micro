(** Objects_not_compiled: the refusal of every vector type a core program
    names, alone or held by a ref or an array, at a position that uses it
    (Leaf_uses).  The core program carries these types so that Call_limits
    judges their elements, but no stage after it compiles a vector yet, so
    the driver runs this check right after Call_limits and nothing on a
    vector is miscompiled.  A stopgap: it goes when the operations on
    vectors compile. *)

(** The refusal, without its span. *)
val message : string

(** [check checked] is the first position, in the order of Leaf_uses, of
    a vector type of [checked], alone or held by a ref or an array, or
    [Ok ()] if it names none. *)
val check : Core_check.t -> (unit, Span.t) result
