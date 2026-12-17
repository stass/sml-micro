(* refused: more than 10000000 steps, the build-time step bound *)
(* A list that grows without end: the step bound also bounds the memory
   the evaluator holds. *)
val x =
  let fun grow (n : int, acc : int list) : int list = grow (n + 1, n :: acc)
  in grow (0, []) end
fun main () = 0
