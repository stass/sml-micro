(* `val*` chains (design 4, "Passing an error on"): typing gives lowering
   the `case` each means, on an `Ok` path, an `Err` path and a loop that
   calls itself last. *)
fun first b = if b > 0 then Ok b else Err b
fun loop 0 = Ok 0
  | loop n = let val* m = Ok (n - 1) in loop m end
fun chain x =
  let
    val* a = first x
    val z = a + 1
    val* (c, _) = Ok (z, a)
  in
    Ok (a + c)
  end
fun main () =
  Result.withDefault 0 (chain 3) + Result.withDefault 0 (chain ~1)
  + Result.withDefault 0 (loop 10)
