(** Smlnj_inputs: the cases of level 1 of design 18, generated from each
    paired binding's type with a fixed seed: each type's edges (ints at
    0, ±1 and their extremes, words at 0 and their maximum, chars, lists
    empty, of one element and longer, reals at signed zeros, subnormals,
    infinities and NaN payloads), then drawn values; function arguments
    are callbacks that record their arguments.  Type variables stand at
    [i32]; every [i32] argument lies within 32 bits, and each case's
    printer is chosen from its result type. *)

(** The seed every run uses, with each binding's name. *)
val seed : int

(** [cases basis entries] is the cases of every binding [entries] pair,
    in the order of [entries], at most 32 each beyond the samples of one
    argument, the same on every run.
    [Error] names each paired binding whose type has a part the
    generator has no samples or printer for. *)
val cases : Ast.program -> Smlnj_oracle.entry list -> (Smlnj_oracle.case list, string list) result
