fun f (b : int, c : i64) = (U16.fromInt b, I8.truncate c, Int.toLarge b)
fun main () = f (1, 2)
