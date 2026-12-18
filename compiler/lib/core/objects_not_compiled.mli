(** Objects_not_compiled: the refusal of every ref, array and vector
    type a core program names, at a position that uses it (Leaf_uses).
    The core program carries these types so that Call_limits judges their
    elements, but no stage after it compiles a value of one yet, so the
    driver runs this check right after Call_limits and nothing on an
    object is miscompiled.  A stopgap: it goes when the operations on
    objects compile (tracker [objects_not_compiled_stopgap]). *)

(** The refusal, without its span. *)
val message : string

(** [check checked] is the first position, in the order of Leaf_uses, of
    a ref, array or vector type of [checked], or [Ok ()] if it names
    none. *)
val check : Core_check.t -> (unit, Span.t) result
