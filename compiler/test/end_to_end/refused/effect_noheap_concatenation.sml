(* refused: effect_noheap_concatenation.sml:3:1: joined is annotated @noheap, but joined -> bytesConcatHeap -> a bytes or bits value allocates on the heap at basis/bytes.sml:48:7 *)
(* A concatenation in the heap allocates its value there. *)
@noheap fun joined (parts : bytes list) = Bytes.concatHeap parts
fun main () =
  case joined [Bytes.buildHeap <<1:u8>>] of <<x:u8>> => U8.toInt x | _ => 0
