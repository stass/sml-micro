fun sum (0, total, _) = total
  | sum (n, total, step) = sum (n - 1, (total * step + n) mod 1009, step + 1)
fun product (0, total, _) = total
  | product (n, total, step) = product (n - 1, (total * n + step) mod 997, step + 2)
val steps = Vector.fromList [sum, product]
fun each (0, total) = total
  | each (n, total) = each (n - 1, total + Vector.sub (steps, n mod 2) (n, 1, total))
fun main () = each (5, 1)
