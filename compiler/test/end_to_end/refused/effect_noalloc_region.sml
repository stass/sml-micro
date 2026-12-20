(* refused: effect_noalloc_region.sml:5:1: first is annotated @noalloc, but first -> the constructor Cons allocates in a region *)
(* @noalloc also forbids allocation in a region; the same function
   under @noheap builds. *)
datatype list = Nil | Cons of int * list
@noalloc fun first (n : int) =
  region r limit 64 in case Cons (n, Nil) at r of Nil => 0 | Cons (x, _) => x end
fun main () = first 5
