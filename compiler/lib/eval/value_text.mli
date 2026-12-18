(** Value_text: the evaluator's values (Value) as text. *)

(** [describe value] is [value] in SML's notation: [~3], [#"a"], ["s"],
    [(1, true)], [()], [SOME (C 1)], [[1, 2]]; a float is the application
    that rebuilds its exact pattern, [Real.fromBits 0wx3FF8000000000000]
    or [F32.fromBits 0wx3FC00000]; a function is [fn]; a ref is
    [ref 3] the first time its cell is reached and [ref ...] after
    that, and an array [Array.fromList [1, 2]] then [Array.fromList ...],
    so a cycle through refs and arrays is shown in finite text; a vector
    is [vector [1, 2]].  A value holds no
    field labels (Value), so a record shows as its fields in its type's
    label order in parentheses, as a tuple does: [{b = 2, a = 1}] as
    [(1, 2)], [{a = 1}] as [(1)].  The text of a string or a character is
    escaped (Source_text), so the result is printable ASCII. *)
val describe : Value.t -> string
