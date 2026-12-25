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

(* Loops that end where a counter equals its bound, which the ranges show to
   be a test of their order, beside loops that count otherwise, where it is
   none: there the counter passes the bound and goes on. *)
let counted =
  [
    value "a counter that ends at the length of an array, and one behind it"
      ("fun sum (a : int array, i, s) = if i = Array.length a then s * 10 + i \
        else sum (a, i + 1, s * 3 mod 65521 + Array.sub (a, i))\n\
        fun f (n : int) = sum (Array.tabulate (n, fn i => i + 1), 0, 1)\n" ^ over 5 "f n");
    value "a counter down to a constant, and one that begins there"
      ("fun f (n : int) = let fun go (i : int, a : int) = if i = 2 then a * 10 + i else \
        go (i - 1, a * 3 mod 65521 + i) in go (9, n) + go (2, n) end\n" ^ over 3 "f n");
    value "two counters, the inner begun again by the outer"
      ("fun f (n : int) = let fun go (y : int, x : int, a : int) = if y = 4 then a \
        else if x = 6 then go (y + 1, 1, a * 2 mod 65521) \
        else go (y, x + 1, (a * 3 + y * 10 + x) mod 65521) in go (1, 1, n) end\n" ^ over 3 "f n");
    value "a bound on either side of its test, and a test for unequal"
      ("fun f (n : int) = let fun go (i : int, a : int) = if n <> i then go (i + 1, a * 3 mod 65521 + i) \
        else a in go (0, 1) + (let fun up (i : int, a : int) = if 5 = i then a else up (1 + i, a + i) in \
        up (0, n) end) end\n" ^ over 6 "f n");
    value "a step of two, which passes its bound"
      ("fun f (n : int) = let fun go (i : int, a : int) = if i = 7 orelse i > 20 then a * 100 + i \
        else go (i + 2, a + 1) in go (n, 0) end\n" ^ over 3 "f n");
    value "a counter begun above its bound"
      ("fun f (n : int) = let fun go (i : int, a : int) = if i = n then a * 100 + i \
        else if a > 5 then ~i else go (i + 1, a + 1) in go (3, 0) end\n" ^ over 6 "f n");
    value "a bound made anew each pass, below the counter"
      ("fun f (n : int) = let fun go (i : int, a : int) = let val b = 6 - a mod 7 in \
        if i = b then a * 100 + i else if a > 9 then ~a else go (i + 1, a + 1 + n) end in go (0, 0) end\n"
      ^ over 4 "f n");
    value "a counter raised where it is equal"
      ("fun f (n : int) = let fun go (i : int, a : int) = if a > 12 then a * 100 + i else \
        if i = 3 then go (i + 1, a + 5) else go (i + 1, a + n + 1) in go (0, 0) end\n" ^ over 4 "f n");
    value "a counter that is set in the loop, at its bound and past it"
      ("fun f (n : int) = let fun go (i : int, a : int) = if a > 9 then a * 100 + i else \
        if i = 4 then go (n, a + 1) else go (i + 1, a + 1) in go (0, 0) end\n" ^ over 7 "f n");
    value "a square and what is divided by it"
      ("fun f (n : int) = let val x = n * 3 - 7 in 262144 div (x * x + 5) + (x * x) mod 8 \
        + (if x * x < 0 then 1 else 2) end\n" ^ over 9 "f n");
    fault "a counter that misses its bound and overflows"
      "fun f (i : int, a : int) = if i = 5 then a else f (i + 1, a)\n\
       fun main () = f (2147483640, 1)\n";
    fault "a counter down that misses its bound and overflows"
      "fun f (i : int, a : int) = if i = 5 then a else f (i - 1, a)\n\
       fun main () = f (~2147483640, 1)\n";
    fault "an element past the counter's last"
      "fun f (a : int array, i, s) = if i = Array.length a then s \
       else f (a, i + 1, s + Array.sub (a, i + 1))\n\
       fun main () = f (Array.fromList [1, 2, 3], 0, 0)\n";
  ]

(* A byte whose place is computed at another type than int. *)
let placed ty =
  let name = String.uppercase_ascii ty in
  value ("a byte of a byte string at a product of type " ^ ty)
    (Printf.sprintf
       "val table = Bytes.fromList [0w3, 0w1, 0w4, 0w1, 0w5, 0w9, 0w2, 0w6]\n\
        fun first (b : bits) = case b of <<c:u8, _:bits>> => U8.toInt c | _ => 0\n\
        val whole : bits = case table of <<b:bits>> => b\n\
        fun go (b : bits, i : %s, s : int) = if i = %s then s else \
        go (b, i + %s, s * 3 mod 65521 + first (Bits.slice (b, %s.toInt (i * %s), 8)))\n\
        fun main () = go (whole, %s, 1)\n" ty
       (if ty = "i64" then "7" else "0w7") (if ty = "i64" then "1" else "0w1") name
       (if ty = "i64" then "8" else "0w8") (if ty = "i64" then "0" else "0w0"))

(* Elements of two bytes and bytes of a byte string, at an index and a
   constant: the ends of each type and of the array, and an index on either
   side of them. *)
let moved =
  let halves ty least greatest =
    value ("neighbors in an array of " ^ ty ^ ", at the ends of the type")
      (Printf.sprintf
         "fun f (n : int) = let val a : %s array = Array.tabulate (9, fn i => if i mod 3 = n mod 3 then %s \
          else if i mod 3 = 1 then %s else %s.fromInt i)\n\
          val v = Vector.tabulate (9, fn i => Array.sub (a, i))\n\
          fun near (i, d) = %s.toInt (Array.sub (a, i + d))\n\
          fun go (i, s) = if i = 8 then s else (Array.update (a, i - 1, Array.sub (a, i + 1)); \
          go (i + 1, (s * 3 + near (i, ~1) - near (i, 1) + %s.toInt (Vector.sub (v, i - 1))) mod 65521))\n\
          in go (1, n) end\n" ty least greatest (String.uppercase_ascii ty) (String.uppercase_ascii ty)
         (String.uppercase_ascii ty)
      ^ over 4 "f n")
  in
  let past what ty array text =
    fault ("an index and a constant " ^ what ^ " of " ^ ty)
      (Printf.sprintf
         "fun f (a : %s, i : int, s : int) = if i = 4 then s else f (a, i + 1, s + %s)\n\
          fun main () = f (%s, 0, 0)\n" ty text array)
  in
  (* The table is read by its name, so where it begins is known. *)
  let leaving what index =
    fault ("an index and a constant " ^ what)
      (Printf.sprintf
         "val table = Bytes.fromList [0w97, 0w98, 0w99, 0w100]\n\
          fun f (i : int, s : int) = if i = 4 then s \
          else f (i + 1, s + U8.toInt (Bytes.sub (table, %s)))\n\
          fun main () = f (0, 0)\n" index)
  in
  let array = "Array.fromList [1, 2, 3, 4]" in
  [
    halves "i16" "~32768" "32767";
    halves "u16" "0w0" "0w65535";
    past "past the last element" "i16 array" array "I16.toInt (Array.sub (a, i + 1))";
    past "before the first element" "i16 array" array "I16.toInt (Array.sub (a, i - 1))";
    past "a far way past the last element" "i16 array" array "I16.toInt (Array.sub (a, i + 127))";
    past "a write past the last element" "i16 array" array "(Array.update (a, i + 1, 7); 1)";
    past "past the last byte" "bytes" "Bytes.fromList [0w97, 0w98, 0w99, 0w100]" "U8.toInt (Bytes.sub (a, i + 1))";
    past "before the first byte" "bytes" "Bytes.fromList [0w97, 0w98, 0w99, 0w100]" "U8.toInt (Bytes.sub (a, i - 1))";
    leaving "past the last byte of a table" "i + 1";
    leaving "before the first byte of a table" "i - 3";
    value "bytes of a constant table by an index and a constant, and of a slice"
      ("val table = Bytes.fromList [0w0, 0w127, 0w128, 0w255, 0w97, 0w98, 0w99]\n\
        fun f (n : int) = let fun go (i : int, s : int) = if i = 6 then s else \
        go (i + 1, (s * 5 + U8.toInt (Bytes.sub (table, i - 1)) * 3 + U8.toInt (Bytes.sub (table, i + 1))) mod 65521) \
        in go (1, n) end\n\
        fun g (n : int) = let val t = Bytes.slice (table, n, 4) fun go (i : int, s : int) = if i = 4 then s \
        else go (i + 1, s * 5 mod 65521 + U8.toInt (Bytes.sub (t, i))) in go (0, n) end\n" ^ over 3 "f n + g n");
  ]

let programs = ordered @ above_a_constant @ counted @ moved @ List.map placed [ "i64"; "u8"; "u32" ]
