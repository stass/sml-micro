fun apply (0, f, total) = total
  | apply (n, f, total) = apply (n - 1, f, total + f (n, total))
fun main () =
  let val base = 7
      fun run (0, total) = total + base
        | run (n, total) = run (n - 1, (total * base + n) mod 1009)
      val twice = Vector.fromList [run, fn (a, b) => a * b + base]
  in apply (4, Vector.sub (twice, 0), 1) + run (3, 4) + run (5, 6) end
