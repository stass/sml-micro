(* partial-sums, ported from SunSpider's math-partial-sums, which Isaac Gouy
   contributed to the Computer Language Shootout, now the Benchmarks Game.

   Copyright (c) 2004-2008 Brent Fulgham, 2005-2025 Isaac Gouy
   All rights reserved.

   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions are
   met:

   - Redistributions of source code must retain the above copyright notice,
     this list of conditions and the following disclaimer.
   - Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
   - Neither the name "The Computer Language Benchmarks Game" nor the name
     "The Benchmarks Game" nor the name "The Computer Language Shootout
     Benchmarks" nor the names of its contributors may be used to endorse
     or promote products derived from this software without specific prior
     written permission.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
   IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
   THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
   PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR
   CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
   EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
   PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
   PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
   LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
   NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
   SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

   main () runs the benchmark [iterations] times and returns 36900, the
   check value, or the first result that differs from it.  One iteration
   adds up the first [terms] terms of nine series and takes a checksum of
   the sums. *)

val iterations = 1

val terms = 2048

val twoThirds = 2.0 / 3.0

(* The sums of the first n terms of each series, in the source's order. *)
fun partial n =
  let
    fun add (i, sign, powers, roots, products, flintHills, cooksonHills,
             harmonic, zeta, alternating, gregory) =
      if i > n then
        [powers, roots, products, flintHills, cooksonHills, harmonic, zeta,
         alternating, gregory]
      else
        let
          val k = Real.fromInt i
          val square = k * k
          val cube = square * k
          val sine = Math.sin k
          val cosine = Math.cos k
        in
          add (i + 1, ~ sign,
            powers + Math.pow (twoThirds, k - 1.0),
            roots + Math.pow (k, ~0.5),
            products + 1.0 / (k * (k + 1.0)),
            flintHills + 1.0 / (cube * sine * sine),
            cooksonHills + 1.0 / (cube * cosine * cosine),
            harmonic + 1.0 / k,
            zeta + 1.0 / square,
            alternating + sign / k,
            gregory + sign / (2.0 * k - 1.0))
        end
  in add (1, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) end

(* A sum to six decimal places: `sin`, `cos` and `pow` may differ in the
   last bit from one library to another. *)
fun mix (x, sum) = (sum * 31 + Real.floor (x * 1000000.0) mod 65521) mod 65521

fun benchmark () = List.foldl mix 0 (partial terms)

val check = 36900

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
