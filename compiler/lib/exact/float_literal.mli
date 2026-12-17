(** Float_literal: the compiler's own decimal conversion (design 4,
    "Floating point", and its alternative "Literals rounded by an exact
    conversion of the compiler's own").  A float literal is rounded once,
    to nearest with ties to even, directly into its format, never through
    the other format or a host's C library, so it gives the same pattern
    on every host.  Typing calls it to refuse a literal that rounds to an
    infinity; the evaluator, for the literal's value. *)

(** [round format text] is the literal [text], as the lexer accepted it
    ([~]? digits, then [.] digits or an exponent or both; the exponent
    [E] or [e], [~]? digits), rounded into [format]: [Some pattern], or
    [None] when it rounds to an infinity, which has no literal.  [~0.0]
    is negative zero, and a literal too small for the format's least
    subnormal rounds to a zero of its sign.  Its work is bounded for any
    literal a source text within Parse's size bound holds. *)
val round : Float_pattern.format -> string -> Float_pattern.t option
