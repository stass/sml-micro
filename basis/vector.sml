(* Vector: SML's immutable vectors (design 4, "Vectors"): the two
   constructors, `sub` and `length`, which the evaluator computes itself
   and build-time evaluation runs (design 8, "What may run"), and SML's
   top-level `vector`.  An index outside the vector and a negative length
   fault with `Bounds`, where SML raises `Subscript` and `Size`. *)

structure Vector = struct
  (* `fromList l`: the elements of `l`, in order. *)
  val fromList = Primitive.vectorFromList

  (* `tabulate (n, f)`: `f 0`, ..., `f (n - 1)`, applied in that order. *)
  val tabulate = Primitive.vectorTabulate

  (* `sub (v, i)`: the element at index `i`. *)
  val sub = Primitive.vectorSub

  val length = Primitive.vectorLength
end

val vector = Vector.fromList
