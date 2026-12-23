(* dft: the discrete Fourier transform of a real signal, by its definition.

   main () runs the benchmark [iterations] times and returns 9119, the
   check value, or the first result that differs from it. One iteration makes
   a signal of 128 samples, takes its first 64 frequencies and gives the mean
   frequency, weighted by power, in thousandths of one turn per signal. *)

val iterations = 1

val size = 128

val circle = 6.283185307179586

fun angle i = circle * Real.fromInt i / Real.fromInt size

(* A whole turn of the cosine and of the sine, in size steps. *)
val cosines = Vector.tabulate (size, fn i => Math.cos (angle i))
val sines = Vector.tabulate (size, fn i => Math.sin (angle i))

(* A saw tooth of 32 samples and a rougher part. *)
fun sample i = Real.fromInt (i mod 32 * 4 - 62 + i * i mod 17)

(* The power of the signal at frequency k. *)
fun power (signal, k) =
  let
    (* The angle of sample n is k * n steps, turns left out. *)
    fun loop (n, step, re, im) =
      if n = size then re * re + im * im
      else
        let
          val x = Array.sub (signal, n)
          val next = step + k
        in
          loop (n + 1, if next >= size then next - size else next,
            re + x * Vector.sub (cosines, step),
            im - x * Vector.sub (sines, step))
        end
  in loop (0, 0, 0.0, 0.0) end

fun benchmark () =
  let
    val signal = Array.tabulate (size, sample)
    fun loop (k, sum, weighted) =
      if k = size div 2 then Real.trunc (1000.0 * weighted / sum)
      else
        let val p = power (signal, k)
        in loop (k + 1, sum + p, weighted + Real.fromInt k * p) end
  in loop (0, 0.0, 0.0) end

val check = 9119

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
