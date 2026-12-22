(* mpuz, ported from MLton's benchmark/tests/mpuz.sml, written by Stephen
   Weeks, loosely after a solution by Laurent Vaucher.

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

   main () runs the benchmark [iterations] times and returns 2841, the check
   value, or the first result that differs from it. One iteration solves the
   multiplication puzzle AB * CD = AABC, whose rows are EDC and AAD, by
   trying every assignment of digits to its letters. *)

val iterations = 1

fun fold (l, b, f) =
  let
    fun loop ([], b) = b
      | loop (x :: l, b) = loop (l, f (x, b))
  in loop (l, b) end

fun foreach (l, f) = fold (l, (), fn (x, ()) => f x)

(* A row of the puzzle: its letters, the most significant first. *)
type row = char vector

fun foldRow (s : row, b, f) =
  let
    val n = Vector.length s
    fun loop (i, b) =
      if i = n then b else loop (i + 1, f (Vector.sub (s, i), b))
  in loop (0, b) end

(* Solves the multiplication a * b, where c is a times b's last letter, d is
   a times b's first letter and e the product.  The answer is the sum over
   the solutions of the letters' values read as one decimal number. *)
fun solve (a, b, c, d, e) =
  let
    val letters =
      fold ([a, b, c, d, e], [], fn (s, letters) =>
        foldRow (s, letters, fn (c, letters) =>
          if List.exists (fn c' => c = c') letters then letters
          else c :: letters))
    val letterValues = Array.array (Char.maxOrd + 1, 0)
    fun letterValue c = Array.sub (letterValues, Char.ord c)
    fun setLetterValue (c, v) = Array.update (letterValues, Char.ord c, v)
    fun stringValue s = foldRow (s, 0, fn (c, v) => v * 10 + letterValue c)
    val found = ref 0
    fun addResult () =
      found := !found + fold (letters, 0, fn (c, v) => v * 10 + letterValue c)
    fun testOk () =
      let
        val b0 = letterValue (Vector.sub (b, 1))
        val b1 = letterValue (Vector.sub (b, 0))
        val a = stringValue a
        val b = stringValue b
        val c = stringValue c
        val d = stringValue d
        val e = stringValue e
      in
        if a * b0 = c andalso a * b1 = d andalso a * b = e
          andalso c + d * 10 = e
        then addResult ()
        else ()
      end
    val values =
      List.map (fn v => (v, ref false)) [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
    (* Tries all assignments of values to letters. *)
    fun loop letters =
      case letters of
        [] => testOk ()
      | c :: letters =>
          foreach (values, fn (v, r) =>
            if !r then ()
            else
              (r := true;
               setLetterValue (c, v);
               loop letters;
               r := false))
  in
    loop letters;
    !found
  end

fun benchmark () =
  solve
    (vector [#"A", #"B"], vector [#"C", #"D"], vector [#"E", #"D", #"C"],
     vector [#"A", #"A", #"D"], vector [#"A", #"A", #"B", #"C"])

val check = 2841

fun main () =
  let
    fun run n =
      if n = 0 then check
      else
        let val result = benchmark ()
        in if result <> check then result else run (n - 1) end
  in run iterations end
