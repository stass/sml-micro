fun long (0, a, b, c, d, e) = (a + b * c - d + e, e)
  | long (n, a, b, c, d, e) = long (n - 1, b + c, c + d, d + e, e + a, a + n)
fun short (0, a) = long (5, 1, 2, 3, 4, a)
  | short (n, a) = short (n - 1, a + 2)
fun main () = let val (x, y) = short (4, 1) val (z, w) = long (x mod 5, 2, y, 3, x, 4) in x + y + z + w end
