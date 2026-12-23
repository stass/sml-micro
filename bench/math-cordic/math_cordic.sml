(* math-cordic: the sine and cosine of an angle by CORDIC, ported from
   SunSpider's math-cordic.js.

   Copyright (C) Rich Moore.  All rights reserved.

   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions
   are met:
   1. Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.
   2. Redistributions in binary form must reproduce the above copyright
      notice, this list of conditions and the following disclaimer in the
      documentation and/or other materials provided with the distribution.

   THIS SOFTWARE IS PROVIDED BY CONTRIBUTORS ``AS IS'' AND ANY
   EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
   IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
   PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL APPLE INC. OR
   CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
   EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
   PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
   PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
   OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
   (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
   OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

   main () runs the benchmark [iterations] times and returns 414502, the check
   value, or the first result that differs from it. One iteration takes the
   sine times the cosine of one angle 1,000 times and gives 1,000 times their
   sum, cut to an integer. *)

val iterations = 1

(* Numbers with 16 bits after the point, kept as reals: a coordinate keeps
   the fraction below them, and only the part of it that is added to the other
   coordinate is cut to such a number. *)
fun fixed x = x * 65536.0
fun float x = x / 65536.0

(* The product of the cosines of the angles.  The turns leave out the cosines,
   which together lengthen the point's distance from the origin by the inverse
   of this, so the point starts at this distance to end at 1. *)
val gain = 0.6072529350

(* The angle in degrees whose tangent is 2 to the power ~i, for each step i. *)
val angles = Vector.map fixed (vector
  [45.0, 26.565, 14.0362, 7.12502, 3.57633, 1.78991, 0.895174, 0.447614,
   0.223811, 0.111906, 0.055953, 0.027977])

(* x cut to an integer and divided by 2 to the power step, rounded down. *)
fun shift (x, step) =
  Real.fromInt (Int.fromBits (
    U32.shiftRightArithmetic (Int.toBits (Real.trunc x), U32.fromInt step)))

(* The sine times the cosine of target, in degrees: the point (gain, 0) is
   turned by each angle in turn, toward target. *)
fun sineTimesCosine target =
  let
    val target = fixed target
    fun loop (step, x, y, angle) =
      if step = Vector.length angles then float x * float y
      else
        let val turn = Vector.sub (angles, step) in
          if target > angle then
            loop (step + 1, x - shift (y, step), shift (x, step) + y,
              angle + turn)
          else
            loop (step + 1, x + shift (y, step), y - shift (x, step),
              angle - turn)
        end
  in loop (0, fixed gain, 0.0, 0.0) end

val target = 28.027

fun benchmark () =
  let
    fun loop (0, total) = Real.trunc (total * 1000.0)
      | loop (n, total) = loop (n - 1, total + sineTimesCosine target)
  in loop (1000, 0.0) end

val check = 414502

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
