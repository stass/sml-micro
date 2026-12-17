(* Computed at build time: the code holds the sum, not the loop. *)
val total =
  let fun sum (n : int, acc : int) = if n = 0 then acc else sum (n - 1, acc + n)
  in sum (100, 0) end
fun main () = total
