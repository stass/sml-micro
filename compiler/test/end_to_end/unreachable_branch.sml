(* The deliberate fault (design 4): `General.unreachable ()` lowers to a
   FAULT of `Unreachable` in `pick`, which the verifier admits. *)
fun pick (n : int) =
  case n of
    0 => 10
  | 1 => 20
  | _ => General.unreachable () (* main passes only 0 and 1 *)
fun main () = pick 0 + pick 1
