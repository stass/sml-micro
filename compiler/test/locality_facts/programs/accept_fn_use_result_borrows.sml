datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun apply (f : local t -> t, n : local t) = size (f n)
fun main () =
  region r limit 64 in
    apply (fn x => Node (Leaf, size x), Node (Leaf, 2) at r)
  end
