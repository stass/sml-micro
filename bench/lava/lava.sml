(* lava: a lava lamp on a panel of 16 by 16 lights.

   main () runs the benchmark [iterations] times and returns 49965, the check
   value, or the first result that differs from it.

   One iteration plays 40 frames of three soft balls that melt into one
   another, their fields added up at every light, and takes a checksum of the
   last picture. *)

val iterations = 1

val width = 16
val height = 16
val pixels = width * height
val frames = 40

(* The next of a row of numbers from 0 to 65535 that looks random. *)
fun next seed = (seed * 2053 + 13849) mod 65536

(* A lava lamp: three soft balls that melt into one another. *)
val sine = Bytes.fromList
  [0w127, 0w130, 0w133, 0w136, 0w139, 0w143, 0w146, 0w149, 0w152, 0w155, 0w158, 0w161,
   0w164, 0w167, 0w170, 0w173, 0w176, 0w179, 0w182, 0w184, 0w187, 0w190, 0w193, 0w195,
   0w198, 0w200, 0w203, 0w205, 0w208, 0w210, 0w213, 0w215, 0w217, 0w219, 0w221, 0w224,
   0w226, 0w228, 0w229, 0w231, 0w233, 0w235, 0w236, 0w238, 0w239, 0w241, 0w242, 0w244,
   0w245, 0w246, 0w247, 0w248, 0w249, 0w250, 0w251, 0w251, 0w252, 0w253, 0w253, 0w254,
   0w254, 0w254, 0w254, 0w254, 0w255, 0w254, 0w254, 0w254, 0w254, 0w254, 0w253, 0w253,
   0w252, 0w251, 0w251, 0w250, 0w249, 0w248, 0w247, 0w246, 0w245, 0w244, 0w242, 0w241,
   0w239, 0w238, 0w236, 0w235, 0w233, 0w231, 0w229, 0w228, 0w226, 0w224, 0w221, 0w219,
   0w217, 0w215, 0w213, 0w210, 0w208, 0w205, 0w203, 0w200, 0w198, 0w195, 0w193, 0w190,
   0w187, 0w184, 0w182, 0w179, 0w176, 0w173, 0w170, 0w167, 0w164, 0w161, 0w158, 0w155,
   0w152, 0w149, 0w146, 0w143, 0w139, 0w136, 0w133, 0w130, 0w127, 0w124, 0w121, 0w118,
   0w115, 0w111, 0w108, 0w105, 0w102, 0w99, 0w96, 0w93, 0w90, 0w87, 0w84, 0w81,
   0w78, 0w75, 0w72, 0w70, 0w67, 0w64, 0w61, 0w59, 0w56, 0w54, 0w51, 0w49,
   0w46, 0w44, 0w41, 0w39, 0w37, 0w35, 0w33, 0w30, 0w28, 0w26, 0w25, 0w23,
   0w21, 0w19, 0w18, 0w16, 0w15, 0w13, 0w12, 0w10, 0w9, 0w8, 0w7, 0w6,
   0w5, 0w4, 0w3, 0w3, 0w2, 0w1, 0w1, 0w0, 0w0, 0w0, 0w0, 0w0,
   0w0, 0w0, 0w0, 0w0, 0w0, 0w0, 0w1, 0w1, 0w2, 0w3, 0w3, 0w4,
   0w5, 0w6, 0w7, 0w8, 0w9, 0w10, 0w12, 0w13, 0w15, 0w16, 0w18, 0w19,
   0w21, 0w23, 0w25, 0w26, 0w28, 0w30, 0w33, 0w35, 0w37, 0w39, 0w41, 0w44,
   0w46, 0w49, 0w51, 0w54, 0w56, 0w59, 0w61, 0w64, 0w67, 0w70, 0w72, 0w75,
   0w78, 0w81, 0w84, 0w87, 0w90, 0w93, 0w96, 0w99, 0w102, 0w105, 0w108, 0w111,
   0w115, 0w118, 0w121, 0w124]
val lava = Bytes.fromList
  [0w0, 0w0, 0w60, 0w2, 0w0, 0w60, 0w4, 0w0, 0w60, 0w6, 0w0, 0w60,
   0w8, 0w0, 0w61, 0w10, 0w0, 0w61, 0w12, 0w0, 0w61, 0w14, 0w0, 0w61,
   0w16, 0w0, 0w62, 0w18, 0w0, 0w62, 0w20, 0w0, 0w62, 0w22, 0w0, 0w62,
   0w24, 0w0, 0w63, 0w26, 0w0, 0w63, 0w28, 0w0, 0w63, 0w30, 0w0, 0w63,
   0w32, 0w0, 0w64, 0w34, 0w0, 0w64, 0w36, 0w0, 0w64, 0w38, 0w0, 0w64,
   0w40, 0w0, 0w65, 0w42, 0w0, 0w65, 0w44, 0w0, 0w65, 0w46, 0w0, 0w65,
   0w48, 0w0, 0w66, 0w50, 0w0, 0w66, 0w52, 0w0, 0w66, 0w54, 0w0, 0w66,
   0w56, 0w0, 0w67, 0w58, 0w0, 0w67, 0w60, 0w0, 0w67, 0w62, 0w0, 0w67,
   0w64, 0w0, 0w68, 0w66, 0w0, 0w68, 0w68, 0w0, 0w68, 0w70, 0w0, 0w68,
   0w72, 0w0, 0w69, 0w74, 0w0, 0w69, 0w76, 0w0, 0w69, 0w78, 0w0, 0w69,
   0w80, 0w0, 0w70, 0w82, 0w0, 0w70, 0w84, 0w0, 0w70, 0w86, 0w0, 0w70,
   0w88, 0w0, 0w71, 0w90, 0w0, 0w71, 0w92, 0w0, 0w71, 0w94, 0w0, 0w71,
   0w96, 0w0, 0w72, 0w98, 0w0, 0w72, 0w100, 0w0, 0w72, 0w102, 0w0, 0w72,
   0w104, 0w0, 0w73, 0w106, 0w0, 0w73, 0w108, 0w0, 0w73, 0w110, 0w0, 0w73,
   0w112, 0w0, 0w74, 0w114, 0w0, 0w74, 0w116, 0w0, 0w74, 0w118, 0w0, 0w74,
   0w120, 0w0, 0w75, 0w122, 0w0, 0w75, 0w124, 0w0, 0w75, 0w126, 0w0, 0w75,
   0w128, 0w0, 0w76, 0w130, 0w0, 0w76, 0w132, 0w0, 0w76, 0w134, 0w0, 0w76,
   0w136, 0w0, 0w77, 0w138, 0w0, 0w77, 0w140, 0w0, 0w77, 0w142, 0w0, 0w77,
   0w144, 0w0, 0w78, 0w146, 0w0, 0w78, 0w148, 0w0, 0w78, 0w150, 0w0, 0w78,
   0w152, 0w0, 0w79, 0w154, 0w0, 0w79, 0w156, 0w0, 0w79, 0w158, 0w0, 0w79,
   0w160, 0w0, 0w80, 0w162, 0w0, 0w80, 0w164, 0w0, 0w80, 0w166, 0w0, 0w80,
   0w168, 0w0, 0w81, 0w170, 0w0, 0w81, 0w172, 0w0, 0w81, 0w174, 0w0, 0w81,
   0w176, 0w0, 0w82, 0w178, 0w0, 0w82, 0w180, 0w0, 0w82, 0w182, 0w0, 0w82,
   0w184, 0w0, 0w83, 0w186, 0w0, 0w83, 0w188, 0w0, 0w83, 0w190, 0w0, 0w83,
   0w192, 0w0, 0w84, 0w194, 0w1, 0w84, 0w196, 0w3, 0w84, 0w198, 0w4, 0w84,
   0w200, 0w6, 0w85, 0w202, 0w8, 0w85, 0w204, 0w9, 0w85, 0w206, 0w11, 0w85,
   0w208, 0w12, 0w86, 0w210, 0w14, 0w86, 0w212, 0w16, 0w86, 0w214, 0w17, 0w86,
   0w216, 0w19, 0w87, 0w218, 0w20, 0w87, 0w220, 0w22, 0w87, 0w222, 0w24, 0w87,
   0w224, 0w25, 0w88, 0w226, 0w27, 0w88, 0w228, 0w28, 0w88, 0w230, 0w30, 0w88,
   0w232, 0w32, 0w89, 0w234, 0w33, 0w89, 0w236, 0w35, 0w89, 0w238, 0w36, 0w89,
   0w240, 0w38, 0w90, 0w242, 0w40, 0w90, 0w244, 0w41, 0w90, 0w246, 0w43, 0w90,
   0w248, 0w44, 0w91, 0w250, 0w46, 0w91, 0w252, 0w48, 0w91, 0w254, 0w49, 0w91,
   0w255, 0w51, 0w92, 0w255, 0w52, 0w92, 0w255, 0w54, 0w91, 0w255, 0w56, 0w91,
   0w255, 0w57, 0w90, 0w255, 0w59, 0w90, 0w255, 0w60, 0w89, 0w255, 0w62, 0w89,
   0w255, 0w64, 0w88, 0w255, 0w65, 0w88, 0w255, 0w67, 0w87, 0w255, 0w68, 0w87,
   0w255, 0w70, 0w86, 0w255, 0w72, 0w86, 0w255, 0w73, 0w85, 0w255, 0w75, 0w85,
   0w255, 0w76, 0w84, 0w255, 0w78, 0w84, 0w255, 0w80, 0w83, 0w255, 0w81, 0w83,
   0w255, 0w83, 0w82, 0w255, 0w85, 0w82, 0w255, 0w86, 0w81, 0w255, 0w88, 0w81,
   0w255, 0w89, 0w80, 0w255, 0w91, 0w80, 0w255, 0w93, 0w79, 0w255, 0w94, 0w79,
   0w255, 0w96, 0w78, 0w255, 0w97, 0w78, 0w255, 0w99, 0w77, 0w255, 0w101, 0w77,
   0w255, 0w102, 0w76, 0w255, 0w104, 0w76, 0w255, 0w105, 0w75, 0w255, 0w107, 0w75,
   0w255, 0w109, 0w74, 0w255, 0w110, 0w74, 0w255, 0w112, 0w73, 0w255, 0w113, 0w73,
   0w255, 0w115, 0w72, 0w255, 0w117, 0w72, 0w255, 0w118, 0w71, 0w255, 0w120, 0w71,
   0w255, 0w121, 0w70, 0w255, 0w123, 0w70, 0w255, 0w125, 0w69, 0w255, 0w126, 0w69,
   0w255, 0w128, 0w68, 0w255, 0w129, 0w68, 0w255, 0w131, 0w67, 0w255, 0w133, 0w67,
   0w255, 0w134, 0w66, 0w255, 0w136, 0w66, 0w255, 0w137, 0w65, 0w255, 0w139, 0w65,
   0w255, 0w141, 0w64, 0w255, 0w142, 0w64, 0w255, 0w144, 0w63, 0w255, 0w145, 0w63,
   0w255, 0w147, 0w62, 0w255, 0w149, 0w62, 0w255, 0w150, 0w61, 0w255, 0w152, 0w61,
   0w255, 0w153, 0w60, 0w255, 0w155, 0w60, 0w255, 0w157, 0w59, 0w255, 0w158, 0w59,
   0w255, 0w160, 0w58, 0w255, 0w161, 0w58, 0w255, 0w163, 0w57, 0w255, 0w165, 0w57,
   0w255, 0w166, 0w56, 0w255, 0w168, 0w56, 0w255, 0w170, 0w55, 0w255, 0w171, 0w55,
   0w255, 0w173, 0w54, 0w255, 0w174, 0w54, 0w255, 0w176, 0w53, 0w255, 0w178, 0w53,
   0w255, 0w179, 0w52, 0w255, 0w181, 0w52, 0w255, 0w182, 0w51, 0w255, 0w184, 0w51,
   0w255, 0w186, 0w50, 0w255, 0w187, 0w50, 0w255, 0w189, 0w49, 0w255, 0w190, 0w49,
   0w255, 0w192, 0w48, 0w255, 0w194, 0w48, 0w255, 0w195, 0w47, 0w255, 0w197, 0w47,
   0w255, 0w198, 0w46, 0w255, 0w200, 0w46, 0w255, 0w202, 0w45, 0w255, 0w203, 0w45,
   0w255, 0w205, 0w44, 0w255, 0w206, 0w44, 0w255, 0w208, 0w43, 0w255, 0w210, 0w43,
   0w255, 0w211, 0w42, 0w255, 0w213, 0w42, 0w255, 0w214, 0w41, 0w255, 0w216, 0w41,
   0w255, 0w218, 0w40, 0w255, 0w219, 0w40, 0w255, 0w221, 0w39, 0w255, 0w222, 0w39,
   0w255, 0w224, 0w38, 0w255, 0w226, 0w38, 0w255, 0w227, 0w37, 0w255, 0w229, 0w37,
   0w255, 0w230, 0w36, 0w255, 0w232, 0w36, 0w255, 0w234, 0w35, 0w255, 0w235, 0w35,
   0w255, 0w237, 0w34, 0w255, 0w238, 0w34, 0w255, 0w240, 0w33, 0w255, 0w242, 0w33,
   0w255, 0w243, 0w32, 0w255, 0w245, 0w32, 0w255, 0w246, 0w31, 0w255, 0w248, 0w31,
   0w255, 0w250, 0w30, 0w255, 0w251, 0w30, 0w255, 0w253, 0w29, 0w255, 0w255, 0w29]
type ball = {x : int, y : int}

fun wave (angle, size) = U8.toInt (Bytes.sub (sine, angle mod 256)) * size div 16

fun ball (t, a, b) : ball =
  {x = wave (t * a + 40 * a, width), y = wave (t * b + 90 * b, height)}

fun heat ({x, y} : ball, px, py) =
  let val dx = px - x val dy = py - y in 262144 div (dx * dx + dy * dy + 256) end

fun paint (strip : u8 array, a, b, c, i) =
  if i = pixels then ()
  else
    let
      val px = 16 * (i mod width)
      val py = 16 * (i div width)
      val field = heat (a, px, py) + heat (b, px, py) + heat (c, px, py)
      val p = 3 * Int.min (255, field)
    in
      Array.update (strip, 3 * i, Bytes.sub (lava, p));
      Array.update (strip, 3 * i + 1, Bytes.sub (lava, p + 1));
      Array.update (strip, 3 * i + 2, Bytes.sub (lava, p + 2));
      paint (strip, a, b, c, i + 1)
    end

fun play strip =
  let
    fun go t =
      if t = frames then ()
      else
        ( paint (strip, ball (t, 2, 3), ball (t, 3, 1), ball (t, 1, 2), 0)
        ; go (t + 1) )
  in go 0 end

fun sum (strip : u8 array) =
  Array.foldl (fn (byte, s) => (s * 31 + U8.toInt byte) mod 65521) 0 strip

fun benchmark () =
  let val strip : u8 array = Array.array (3 * pixels, 0w0)
  in play strip; sum strip end

val check = 49965

fun main () =
  let
    fun run (0, result) = result
      | run (n, _) =
          let val result = benchmark () in
            if result = check then run (n - 1, result) else result
          end
  in run (iterations, check) end
