(* Repeat_programs: programs whose answer tells a value read again from the
   one read before.

   Each reads a ref or an array, lets something write it, and reads it again:
   through another name of the same object, in a called function, on one arm of
   a test, in the pass of a loop before; or repeats a computation that faults
   after an effect, or passes a switch a constant that it knows.  The arguments come from loops or from functions, so no
   stage knows them. *)

open Build_programs

let value name text = { name; text; outcome = Value }
let fault name text = { name; text; outcome = Fault }

let programs =
  [
    value "a ref written through its other name"
      "fun f (r : int ref, s : int ref, n : int) =\n\
      \  let val a = !r in s := a + n; a * 100 + !r end\n\
       fun main () = let val r = ref 3 val s = ref 5 in f (r, r, 4) * 10000 + f (r, s, 2) end";
    value "an array written through its other name"
      "fun f (a : int array, b : int array, i : int, j : int) =\n\
      \  let val x = Array.sub (a, i) in\n\
      \    Array.update (b, j, x + 7); x * 100 + Array.sub (a, i)\n\
      \  end\n\
       fun main () =\n\
      \  let val a = Array.tabulate (4, fn i => i + 1) val b = Array.array (4, 9) in\n\
      \    f (a, a, 2, 2) + 1000 * f (a, a, 1, 3) + 100000 * f (a, b, 0, 0)\n\
      \  end";
    value "what a write stored, over a write beside it"
      "fun f (a : int array, i : int, j : int, x : int) =\n\
      \  (Array.update (a, i, x); Array.update (a, j, x + 1); Array.sub (a, i) + Array.sub (a, j))\n\
       fun main () =\n\
      \  let val a = Array.array (3, 0) in f (a, 1, 1, 10) * 1000 + f (a, 1, 2, 20) end";
    value "a write in a function called between"
      "fun bump (r : int ref, n : int) = if n = 0 then () else (r := !r + n; bump (r, n - 1))\n\
       fun twice (r : int ref, n : int) = (bump (r, n); bump (r, n - 1))\n\
       fun f (r : int ref, n : int) = let val a = !r in twice (r, n); a * 1000 + !r end\n\
       fun main () = f (ref 5, 4) + f (ref 6, 3)";
    value "a write in a function value called between"
      "fun run (g : int -> unit, n : int) = if n = 0 then () else (g n; run (g, n - 1))\n\
       fun f (r : int ref, n : int) =\n\
      \  let val a = !r in run (fn i => r := !r * 2 + i, n); a * 1000 + !r end\n\
       fun main () = f (ref 1, 4) + f (ref 2, 3)";
    value "a write on one arm of a test"
      "fun f (r : int ref, n : int) =\n\
      \  let val a = !r in if n > 2 then r := a + n else (); a * 100 + !r end\n\
       fun main () = f (ref 1, 1) + 1000 * f (ref 2, 5)";
    value "a write in the pass of a loop before"
      "fun f (r : int ref, a : int array, n : int) =\n\
      \  let\n\
      \    val first = !r + Array.sub (a, 0)\n\
      \    fun loop (i : int, h : int) =\n\
      \      if i = n then h\n\
      \      else\n\
      \        let val h = (h * 31 + !r + Array.sub (a, 0)) mod 65521 in\n\
      \          r := !r + i; Array.update (a, i mod 2, h); loop (i + 1, h)\n\
      \        end\n\
      \  in loop (0, first) end\n\
       fun main () = f (ref 3, Array.array (2, 8), 9)";
    value "leaves of one ref written one after another"
      "fun f (r : (int * int) ref, n : int) =\n\
      \  let val (a, b) = !r in\n\
      \    r := (b, a + n); let val (c, d) = !r in a + 10 * b + 100 * c + 1000 * d end\n\
      \  end\n\
       fun main () = f (ref (1, 2), 3) + f (ref (4, 5), 6)";
    value "one value matched again below its case"
      "datatype t = L of int | N of t * int * t\n\
       fun build (n : int) = if n = 0 then L 3 else N (build (n - 1), n, L n)\n\
       fun left (t : t) = case t of L n => n | N (l, _, _) => left l\n\
       fun f (t : t) =\n\
      \  case t of\n\
      \    L n => n\n\
      \  | N (l, k, r) =>\n\
      \      let val a = case t of N (_, m, L x) => m * x | N (_, m, _) => m | L x => ~x in\n\
      \        (case t of N (l2, _, _) => left l2 | L _ => 1000) + a * 100 + k + f l + f r\n\
      \      end\n\
       fun main () = f (build 6)";
    value "constants of a datatype passed to a loop that switches on them"
      "datatype s = Idle | Busy of int | Done | Pair of int * s | Name of string * s\n\
       fun next (s : s, n : int) : s =\n\
       \  if n mod 5 = 0 then Idle else if n mod 5 = 1 then Busy 3 else if n mod 5 = 2 then Done\n\
       \  else if n mod 5 = 3 then Pair (4, Pair (5, Idle)) else Name (\"ab\", Done)\n\
       fun cost (s : s) = case s of Idle => 1 | Busy _ => 20 | Name _ => 300 | _ => 4000\n\
       fun cost2 (s : s) = case s of Pair (_, Pair _) => 7 | Pair _ => 11 | Busy k => k | _ => 13\n\
       fun loop (s : s, n : int, a : int) : int =\n\
       \  case s of\n\
       \    Idle => if n > 40 then a else loop (Done, n + 1, a * 3 + n)\n\
       \  | Done => if n > 40 then a + 1 else loop (Busy 9, n + 1, a + 2)\n\
       \  | Busy k => if n mod 2 = 0 then loop (Idle, n + 1, (a + k) mod 9973) else loop (Pair (n, Idle), n + 1, a)\n\
       \  | Pair _ => loop (Name (\"x\", Idle), n + 1, a + 5)\n\
       \  | Name _ => if n mod 3 = 0 then loop (Pair (1, Done), n + 1, a mod 7919) else loop (Idle, n + 1, a + 1)\n\
       fun spin (s : s, n : int) : int = case s of Idle => if n = 0 then 5 else spin (Done, n - 1) | Done => if n < 2 then 6 else spin (Idle, n - 2) | _ => 9\n\
       fun sum (n : int, a : int) = if n = 0 then a else sum (n - 1, (a * 7 + cost (next (Idle, n)) + cost2 (next (Done, n))) mod 100003)\n\
       fun pick (n : int, t : s) = let val u = if n > 2 then Busy 8 else if n > 1 then t else Done in case u of Busy k => k + n | Done => 2 | _ => 70 end\n\
       fun main () = sum (23, 1) + 3 * loop (Idle, 0, 1) + 5 * loop (Busy 2, 4, 6) + 11 * spin (Idle, 17) + 13 * spin (Done, 8)\n\
       \  + pick (3, Idle) + pick (2, Busy 6) * 17 + pick (2, Pair (1, Idle)) * 19 + pick (0, Idle)";
    value "objects of constants alone, some alike"
      "datatype t = E | T of t * int * t | R of real * string * (int * i64) option | F of (int -> int) * t\n\
       fun twice (n : int) = n * 2\n\
       val top = T (E, 1, E)\n\
       fun size (t : t) = case t of E => 1 | T (a, n, b) => size a * 3 + n + size b * 5\n\
      \  | R (x, s, SOME (a, b)) => (if x < 0.0 then 1 else 2) + String.size s + a + I64.toInt b\n\
      \  | R (x, s, NONE) => (if 1.0 / x < 0.0 then 100 else 200) + String.size s | F (g, u) => g (size u)\n\
       fun sum (l : int list, a : int) = case l of [] => a | n :: l => sum (l, a * 3 + n)\n\
       fun f (n : int) = case n mod 7 of 0 => T (E, 1, E) | 1 => T (T (E, 1, E), 2, T (E, 2, E))\n\
      \  | 2 => R (0.0, \"ab\", NONE) | 3 => R (~0.0, \"ab\", NONE) | 4 => R (1.5, \"abc\", SOME (n - n, 7))\n\
      \  | 5 => F (twice, T (top, 2, R (~2.5, \"\", SOME (5, ~3)))) | _ => T (E, n, T (E, 1, E))\n\
       fun go (i : int, h : int) = if i > 30 then h\n\
      \  else go (i + 1, (h * 31 + size (f i) + sum ([1, 2, 3], i) + sum ([3, 2, 3], 1)\n\
      \    + (case (f i, top) of (T (_, a, _), T (_, b, _)) => a - b | _ => 7)) mod 65521)\n\
       fun main () = go (0, 7)";
    value "an object matched where it was built"
      "datatype t = E | T of int * real * t | N of string * int\n\
       fun size (t : t) = case t of E => 0 | T (n, _, u) => n + size u | N (s, n) => String.size s + n\n\
       fun held (t : t, n : int) = case t of T (a, x, N (s, b)) => a * 5 + (if x < 2.5 then b else String.size s) + n\n\
      \  | T (_, _, E) => 2 | N (s, k) => k - String.size s | _ => 3\n\
       fun f (n : int, m : int, u : t) =\n\
      \  let val inner = N (\"abc\", n + m)\n\
      \      val t = if n mod 3 = 0 then inner else T (m, 2.0, inner) in\n\
      \    held (T (n, 3.0, inner), m) + held (T (m, 1.0, u), n) * 7 + held (inner, n) * 11 + held (t, m) * 13\n\
      \      + (case T (n, 0.5, t) of T (a, _, v) => a + size v | _ => 1) end\n\
       fun go (i : int, h : int) = if i > 12 then h\n\
      \  else go (i + 1, (h * 31 + f (i, 3, E) + f (3, i, T (i, 1.0, E)) + f (i, i, N (\"q\", i))) mod 65521)\n\
       fun main () = go (0, 7)";
    value "a comparison of floats repeated under its outcome"
      "fun f (x : real, y : real) =\n\
      \  if x < y then (if x < y then 1 else 2) else (if x < y then 3 else if y < x then 4 else 5)\n\
       fun main () =\n\
      \  let val nan = 0.0 / 0.0 in f (1.0, 2.0) + 10 * f (2.0, 1.0) + 100 * f (nan, 1.0) end";
    fault "a sum that faults after a write, repeated"
      "fun f (r : int ref, a : int, b : int) = (r := a; if a > 5 then r := a + b else (); !r + (a + b))\n\
       fun main () = f (ref 0, 1, 2) + f (ref 0, 2147483647, 1)";
  ]
