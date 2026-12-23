(* fasta, ported from SunSpider's string-fasta, which Ian Osgood contributed
   to the Computer Language Shootout, now the Benchmarks Game.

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

   main () runs the benchmark [iterations] times and returns 50611, the check
   value, or the first result that differs from it.  One iteration cuts one
   sequence of letters into lines, draws two more at random from tables of
   frequencies, and takes a checksum of the lines. *)

val iterations = 1

(* The size of the program, 7 in the source. *)
val count = 1

val lineSize = 60

val alu =
  "GGCCGGGCGCGGTGGCTCACGCCTGTAATCCCAGCACTTTGG\
  \GAGGCCGAGGCGGGCGGATCACCTGAGGTCAGGAGTTCGAGA\
  \CCAGCCTGGCCAACATGGTGAAACCCCGTCTCTACTAAAAAT\
  \ACAAAAATTAGCCGGGCGTGGTGGCGCGCGCCTGTAATCCCA\
  \GCTACTCGGGAGGCTGAGGCAGGAGAATCGCTTGAACCCGGG\
  \AGGCGGAGGTTGCAGTGAGCCGAGATCGCGCCACTGCACTCC\
  \AGCCTGGGCGACAGAGCGAGACTCCGTCTCAAAAA"

(* The letters of a random sequence, each with its frequency. *)
type frequencies = (char * real) list

val iub : frequencies =
  [(#"a", 0.27), (#"c", 0.12), (#"g", 0.12), (#"t", 0.27), (#"B", 0.02),
   (#"D", 0.02), (#"H", 0.02), (#"K", 0.02), (#"M", 0.02), (#"N", 0.02),
   (#"R", 0.02), (#"S", 0.02), (#"V", 0.02), (#"W", 0.02), (#"Y", 0.02)]

val homoSapiens : frequencies =
  [(#"a", 0.3029549426680), (#"c", 0.1979883004921),
   (#"g", 0.1975473066391), (#"t", 0.3015094502008)]

(* Each letter with the sum of the frequencies up to its own. *)
fun cumulative (frequencies : frequencies) : frequencies =
  let
    fun from (_, []) = []
      | from (sum, (letter, frequency) :: rest) =
          (letter, sum + frequency) :: from (sum + frequency, rest)
  in from (0.0, frequencies) end

(* The first letter whose sum is above r, the last one if none is. *)
fun pick (_, []) = General.unreachable ()
  | pick (_, [(letter, _)]) = letter
  | pick (r : real, (letter, sum) :: rest) =
      if r < sum then letter else pick (r, rest)

(* A random number from 0 up to 1, of the generator whose state is last. *)
fun random last =
  (last := (!last * 3877 + 29573) mod 139968;
   Real.fromInt (!last) / 139968.0)

(* A checksum of a line's size and of its first and last letters. *)
fun mix (sum, line) =
  let
    val size = String.size line
    val ends =
      Char.ord (String.sub (line, 0)) + Char.ord (String.sub (line, size - 1))
  in ((sum * 31 + size) * 31 + ends) mod 65521 end

(* The first n letters of text over and over, in lines. *)
fun repeated (n, text, sum) =
  let
    val size = String.size text
    fun lines (0, _, sum) = sum
      | lines (n, start, sum) =
          let
            val length = Int.min (n, lineSize)
            val stop = start + length
            val (line, next) =
              if stop < size then (String.substring (text, start, length), stop)
              else
                (String.extract (text, start, NONE)
                   ^ String.substring (text, 0, stop - size),
                 stop - size)
          in lines (n - length, next, mix (sum, line)) end
  in lines (n, 0, sum) end

(* n random letters, in lines. *)
fun drawn (n, frequencies, last, sum) =
  let
    val letters = cumulative frequencies
    fun lines (0, sum) = sum
      | lines (n, sum) =
          let
            val length = Int.min (n, lineSize)
            val line =
              String.implode
                (List.tabulate (length, fn _ => pick (random last, letters)))
          in lines (n - length, mix (sum, line)) end
  in lines (n, sum) end

fun benchmark () =
  let
    val last = ref 42
    val sum = repeated (2 * count * 100000, alu, 0)
    val sum = drawn (3 * count * 1000, iub, last, sum)
  in drawn (5 * count * 1000, homoSapiens, last, sum) end

val check = 50611

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
