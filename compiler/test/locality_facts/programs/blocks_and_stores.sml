datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun first (a : t, b : t) = a
fun main () =
  let val c = ref Leaf
      val h = Node (Leaf, 1)
      val kept = region r limit 64 in first (h, Node (Leaf, 2) at r) end
      val own = region r limit 64 in first (Node (h, 3) at r, h) end
      val _ = c := h
      val _ = region r limit 64 in c := (Node (Leaf, 4) at r) end
  in size kept + size own + size (!c) end
