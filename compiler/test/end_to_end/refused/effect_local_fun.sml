(* refused: effect_local_fun.sml:5:5: inner is annotated @noheap, but inner -> a ref allocates on the heap *)
(* An annotation on a local fun holds for it. *)
fun outer (n : int) =
  let
    @noheap fun inner (m : int) = !(ref m) + n
  in
    inner n + inner 1
  end
fun main () = outer 2
