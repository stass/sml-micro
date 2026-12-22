(* refused: the result of this region block, the value at 6:5, borrows from the block's own region *)
(* A text read from bytes in a region is a view of them, and so is a part
   of it. *)
fun f (x : u16) =
  region r limit 64 in
    case String.fromBytes (Bytes.buildIn (r, <<x:u16>>)) of
      SOME s => substring (s, 0, 1)
    | NONE => "none"
  end
fun main () = size (f 0wx6162)
