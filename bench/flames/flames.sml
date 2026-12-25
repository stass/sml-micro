(* flames: fire on a panel of 16 by 16 lights.

   main () runs the benchmark [iterations] times and returns 48230, the check
   value, or the first result that differs from it.

   One iteration plays 40 frames: heat rises from the lowest row, spreads
   sideways and cools, and a table gives its colors. The result is a checksum
   of the last picture. *)

val iterations = 1

val width = 16
val height = 16
val pixels = width * height
val frames = 40

(* The next of a row of numbers from 0 to 65535 that looks random. *)
fun next seed = (seed * 2053 + 13849) mod 65536

(* Heat rises from the lowest row, spreads sideways and cools. *)
val fire = Bytes.fromList
  [0w0, 0w0, 0w0, 0w3, 0w0, 0w0, 0w6, 0w0, 0w0, 0w9, 0w0, 0w0,
   0w12, 0w0, 0w0, 0w15, 0w0, 0w0, 0w18, 0w0, 0w0, 0w21, 0w0, 0w0,
   0w24, 0w0, 0w0, 0w27, 0w0, 0w0, 0w30, 0w0, 0w0, 0w33, 0w0, 0w0,
   0w36, 0w0, 0w0, 0w39, 0w0, 0w0, 0w42, 0w0, 0w0, 0w45, 0w0, 0w0,
   0w48, 0w0, 0w0, 0w51, 0w0, 0w0, 0w54, 0w0, 0w0, 0w57, 0w0, 0w0,
   0w60, 0w0, 0w0, 0w63, 0w0, 0w0, 0w66, 0w0, 0w0, 0w69, 0w0, 0w0,
   0w72, 0w0, 0w0, 0w75, 0w0, 0w0, 0w78, 0w0, 0w0, 0w81, 0w0, 0w0,
   0w84, 0w0, 0w0, 0w87, 0w0, 0w0, 0w90, 0w0, 0w0, 0w93, 0w0, 0w0,
   0w96, 0w0, 0w0, 0w99, 0w0, 0w0, 0w102, 0w0, 0w0, 0w105, 0w0, 0w0,
   0w108, 0w0, 0w0, 0w111, 0w0, 0w0, 0w114, 0w0, 0w0, 0w117, 0w0, 0w0,
   0w120, 0w0, 0w0, 0w123, 0w0, 0w0, 0w126, 0w0, 0w0, 0w129, 0w0, 0w0,
   0w132, 0w0, 0w0, 0w135, 0w0, 0w0, 0w138, 0w0, 0w0, 0w141, 0w0, 0w0,
   0w144, 0w0, 0w0, 0w147, 0w0, 0w0, 0w150, 0w0, 0w0, 0w153, 0w0, 0w0,
   0w156, 0w0, 0w0, 0w159, 0w0, 0w0, 0w162, 0w0, 0w0, 0w165, 0w0, 0w0,
   0w168, 0w0, 0w0, 0w171, 0w0, 0w0, 0w174, 0w0, 0w0, 0w177, 0w0, 0w0,
   0w180, 0w0, 0w0, 0w183, 0w0, 0w0, 0w186, 0w0, 0w0, 0w189, 0w0, 0w0,
   0w192, 0w0, 0w0, 0w195, 0w0, 0w0, 0w198, 0w0, 0w0, 0w201, 0w0, 0w0,
   0w204, 0w0, 0w0, 0w207, 0w0, 0w0, 0w210, 0w0, 0w0, 0w213, 0w0, 0w0,
   0w216, 0w0, 0w0, 0w219, 0w0, 0w0, 0w222, 0w0, 0w0, 0w225, 0w0, 0w0,
   0w228, 0w0, 0w0, 0w231, 0w0, 0w0, 0w234, 0w0, 0w0, 0w237, 0w0, 0w0,
   0w240, 0w0, 0w0, 0w243, 0w0, 0w0, 0w246, 0w0, 0w0, 0w249, 0w0, 0w0,
   0w252, 0w0, 0w0, 0w255, 0w0, 0w0, 0w255, 0w3, 0w0, 0w255, 0w6, 0w0,
   0w255, 0w9, 0w0, 0w255, 0w12, 0w0, 0w255, 0w15, 0w0, 0w255, 0w18, 0w0,
   0w255, 0w21, 0w0, 0w255, 0w24, 0w0, 0w255, 0w27, 0w0, 0w255, 0w30, 0w0,
   0w255, 0w33, 0w0, 0w255, 0w36, 0w0, 0w255, 0w39, 0w0, 0w255, 0w42, 0w0,
   0w255, 0w45, 0w0, 0w255, 0w48, 0w0, 0w255, 0w51, 0w0, 0w255, 0w54, 0w0,
   0w255, 0w57, 0w0, 0w255, 0w60, 0w0, 0w255, 0w63, 0w0, 0w255, 0w66, 0w0,
   0w255, 0w69, 0w0, 0w255, 0w72, 0w0, 0w255, 0w75, 0w0, 0w255, 0w78, 0w0,
   0w255, 0w81, 0w0, 0w255, 0w84, 0w0, 0w255, 0w87, 0w0, 0w255, 0w90, 0w0,
   0w255, 0w93, 0w0, 0w255, 0w96, 0w0, 0w255, 0w99, 0w0, 0w255, 0w102, 0w0,
   0w255, 0w105, 0w0, 0w255, 0w108, 0w0, 0w255, 0w111, 0w0, 0w255, 0w114, 0w0,
   0w255, 0w117, 0w0, 0w255, 0w120, 0w0, 0w255, 0w123, 0w0, 0w255, 0w126, 0w0,
   0w255, 0w129, 0w0, 0w255, 0w132, 0w0, 0w255, 0w135, 0w0, 0w255, 0w138, 0w0,
   0w255, 0w141, 0w0, 0w255, 0w144, 0w0, 0w255, 0w147, 0w0, 0w255, 0w150, 0w0,
   0w255, 0w153, 0w0, 0w255, 0w156, 0w0, 0w255, 0w159, 0w0, 0w255, 0w162, 0w0,
   0w255, 0w165, 0w0, 0w255, 0w168, 0w0, 0w255, 0w171, 0w0, 0w255, 0w174, 0w0,
   0w255, 0w177, 0w0, 0w255, 0w180, 0w0, 0w255, 0w183, 0w0, 0w255, 0w186, 0w0,
   0w255, 0w189, 0w0, 0w255, 0w192, 0w0, 0w255, 0w195, 0w0, 0w255, 0w198, 0w0,
   0w255, 0w201, 0w0, 0w255, 0w204, 0w0, 0w255, 0w207, 0w0, 0w255, 0w210, 0w0,
   0w255, 0w213, 0w0, 0w255, 0w216, 0w0, 0w255, 0w219, 0w0, 0w255, 0w222, 0w0,
   0w255, 0w225, 0w0, 0w255, 0w228, 0w0, 0w255, 0w231, 0w0, 0w255, 0w234, 0w0,
   0w255, 0w237, 0w0, 0w255, 0w240, 0w0, 0w255, 0w243, 0w0, 0w255, 0w246, 0w0,
   0w255, 0w249, 0w0, 0w255, 0w252, 0w0, 0w255, 0w255, 0w0, 0w255, 0w255, 0w3,
   0w255, 0w255, 0w6, 0w255, 0w255, 0w9, 0w255, 0w255, 0w12, 0w255, 0w255, 0w15,
   0w255, 0w255, 0w18, 0w255, 0w255, 0w21, 0w255, 0w255, 0w24, 0w255, 0w255, 0w27,
   0w255, 0w255, 0w30, 0w255, 0w255, 0w33, 0w255, 0w255, 0w36, 0w255, 0w255, 0w39,
   0w255, 0w255, 0w42, 0w255, 0w255, 0w45, 0w255, 0w255, 0w48, 0w255, 0w255, 0w51,
   0w255, 0w255, 0w54, 0w255, 0w255, 0w57, 0w255, 0w255, 0w60, 0w255, 0w255, 0w63,
   0w255, 0w255, 0w66, 0w255, 0w255, 0w69, 0w255, 0w255, 0w72, 0w255, 0w255, 0w75,
   0w255, 0w255, 0w78, 0w255, 0w255, 0w81, 0w255, 0w255, 0w84, 0w255, 0w255, 0w87,
   0w255, 0w255, 0w90, 0w255, 0w255, 0w93, 0w255, 0w255, 0w96, 0w255, 0w255, 0w99,
   0w255, 0w255, 0w102, 0w255, 0w255, 0w105, 0w255, 0w255, 0w108, 0w255, 0w255, 0w111,
   0w255, 0w255, 0w114, 0w255, 0w255, 0w117, 0w255, 0w255, 0w120, 0w255, 0w255, 0w123,
   0w255, 0w255, 0w126, 0w255, 0w255, 0w129, 0w255, 0w255, 0w132, 0w255, 0w255, 0w135,
   0w255, 0w255, 0w138, 0w255, 0w255, 0w141, 0w255, 0w255, 0w144, 0w255, 0w255, 0w147,
   0w255, 0w255, 0w150, 0w255, 0w255, 0w153, 0w255, 0w255, 0w156, 0w255, 0w255, 0w159,
   0w255, 0w255, 0w162, 0w255, 0w255, 0w165, 0w255, 0w255, 0w168, 0w255, 0w255, 0w171,
   0w255, 0w255, 0w174, 0w255, 0w255, 0w177, 0w255, 0w255, 0w180, 0w255, 0w255, 0w183,
   0w255, 0w255, 0w186, 0w255, 0w255, 0w189, 0w255, 0w255, 0w192, 0w255, 0w255, 0w195,
   0w255, 0w255, 0w198, 0w255, 0w255, 0w201, 0w255, 0w255, 0w204, 0w255, 0w255, 0w207,
   0w255, 0w255, 0w210, 0w255, 0w255, 0w213, 0w255, 0w255, 0w216, 0w255, 0w255, 0w219,
   0w255, 0w255, 0w222, 0w255, 0w255, 0w225, 0w255, 0w255, 0w228, 0w255, 0w255, 0w231,
   0w255, 0w255, 0w234, 0w255, 0w255, 0w237, 0w255, 0w255, 0w240, 0w255, 0w255, 0w243,
   0w255, 0w255, 0w246, 0w255, 0w255, 0w249, 0w255, 0w255, 0w252, 0w255, 0w255, 0w255]
fun rise (heat : u8 array, y, x, seed) =
  if y = 0 then seed
  else if x = width then rise (heat, y - 1, 0, seed)
  else
    let
      fun below x = U8.toInt (Array.sub (heat, (y - 1) * width + x))
      val left = below (if x = 0 then width - 1 else x - 1)
      val right = below (if x = width - 1 then 0 else x + 1)
      val seed = next seed
      val warm = (left + 2 * below x + right) div 4 - seed div 2048
    in
      Array.update (heat, y * width + x, U8.fromInt (Int.max (0, warm)));
      rise (heat, y, x + 1, seed)
    end

fun feed (heat : u8 array, x, seed) =
  if x = width then seed
  else
    let
      val seed = next seed
      val warm =
        if seed div 256 < 100 then 160 + seed mod 64
        else Int.max (0, U8.toInt (Array.sub (heat, x)) - 12)
    in
      Array.update (heat, x, U8.fromInt warm);
      feed (heat, x + 1, seed)
    end

fun paint (strip : u8 array, heat : u8 array, i) =
  if i = pixels then ()
  else
    let val p = 3 * U8.toInt (Array.sub (heat, i)) in
      Array.update (strip, 3 * i, Bytes.sub (fire, p));
      Array.update (strip, 3 * i + 1, Bytes.sub (fire, p + 1));
      Array.update (strip, 3 * i + 2, Bytes.sub (fire, p + 2));
      paint (strip, heat, i + 1)
    end

fun play strip =
  let
    val heat : u8 array = Array.array (pixels, 0w0)
    fun go (0, _) = ()
      | go (n, seed) =
          let
            val seed = rise (heat, height - 1, 0, seed)
            val seed = feed (heat, 0, seed)
          in paint (strip, heat, 0); go (n - 1, seed) end
  in go (frames, 1) end

fun sum (strip : u8 array) =
  Array.foldl (fn (byte, s) => (s * 31 + U8.toInt byte) mod 65521) 0 strip

fun benchmark () =
  let val strip : u8 array = Array.array (3 * pixels, 0w0)
  in play strip; sum strip end

val check = 48230

fun main () =
  let
    fun run (0, result) = result
      | run (n, _) =
          let val result = benchmark () in
            if result = check then run (n - 1, result) else result
          end
  in run (iterations, check) end
