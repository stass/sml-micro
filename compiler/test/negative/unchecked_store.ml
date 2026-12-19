(* expect-error: but an expression was expected of type Value.global *)
(* A value written into a ref without Value.global's check could reach a
   region, and a read of it after the region ended would go unstopped. *)
let store (cell : Value.cell) (value : Value.t) = cell.contents <- value
