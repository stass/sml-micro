(* refused: linked_node_writer.sml:13:14: this heap object holds the writer lent to the parameter at 10:12; a writer works only until the function it is lent to returns, and a value on the heap can outlive it: build the value in a region, as in `(w :: nil) at r` *)
(* A node on the heap around a writer, beside the same node in a region,
   which is accepted.  [lent] stands for what lends a writer. *)
datatype sink = Shut | Sink of Buffer.writer * sink ref
fun lent () : Buffer.writer = lent ()
fun lend (f : (local Buffer.writer) -> int) = f (lent ())
fun put (Shut) = 0
  | put (Sink (w, _)) = case Buffer.buildInto (w, <<1:u8>>) of Ok () => 1 | Err _ => 2
fun main () =
  lend (fn w =>
    region r limit 32 in
      put (Sink (w, ref Shut) at r)
      + put (Sink (w, ref Shut))
    end)
