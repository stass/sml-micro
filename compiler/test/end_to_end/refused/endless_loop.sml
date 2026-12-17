(* refused: more than 10000000 steps, the build-time step bound *)
(* A loop in tail position runs in constant depth; only the step bound
   ends it. *)
val x = let fun loop (n : int) : int = loop (n + 1) in loop 0 end
fun main () = x
