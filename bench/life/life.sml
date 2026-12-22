(* Life, ported from the SML/NJ benchmark suite's programs/life, which is
   from Reade's book.

   COPYRIGHT (c) 2021 The Fellowship of SML/NJ (https://smlnj.org)
   All rights reserved.

   Copyright (c) 2024, Standard ML of New Jersey

   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions are met:

   1. Redistributions of source code must retain the above copyright notice, this
      list of conditions and the following disclaimer.

   2. Redistributions in binary form must reproduce the above copyright notice,
      this list of conditions and the following disclaimer in the documentation
      and/or other materials provided with the distribution.

   3. Neither the name of the copyright holder nor the names of its
      contributors may be used to endorse or promote products derived from
      this software without specific prior written permission.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
   AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
   IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
   DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
   FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
   DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
   SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
   CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
   OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
   OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

   main () runs the benchmark [iterations] times and returns 27271, the check
   value, or the first result that differs from it. One iteration runs 10
   generations of a glider gun and takes a checksum of the live cells. *)

val iterations = 1

fun revAppend ([], l) = l
  | revAppend (x :: r, l) = revAppend (r, x :: l)

fun rev l = revAppend (l, [])

fun accumulate f =
  let
    fun foldf a [] = a
      | foldf a (b :: x) = foldf (f a b) x
  in foldf end

fun filter p l =
  let fun consifp x a = if p a then a :: x else x
  in rev (accumulate consifp [] l) end

fun exists p =
  let
    fun existsp [] = false
      | existsp (a :: x) = if p a then true else existsp x
  in existsp end

fun equal (a1 : int, b1 : int) (a2, b2) = a1 = a2 andalso b1 = b2

fun member x a = exists (equal a) x

fun C f x y = f y x

fun cons a x = a :: x

fun revonto x = accumulate (C cons) x

fun length x = let fun count n _ = n + 1 in accumulate count 0 x end

fun lexless (a1 : int, b1 : int) (a2, b2) =
  if a2 < a1 then true else if a2 = a1 then b2 < b1 else false

fun lexgreater pr1 pr2 = lexless pr2 pr1

fun lexordset [] = []
  | lexordset (a :: x) =
      lexordset (filter (lexless a) x) @ [a]
      @ lexordset (filter (lexgreater a) x)

fun collect f list =
  let
    fun accumf sofar [] = sofar
      | accumf sofar (a :: x) = accumf (revonto sofar (f a)) x
  in accumf [] list end

(* The coordinates that occur exactly 3 times in x. *)
fun occurs3 x =
  let
    fun diff x y = filter (not o member y) x
    fun f xover x3 _ _ [] = diff x3 xover
      | f xover x3 x2 x1 (a :: x) =
          if member xover a then f xover x3 x2 x1 x
          else if member x3 a then f (a :: xover) x3 x2 x1 x
          else if member x2 a then f xover (a :: x3) x2 x1 x
          else if member x1 a then f xover x3 (a :: x2) x1 x
          else f xover x3 x2 (a :: x1) x
  in f [] [] [] [] x end

signature GENERATION =
sig
  type generation
  val alive : generation -> (int * int) list
  val mkgen : (int * int) list -> generation
  val mk_nextgen_fn :
    (int * int -> (int * int) list) -> generation -> generation
end

structure Generation :> GENERATION =
struct
  datatype generation = GEN of (int * int) list
  fun alive (GEN livecoords) = livecoords
  fun mkgen coordlist = GEN (lexordset coordlist)
  fun mk_nextgen_fn neighbours gen =
    let
      val living = alive gen
      val isalive = member living
      val liveneighbours = length o filter isalive o neighbours
      fun twoorthree n = n = 2 orelse n = 3
      val survivors = filter (twoorthree o liveneighbours) living
      val newnbrlist = collect (filter (not o isalive) o neighbours) living
      val newborn = occurs3 newnbrlist
    in mkgen (survivors @ newborn) end
end

fun neighbours (i, j) =
  [(i - 1, j - 1), (i - 1, j), (i - 1, j + 1),
   (i, j - 1), (i, j + 1),
   (i + 1, j - 1), (i + 1, j), (i + 1, j + 1)]

fun nthgen g 0 = g
  | nthgen g i = nthgen (Generation.mk_nextgen_fn neighbours g) (i - 1)

(* A glider gun. *)
val gun = Generation.mkgen
  [(2,20),(3,19),(3,21),(4,18),(4,22),(4,23),(4,32),(5,7),(5,8),(5,18),
   (5,22),(5,23),(5,29),(5,30),(5,31),(5,32),(5,36),(6,7),(6,8),(6,18),
   (6,22),(6,23),(6,28),(6,29),(6,30),(6,31),(6,36),(7,19),(7,21),(7,28),
   (7,31),(7,40),(7,41),(8,20),(8,28),(8,29),(8,30),(8,31),(8,40),(8,41),
   (9,29),(9,30),(9,31),(9,32)]

(* A checksum of the live cells, which are in order. *)
fun benchmark () =
  accumulate (fn sum => fn (i, j) => (sum * 31 + i * 64 + j) mod 65521) 0
    (Generation.alive (nthgen gun 10))

val check = 27271

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
