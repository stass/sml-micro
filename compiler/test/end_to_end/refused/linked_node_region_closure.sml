(* refused: linked_node_region_closure.sml:10:15: this heap object holds the value at 8:20, which borrows from the region of the block at 7:3; build that value on the heap instead of in the region, or copy it to the heap first, or build this object in a region, as in `(x :: xs) at r` *)
(* A node on the heap around a region's closure, beside the same node in
   that region, which is accepted. *)
datatype hook = Last | Hook of (int -> int) * hook ref
fun call (Hook (f, _), x : int) = f x | call (Last, x) = x
fun adding (k : int) =
  region r limit 64 in
    let val add = (fn x => x + k) at r in
      call (Hook (add, ref Last) at r, 1)
      + call (Hook (add, ref Last), 2)
    end
  end
fun main () = adding 3
