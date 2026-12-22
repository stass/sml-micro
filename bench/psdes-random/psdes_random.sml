(* psdes-random, ported from MLton's benchmark/tests/psdes-random.sml,
   written by Stephen Weeks after page 302 of Numerical Recipes in C.

   Copyright (C) 1999-2025 Henry Cejtin, Matthew Fluet, Suresh
      Jagannathan, and Stephen Weeks.
   Copyright (C) 1997-2000 by the NEC Research Institute

   Permission to use, copy, modify, and distribute this software and its
   documentation for any purpose and without fee is hereby granted,
   provided that the above copyright notice appear in all copies and that
   both the copyright notice and this permission notice and warranty
   disclaimer appear in supporting documentation, and that the name of
   the above copyright holders, or their entities, not be used in
   advertising or publicity pertaining to distribution of the software
   without specific, written prior permission.

   The above copyright holders disclaim all warranties with regard to
   this software, including all implied warranties of merchantability and
   fitness. In no event shall the above copyright holders be liable for
   any special, indirect or consequential damages or any damages
   whatsoever resulting from loss of use, data or profits, whether in an
   action of contract, negligence or other tortious action, arising out
   of or in connection with the use or performance of this software.

   main () runs the benchmark [iterations] times and returns 329601077, the
   check value, or the first result that differs from it. One iteration adds
   the first 5,000 numbers of a random number generator, modulo 2^32, and
   reads the sum as a signed number. *)

val iterations = 1

fun natFold (start, stop, ac, f) =
  let fun loop (i, ac) = if i = stop then ac else loop (i + 1, f (i, ac))
  in loop (start, ac) end

val niter = 4

fun make (l : word list) =
  let val a = Array.fromList l
  in fn i => Array.sub (a, i) end

val half : word = 0w16

fun reverse w = U32.orb (U32.shiftRight (w, half), U32.shiftLeft (w, half))

(* The sum of the first n numbers. *)
fun sum n =
  let
    val c1 = make [0wxbaa96887, 0wx1e17d32c, 0wx03bdcd3c, 0wx0f33d1b2]
    val c2 = make [0wx4b0f3b58, 0wxe874f0c3, 0wx6955c5a6, 0wx55a7ca46]
    fun psdes (lword, irword) =
      natFold (0, niter, (lword, irword), fn (i, (lword, irword)) =>
        let
          val ia = U32.xorb (irword, c1 i)
          val itmpl = U32.andb (ia, 0wxffff)
          val itmph = U32.shiftRight (ia, half)
          val ib = itmpl * itmpl + U32.notb (itmph * itmph)
        in
          (irword,
           U32.xorb (lword, itmpl * itmph + U32.xorb (c2 i, reverse ib)))
        end)
    val lword = ref (0w13 : word)
    val irword = ref (0w14 : word)
    val needTo = ref true
    fun word () =
      if !needTo then
        let val (l, i) = psdes (!lword, !irword) in
          lword := l;
          irword := i;
          needTo := false;
          l
        end
      else (needTo := true; !irword)
    fun loop (i, w) = if i = 0 then w else loop (i - 1, w + word ())
  in loop (n, 0w0) end

fun benchmark () = Int.fromBits (sum 5000)

val check = 329601077

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
