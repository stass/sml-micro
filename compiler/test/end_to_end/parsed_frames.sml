(* A parse of frames whole, cut short and wrong, one with views of a local
   input in its arm. *)
val whole = Bytes.buildHeap <<0xA7:u8, 0x35:u8, 0:u8, 2:u8, 0x10:u8, 0x20:u8>>
val wrong = Bytes.buildHeap <<0xA7:u8, 0x55:u8>>
fun sum (b : local bytes, total) =
  case b of <<x:u8, rest:bytes>> => sum (rest, total + U8.toInt x) | _ => total
fun frame (b : local bytes) =
  parse b with <<0xA7:u8, 1:u3, _:u5, n:u16, body:bytes(n max 512)>> of
    Done used => used + sum (body, 0)
  | Need k => ~k
  | Bad (reason, offset) => (case reason of Parse.Literal => 1000 | _ => 2000) + offset
fun main () = frame whole + frame wrong
