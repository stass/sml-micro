(* Storage, ported from Are We Fast Yet's Storage.java and som/Random.java.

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

   main () runs the benchmark [innerIterations] times and returns 22420, the
   sum of the leaf lengths, when every run verifies, or ~1 when one does
   not.  The original's arrays of objects are a datatype: a leaf is an array
   of as many words as the original's array of nulls, an inner node an
   array of four trees.  The random generator's [& 65535] of a
   non-negative value is [mod 65536] here, since the signed integer has no
   bit operations. *)

val innerIterations = 1

(* AWFY's random generator: a seed advanced on each call. *)
fun next seed =
  (seed := (!seed * 1309 + 13849) mod 65536;
   !seed)

datatype tree = Leaf of int array | Node of tree array

fun buildTreeDepth (count, leafSum, random, depth) =
  (count := !count + 1;
   if depth = 1 then
     let val leaf = Array.array (next random mod 10 + 1, 0)
     in leafSum := !leafSum + Array.length leaf; Leaf leaf end
   else
     Node (Array.tabulate
             (4, fn _ => buildTreeDepth (count, leafSum, random, depth - 1))))

fun benchmark count =
  let val leafSum = ref 0
  in
    count := 0;
    ignore (buildTreeDepth (count, leafSum, ref 74755, 7));
    !leafSum
  end

fun verifyResult (count, result) = result = 22420 andalso !count = 5461

fun innerBenchmarkLoop (count, n) =
  if n = 0 then 22420
  else if verifyResult (count, benchmark count) then innerBenchmarkLoop (count, n - 1)
  else ~1

fun main () = innerBenchmarkLoop (ref 0, innerIterations)
