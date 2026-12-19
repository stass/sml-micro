(* Permute, ported from Are We Fast Yet's Permute.java.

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

   main () runs the benchmark [innerIterations] times and returns 720, the
   checksum, when every run verifies, or ~1 when one does not.  The
   original's [& 65535] of a non-negative value is [mod 65536] here, since
   the signed integer has no bit operations. *)

val innerIterations = 1

(* The benchmark object: its fields, the array replaced on each run. *)
type permute = {count : int ref, checksum : int ref, v : int array ref}

fun swap ({v, ...} : permute, i, j) =
  let val a = !v
      val tmp = Array.sub (a, i)
  in
    Array.update (a, i, Array.sub (a, j));
    Array.update (a, j, tmp)
  end

fun permute (p as {count, checksum, v} : permute, n) =
  let
    fun loop i =
      if i < 0 then ()
      else
        (swap (p, n - 1, i);
         permute (p, n - 1);
         swap (p, n - 1, i);
         loop (i - 1))
  in
    count := !count + 1;
    if n <> 1 then (permute (p, n - 1); loop (n - 2))
    else checksum := (!checksum * 31 + Array.sub (!v, 0)) mod 65536
  end

fun benchmark (p as {count, checksum, v} : permute) =
  (count := 0;
   checksum := 0;
   v := Array.tabulate (7, fn i => i);
   permute (p, 7);
   !checksum)

fun verifyResult ({count, ...} : permute, result) =
  result = 720 andalso !count = 8660

fun innerBenchmarkLoop (p, n) =
  if n = 0 then 720
  else if verifyResult (p, benchmark p) then innerBenchmarkLoop (p, n - 1)
  else ~1

fun main () =
  innerBenchmarkLoop
    ({count = ref 0, checksum = ref 0, v = ref (Array.array (0, 0))},
     innerIterations)
