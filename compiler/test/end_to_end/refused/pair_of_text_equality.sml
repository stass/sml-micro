(* refused: `=` does not apply to tuples; compare their components *)
(* Texts are compared, and what holds them is not. *)
fun f (s : string, t : string) = (s, 1) = (t, 1)
fun main () = f ("a", "b")
