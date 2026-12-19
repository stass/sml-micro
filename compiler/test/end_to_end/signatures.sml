(* Opaque ascription: a client calls a structure's functions through a
   signature, one of them at an instance of its declared scheme, and sees
   a manifest type; a helper the signature does not specify stays
   hidden.  Ascription leaves no trace in the image. *)

signature STEP =
sig
  type count = int
  val start : count
  val step : count -> count
  val twice : (int -> int) -> int -> int
end

structure Step :> STEP =
struct
  type count = int
  fun bump x = x + 1
  val start = 40
  fun step n = bump n
  fun twice f x = f (f x)
end

fun main () = Step.twice Step.step Step.start
