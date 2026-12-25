fun weigh (x, total) = let fun go (0, total, _) = total
  | go (n, total, step) = go (n - 1, (total * step + n) mod 1009, step + 1) in go (x mod 6, total, x) end
fun heavier (x, total) = if x > total then x else total
val steps = Vector.fromList [weigh, heavier]
fun over (0, total, _) = total
  | over (n, total, rows) = over (n - 1, List.foldl (Vector.sub (steps, n mod 2)) total rows, rows)
fun main () = over (3, 2, [1, 7, 3, 8, 5]) + List.foldr (Vector.sub (steps, 0)) 1 [4, 5, 11]
