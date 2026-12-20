datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun main () =
  let val c = ref Leaf
      val _ = region r limit 64 in c := (Node (Leaf, 4) at r) end
  in size (!c) end
