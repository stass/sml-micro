(* General: SML's `order`, the functions that `o` and `before` name
   (design 4, "What each operator means") and SML's `ignore`, also bound
   at the top level.  `:=` names `General.assign`, a primitive over refs,
   which the evaluator does not run yet (plan M5.2), so it is left out
   and `:=` is refused. *)

datatype order = LESS | EQUAL | GREATER

structure General = struct
  (* `f o g`: the function that applies `g`, then `f`. *)
  fun compose (f, g) x = f (g x)

  (* `a before b`: `a`, after both operands are evaluated. *)
  fun first (a, ()) = a

  (* Drops its argument: says that a result is not used. *)
  fun ignore _ = ()
end

val ignore = General.ignore
