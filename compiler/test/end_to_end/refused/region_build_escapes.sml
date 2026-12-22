(* refused: region_build_escapes.sml:3:19: the result of this region block, the value at 3:40, borrows from the block's own region *)
(* A value built in a region leaves it as the region's result. *)
fun f (x : u16) = region r limit 64 in Bytes.buildIn (r, <<x:u16>>) end

fun main () = f 0w1
