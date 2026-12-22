(* refused: `^` names the Basis function `String.append`, which the Basis does not provide *)
(* A text built from two others. *)
fun f (s : string, t) = s ^ t
fun main () = size (f ("a", "b"))
