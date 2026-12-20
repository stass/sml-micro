datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun show (n : t) =
  region r limit 64 in
    let val get = (fn () => n) at r in size (get ()) end
  end
fun main () = show (Node (Leaf, 1))
