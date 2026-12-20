(* refused: effect_polymorphic_instance.sml:5:1: apply is annotated @noheap, but apply -> boxed -> boxed -> a ref allocates on the heap *)
(* apply has an instance per type: at bool it calls flip, which
   allocates nothing; at int it calls boxed, which allocates a ref.
   Only the int instance is reported. *)
@noheap fun apply (f : 'a -> 'a, x : 'a) = f x
fun flip (b : bool) = not b
fun boxed (n : int) = !(ref n)
fun main () = if apply (flip, true) then 0 else apply (boxed, 1)
