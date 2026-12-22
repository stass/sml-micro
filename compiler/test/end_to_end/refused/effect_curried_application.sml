(* refused: effect_curried_application.sml:6:1: main is annotated @noheap, but main -> add -> a closure of fn allocates on the heap *)
(* main's full application of add calls add and applies the closure add's
   fn builds.  The verdict is read before any optimization, so main is
   refused although arity raising compiles the call with no closure. *)
fun add (a : int) = fn (b : int) => a + b
@noheap fun main () = add 1 2 + add 3 4
