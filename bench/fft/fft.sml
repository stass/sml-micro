(* fft: the discrete Fourier transform of a real signal, by the fast Fourier
   transform of Cooley and Tukey, in place and by halves.

   main () runs the benchmark [iterations] times and returns 35407, the
   check value, or the first result that differs from it. One iteration makes
   a signal of 512 samples, takes its frequencies and gives the mean of the
   lower half of them, weighted by power, in thousandths of one turn per
   signal. *)

val iterations = 1

val size = 512

val circle = 6.283185307179586

fun angle i = circle * Real.fromInt i / Real.fromInt size

(* Half a turn of the cosine and of the sine, in steps of a size-th turn. *)
val cosines = Vector.tabulate (size div 2, fn i => Math.cos (angle i))
val sines = Vector.tabulate (size div 2, fn i => Math.sin (angle i))

(* The sample that stands at place i before the transform: i with its bits in
   reverse. *)
val order =
  Vector.tabulate (size, fn i =>
    let
      fun loop (1, _, reversed) = reversed
        | loop (weight, i, reversed) =
            loop (weight div 2, i div 2, reversed * 2 + i mod 2)
    in loop (size, i, 0) end)

(* A saw tooth of 32 samples and a rougher part. *)
fun sample i = Real.fromInt (i mod 32 * 4 - 62 + i * i mod 17)

(* Joins the transforms of the even and the odd samples of a group, which
   stand one after the other from place first, half long each. *)
fun join (re, im, first, half) =
  let
    val stride = size div (2 * half)
    fun loop k =
      if k = half then ()
      else
        let
          val even = first + k
          val odd = even + half
          val cosine = Vector.sub (cosines, k * stride)
          val sine = Vector.sub (sines, k * stride)
          val x = Array.sub (re, odd)
          val y = Array.sub (im, odd)
          val turnedX = x * cosine + y * sine
          val turnedY = y * cosine - x * sine
          val evenX = Array.sub (re, even)
          val evenY = Array.sub (im, even)
        in
          Array.update (re, even, evenX + turnedX);
          Array.update (im, even, evenY + turnedY);
          Array.update (re, odd, evenX - turnedX);
          Array.update (im, odd, evenY - turnedY);
          loop (k + 1)
        end
  in loop 0 end

(* Transforms re + i * im, whose samples stand in reversed order. *)
fun transform (re, im) =
  let
    fun groups (first, half) =
      if first = size then ()
      else (join (re, im, first, half); groups (first + 2 * half, half))
    fun passes half =
      if half = size then () else (groups (0, half); passes (2 * half))
  in passes 1 end

fun benchmark () =
  let
    val re = Array.tabulate (size, fn i => sample (Vector.sub (order, i)))
    val im = Array.array (size, 0.0)
    fun loop (k, sum, weighted) =
      if k = size div 2 then Real.trunc (1000.0 * weighted / sum)
      else
        let
          val x = Array.sub (re, k)
          val y = Array.sub (im, k)
          val p = x * x + y * y
        in loop (k + 1, sum + p, weighted + Real.fromInt k * p) end
  in
    transform (re, im);
    loop (0, 0.0, 0.0)
  end

val check = 35407

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
