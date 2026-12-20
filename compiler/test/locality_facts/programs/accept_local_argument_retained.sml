datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun wrap (n : t) = Node (n, 0)
fun relay (a : t, b : t) = (size a, wrap b)
fun walk (n : t, acc : t) = case n of Leaf => acc | Node (m, k) => walk (m, Node (acc, k))
fun main () =
  let val h = Node (Leaf, 1)
  in region r limit 64 in
       let val n = Node (Leaf, 2) at r
           val (k, w) = relay (n, h)
           val all = walk (n, h)
       in k + size w + size all end
     end
  end
