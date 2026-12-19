(* Function values: closures over an int, a ref and a two-word real, made
   by a fn and by a partial application, and a fun used as a value; called
   through a value, in tail position and not, and directly where the
   closure is known; closures held live across a call that allocates, so
   their frame slots are in that call's root map. *)

fun scale (k : int) (x : int) = k * x

fun app (f : int -> int, x : int) = f x

fun twice (f : int -> int) (x : int) = f (f x)

fun inc (x : int) = x + 1

fun box (x : int) = ref x

fun main () =
  let
    val r = ref 3
    val d = 1.5
    val bump = fn (x : int) => (r := !r + x; !r)
    val half = fn (x : int) => Real.trunc (d * Real.fromInt x)
    val triple = scale 3
    val held = twice triple 2
    val cell = box held
  in
    app (bump, 4) + bump 1 + app (half, 10) + twice triple 1 + !cell
    + app (inc, 5)
    + List.foldl (fn (x, acc) => acc + x) 0 (List.map triple [1, 2, 3])
  end
