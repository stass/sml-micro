(* refused: linked_node_borrowed.sml:7:38: this heap object holds the `local` parameter at 7:11; copy that value to the heap first, or leave the `local` mark off the parameter at 7:11, or build this object in a region, as in `(x :: xs) at r` *)
(* A node on the heap around a borrowed view.  placed, which builds the same
   node in a region, is accepted. *)
datatype text = End | View of bytes | Next of text ref
fun length (View b) = Bytes.length b | length _ = 0
fun placed (b : local bytes) = region r limit 16 in length (View b at r) end
fun kept (b : local bytes) = length (View b)
fun main () = let val b = Bytes.buildHeap <<1:u8, 2:u8>> in placed b + kept b end
