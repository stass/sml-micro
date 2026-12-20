datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun main () =
  let val c = ref Leaf
      val h = Node (Leaf, 1)
      val placed = region r limit 64 in c := h; size (Node (Leaf, 4) at r) end
  in placed + size (!c) end
