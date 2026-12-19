(* Bounce, ported from Are We Fast Yet's Bounce.java and som/Random.java.

   This code is based on the SOM class library.

   Copyright (c) 2001-2016 see AUTHORS.md file

   Permission is hereby granted, free of charge, to any person obtaining a copy
   of this software and associated documentation files (the 'Software'), to deal
   in the Software without restriction, including without limitation the rights
   to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
   copies of the Software, and to permit persons to whom the Software is
   furnished to do so, subject to the following conditions:

   The above copyright notice and this permission notice shall be included in
   all copies or substantial portions of the Software.

   THE SOFTWARE IS PROVIDED 'AS IS', WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
   IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
   FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
   AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
   LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
   OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
   THE SOFTWARE.

   main () runs the benchmark [innerIterations] times and returns 1331, the
   number of bounces, when every run verifies, or ~1 when one does not.  The
   random generator's [& 65535] of a non-negative value is [mod 65536]
   here, since the signed integer has no bit operations; the original's
   [%] of a non-negative value is [mod]. *)

val innerIterations = 1

(* AWFY's random generator: a seed advanced on each call. *)
fun next seed =
  (seed := (!seed * 1309 + 13849) mod 65536;
   !seed)

type ball = {x : int ref, y : int ref, xVel : int ref, yVel : int ref}

fun newBall random : ball =
  let
    val x = next random mod 500
    val y = next random mod 500
    val xVel = next random mod 300 - 150
    val yVel = next random mod 300 - 150
  in
    {x = ref x, y = ref y, xVel = ref xVel, yVel = ref yVel}
  end

fun bounce ({x, y, xVel, yVel} : ball) =
  let
    val xLimit = 500
    val yLimit = 500
    val () = x := !x + !xVel
    val () = y := !y + !yVel
    (* The original's local [bounced], set by each of the four tests. *)
    val b1 = if !x > xLimit then (x := xLimit; xVel := ~(abs (!xVel)); true) else false
    val b2 = if !x < 0 then (x := 0; xVel := abs (!xVel); true) else false
    val b3 = if !y > yLimit then (y := yLimit; yVel := ~(abs (!yVel)); true) else false
    val b4 = if !y < 0 then (y := 0; yVel := abs (!yVel); true) else false
  in
    b1 orelse b2 orelse b3 orelse b4
  end

fun benchmark () =
  let
    val random = ref 74755
    val ballCount = 100
    val bounces = ref 0
    val balls = Array.tabulate (ballCount, fn _ => newBall random)
    fun loop i =
      if i >= 50 then ()
      else
        (Array.app (fn ball => if bounce ball then bounces := !bounces + 1 else ())
           balls;
         loop (i + 1))
  in
    loop 0;
    !bounces
  end

fun verifyResult result = result = 1331

fun innerBenchmarkLoop n =
  if n = 0 then 1331
  else if verifyResult (benchmark ()) then innerBenchmarkLoop (n - 1)
  else ~1

fun main () = innerBenchmarkLoop innerIterations
