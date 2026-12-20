datatype t = Leaf | Node of t * int
structure Stash :> sig val keep : t ref * local t -> int end = struct
  fun keep (cell, x) = (cell := x; 0)
end
fun main () = Stash.keep (ref Leaf, Node (Leaf, 2))
