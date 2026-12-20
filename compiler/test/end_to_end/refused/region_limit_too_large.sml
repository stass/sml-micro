(* refused: a region limit above 65535 bytes, which the compiler cannot build into an image *)
fun f (x : int) = region r limit 65536 in !(ref x at r) end
fun main () = f 1
