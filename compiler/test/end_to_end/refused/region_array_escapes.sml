(* refused: region_array_escapes.sml:5:15: the result of this region block, the value at 5:36, borrows from the block's own region; copy that value to the heap, or to a region that encloses the block, before the block ends *)
(* An array placed in a region and given as the block's result would
   outlive the region that holds it. *)
fun f (n : int) =
  let val a = region r limit 64 in Array.newIn (r, n, 0) end
  in Array.length a end
fun main () = f 3
