(* Sieve, ported from Are We Fast Yet's Sieve.java.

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

   main () runs the benchmark [iterations] times and returns 669, the check
   value, or the first result that differs from it. One iteration counts the
   primes up to 5,000. *)

val iterations = 1

(* The number of primes up to size, by the sieve of Eratosthenes over
   flags. *)
fun sieve (flags, size) =
  let
    fun clear (k, i) =
      if k <= size then (Array.update (flags, k - 1, false); clear (k + i, i))
      else ()
    fun loop (i, primeCount) =
      if i > size then primeCount
      else if Array.sub (flags, i - 1) then
        (clear (i + i, i); loop (i + 1, primeCount + 1))
      else loop (i + 1, primeCount)
  in loop (2, 0) end

fun benchmark () = sieve (Array.array (5000, true), 5000)

val check = 669

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
