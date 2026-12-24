(* refused: linked_node_noheap.sml:7:50; allocate it in a region, as in `(x :: xs) at r`, or leave @noheap off the function *)
(* A datatype that reaches itself through a ref, with a payload of two
   words, is an object, so building one allocates.  link, which builds it
   in a region, is accepted. *)
datatype node = End | Node of u32 * node ref
@noheap fun link (r, size : u32, next : local node ref) = Node (size, next) at r
@noheap fun make (size : u32, next : node ref) = Node (size, next)
fun main () =
  region r limit 64 in
    case (make (0w1, ref End), link (r, 0w2, ref End)) of (Node (a, _), Node (b, _)) => a + b | _ => 0w0
  end
