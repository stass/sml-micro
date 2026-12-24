(* A writer used while it is lent: alone, in an option, in a tuple of a
   datatype, by a function value, by a closure in a region. *)
datatype place = At of Buffer.writer * int | Nowhere
fun code (r : (unit, Buffer.buildError) result) = case r of Ok () => 0 | Err _ => 1
fun put (w : Buffer.writer, n : int) = code (Buffer.buildInto (w, <<n:i32>>))
fun option (w : Buffer.writer option) = case w of SOME w => put (w, 1) | NONE => 9
fun place (p : place) = case p of At (w, n) => put (w, n) | Nowhere => 8
fun by (f : (local Buffer.writer) * int -> int, w : local Buffer.writer) = f (w, 2)
fun lent () : Buffer.writer = lent ()
fun lend (f : (local Buffer.writer) -> int) = f (lent ())
fun main () = lend (fn w =>
  option (SOME w) + option NONE + place (At (w, 3)) + place Nowhere + by (put, w)
  + region r limit 64 in let val k = (fn n => put (w, n)) at r in k 4 + k 5 end end)
