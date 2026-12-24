(* refused: linked_node_region.sml:10:16: this heap object holds the value at 7:15, which borrows from the region of the block at 5:3; build that value on the heap instead of in the region, or copy it to the heap first, or build this object in a region, as in `(x :: xs) at r` *)
(* The same node around a ref of a region: b, built there too, is accepted. *)
datatype node = End | Node of u32 * node ref
fun main () =
  region r limit 64 in
    let
      val a = ref End at r
      val b = Node (0w1, a) at r
    in
      case (b, Node (0w2, a)) of (Node (m, _), Node (n, _)) => m + n | _ => 0w0
    end
  end
