datatype t = Leaf | Node of t * int
structure O :> sig val getOpt : t option * t -> t end = Option
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun main () = region r limit 64 in size (O.getOpt (NONE, Node (Leaf, 2) at r)) end
