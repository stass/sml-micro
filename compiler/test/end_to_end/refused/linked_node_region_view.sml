(* refused: linked_node_region_view.sml:10:17: this heap object holds the value at 8:17, which borrows from the region of the block at 7:3; build that value on the heap instead of in the region, or copy it to the heap first, or build this object in a region, as in `(x :: xs) at r` *)
(* A node on the heap around the view of a region's bytes, beside the same
   node in that region, which is accepted. *)
datatype text = End | View of bytes | Next of text ref
fun length (View b) = Bytes.length b | length _ = 0
fun main () =
  region r limit 64 in
    let val b = Bytes.buildIn (r, <<1:u8, 2:u8>>) in
      length (View b at r)
      + length (View b)
    end
  end
