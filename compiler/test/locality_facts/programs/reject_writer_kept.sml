(* A writer that a callback keeps in a ref, in an option. *)
fun lent () : Buffer.writer = lent ()
fun lend (f : (local Buffer.writer) -> int) = f (lent ())
fun main () = let val kept = ref NONE in lend (fn w => (kept := SOME w; 0)) end
