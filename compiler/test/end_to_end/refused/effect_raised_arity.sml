(* refused: effect_raised_arity.sml:5:1: add is annotated @noheap, but add -> a closure of t allocates on the heap *)
(* Every call of add is full, so the build calls a version of add that
   takes both arguments and builds no closure; add itself, which builds
   one, is still held to its annotation. *)
@noheap fun add (a : int) = fn (b : int) => a + b
fun main () = add 1 2 + add 3 4
