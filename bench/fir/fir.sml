(* fir: a finite impulse response filter over 16-bit fixed-point samples.

   main () runs the benchmark [iterations] times and returns 49093, the
   check value, or the first result that differs from it. One iteration
   filters a signal of 512 samples in blocks of 64 through 32 coefficients and
   gives a checksum of the output. *)

val iterations = 1

val taps = 32
val history = taps - 1
val blockSize = 64
val blocks = 8

(* A low-pass filter: a triangle whose sum is just below 1.  Numbers have 15
   bits after the point. *)
val coefficients : i16 vector =
  Vector.tabulate (taps, fn i =>
    I16.fromInt ((Int.min (i, taps - 1 - i) + 1) * 120))

fun saturate x = Int.max (~32768, Int.min (32767, x))

(* One output: the coefficients times the taps samples of line up to place
   last, the newest first, rounded to the nearest. *)
fun output (line : i16 array, last) =
  let
    fun loop (i, sum : i64) =
      if i = taps then
        saturate (Int.fromLarge (I64.fromBits (
          U64.shiftRightArithmetic (I64.toBits (sum + 16384), 0w15))))
      else
        loop (i + 1,
          sum + Int.toLarge
            (I16.toInt (Vector.sub (coefficients, i))
             * I16.toInt (Array.sub (line, last - i))))
  in loop (0, 0) end

(* A square wave of 40 samples with a rougher part on it, loud enough for the
   sum of both to be cut. *)
fun sample i =
  I16.fromInt (saturate ((if i mod 40 < 20 then 30000 else ~30000)
                         + (i * 7919 mod 9001 - 4500)))

fun mix (sum, x) = (sum * 31 + x) mod 65521

fun benchmark () =
  let
    (* The history samples before a block, then the block. *)
    val line : i16 array = Array.array (history + blockSize, 0)
    fun take (n, i) =
      if i = blockSize then ()
      else
        (Array.update (line, history + i, sample (n * blockSize + i));
         take (n, i + 1))
    fun filter (i, sum) =
      if i = blockSize then sum
      else filter (i + 1, mix (sum, output (line, history + i)))
    fun keep i =
      if i = history then ()
      else
        (Array.update (line, i, Array.sub (line, i + blockSize)); keep (i + 1))
    fun loop (n, sum) =
      if n = blocks then sum
      else
        let
          val () = take (n, 0)
          val sum = filter (0, sum)
        in keep 0; loop (n + 1, sum) end
  in loop (0, 0) end

val check = 49093

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
