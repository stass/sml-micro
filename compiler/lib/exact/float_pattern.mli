(** Float_pattern: a float as its bit pattern and its format (design 4,
    "Floating point": a float is its bit pattern).  The evaluator holds
    every float as one, and the decimal conversion (Float_literal) makes
    them; no OCaml [float] stands between, so every pattern, a NaN's
    payload included, is kept as it is. *)

(** The two formats: [F32] is IEEE 754 binary32, [F64] binary64 (design 4,
    [real] and [f64]). *)
type format = F32 | F64

(** A pattern of its format's width: the bits of an [F32] are the low 32
    of the [Int64], the rest zero. *)
type t

(** [of_bits format bits] is the pattern [bits] of [format]; for [F32]
    only the low 32 bits are read. *)
val of_bits : format -> Int64.t -> t

val format : t -> format

(** [bits pattern] is the pattern as an unsigned number: below [2^32] for
    an [F32]. *)
val bits : t -> Int64.t

(** [width format] is 32 or 64. *)
val width : format -> int
