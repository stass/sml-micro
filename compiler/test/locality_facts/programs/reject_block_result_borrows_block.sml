datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun first (a : t, b : t) = a
fun main () =
  let val h = Node (Leaf, 1)
      val own = region r limit 64 in first (Node (h, 3) at r, h) end
  in size own end
