datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun main () =
  let val c = ref Leaf
      val h = Node (Leaf, 1)
  in region r limit 64 in
       let val n = Node (h, 2) at r
           val heap = fn (y : int) => size n + y
           val placed = (fn (y : int) => size n + size h + y) at r
           val keeps = (fn (y : int) => let val _ = c := n in y end) at r
       in heap 1 + placed 2 + keeps 3 end
     end
  end
