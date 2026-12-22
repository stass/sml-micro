(* Mandelbrot, ported from Are We Fast Yet's Mandelbrot.java.

   This benchmark has been modified based on the SOM benchmark.

   Copyright (C) 2004-2013 Brent Fulgham

   All rights reserved.

   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright notice,
       this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright notice,
       this list of conditions and the following disclaimer in the documentation
       and/or other materials provided with the distribution.

   * Neither the name of "The Computer Language Benchmarks Game" nor the name
       of "The Computer Language Shootout Benchmarks" nor the names of its
       contributors may be used to endorse or promote products derived from this
       software without specific prior written permission.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
   AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
   IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
   DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE
   FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
   DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
   SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
   CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
   OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
   OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

   The Computer Language Benchmarks Game
   http://benchmarksgame.alioth.debian.org

    contributed by Karl von Laudermann
    modified by Jeremy Echols
    modified by Detlef Reichl
    modified by Joseph LaFata
    modified by Peter Zotov

   main () runs the benchmark [iterations] times and returns 37233, the check
   value, or the first result that differs from it. One iteration computes
   the bitmap of 50 by 50 points and adds its bytes. *)

val iterations = 1

(* The sum of the bytes of the bitmap of size by size points. *)
fun mandelbrot size =
  let
    (* 1 when the point escapes within 50 steps, 0 when it does not. *)
    fun escape (cr, ci) =
      let
        fun step (zrzr, zi, zizi, z) =
          if z >= 50 then 0
          else
            let
              val zr = zrzr - zizi + cr
              val zi = 2.0 * zr * zi + ci
              (* preserve recalculation *)
              val zrzr = zr * zr
              val zizi = zi * zi
            in
              if zrzr + zizi > 4.0 then 1 else step (zrzr, zi, zizi, z + 1)
            end
      in step (0.0, 0.0, 0.0, 0) end
    fun shiftLeft (byte, count) =
      U32.toInt (U32.shiftLeft (U32.fromInt byte, U32.fromInt count))
    fun row (y, sum) =
      if y >= size then sum
      else
        let
          val ci = 2.0 * Real.fromInt y / Real.fromInt size - 1.0
          fun column (x, byteAcc, bitNum, sum) =
            if x >= size then sum
            else
              let
                val cr = 2.0 * Real.fromInt x / Real.fromInt size - 1.5
                val byteAcc = shiftLeft (byteAcc, 1) + escape (cr, ci)
                val bitNum = bitNum + 1
              in
                (* Whole bytes need no shift, which is most of them. *)
                if bitNum = 8 then column (x + 1, 0, 0, sum + byteAcc)
                else if x = size - 1 then
                  column (x + 1, 0, 0, sum + shiftLeft (byteAcc, 8 - bitNum))
                else column (x + 1, byteAcc, bitNum, sum)
              end
        in row (y + 1, column (0, 0, 0, sum)) end
  in row (0, 0) end

fun benchmark () = mandelbrot 50

val check = 37233

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
