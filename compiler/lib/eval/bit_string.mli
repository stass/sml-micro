(** Bit_string: a [bytes] or [bits] value as the evaluator holds it, a run
    of bits of an immutable owner.

    A value is a view: an owner (a string of bytes), the position of the
    view's first bit in it and the number of bits.  Bits are numbered from
    bit 7 down to bit 0 of each byte, most significant first.  Cutting a
    field out of a value makes another view of the same owner and copies
    nothing.  Nothing read through this interface depends on where a view
    lies in its owner or on the owner's bits around it: positions count
    from the view's first bit.  Whether a value is [bytes] or [bits] is its
    type's, as for every value; a [bytes] value is one whose length and
    position are whole bytes. *)

type t

(** [view owner ~at ~length] is the [length] bits of [owner] from bit
    [at].  [Invalid_argument] when they do not lie inside [owner]. *)
val view : string -> at:int -> length:int -> t

(** [of_bytes owner] is all of [owner]. *)
val of_bytes : string -> t

(** The number of bits. *)
val length : t -> int

(** [owner value] and [at value]: the owner [value] is a view of, and the
    position of its first bit there.  Only the writing of a top-level
    value as a constant reads them, to write each owner once, its views
    as offsets into it; no result of evaluation depends on them. *)
val owner : t -> string

val at : t -> int

(** [bit value position] is the bit at [position], counted from the
    value's first bit: [0] or [1].  [Invalid_argument] outside the
    value. *)
val bit : t -> int -> int

(** [sub value ~at ~length] is the [length] bits of [value] from its bit
    [at], a view of the same owner.  [Invalid_argument] when they do not
    lie inside [value]. *)
val sub : t -> at:int -> length:int -> t
