(** Exact: the integers of mathematics, of any size, as the reference
    evaluator computes with them (design 8, "Reference evaluator").  An
    operation here never wraps or overflows; the width of an SMLMicro
    integer type is applied afterwards, by Integer_arithmetic. *)

type t

val zero : t

(** [of_int n] is the integer [n]. *)
val of_int : int -> t

(** [of_unsigned_int64 bits] is [bits] read as an unsigned 64-bit number,
    0 to [2^64 - 1], as Ast's literal magnitudes and Types' range limits
    are written. *)
val of_unsigned_int64 : Int64.t -> t

val negate : t -> t

val add : t -> t -> t

val subtract : t -> t -> t

val multiply : t -> t -> t

(** [floor_divide a b] is the quotient of [a] by [b] rounded toward
    negative infinity, and [floor_modulo a b] the remainder that goes with
    it, which has the sign of [b]: [a = b * floor_divide a b + floor_modulo a
    b].  Each is [None] when [b] is zero. *)
val floor_divide : t -> t -> t option

val floor_modulo : t -> t -> t option

(** [shift_left n count] is [n * 2^count], for [count >= 0]. *)
val shift_left : t -> int -> t

(** [bit_length n] is the number of bits of [|n|] up to its highest 1 bit:
    0 for zero, 1 for 1, 4 for [~8]. *)
val bit_length : t -> int

val compare : t -> t -> int

val equal : t -> t -> bool

(** [to_string n] is [n] in decimal, with SML's [~] before a negative
    number: [~42]. *)
val to_string : t -> string

(** [to_small_int n] is [n] as an OCaml [int] when its magnitude is below
    [2^48], else [None]: a character's ordinal, a shift count below a
    width. *)
val to_small_int : t -> int option

(** [low_bits n] is the low 64 bits of [n] in two's complement: [n]
    modulo [2^64], read as the bits of an [Int64]. *)
val low_bits : t -> Int64.t
