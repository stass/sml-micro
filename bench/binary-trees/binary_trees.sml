(* binary-trees, ported from the Computer Language Benchmarks Game's C
   program binarytrees.gcc-1, contributed by Kevin Carson.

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

   main () runs the program at size [n] and returns the sum of every check
   the original prints: the stretch tree's, each depth's and the long-lived
   tree's.  A node is allocated for every tree, a leaf too, as the
   original's one allocation per node; a leaf's children are [Empty], the
   original's null pointers.  The collector frees what the original frees
   by hand. *)

val n = 10

datatype tree = Empty | Node of tree * tree

fun itemCheck (Node (Empty, _)) = 1
  | itemCheck (Node (left, right)) = 1 + itemCheck left + itemCheck right
  | itemCheck Empty = General.unreachable ()

fun bottomUpTree depth =
  if depth > 0 then Node (bottomUpTree (depth - 1), bottomUpTree (depth - 1))
  else Node (Empty, Empty)

(* The original's pow (2, k), in integers. *)
fun powerOfTwo k = if k = 0 then 1 else 2 * powerOfTwo (k - 1)

(* The checks of [iterations] trees of [depth] made and dropped in turn. *)
fun churn (depth, iterations) =
  let
    fun loop (i, check) =
      if i > iterations then check
      else loop (i + 1, check + itemCheck (bottomUpTree depth))
  in
    loop (1, 0)
  end

fun main () =
  let
    val minDepth = 4
    val maxDepth = if minDepth + 2 > n then minDepth + 2 else n
    val stretchDepth = maxDepth + 1
    val stretchCheck = itemCheck (bottomUpTree stretchDepth)
    val longLivedTree = bottomUpTree maxDepth
    fun depths (depth, sum) =
      if depth > maxDepth then sum
      else
        depths (depth + 2,
                sum + churn (depth, powerOfTwo (maxDepth - depth + minDepth)))
    val sum = depths (minDepth, stretchCheck)
  in
    sum + itemCheck longLivedTree
  end
