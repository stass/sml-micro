datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun const (x : t) = fn () => x
fun main () = size ((const (Node (Leaf, 1))) ())
