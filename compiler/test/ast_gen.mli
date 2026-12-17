(** Random syntax trees, for round-trip properties. *)

(** Programs of a few declarations nested a few levels deep, every span
    the same fixed span. *)
val program : Ast.program QCheck2.Gen.t
