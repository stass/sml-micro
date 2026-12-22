(** Text_pattern: a string literal as a pattern, as the bit pattern that
    matches the same texts.  Lowering compiles a literal pattern by it, so a
    text is matched as any view of bytes is; typing, the match check and the
    evaluator keep the literal. *)

(** [layout text span] is one unsigned field of 8 bits for each byte of
    [text], which it must equal, and nothing after them, so a value of any
    other length does not match; every place in it is [span]. *)
val layout : Source_text.t -> Span.t -> Bit_pattern.t
