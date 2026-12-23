(* recursive, ported from SunSpider's controlflow-recursive, which Isaac
   Gouy contributed to the Computer Language Shootout, now the Benchmarks
   Game.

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

   main () runs the benchmark [iterations] times and returns 57775, the check
   value, or the first result that differs from it.  One iteration computes
   Ackermann's function, a Fibonacci number and Takeuchi's function at three
   sizes each and adds up the values. *)

val iterations = 1

fun ack (0, n) = n + 1
  | ack (m, 0) = ack (m - 1, 1)
  | ack (m, n) = ack (m - 1, ack (m, n - 1))

fun fib n = if n < 2 then 1 else fib (n - 2) + fib (n - 1)

fun tak (x, y, z) =
  if y >= x then z
  else tak (tak (x - 1, y, z), tak (y - 1, z, x), tak (z - 1, x, y))

fun benchmark () =
  let
    fun sum (i, total) =
      if i > 5 then total
      else
        sum (i + 1,
          total + ack (3, i) + fib (17 + i)
            + tak (3 * i + 3, 2 * i + 2, i + 1))
  in sum (3, 0) end

val check = 57775

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
