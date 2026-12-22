(* refused: a build with a `bytes`, `bits` or `pad` field is not compiled yet: only integer fields are *)
(* A view copied into a build. *)
fun f (b : bytes) = Bytes.buildHeap <<1:u8, b:bytes>>

fun main () = f (Bytes.buildHeap <<2:u8>>)
