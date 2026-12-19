(* Towers, ported from Are We Fast Yet's Towers.java.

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

   main () runs the benchmark [innerIterations] times and returns 8191, the
   number of moves, when every run verifies, or ~1 when one does not.  A
   disk placed on a smaller one, or taken from an empty pile, ends the
   process with the fault Unreachable, where the original throws. *)

val innerIterations = 1

datatype disk = Disk of {size : int, next : disk option ref}

type towers = {piles : disk option array, movesDone : int ref}

fun pushDisk ({piles, ...} : towers, disk as Disk {size, next}, pile) =
  let val top = Array.sub (piles, pile)
  in
    (case top of
       SOME (Disk {size = topSize, ...}) =>
         if size >= topSize then General.unreachable () else ()
     | NONE => ());
    next := top;
    Array.update (piles, pile, SOME disk)
  end

fun popDiskFrom ({piles, ...} : towers, pile) =
  case Array.sub (piles, pile) of
    NONE => General.unreachable ()
  | SOME (top as Disk {next, ...}) =>
      (Array.update (piles, pile, !next); next := NONE; top)

fun moveTopDisk (towers as {movesDone, ...} : towers, fromPile, toPile) =
  (pushDisk (towers, popDiskFrom (towers, fromPile), toPile);
   movesDone := !movesDone + 1)

fun buildTowerAt (towers, pile, disks) =
  if disks < 0 then ()
  else
    (pushDisk (towers, Disk {size = disks, next = ref NONE}, pile);
     buildTowerAt (towers, pile, disks - 1))

fun moveDisks (towers, disks, fromPile, toPile) =
  if disks = 1 then moveTopDisk (towers, fromPile, toPile)
  else
    let val otherPile = (3 - fromPile) - toPile
    in
      moveDisks (towers, disks - 1, fromPile, otherPile);
      moveTopDisk (towers, fromPile, toPile);
      moveDisks (towers, disks - 1, otherPile, toPile)
    end

fun benchmark () =
  let val towers = {piles = Array.array (3, NONE), movesDone = ref 0}
  in
    buildTowerAt (towers, 0, 13);
    #movesDone towers := 0;
    moveDisks (towers, 13, 0, 1);
    !(#movesDone towers)
  end

fun verifyResult result = result = 8191

fun innerBenchmarkLoop n =
  if n = 0 then 8191
  else if verifyResult (benchmark ()) then innerBenchmarkLoop (n - 1)
  else ~1

fun main () = innerBenchmarkLoop innerIterations
