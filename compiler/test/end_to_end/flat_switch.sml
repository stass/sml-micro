datatype t = A of int | B of int * int
fun g (v : t) = case v of A n => n | B (_, m) => m
fun f (x : int) = g (A x) + x
fun main () = f 3
