(* ripples: drops on water on a panel of 16 by 16 lights.

   main () runs the benchmark [iterations] times and returns 37203, the check
   value, or the first result that differs from it.

   One iteration plays 40 frames of the wave equation over arrays of 16-bit
   levels, lit from the left, and takes a checksum of the last picture. *)

val iterations = 1

val width = 16
val height = 16
val pixels = width * height
val frames = 40

(* The next of a row of numbers from 0 to 65535 that looks random. *)
fun next seed = (seed * 2053 + 13849) mod 65536

(* Drops on water: the wave equation on the panel, lit from the left. *)
fun spread (now : i16 array, old : i16 array, y, x) =
  if y = height - 1 then ()
  else if x = width - 1 then spread (now, old, y + 1, 1)
  else
    let
      val i = y * width + x
      fun level i = I16.toInt (Array.sub (now, i))
      val sum = level (i - 1) + level (i + 1) + level (i - width) + level (i + width)
      val v = sum div 2 - I16.toInt (Array.sub (old, i))
    in
      Array.update (old, i, I16.fromInt (v - v div 16));
      spread (now, old, y, x + 1)
    end

fun paint (strip : u8 array, now : i16 array, y, x) =
  if y = height - 1 then ()
  else if x = width - 1 then paint (strip, now, y + 1, 1)
  else
    let
      val i = y * width + x
      fun level i = I16.toInt (Array.sub (now, i))
      val light = Int.min (255, Int.max (0, 96 + level (i - 1) - level (i + 1)))
    in
      Array.update (strip, 3 * i, U8.fromInt (light div 4));
      Array.update (strip, 3 * i + 1, U8.fromInt (light div 2));
      Array.update (strip, 3 * i + 2, U8.fromInt light);
      paint (strip, now, y, x + 1)
    end

fun play strip =
  let
    fun go (t, now, old, seed) =
      if t = frames then ()
      else
        let
          val seed = if t mod 8 = 0 then next seed else seed
          val y = 1 + seed div 256 mod (height - 2)
          val x = 1 + seed div 8 mod (width - 2)
        in
          if t mod 8 = 0 then Array.update (now, y * width + x, 900) else ();
          spread (now, old, 1, 1);
          paint (strip, old, 1, 1);
          go (t + 1, old, now, seed)
        end
  in go (0, Array.array (pixels, 0), Array.array (pixels, 0), 1) end

fun sum (strip : u8 array) =
  Array.foldl (fn (byte, s) => (s * 31 + U8.toInt byte) mod 65521) 0 strip

fun benchmark () =
  let val strip : u8 array = Array.array (3 * pixels, 0w0)
  in play strip; sum strip end

val check = 37203

fun main () =
  let
    fun run (0, result) = result
      | run (n, _) =
          let val result = benchmark () in
            if result = check then run (n - 1, result) else result
          end
  in run (iterations, check) end
