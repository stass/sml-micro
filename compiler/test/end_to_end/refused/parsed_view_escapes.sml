(* refused: parsed_view_escapes.sml:8:19: this write stores the `local` parameter at 6:11 *)
(* A view that a parse cuts from a local input is held to the input's
   mark, so its arm cannot store it where it outlives the input. *)
val none = Bytes.buildHeap <<>>
val frame = Bytes.buildHeap <<1:u8, 2:u8>>
fun body (b : local bytes, kept : bytes ref) =
  parse b with <<n:u8, view:bytes(n)>> of
    Done used => (kept := view; used)
  | Need k => k
  | Bad (_, offset) => offset
fun main () = let val kept = ref none in body (frame, kept) end
