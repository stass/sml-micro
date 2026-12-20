(* refused: effect_built_in_place.sml:7:1: rx is annotated @noheap, but rx -> decode -> double -> the constructor Cons allocates on the heap *)
(* rx calls decode, decode calls double: each is called from one place,
   so code generation builds both into rx; the path still names them. *)
datatype list = Nil | Cons of int * list
fun double xs = case xs of Nil => Nil | Cons (x, r) => Cons (x * 2, double r)
fun decode xs = double xs
@noheap fun rx xs = case decode xs of Nil => 0 | Cons (x, _) => x
fun main () = rx (Cons (1, Nil))
