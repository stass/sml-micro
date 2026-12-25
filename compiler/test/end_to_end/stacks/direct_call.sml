fun sum (0, total, _) = total
  | sum (n, total, step) = sum (n - 1, (total * step + n) mod 1009, step + 1)
fun twice (0, total) = total
  | twice (n, total) = twice (n - 1, total + sum (n, 1, 2) * sum (n + 1, 3, total))
fun main () = twice (3, 1) + twice (4, 2)
