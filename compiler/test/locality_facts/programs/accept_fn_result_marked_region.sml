datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun use (f : region * int -> local t) = region r limit 64 in size (f (r, 2)) end
fun main () = use (fn (s : region, k : int) => Node (Leaf, k) at s)
