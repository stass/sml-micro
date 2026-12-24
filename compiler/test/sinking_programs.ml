(* Sinking_programs: programs that do work one path needs above the test that
   chooses the path.

   Each computes a value, loads a field or makes a flat constructor, then
   tests something the value is not in: with the value read on one side, on
   two sides that meet, past a loop or in one, past a call that allocates, or
   nowhere on the path taken, where the work may fault.  The arguments come
   from loops or from functions, so no stage knows them. *)

open Build_programs

let value name text = { name; text; outcome = Value }
let fault name text = { name; text; outcome = Fault }

let programs =
  [
    value "sums and products of reals read on one side"
      "fun f (x : real, y : real, n : int) =\n\
      \  let val s = x + y val p = x * y val d = x / y in\n\
      \    if n = 0 then 1.0 else if n = 1 then s else if n = 2 then p + s else d - p\n\
      \  end\n\
       fun loop (n, a) = if n = 4 then a else loop (n + 1, a * 10.0 + f (6.0, 1.5, n))\n\
       fun main () = Real.trunc (loop (0, 0.0))";
    value "words read on two sides that meet"
      "fun f (x : u32, y : u32, n : int) =\n\
      \  let\n\
      \    val s = x + y\n\
      \    val m = U32.xorb (s, 0w255)\n\
      \    val k = if n > 5 then s * 0w3 else if n = 2 then 0w1 else if n = 3 then m else 0w9\n\
      \  in if U32.andb (k, 0w1) = 0w1 then k + s else if n = 4 then m else 0w2 end\n\
       fun loop (n, a) = if n = 9 then a else loop (n + 1, a * 0w7 + f (a, 0wxfffffff0, n))\n\
       fun main () = U32.toInt (U32.andb (loop (0, 0w1), 0wxffffff))";
    value "the fields of a match past tests, joins and calls that allocate"
      "datatype t = E | T of int * string * int list * t\n\
       fun add (n, l) = if n = 0 then l else add (n - 1, n :: l)\n\
       fun sum (nil, a) = a | sum (x :: l, a) = sum (l, a + x)\n\
       fun f (t, n) =\n\
      \  case t of\n\
      \    E => n\n\
      \  | T (a, s, l, rest) =>\n\
      \      let val k = if n = 0 then a else if n = 1 then sum (add (5, l), 0) else if n = 2 then 7 else size s\n\
      \      in if k > 100 then f (rest, n) + a else if k > 6 then k + sum (l, 0) else f (rest, n + 1) end\n\
       fun make (n, t) = if n = 0 then t else make (n - 1, T (n * 31, if n > 2 then \"abcdefgh\" else \"q\", add (n, nil), t))\n\
       fun main () = f (make (6, E), 0) + 1000 * f (make (5, E), 1) + 100000 * f (make (4, E), 2) + 3 * f (make (3, E), 3)";
    value "work above a loop that reads it on one side of its test"
      "datatype p = P of word * word * string\n\
       fun f (P (a, b, s), n : int) =\n\
      \  let\n\
      \    val k = a * b\n\
      \    fun go (i, t : u32) = if i = n then t else if i mod 3 = 1 then go (i + 1, t + k) else go (i + 1, t * 0w5 + b)\n\
      \    val t = go (0, 0w1)\n\
      \  in if n > 6 then t + U32.fromInt (size s) else if n = 5 then k else 0w3 end\n\
       fun loop (n, a) = if n = 9 then a else loop (n + 1, U32.xorb (a, f (P (a, 0w11, \"xyz\"), n)))\n\
       fun main () = U32.toInt (U32.andb (loop (0, 0w5), 0wxffffff))";
    value "flat constructors and lengths read on one side"
      "datatype s = Idle | Busy of int * bool\n\
       fun f (a : int array, n : int) =\n\
      \  let val s = if n > 3 then Busy (n, n = 5) else Idle val t = Busy (n, true) val l = Array.length a in\n\
      \    if n = 2 then l else case (if n mod 2 = 0 then t else s) of Idle => 1 | Busy (k, b) => if b then k + l else k\n\
      \  end\n\
       fun loop (n, a) = if n = 9 then a else loop (n + 1, a * 5 + f (Array.array (n + 1, 0), n))\n\
       fun main () = loop (0, 0)";
    value "a payload used past a region and in it"
      "datatype t = E | T of int * int * t\n\
       fun f (t, n) =\n\
      \  case t of E => n\n\
      \  | T (a, b, rest) =>\n\
      \      let val x = region r limit 256 in let val c = ref a at r in (c := !c + n; if !c > 6 then !c else b) end end\n\
      \      in if x > 9 then x + b else f (rest, n + a) end\n\
       fun main () = f (T (1, 2, T (3, 4, T (5, 6, E))), 1) + 100 * f (T (1, 2, T (3, 4, E)), 8)";
    fault "a sum of ints that faults on the side that does not read it"
      "fun f (a : int, b : int, n : int) = let val s = a + b in if n = 0 then 1 else s end\n\
       fun main () = f (1, 2, 0) + f (2147483647, 1, 0)";
    fault "a quotient that faults on the side that does not read it"
      "fun f (a : u32, b : u32, n : int) = let val q = a div b in if n = 0 then 0w1 else q end\n\
       fun main () = U32.toInt (f (0w9, 0w2, 1) + f (0w9, 0w0, 0))";
    fault "a real too large for an int on the side that does not read it"
      "fun f (x : real, n : int) = let val i = Real.trunc x in if n = 0 then 1 else i end\n\
       fun main () = f (2.5, 1) + f (1E300, 0)";
  ]
