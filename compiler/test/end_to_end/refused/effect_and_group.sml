(* refused: effect_and_group.sml:4:1: leaky is annotated @noheap, but leaky -> a ref allocates on the heap *)
(* The annotation holds for every function of the group: leaky, the
   second, allocates a ref. *)
@noheap fun small (n : int) = n + 1
and leaky (n : int) = !(ref n) + small n
fun main () = leaky 1
