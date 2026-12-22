(* A fluid simulation by the Navier-Stokes equations, ported from Octane's
   navier-stokes.js.

   Copyright 2013 the V8 project authors. All rights reserved.
   Copyright 2009 Oliver Hunt <http://nerget.com>

   Permission is hereby granted, free of charge, to any person
   obtaining a copy of this software and associated documentation
   files (the "Software"), to deal in the Software without
   restriction, including without limitation the rights to use,
   copy, modify, merge, publish, distribute, sublicense, and/or sell
   copies of the Software, and to permit persons to whom the
   Software is furnished to do so, subject to the following
   conditions:

   The above copyright notice and this permission notice shall be
   included in all copies or substantial portions of the Software.

   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
   EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
   OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
   NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
   HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
   WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
   FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
   OTHER DEALINGS IN THE SOFTWARE.

   main () simulates [frames] steps from a fluid at rest, [iterations] times,
   and returns 913, the checksum of the densities, when every run gave it, or
   the first result that differs from it. *)

val iterations = 1

(* The grid is size by size cells inside a border of one cell; a relaxation
   goes over it [relaxations] times.  One iteration of the benchmark is
   [frames] steps in time. *)
val size = 20
val relaxations = 20
val frames = 7

val timeStep = 0.1

val rowSize = size + 2
val cells = rowSize * rowSize
val scale = Real.fromInt size

(* Applies f to the integers from first to last in turn. *)
fun for (first, last, f) =
  if first <= last then (f first; for (first + 1, last, f)) else ()

(* The density of the fluid and the two parts of its velocity, in rows one
   after the other, and what the step before left of each. *)
type fluid = {density : real array, densityBefore : real array,
              u : real array, uBefore : real array,
              v : real array, vBefore : real array}

(* What a field is, for its values on the border: the horizontal velocity
   changes sign across the left and right edges, the vertical one across the
   top and bottom edges. *)
datatype quantity = Scalar | Horizontal | Vertical

(* Sets the border from the cells next to it, and a corner to the mean of
   its two neighbors. *)
fun setBoundary (quantity, x) =
  let
    fun copy (to, from) = Array.update (x, to, Array.sub (x, from))
    fun negate (to, from) = Array.update (x, to, ~ (Array.sub (x, from)))
    fun topAndBottom set =
      for (1, size, fn i =>
        (set (i, i + rowSize);
         set (i + (size + 1) * rowSize, i + size * rowSize)))
    fun leftAndRight set =
      for (1, size, fn j =>
        (set (j * rowSize, 1 + j * rowSize);
         set (size + 1 + j * rowSize, size + j * rowSize)))
    fun corner (c, a, b) =
      Array.update (x, c, 0.5 * (Array.sub (x, a) + Array.sub (x, b)))
    val last = (size + 1) * rowSize
  in
    case quantity of
      Horizontal => (topAndBottom copy; leftAndRight negate)
    | Vertical => (topAndBottom negate; leftAndRight copy)
    | Scalar => (topAndBottom copy; leftAndRight copy);
    corner (0, 1, rowSize);
    corner (last, 1 + last, size * rowSize);
    corner (size + 1, size, size + 1 + rowSize);
    corner (size + 1 + last, size + last, size + 1 + size * rowSize)
  end

fun addFields (x, source) =
  Array.modifyi (fn (i, a) => a + timeStep * Array.sub (source, i)) x

(* The fluid does not diffuse, so the solver of that step only copies. *)
fun diffuse (quantity, x, old) =
  (for (1, size, fn j =>
     for (j * rowSize + 1, j * rowSize + size, fn i =>
       Array.update (x, i, Array.sub (old, i))));
   setBoundary (quantity, x))

(* Solves for x where each cell is its value in source plus the sum of its
   four neighbors, all divided by 4, by relaxation. *)
fun solve (x, source) =
  for (1, relaxations, fn _ =>
    (for (1, size, fn j =>
       let
         val last = j * rowSize + size
         fun row (i, left) =
           if i > last then ()
           else
             let
               val new = (Array.sub (source, i)
                          + (left + Array.sub (x, i + 1)
                             + Array.sub (x, i - rowSize)
                             + Array.sub (x, i + rowSize))) * 0.25
             in
               Array.update (x, i, new);
               row (i + 1, new)
             end
       in row (j * rowSize + 1, Array.sub (x, j * rowSize)) end);
     setBoundary (Scalar, x)))

(* Moves old along the velocity (u, v) for one step into x: each cell
   gets what was where its content comes from, weighted over the four cells
   around that point. *)
fun advect (quantity, x, old, u, v) =
  let
    val distance = timeStep * scale
    val limit = scale + 0.5
    fun clamp p = if p < 0.5 then 0.5 else if p > limit then limit else p
  in
    for (1, size, fn j =>
      for (1, size, fn i =>
        let
          val cell = i + j * rowSize
          val px = clamp (Real.fromInt i - distance * Array.sub (u, cell))
          val py = clamp (Real.fromInt j - distance * Array.sub (v, cell))
          val i0 = Real.trunc px
          val j0 = Real.trunc py
          val s1 = px - Real.fromInt i0
          val s0 = 1.0 - s1
          val t1 = py - Real.fromInt j0
          val t0 = 1.0 - t1
          val corner = i0 + j0 * rowSize
          fun value offset = Array.sub (old, corner + offset)
        in
          Array.update (x, cell,
            s0 * (t0 * value 0 + t1 * value rowSize)
            + s1 * (t0 * value 1 + t1 * value (rowSize + 1)))
        end));
    setBoundary (quantity, x)
  end

(* Takes out of the velocity (u, v) the part that makes fluid come from or
   go to nowhere; pressure and divergence are space to work in. *)
fun project (u, v, pressure, divergence) =
  let
    val h = ~0.5 / scale
    val half = 0.5 * scale
    fun difference (a, i, step) = Array.sub (a, i + step) - Array.sub (a, i - step)
  in
    for (1, size, fn j =>
      for (j * rowSize + 1, j * rowSize + size, fn i =>
        (Array.update (divergence, i,
           h * (Array.sub (u, i + 1) - Array.sub (u, i - 1)
                + Array.sub (v, i + rowSize) - Array.sub (v, i - rowSize)));
         Array.update (pressure, i, 0.0))));
    setBoundary (Scalar, divergence);
    setBoundary (Scalar, pressure);
    solve (pressure, divergence);
    for (1, size, fn j =>
      for (j * rowSize + 1, j * rowSize + size, fn i =>
        (Array.update (u, i,
           Array.sub (u, i) - half * difference (pressure, i, 1));
         Array.update (v, i,
           Array.sub (v, i) - half * difference (pressure, i, rowSize)))));
    setBoundary (Horizontal, u);
    setBoundary (Vertical, v)
  end

fun stepVelocity ({u, v, uBefore, vBefore, ...} : fluid) =
  (addFields (u, uBefore);
   addFields (v, vBefore);
   diffuse (Horizontal, uBefore, u);
   diffuse (Vertical, vBefore, v);
   project (uBefore, vBefore, u, v);
   advect (Horizontal, u, uBefore, uBefore, vBefore);
   advect (Vertical, v, vBefore, uBefore, vBefore);
   project (u, v, uBefore, vBefore))

fun stepDensity ({density, densityBefore, u, v, ...} : fluid) =
  (addFields (density, densityBefore);
   diffuse (Scalar, densityBefore, density);
   advect (Scalar, density, densityBefore, u, v))

(* Lets fluid in along three diagonals. *)
fun addPoints ({densityBefore, uBefore, vBefore, ...} : fluid) =
  let
    val n = size div 2
    val speed = Real.fromInt n
    fun put (x, y, velocity, density) =
      let val i = (x + 1) + (y + 1) * rowSize in
        Array.update (uBefore, i, velocity);
        Array.update (vBefore, i, velocity);
        Array.update (densityBefore, i, density)
      end
  in
    for (1, n, fn i =>
      (put (i, i, speed, 5.0);
       put (i, n - i, ~speed, 20.0);
       put (size - i, n + i, ~speed, 30.0)))
  end

fun clear a = Array.modify (fn _ => 0.0) a

(* Runs the frames.  Points are added in the first, then after 5 frames
   without, then after 6 and so on. *)
fun run fluid =
  let
    val {densityBefore, uBefore, vBefore, ...} : fluid = fluid
    fun loop (frame, wait, pause) =
      if frame > frames then ()
      else
        (clear densityBefore;
         clear uBefore;
         clear vBefore;
         if wait = 0 then addPoints fluid else ();
         stepVelocity fluid;
         stepDensity fluid;
         if wait = 0 then loop (frame + 1, pause, pause + 1)
         else loop (frame + 1, wait - 1, pause))
  in loop (1, 0, 5) end

(* The sum of ten times the density of each cell, each cut to an integer. *)
fun benchmark () =
  let
    fun field () = Array.array (cells, 0.0)
    val density = field ()
  in
    run {density = density, densityBefore = field (), u = field (),
         uBefore = field (), v = field (), vBefore = field ()};
    Array.foldl (fn (d, sum) => sum + Real.trunc (d * 10.0)) 0 density
  end

val check = 913

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
