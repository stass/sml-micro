datatype t = Leaf | Node of t * int
structure I :> sig val id : local t -> t end = struct
  fun id x = x
end
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun main () = size (I.id (Node (Leaf, 2)))
