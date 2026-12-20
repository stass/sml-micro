(* refused: vector_of_local_values.sml:7:20: this call passes the value at 7:44, which borrows from the `local` parameter at 5:12, to a parameter that the function it calls keeps or that its type leaves unmarked; copy that value to the heap first, or leave the `local` mark off the parameter at 5:12 *)
(* A vector holds only global elements, even in a region: a list of
   `local` values given to the builder is refused where it is applied. *)
datatype t = Leaf | Node of t * int
fun views (frame : local t) =
  region vr limit 256 in
    Vector.length (Vector.fromListIn (vr, (frame :: []) at vr))
  end
fun main () = views (Node (Leaf, 1))
