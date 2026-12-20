(* refused: local_parameter_kept.sml:4:37: this write stores the `local` parameter at 4:22, in the mutable field of the value at 4:11; copy that value to the heap first, or leave the `local` mark off the parameter at 4:22 *)
(* A `local` parameter stored in a ref outlives the call that lends it. *)
datatype t = Leaf | Node of t * int
fun keep (c : t ref, n : local t) = c := n
fun main () = let val c = ref Leaf in keep (c, Node (Leaf, 1)); case !c of Leaf => 0 | Node (_, k) => k end
