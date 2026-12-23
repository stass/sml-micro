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

let ordered =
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

(* Loops that go on while a value is above a constant: [test] of [n], on
   both sides of the last value that goes on, the exit reading what the
   last pass left. *)
let above ?(ty = "int") ?(first = "k - 4") what test step =
  value ("a loop that goes on while " ^ what)
    (Printf.sprintf
       "fun f (n : %s, a : int) = if %s then f (n - %d, a * 3 mod 65521 + 1) else a * 7 + %s\n\
        fun g (n : %s) = let fun go (n : %s, a : int) = if %s then go (n - %d, a * 5 mod 65521 + 2) \
        else a * 11 + %s in go (n, 1) end\n"
       ty test step
       (if ty = "int" then "n" else "I8.toInt n")
       ty ty test step
       (if ty = "int" then "n" else "I8.toInt n")
    ^ over 12
        (let n = if ty = "int" then first else "I8.fromInt (" ^ first ^ ")" in
         let n = "(let val k = n in " ^ n ^ " end)" in
         Printf.sprintf "(f (%s, 1) + g (%s)) mod 65521" n n))

let above_a_constant =
  [
    above "n >= 3" "n >= 3" 2;
    above "n > 3" "n > 3" 1;
    above "not (n < 4)" "not (n < 4)" 3;
    above "not (n <= 4)" "not (n <= 4)" 1;
    above "3 < n" "3 < n" 2;
    above "3 <= n" "3 <= n" 2;
    above "n > 0" "n > 0" 1;
    above "n >= 0, whose constant below takes two loads" "n >= 0" 1;
    above ~ty:"i8" ~first:"k * 20 - 113" "an i8 is above 100" "n > 100" 9;
    above ~first:"k + 65530" "n >= 65536, the last constant one load gives" "n >= 65536" 2;
    above ~first:"k + 65530" "n >= 65537, one load too many" "n >= 65537" 2;
    value "the words of bytes, and what is left of them"
      ("fun sum (b : bytes, a : int) = case b of <<x:u16, r:bytes>> => sum (r, a * 3 mod 65521 + U16.toInt x) \
        | <<x:u8, _:bytes>> => a * 7 + U8.toInt x | <<>> => a * 5\n"
      ^ over 9 "sum (Bytes.buildHeap <<(n + 1):i32, 77:i32, _:pad(n * 8)>>, 1) \
                + sum (Bytes.buildHeap <<_:pad(n * 8)>>, 2)");
    value "a loop with two exits, one above a constant"
      ("fun f (n : int, stop : int) = let fun go (n : int, a : int) = if n > 2 then \
        (if a > stop then a * 7 + n else go (n - 2, a + n)) else ~ (a * 5 + n) in go (n, 1) end\n"
      ^ over 9 "f (n, 0) + 3 * f (n, 6) + 5 * f (n, 100)");
    value "a loop above a constant in another, entered again by each pass"
      ("fun f (n : int) = let fun outer (i : int, a : int) = if i > 1 then \
        let fun inner (j : int, a : int) = if j >= 3 then inner (j - 1, a * 3 mod 65521 + j) \
        else outer (i - 1, a + j) in inner (i, a) end else a * 10 + i in outer (n, 1) end\n"
      ^ over 7 "f n mod 65521");
    value "a loop above a constant that calls"
      ("fun depth (n : int) = if n = 0 then 0 else 1 + depth (n - 1)\n\
        fun f (n : int, a : int) = if n > 2 then f (n - 1, a * 3 mod 65521 + depth n) else a + n\n"
      ^ over 7 "f (n, 1)");
    fault "a fault in the last pass of a loop above a constant"
      "fun f (n : int, a : int) = if n > 2 then f (n - 1, a + 10 div (n - 3)) else a\n\
       fun main () = f (2, 1) + f (5, 0)\n";
  ]

let programs = ordered @ above_a_constant
