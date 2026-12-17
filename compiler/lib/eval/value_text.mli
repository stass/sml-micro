(** Value_text: the evaluator's values (Value) as text. *)

(** [describe value] is [value] in SML's notation: [~3], [#"a"], ["s"],
    [(1, true)], [()], [{a = 1, b = ()}], [SOME (C 1)], [[1, 2]]; a
    float is the application that rebuilds its exact pattern,
    [Real.fromBits 0wx3FF8000000000000] or [F32.fromBits 0wx3FC00000]; a
    function is [fn].  The text of a string or a character is escaped
    (Source_text), so the result is printable ASCII. *)
val describe : Value.t -> string
