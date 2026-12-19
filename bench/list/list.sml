(* List, ported from Are We Fast Yet's List.java.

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

   A list-based version of tak.  main () runs the benchmark [innerIterations]
   times and returns 65, the result's length plus its sum, when every run
   verifies, or ~1 when one does not.  The original's nullable Element is
   an [element option]. *)

val innerIterations = 1

datatype element = Element of {value : int, next : element option}

fun sum (Element {value, next = NONE}) = value
  | sum (Element {value, next = SOME next}) = value + sum next

fun length (Element {next = NONE, ...}) = 1
  | length (Element {next = SOME next, ...}) = 1 + length next

fun next (Element {next, ...}) = next

fun makeList len =
  if len = 0 then NONE
  else SOME (Element {value = len, next = makeList (len - 1)})

fun isShorterThan (_, NONE) = false
  | isShorterThan (NONE, SOME _) = true
  | isShorterThan (SOME x, SOME y) = isShorterThan (next x, next y)

(* The tail of a list the original dereferences; an empty one is its null
   pointer exception. *)
fun tail (SOME element) = next element
  | tail NONE = General.unreachable ()

fun tak (count, x, y, z) =
  (count := !count + 1;
   if isShorterThan (y, x) then
     tak (count,
          tak (count, tail x, y, z),
          tak (count, tail y, z, x),
          tak (count, tail z, x, y))
   else z)

fun benchmark count =
  (count := 0;
   case tak (count, makeList 15, makeList 10, makeList 6) of
     SOME result => length result + sum result
   | NONE => General.unreachable ())

fun verifyResult (count, result) = result = 65 andalso !count = 2809

fun innerBenchmarkLoop (count, n) =
  if n = 0 then 65
  else if verifyResult (count, benchmark count) then innerBenchmarkLoop (count, n - 1)
  else ~1

fun main () = innerBenchmarkLoop (ref 0, innerIterations)
