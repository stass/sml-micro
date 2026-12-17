(** Float_arithmetic: the float operations of design 4 ("Floating point")
    on a float's bit pattern, the one definition of them that the
    evaluator uses and constant folding is to share (design 8, "Reference
    evaluator").  The result of each depends on the operands' patterns
    alone.

    Design 9's two kinds of operation are kept apart here.  An arithmetic
    step ([arithmetic]) rounds once, to nearest with ties to even, into
    its format, and every NaN it gives is [canonical_nan].  A sign
    operation ([negate], [absolute]) acts on the sign bit of the pattern
    alone, so it keeps a NaN's payload, a signaling NaN's included.  An
    ordering ([holds], [equal]) produces no float.  A conversion between
    the formats ([convert]) is an arithmetic step.

    Each operation takes the format typing gave it; an operand of the
    other format, which typing never admits, is an internal error. *)

(** [canonical_nan format] is the NaN every arithmetic step of [format]
    gives: quiet, positive, no payload; the patterns [spec/isa] states,
    read from the generated table [Isa]. *)
val canonical_nan : Float_pattern.format -> Float_pattern.t

(** [arithmetic format operation a b] is [a + b], [a - b], [a * b] or
    [a / b] at [format]: IEEE 754's correctly rounded result, an infinity
    where it overflows or for a nonzero dividend over a zero,
    [canonical_nan] where it is a NaN.  [div] and [mod], which typing
    admits on integers only, are an internal error. *)
val arithmetic :
  Float_pattern.format ->
  Infix.arithmetic ->
  Float_pattern.t ->
  Float_pattern.t ->
  Float_pattern.t

(** [negate format a] is [~a]: the pattern with its sign bit flipped. *)
val negate : Float_pattern.format -> Float_pattern.t -> Float_pattern.t

(** [absolute format a] is [abs a]: the pattern with its sign bit
    cleared. *)
val absolute : Float_pattern.format -> Float_pattern.t -> Float_pattern.t

(** [holds format ordering a b] compares as IEEE 754 does: false when
    either operand is a NaN, and the two zeros are equal, so [~0.0 < 0.0]
    is false and [~0.0 <= 0.0] true. *)
val holds :
  Float_pattern.format ->
  Infix.ordering ->
  Float_pattern.t ->
  Float_pattern.t ->
  bool

(** [equal format a b] is IEEE 754's equality, [Real.==]: false when
    either operand is a NaN, so a NaN is unequal to itself, and true for
    the two zeros. *)
val equal : Float_pattern.format -> Float_pattern.t -> Float_pattern.t -> bool

(** [convert ~from ~into a] is [a], of format [from], in format [into]:
    an arithmetic step, so [F32] to [F64] is exact, [F64] to [F32] rounds
    once and gives an infinity exactly where the rounded value overflows,
    and every NaN becomes [canonical_nan into]. *)
val convert :
  from:Float_pattern.format ->
  into:Float_pattern.format ->
  Float_pattern.t ->
  Float_pattern.t
