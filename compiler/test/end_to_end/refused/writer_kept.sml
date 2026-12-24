(* refused: writer_kept.sml:7:21: this write stores the value at 7:29, which borrows from the writer lent to the parameter at 7:15, in the mutable field of the value at 6:7; a writer works only until the function it is lent to returns: append to it inside that function, and keep the values to append, not the writer *)
(* A writer stored in a ref by the callback it is lent to; [lent] stands for what lends it. *)
fun lent () : Buffer.writer = lent ()
fun lend (f : (local Buffer.writer) -> int) = f (lent ())
fun main () = let
  val kept = ref NONE
  in lend (fn w => (kept := SOME w; 0)) end
