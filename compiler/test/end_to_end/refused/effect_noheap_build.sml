(* refused: effect_noheap_build.sml:3:27; allocate it in a region, with a function whose name ends in `In`, or leave @noheap off the function *)
(* A build into the heap in a function that promises none. *)
@noheap fun f (x : u16) = Bytes.buildHeap <<x:u16>>

fun main () = f 0w1
