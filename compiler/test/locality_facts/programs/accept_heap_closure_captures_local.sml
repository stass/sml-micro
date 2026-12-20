datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun main () =
  let val h = Node (Leaf, 1)
  in region r limit 64 in
       let val n = Node (h, 2) at r
           val heap = fn (y : int) => size h + y
       in size n + heap 1 end
     end
  end
