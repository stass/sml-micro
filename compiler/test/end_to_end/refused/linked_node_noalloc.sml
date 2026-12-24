(* refused: linked_node_noalloc.sml:6:51; a region does not help, as @noalloc forbids allocation there too: allocate nothing in the function, or leave @noalloc off it *)
(* @noalloc forbids the node in a region as on the heap; again, which is
   handed the node it changes, is accepted. *)
datatype node = End | Node of u32 * node ref
@noalloc fun again (n as Node (_, next)) = (next := n; n) | again End = End
@noalloc fun make (size : u32, next : node ref) = Node (size, next)
fun main () = case again (make (0w1, ref End)) of Node (n, _) => n | End => 0w0
