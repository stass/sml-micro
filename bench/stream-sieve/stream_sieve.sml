(* stream-sieve, ported from the SML/NJ benchmark suite's
   programs/stream-sieve.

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

   main () runs the benchmark [iterations] times and returns 877, the check
   value, or the first result that differs from it. One iteration finds the
   prime with 150 primes below it, by a sieve of lazy streams. *)

val iterations = 1

signature STREAMS =
sig
  type 'a t
  val make : 'a * (unit -> 'a t) -> 'a t
  val unfold : 'a t -> 'a * 'a t
  val get : 'a t * int -> 'a
end

structure Streams :> STREAMS =
struct
  datatype 'a t = S of 'a * (unit -> 'a t)
  val make = S
  fun unfold (S (fst, thunk)) = (fst, thunk ())
  fun get (S (fst, _), 0) = fst
    | get (S (_, thunk), n) = get (thunk (), n - 1)
end

fun countFromN n = Streams.make (n, fn () => countFromN (n + 1))

fun sift (n, strm) =
  let val (k, strm') = Streams.unfold strm in
    if Int.rem (k, n) = 0 then sift (n, strm')
    else Streams.make (k, fn () => sift (n, strm'))
  end

(* Sieve of Eratosthenes *)
fun sieve strm =
  let val (k, strm') = Streams.unfold strm
  in Streams.make (k, fn () => sieve (sift (k, strm'))) end

fun primes () = sieve (countFromN 2)

fun benchmark () = Streams.get (primes (), 150)

val check = 877

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
