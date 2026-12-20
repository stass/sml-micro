datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun first (a : t, b : t) = a
fun main () =
  let val h = Node (Leaf, 1)
      val kept = region r limit 64 in first (h, Node (Leaf, 2) at r) end
  in size kept end
