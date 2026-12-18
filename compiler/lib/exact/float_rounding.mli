(** Float_rounding: exact numbers into and out of the float formats
    (design 4, "Floating point").  A number goes in by rounding once, to
    nearest with ties to even, directly into its format; a float comes out
    as the exact integer its named rounding gives.  No OCaml [float]
    stands between, so no step rounds twice: an [i64] reaches [f32]
    without passing through binary64.  Callers: Float_literal, for a
    literal's decimal, and the evaluator, for the conversions between
    floats and integers. *)

(** [round format ~negative numerator denominator] is the number
    [numerator / denominator], given with a non-negative [numerator] and a
    positive [denominator], with the sign [negative], rounded into
    [format]: [Some pattern], or [None] when it rounds to an infinity.
    Zero is the zero of that sign; a magnitude of at most half the
    format's least subnormal rounds to it. *)
val round :
  Float_pattern.format ->
  negative:bool ->
  Exact.t ->
  Exact.t ->
  Float_pattern.t option

(** [of_integer format n] is [n] rounded into [format], an infinity of
    its sign where it overflows; zero is positive zero. *)
val of_integer : Float_pattern.format -> Exact.t -> Float_pattern.t

(** The roundings a conversion to an integer names: SML's [floor], [ceil],
    [trunc] and [round], the last to nearest with ties to even. *)
type rounding = Floor | Ceiling | Truncate | Nearest

(** The SML function that names [rounding]: [floor], [ceil], [trunc] or
    [round]. *)
val name : rounding -> string

(** [to_integer rounding pattern] is the integer [rounding] gives for the
    number [pattern] holds, exactly; [None] for a NaN or an infinity.
    Both zeros give 0. *)
val to_integer : rounding -> Float_pattern.t -> Exact.t option
