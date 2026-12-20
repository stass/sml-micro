(* refused: effect_mutual_recursion.sml:5:1: even is annotated @noheap, but even -> odd -> the constructor Cons allocates on the heap *)
(* even and odd call each other; only odd builds a Cons, and even
   reaches it through odd.  Both carry the annotation. *)
datatype list = Nil | Cons of int * list
@noheap fun even (n : int) = if n = 0 then Nil else odd (n - 1)
and odd (n : int) = if n = 0 then Cons (n, Nil) else even (n - 1)
fun main () = case even 4 of Nil => 0 | Cons (x, _) => x
