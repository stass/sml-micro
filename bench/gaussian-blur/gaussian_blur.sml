(* gaussian-blur: a color image blurred by a Gaussian kernel, by the
   definition of the convolution.

   main () runs the benchmark [iterations] times and returns 11041, the
   check value, or the first result that differs from it. One iteration draws
   an image of 20 by 16 pixels of four bytes, blurs it with a kernel of 5 by 5
   and gives a checksum of the new image. *)

val iterations = 1

val width = 20
val height = 16

(* The kernel reaches this many pixels to each side. *)
val reach = 2
val side = 2 * reach + 1

(* The weights of the kernel by rows, for a standard deviation of 1.2 pixels;
   they add up to 1. *)
val kernel =
  let
    fun weight i =
      let
        val x = i mod side - reach
        val y = i div side - reach
      in Math.exp (Real.fromInt (~ (x * x + y * y)) / (2.0 * 1.2 * 1.2)) end
    val weights = Vector.tabulate (side * side, weight)
    val sum = Vector.foldl (op +) 0.0 weights
  in Vector.map (fn w => w / sum) weights end

fun clamp (x, limit) = if x < 0 then 0 else if x >= limit then limit - 1 else x

(* The blurred pixel at (x, y) goes to the same place of blurred.  Outside the
   image, a pixel is the nearest one inside. *)
fun blurPixel (image : u8 array, blurred, x, y) =
  let
    fun put (channel, value) =
      Array.update (blurred, 4 * (y * width + x) + channel,
        U8.fromInt (Real.trunc (value + 0.5)))
    fun window (i, j, r, g, b, a) =
      if j = side then
        (put (0, r); put (1, g); put (2, b); put (3, a))
      else if i = side then window (0, j + 1, r, g, b, a)
      else
        let
          val row = clamp (y + j - reach, height)
          val from = 4 * (row * width + clamp (x + i - reach, width))
          val weight = Vector.sub (kernel, j * side + i)
          fun part channel =
            weight * Real.fromInt (U8.toInt (Array.sub (image, from + channel)))
        in
          window (i + 1, j, r + part 0, g + part 1, b + part 2, a + part 3)
        end
  in window (0, 0, 0.0, 0.0, 0.0, 0.0) end

(* A slope in red, squares in green, noise in blue, and opaque. *)
fun draw () =
  let
    val image = Array.array (4 * width * height, 0w0)
    fun loop (x, y, i) =
      if y = height then ()
      else if x = width then loop (0, y + 1, i)
      else
        (Array.update (image, i, U8.fromInt (x * 8 + y * 5));
         Array.update (image, i + 1,
           if (x div 4 + y div 4) mod 2 = 0 then 0w230 else 0w20);
         Array.update (image, i + 2,
           U8.fromInt ((x * 97 + y * 57 + x * y * 31) mod 256));
         Array.update (image, i + 3, 0w255);
         loop (x + 1, y, i + 4))
  in loop (0, 0, 0); image end

fun benchmark () =
  let
    val image = draw ()
    val blurred = Array.array (4 * width * height, 0w0)
    fun loop (x, y) =
      if y = height then ()
      else if x = width then loop (0, y + 1)
      else (blurPixel (image, blurred, x, y); loop (x + 1, y))
  in
    loop (0, 0);
    Array.foldl (fn (byte, sum) => (sum * 31 + U8.toInt byte) mod 65521) 0
      blurred
  end

val check = 11041

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
