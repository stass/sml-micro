(* refused: effect_partial_application.sml:5:1: main is annotated @noheap, but main -> a closure of add allocates on the heap *)
(* The closure a partial application builds is the caller's
   allocation: main is reported, add is not. *)
@noheap fun add (a : int) (b : int) = a + b
@noheap fun main () = let val inc = add 1 in inc 2 + inc 3 end
