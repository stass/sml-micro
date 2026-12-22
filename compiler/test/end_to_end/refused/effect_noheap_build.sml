(* refused: effect_noheap_build.sml:3:1: f is annotated @noheap, but f -> a bytes or bits value allocates on the heap *)
(* A build into the heap in a function that promises none. *)
@noheap fun f (x : u16) = Bytes.buildHeap <<x:u16>>

fun main () = f 0w1
