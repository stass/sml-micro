(* dot-product: dot products of vectors of 16-bit fixed-point numbers.

   main () runs the benchmark [iterations] times and returns 55016, the
   check value, or the first result that differs from it. One iteration makes
   16 vectors of 64 numbers, takes the dot product of each with itself and
   with those after it, and gives a checksum of the 136 products. *)

val iterations = 1

val vectors = 16
val size = 64

(* The dot product of a and b, numbers with 15 bits after the point.  The sum
   has 30, in 64 bits, so no sum of products overflows; the answer has 15
   again. *)
fun dot (a : i16 array, b : i16 array) =
  let
    fun loop (i, sum : i64) =
      if i = Array.length a then
        Int.fromLarge (I64.fromBits (
          U64.shiftRightArithmetic (I64.toBits sum, 0w15)))
      else
        loop (i + 1,
          sum + Int.toLarge
            (I16.toInt (Array.sub (a, i)) * I16.toInt (Array.sub (b, i))))
  in loop (0, 0) end

(* Vector n: a wave of its own length and a slope. *)
fun makeVector n =
  Array.tabulate (size, fn i =>
    I16.fromInt ((i * (n + 3) mod 32 - 16) * 1500 + i * 97 - n * 300))

fun mix (sum, x) = (sum * 31 + x) mod 65521

fun benchmark () =
  let
    val rows = Vector.tabulate (vectors, makeVector)
    fun pairs (i, j, sum) =
      if i = vectors then sum
      else if j = vectors then pairs (i + 1, i + 1, sum)
      else
        pairs (i, j + 1,
          mix (sum, dot (Vector.sub (rows, i), Vector.sub (rows, j))))
  in pairs (0, 0, 0) end

val check = 55016

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
