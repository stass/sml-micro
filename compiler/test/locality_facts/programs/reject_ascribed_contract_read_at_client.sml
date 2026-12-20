datatype t = Leaf | Node of t * int
structure S :> sig val size : t -> int end = struct
  fun size (n : local t) = case n of Leaf => 0 | Node (_, k) => k
end
fun main () = region r limit 64 in S.size (Node (Leaf, 2) at r) end
