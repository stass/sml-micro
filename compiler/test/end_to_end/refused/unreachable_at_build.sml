(* refused: fault Unreachable at *)
(* A top-level check the build runs (design 4, "The deliberate fault"):
   the branch is reached, so build-time evaluation stops the build. *)
val limit = 4
val _ = if limit < 4 then () else General.unreachable ()
fun main () = limit
