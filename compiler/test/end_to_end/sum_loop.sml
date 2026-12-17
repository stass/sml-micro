fun sum (n : int, acc : int) = if n = 0 then acc else sum (n - 1, acc + n)
fun main () = sum (3, 0)
