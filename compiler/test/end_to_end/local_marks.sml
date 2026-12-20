(* A function whose parameters and results carry `local` marks it keeps:
   the locality check accepts it and the program builds. *)
datatype t = Leaf | Node of t * int
fun size (n : local t) = case n of Leaf => 0 | Node (_, k) => k
fun second (n : local t) : local t = case n of Leaf => n | Node (m, _) => m
fun main () = size (second (Node (Node (Leaf, 2), 1)))
