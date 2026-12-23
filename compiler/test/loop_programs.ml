(* Loop_programs: loops that make no pass, one and many, run by the
   differential test like the builds.

   Each folds what its loop gives into one hash, over lengths on both sides
   of the one where the loop ends, so a first test left out, a pass too few
   or too many, or an exit that reads a value of the pass before gives
   another answer.  The arguments come from loops, so no stage knows them. *)

open Build_programs

let value name text = { name; text; outcome = Value }
let fault name text = { name; text; outcome = Fault }

(* [f] of every number from 0 to [last], in one hash. *)
let over last f_of_n =
  Printf.sprintf
    "fun over (n : int, h : int) = if n > %d then h else over (n + 1, h * 31 mod 65521 + (%s))\n\
     fun main () = over (0, 7)\n"
    last f_of_n

let programs =
  [
    value "a loop that goes on while below, its exit reading both counters"
      ("fun f (n : int) = let fun go (i : int, a : int) = if i < n then go (i + 1, a * 3 + i) \
        else a * 100 + i in go (0, n) end\n" ^ over 6 "f n");
    value "a loop over a list, its exit reading the values of the last pass"
      ("fun upto (n : int, l : int list) = if n = 0 then l else upto (n - 1, n :: l)\n\
        fun f (n : int) = let fun go (l, last, a) = case l of x :: r => go (r, x, a * 3 + x) \
        | [] => a * 10 + last in go (upto (n, []), ~1, 1) end\n" ^ over 5 "f n");
    value "a loop with two exits"
      ("fun f (n : int, stop : int) = let fun go (i : int, a : int) = if i < n then \
        (if a > stop then a * 7 + i else go (i + 1, a + i)) else ~ (a * 5 + i) in go (0, 1) end\n"
      ^ over 8 "f (n, 0) + 3 * f (n, 5) + 5 * f (n, 100)");
    value "a loop in a loop, the inner making no pass at first"
      ("fun f (n : int) = let fun outer (i : int, a : int) = if i < n then \
        let fun inner (j : int, a : int) = if j < i then inner (j + 1, a * 3 + j) \
        else outer (i + 1, a + j) in inner (0, a) end else a in outer (0, 1) end\n"
      ^ over 5 "f n mod 65521");
    value "a loop after a loop, the first left straight into the second's test"
      ("fun f (n : int) = let fun second (j : int, a : int) = if j < 3 then second (j + 1, a * 5 + j) \
        else a fun first (i : int, a : int) = if i < n then first (i + 1, a * 3 + i) \
        else second (i, a) in first (0, 1) end\n" ^ over 5 "f n");
    value "two jumps back to one test"
      ("fun f (n : int) = let fun go (i : int, a : int) = if i < n then \
        (if i mod 2 = 0 then go (i + 1, a * 3) else go (i + 2, a + i)) else a * 10 + i \
        in go (0, 1) end\n" ^ over 7 "f n");
    value "while, its test read before the first pass"
      ("fun f (n : int) = let val i = ref 0 val a = ref 1 in \
        while !i < n do (a := !a * 3 + !i; i := !i + 1); !a * 10 + !i end\n" ^ over 5 "f n");
    value "a call that ends a pass, before a test that allocates"
      ("fun upto (n : int) = if n = 0 then [] else n :: upto (n - 1)\n\
        fun total (l : int list, a : int) = case l of x :: r => total (r, a * 3 + x) | [] => a\n\
        fun f (n : int) = let fun go (i : int, l : int list) = let val m = i :: l in \
        if i < n then go (i + 1, upto (total (m, 0) mod 5)) else total (m, 1) end \
        in go (0, []) end\n" ^ over 6 "f n mod 65521");
    fault "a fault in the test of a pass after the first"
      ("fun f (a : int array) = let fun go (i : int, s : int) = \
        if Array.sub (a, i) < 9 then go (i + 1, s + 1) else s in go (0, 0) end\n\
        fun main () = f (Array.fromList [1, 2, 9]) + f (Array.fromList [1, 2, 3])\n");
    fault "a fault in a pass, before the test that would leave"
      "fun f (n : int, by : int) = let fun go (i : int, a : int) = if i < n then \
       go (i + 1, a + 10 div (by - i)) else a in go (0, 0) end\n\
       fun main () = f (3, 5) + f (0, 0) + f (3, 2)\n";
  ]
