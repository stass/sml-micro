datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun pick (f : local t -> local t, n : local t) = f n
fun main () =
  let val kept = region r limit 64 in pick (fn x => x, Node (Leaf, 2) at r) end
  in size kept end
