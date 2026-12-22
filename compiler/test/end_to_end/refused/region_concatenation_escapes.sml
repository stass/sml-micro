(* refused: region_concatenation_escapes.sml:5:3: the result of this region block, the value at 5:25, borrows from the block's own region; copy that value to the heap, or to a region that encloses the block, before the block ends *)
(* A concatenation placed in a region and given as the block's result would
   outlive the region that holds its bytes. *)
fun joined (parts : bytes list) =
  region r limit 256 in Bytes.concatIn (r, parts) end
fun main () =
  case joined [Bytes.buildHeap <<1:u8>>] of <<x:u8>> => U8.toInt x | _ => 0
