(* sparks: light sparks on a strip of 256 lights, which fade.

   main () runs the benchmark [iterations] times and returns 48499, the check
   value, or the first result that differs from it.

   One iteration plays 40 frames, each of three new sparks and a pass that
   fades every color, and takes a checksum of the last picture. *)

val iterations = 1

val width = 16
val height = 16
val pixels = width * height
val frames = 40

(* The next of a row of numbers from 0 to 65535 that looks random. *)
fun next seed = (seed * 2053 + 13849) mod 65536

(* Three new sparks a frame, and every color fades by 3. *)
type strip = u8 array

fun put (strip : strip, pixel, red, green, blue) =
  ( Array.update (strip, 3 * pixel, red)
  ; Array.update (strip, 3 * pixel + 1, green)
  ; Array.update (strip, 3 * pixel + 2, blue) )

fun light (_, seed, 0) = seed
  | light (strip, seed, n) =
      let val seed = next seed in
        put (strip, seed div 16 mod pixels, 0w255, 0w102, 0w0);
        light (strip, seed, n - 1)
      end

fun fade (strip : strip, i) =
  if i = Array.length strip then ()
  else
    let val v = Array.sub (strip, i) in
      Array.update (strip, i, if v > 0w3 then v - 0w3 else 0w0);
      fade (strip, i + 1)
    end

fun play strip =
  let
    fun go (0, _) = ()
      | go (n, seed) =
          let val seed = light (strip, seed, 3) in
            fade (strip, 0); go (n - 1, seed)
          end
  in go (frames, 1) end

fun sum (strip : u8 array) =
  Array.foldl (fn (byte, s) => (s * 31 + U8.toInt byte) mod 65521) 0 strip

fun benchmark () =
  let val strip : u8 array = Array.array (3 * pixels, 0w0)
  in play strip; sum strip end

val check = 48499

fun main () =
  let
    fun run (0, result) = result
      | run (n, _) =
          let val result = benchmark () in
            if result = check then run (n - 1, result) else result
          end
  in run (iterations, check) end
