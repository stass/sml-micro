(* Queens, ported from Are We Fast Yet's Queens.java.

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

   main () runs the benchmark [innerIterations] times and returns 20884, the
   checksum, when every run verifies, or ~1 when one does not.  The
   original's [& 65535] of a non-negative value is [mod 65536] here, since
   the signed integer has no bit operations. *)

val innerIterations = 1

(* The benchmark object: its fields, the arrays replaced on each solve. *)
type queens =
  {freeMaxs : bool array ref, freeRows : bool array ref,
   freeMins : bool array ref, queenRows : int array ref,
   count : int ref, checksum : int ref}

fun getRowColumn ({freeRows, freeMaxs, freeMins, ...} : queens, r, c) =
  Array.sub (!freeRows, r) andalso Array.sub (!freeMaxs, c + r)
  andalso Array.sub (!freeMins, c - r + 7)

fun setRowColumn ({freeRows, freeMaxs, freeMins, ...} : queens, r, c, v) =
  (Array.update (!freeRows, r, v);
   Array.update (!freeMaxs, c + r, v);
   Array.update (!freeMins, c - r + 7, v))

fun placeQueen (q as {count, queenRows, ...} : queens, c) =
  let
    fun tryRow r =
      if r >= 8 then false
      else if getRowColumn (q, r, c) then
        (Array.update (!queenRows, r, c);
         setRowColumn (q, r, c, false);
         if c = 7 then true
         else if placeQueen (q, c + 1) then true
         else (setRowColumn (q, r, c, true); tryRow (r + 1)))
      else tryRow (r + 1)
  in
    count := !count + 1;
    tryRow 0
  end

fun solve (q as {freeRows, freeMaxs, freeMins, queenRows, checksum, ...} : queens) =
  let
    val () = freeRows := Array.array (8, true)
    val () = freeMaxs := Array.array (16, true)
    val () = freeMins := Array.array (16, true)
    val () = queenRows := Array.array (8, ~1)
    val result = placeQueen (q, 0)
  in
    checksum :=
      ((!checksum * 31 + Array.sub (!queenRows, 0)) * 31
       + Array.sub (!queenRows, 7)) mod 65536;
    result
  end

fun benchmark (q as {count, checksum, ...} : queens) =
  let
    fun loop (i, result) =
      if i >= 10 then result else loop (i + 1, result andalso solve q)
  in
    count := 0;
    checksum := 0;
    loop (0, true)
  end

fun verifyResult ({count, checksum, ...} : queens, result) =
  result andalso !count = 1130 andalso !checksum = 20884

fun innerBenchmarkLoop (q, n) =
  if n = 0 then 20884
  else if verifyResult (q, benchmark q) then innerBenchmarkLoop (q, n - 1)
  else ~1

fun main () =
  let
    val empty = Array.array (0, false)
    val q =
      {freeMaxs = ref empty, freeRows = ref empty, freeMins = ref empty,
       queenRows = ref (Array.array (0, 0)), count = ref 0, checksum = ref 0}
  in
    innerBenchmarkLoop (q, innerIterations)
  end
