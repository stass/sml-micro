fun sum (0, a, b, c, d, e, f, g) = a + b - c + d - e + f + g
  | sum (n, a, b, c, d, e, f, g) = sum (n - 1, b, c, d, e, f, g, a)
fun other (0, a, b, c, d, e, f, g) = (a * b - c * d) * (e * f - g) - (a - b * c) * (d - e * f) + a * g
  | other (n, a, b, c, d, e, f, g) = other (n - 1, b, c + n, d, e, f, g, a)
val steps = Vector.fromList [sum, other]
fun go (0, t) = Vector.sub (steps, t mod 2) (4, 1, 2, 3, 4, 5, 6, t)
  | go (n, t) = go (n - 1, (t * 5 mod 97 + n * n mod 7) * 2 + 1 + t div 3)
fun main () = go (3, 1) + go (4, 0) + go (2, 5) + go (5, 2) + go (6, 3)
