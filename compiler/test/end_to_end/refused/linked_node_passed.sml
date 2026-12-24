(* refused: linked_node_passed.sml:7:70: this call passes the value at 7:48, which borrows from the region of the block at 7:15, to a parameter that the function it calls keeps or that its type leaves unmarked; build that value on the heap instead of in the region, or copy it to the heap first *)
(* A function that builds a node on the heap keeps the ref it is passed, so
   one of a region is refused at the call. *)
datatype node = End | Node of u32 * node ref
fun link (size : u32, next) = Node (size, next)
fun size (Node (n, _)) = n | size End = 0w0
fun main () = region r limit 64 in let val a = ref End at r in size (link (0w1, a)) end end
