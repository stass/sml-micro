datatype t = Leaf | Node of t * int
fun size (n : t) = case n of Leaf => 0 | Node (_, k) => k
fun main () =
  let val h = Node (Leaf, 1) in
    region r limit 64 in
      let val get = (fn () => h) at r in size (get ()) end
    end
  end
