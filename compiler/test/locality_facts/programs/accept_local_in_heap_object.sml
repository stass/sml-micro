datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun main () =
  let val h = Node (Leaf, 1)
  in region r limit 64 in
       let val n = Node (h, 2) at r
           val held = Node (h, 3)
       in size n + size held end
     end
  end
