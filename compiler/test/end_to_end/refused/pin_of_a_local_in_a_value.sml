(* refused: this top-level value holds a function that 0.1 cannot write as a constant *)
(* A pin reads the variable it names, so a fn whose layout pins a binder of
   the let around it captures that binder. *)
val fs =
  let val k : u8 = 0w1
  in [fn (b : bytes) => parse b with <<^k:u8>> of Done n => n | Need n => n | Bad (_, n) => n] end
val one = Bytes.buildHeap <<1:u8>>
fun main () = case fs of f :: _ => f one | [] => 0
