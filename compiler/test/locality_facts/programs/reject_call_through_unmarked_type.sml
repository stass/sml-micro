datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun apply (f : t -> int, n : local t) = f n
fun main () =
  region r limit 64 in
    apply (size, Node (Leaf, 2) at r)
  end
