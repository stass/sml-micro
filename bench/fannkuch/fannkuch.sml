(* fannkuch, ported from the SML/NJ benchmark suite's programs/fannkuch.

   COPYRIGHT (c) 2026 The Fellowship of SML/NJ (https://smlnj.org)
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

   main () runs the benchmark [iterations] times and returns 228016, the
   check value, or the first result that differs from it. One iteration runs
   fannkuch 7: over the 5,040 permutations of 7 numbers, the checksum of the
   flips that bring 0 to the front, times 1,000, plus the most flips. *)

val iterations = 1

fun for (start, stop, f) =
  let fun lp i = if i <= stop then (f i; lp (i + 1)) else ()
  in lp start end

(* The number of flips before 0 is the first element. *)
fun countFlips perm =
  let
    fun loop c =
      let val k = Array.sub (perm, 0) in
        if k = 0 then c
        else
          (* reverse the elements [0..k] *)
          (for (0, k div 2, fn i =>
             let
               val ki = k - i
               val permI = Array.sub (perm, i)
             in
               Array.update (perm, i, Array.sub (perm, ki));
               Array.update (perm, ki, permI)
             end);
           loop (c + 1))
      end
  in loop 0 end

fun fannkuch n =
  let
    val perm = Array.array (n, 0)
    val perm1 = Array.tabulate (n, fn i => i)
    val count = Array.array (n, 0)
    fun setCounts r =
      if r = 1 then 1 else (Array.update (count, r - 1, r); setCounts (r - 1))
    (* Makes perm1 the next permutation; the answer is 0 after the last. *)
    fun next r =
      if r = n then 0
      else
        let val t = Array.sub (perm1, 0) in
          for (0, r - 1, fn i =>
            Array.update (perm1, i, Array.sub (perm1, i + 1)));
          Array.update (perm1, r, t);
          Array.update (count, r, Array.sub (count, r) - 1);
          if Array.sub (count, r) > 0 then r else next (r + 1)
        end
    fun loop (0, maxFlips, checkSum, _) = (maxFlips, checkSum)
      | loop (r, maxFlips, checkSum, nPerm) =
          let
            val () = for (0, n - 1, fn i =>
              Array.update (perm, i, Array.sub (perm1, i)))
            val r = setCounts r
            val nFlips = countFlips perm
            val checkSum =
              if nPerm mod 2 = 0 then checkSum + nFlips else checkSum - nFlips
          in loop (next r, Int.max (maxFlips, nFlips), checkSum, nPerm + 1) end
  in loop (n, 0, 0, 0) end

fun benchmark () =
  let val (maxFlips, checkSum) = fannkuch 7
  in checkSum * 1000 + maxFlips end

val check = 228016

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
