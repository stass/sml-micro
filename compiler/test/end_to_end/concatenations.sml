(* Byte strings joined from lists of parts in the heap and in a region.  The
   heap build's reserve may collect while the list is live. *)
fun record (n : int) =
  Bytes.buildHeap <<n:i32, 0xEE:u8, n:i32le>>

fun records (n : int, made : bytes list) =
  if n = 0 then made else records (n - 1, record n :: Bytes.buildHeap <<>> :: made)

fun digest (b : bytes, h : int) =
  case b of <<x:u8, rest:bytes>> => digest (rest, (h * 31 + U8.toInt x) mod 100003) | _ => h

fun main () =
  let
    val parts = records (9, [])
    val joined = Bytes.concatHeap parts
  in
    ( digest (joined, 1),
      digest (Bytes.concatHeap [joined, record 7, joined], 1),
      region r limit 256 in digest (Bytes.concatIn (r, parts), 1) end )
  end
