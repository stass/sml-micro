(* refused: `=` does not apply to strings; compare them with `String.compare` *)
(* Two texts compared as scalars are. *)
fun f (s : string, t : string) = s = t
fun main () = f ("a", "b")
