(** Bit_string: a [bytes], [bits] or [string] value as the evaluator holds
    it, a run of bits of an immutable owner.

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

(** [of_text text] is the bytes of [text], which is the owner itself: no
    byte is copied, so the work is the same for every text. *)
val of_text : Source_text.t -> t

(** [to_text value] is the text whose bytes are those of [value], or [None]
    when [value] is not whole bytes of valid UTF-8. *)
val to_text : t -> Source_text.t option

(** [bytes value] is a copy of the bytes of [value].  [Invalid_argument]
    when it is not whole bytes. *)
val bytes : t -> string

(** The order of two values by their bytes, unsigned, and then by their
    sizes.  It reads no byte past the first that differs and copies none.
    [Invalid_argument] when either is not whole bytes. *)
val compare_bytes : t -> t -> int

(** The number of bits. *)
val length : t -> int

(** The owner of a value: the bytes it is a view of. *)
type owner

(** [owner value] and [at value]: the owner [value] is a view of, and the
    position of its first bit there.  Only the writing of a value as a
    constant reads them, to write each owner once, its views as offsets
    into it; no result of evaluation depends on them. *)
val owner : t -> owner

val at : t -> int

(** The number of bytes of an owner, and the bytes themselves. *)
val owner_size : owner -> int

val owner_bytes : owner -> string

(** Whether two owners are written as one constant: the texts of literals
    that hold the same bytes, wherever they stand and however often they
    were evaluated; any other owner only itself. *)
val same_owner : owner -> owner -> bool

(** A hash that agrees with [same_owner], of the same work for every
    owner. *)
val hash_owner : owner -> int

(** [bit value position] is the bit at [position], counted from the
    value's first bit: [0] or [1].  [Invalid_argument] outside the
    value. *)
val bit : t -> int -> int

(** [unsigned value ~at ~count] is the [count] bits of [value] from [at],
    most significant first, as an unsigned number.  [Invalid_argument]
    outside the value. *)
val unsigned : t -> at:int -> count:int -> Exact.t

(** [sub value ~at ~length] is the [length] bits of [value] from its bit
    [at], a view of the same owner.  [Invalid_argument] when they do not
    lie inside [value]. *)
val sub : t -> at:int -> length:int -> t
