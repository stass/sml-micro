(* refused: region_vector_escapes.sml:5:15: the result of this region block, the value at 5:38, borrows from the block's own region; copy that value to the heap, or to a region that encloses the block, before the block ends *)
(* A vector placed in a region and given as the block's result would
   outlive the region that holds it. *)
fun keep (xs : int list) =
  let val v = region kr limit 256 in Vector.fromListIn (kr, xs) end
  in Vector.length v end
fun main () = keep [1, 2]
