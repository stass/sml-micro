(* cube: a turning cube, drawn as the lines of its visible faces.

   main () runs the benchmark [iterations] times and returns 22875, the check
   value, or the first result that differs from it.  One iteration draws
   [frames] frames and takes a checksum of the cells the lines cover. *)

val iterations = 1

val frames = 100

(* The screen: side by side cells, each with the number of the last frame
   that drew on it. *)
val side = 64

(* A transformation of space: a 4 by 4 matrix, its rows one after the
   other, for column vectors whose fourth coordinate is 1. *)
type matrix = real vector

fun multiply (a : matrix, b : matrix) : matrix =
  let
    fun entry i =
      let
        val row = i div 4 * 4
        val column = i mod 4
        fun product k = Vector.sub (a, row + k) * Vector.sub (b, column + 4 * k)
      in product 0 + product 1 + product 2 + product 3 end
  in Vector.tabulate (16, entry) end

fun turnX angle : matrix =
  let val c = Math.cos angle val s = Math.sin angle in
    Vector.fromList [1.0, 0.0, 0.0, 0.0,
                     0.0, c, ~ s, 0.0,
                     0.0, s, c, 0.0,
                     0.0, 0.0, 0.0, 1.0]
  end

fun turnY angle : matrix =
  let val c = Math.cos angle val s = Math.sin angle in
    Vector.fromList [c, 0.0, s, 0.0,
                     0.0, 1.0, 0.0, 0.0,
                     ~ s, 0.0, c, 0.0,
                     0.0, 0.0, 0.0, 1.0]
  end

fun turnZ angle : matrix =
  let val c = Math.cos angle val s = Math.sin angle in
    Vector.fromList [c, ~ s, 0.0, 0.0,
                     s, c, 0.0, 0.0,
                     0.0, 0.0, 1.0, 0.0,
                     0.0, 0.0, 0.0, 1.0]
  end

fun shift (x, y, z) : matrix =
  Vector.fromList [1.0, 0.0, 0.0, x,
                   0.0, 1.0, 0.0, y,
                   0.0, 0.0, 1.0, z,
                   0.0, 0.0, 0.0, 1.0]

fun transform (m : matrix, (x, y, z)) =
  let
    fun coordinate row =
      Vector.sub (m, row) * x + Vector.sub (m, row + 1) * y
        + Vector.sub (m, row + 2) * z + Vector.sub (m, row + 3)
  in (coordinate 0, coordinate 4, coordinate 8) end

(* The cube's corners, and its faces as the corners around each,
   counterclockwise for a viewer outside the cube. *)

val corners =
  Vector.fromList
    [(~1.0, ~1.0, ~1.0), (1.0, ~1.0, ~1.0), (1.0, 1.0, ~1.0), (~1.0, 1.0, ~1.0),
     (~1.0, ~1.0, 1.0), (1.0, ~1.0, 1.0), (1.0, 1.0, 1.0), (~1.0, 1.0, 1.0)]

val faces =
  [(4, 5, 6, 7), (1, 0, 3, 2), (5, 1, 2, 6), (0, 4, 7, 3), (7, 6, 2, 3),
   (0, 1, 5, 4)]

(* The cell a point falls on, for a viewer on the z axis. *)
fun project (x, y, z) =
  let
    val scale = Real.fromInt side * 1.8 / (6.0 - z)
    val middle = Real.fromInt (side div 2) + 0.5
  in (Real.floor (middle + x * scale), Real.floor (middle + y * scale)) end

(* Whether three points of the screen turn counterclockwise. *)
fun facing ((x0, y0), (x1, y1), (x2, y2)) =
  (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0) > 0

(* Bresenham's line from one cell to another, both drawn. *)
fun line (plot, (x0, y0), (x1, y1)) =
  let
    val dx = abs (x1 - x0)
    val dy = ~ (abs (y1 - y0))
    val stepX = if x0 < x1 then 1 else ~1
    val stepY = if y0 < y1 then 1 else ~1
    fun draw (x, y, error) =
      (plot (x, y);
       if x = x1 andalso y = y1 then ()
       else
         let
           val right = 2 * error >= dy
           val down = 2 * error <= dx
         in
           draw (if right then x + stepX else x, if down then y + stepY else y,
             error + (if right then dy else 0) + (if down then dx else 0))
         end)
  in draw (x0, y0, dx + dy) end

fun benchmark () =
  let
    val screen = Array.array (side * side, 0)
    fun frame (number, attitude, sum) =
      let
        val place = multiply (shift (0.0, 0.0, ~1.0), attitude)
        val points =
          Vector.map (fn corner => project (transform (place, corner))) corners
        val lit = ref 0
        fun plot (x, y) =
          let val cell = y * side + x in
            if Array.sub (screen, cell) = number then ()
            else (Array.update (screen, cell, number); lit := !lit + 1)
          end
        fun drawFace (a, b, c, d) =
          let
            val a = Vector.sub (points, a)
            val b = Vector.sub (points, b)
            val c = Vector.sub (points, c)
            val d = Vector.sub (points, d)
          in
            if facing (a, b, c) then
              (line (plot, a, b); line (plot, b, c); line (plot, c, d);
               line (plot, d, a))
            else ()
          end
        val () = List.app drawFace faces
        val (x, y) = Vector.sub (points, 0)
      in ((sum * 31 + !lit) * 31 + y * side + x) mod 65521 end
    fun animate (number, attitude, sum) =
      if number > frames then sum
      else
        let
          val turned =
            multiply (turnX 0.05,
              multiply (turnY 0.08, multiply (turnZ 0.03, attitude)))
        in animate (number + 1, turned, frame (number, turned, sum)) end
  in animate (1, shift (0.0, 0.0, 0.0), 0) end

val check = 22875

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
