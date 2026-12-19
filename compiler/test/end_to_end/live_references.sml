datatype l = N | C of int ref * l
fun len (x : l) = case x of N => 0 | C (_, t) => 1 + len t
fun f (r : int ref) =
  let val y = C (r, N) val n = len y val a = Array.array (n, r)
  in !r + len y + Array.length a end
fun main () = f (ref 1) + f (ref 2)
