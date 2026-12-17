(* Bool: SML's `not`, as `Bool.not` and at top level (design 4, "Basis").
   `Bool.toString` and `Bool.fromString` are left out: the Basis has no
   `String` yet. *)

structure Bool = struct
  fun not true = false
    | not false = true
end

val not = Bool.not
