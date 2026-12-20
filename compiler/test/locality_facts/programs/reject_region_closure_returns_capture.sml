datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun main () =
  region r limit 64 in
    let val n = Node (Leaf, 2) at r
        val g = (fn () => n) at r
    in size (g ()) end
  end
