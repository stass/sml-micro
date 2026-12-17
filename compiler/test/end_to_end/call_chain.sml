fun g (a : int, b : int) = a * b
fun f (x : int) = let val a = x + 1 val b = x + 2 in g (a, b) + x end
fun main () = f 3
