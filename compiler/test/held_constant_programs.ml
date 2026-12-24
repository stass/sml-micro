(* Held_constant_programs: loops that read constants no step holds in an
   operand.

   Numbers of one word and of two, reals, characters and objects of the
   image, in a loop that is the whole function, in one inside another, in one
   that calls, collects, is entered twice or for no pass, beside faults, and
   in more loops and constants than one function may hold. *)

open Build_programs

let value name text = { name; text; outcome = Value }
let fault name text = { name; text; outcome = Fault }

(* [count] loops one after another, each with a constant of its own. *)
let many_loops count =
  let loop n =
    Printf.sprintf
      "    fun go%d (i : int, t : u32) = if i = 0 then t else go%d (i - 1, U32.xorb (t * 0w%d, 0w%d))\n\
      \    val a = go%d (3, a)\n"
      n n (100003 + n) (70001 * n) n
  in
  Printf.sprintf
    "fun f (a : u32) =\n  let\n%s  in a end\n\
     fun main () = U32.toInt (U32.andb (f 0w1 + f 0w2, 0wxffffff))"
    (String.concat "" (List.init count (fun n -> loop (n + 1))))

let programs =
  [
    value "a function that is one loop over a number of two loads"
      "fun crc (n : int, a : u32) =\n\
      \  if n = 0 then a\n\
      \  else crc (n - 1, if U32.andb (a, 0w1) = 0w1 then U32.xorb (a div 0w2, 0wxedb88320) else U32.xorb (a, 0wx10001))\n\
       fun main () = U32.toInt (U32.andb (crc (40, 0wxffffffff) + crc (0, 0w5), 0wxffffff))";
    value "reals and wide words in one loop inside another"
      "fun f (n : int, x : real, w : u64) =\n\
      \  let\n\
      \    fun inner (i, x : real, w : u64) =\n\
      \      if i = 0 then (x, w) else inner (i - 1, x * 1.0625 + 0.3, U64.xorb (w * 0w6364136223846793005, 0w1442695040888963407))\n\
      \    fun outer (n, x, w) =\n\
      \      if n = 0 then (x, w) else let val (x, w) = inner (n, x, w) in outer (n - 1, x + 0.3, U64.xorb (w, 0w1442695040888963407)) end\n\
      \  in outer (n, x, w) end\n\
       fun main () = let val (x, w) = f (5, 1.5, 0w9) in Real.trunc x + U64.toInt (U64.andb (w, 0w65535)) end";
    value "an object of the image read in a loop that allocates and calls"
      "datatype t = E | T of int * t\n\
       val table = T (3, T (5, T (7, E)))\n\
       fun find (T (k, rest), n : int) = if n = 0 then k else find (rest, n - 1)\n\
      \  | find (E, _) = 11\n\
       fun build (n : int, l) = if n = 0 then l else build (n - 1, (n * 70001) :: l)\n\
       fun sum (nil, a : int) = a | sum (x :: l, a) = sum (l, (a + x) mod 1000003)\n\
       fun f (n : int, a : int) =\n\
      \  if n = 0 then a\n\
      \  else f (n - 1, sum (build (n, find (table, n mod 5) :: nil), (a * 31) mod 99991))\n\
       fun main () = f (30, 1)";
    value "a string and a character compared in each pass"
      "fun f (s, n : int, a : int) =\n\
      \  if n = 0 then a\n\
      \  else f (if s = \"abcab\" then \"abc\" else s ^ \"ab\", n - 1, if String.sub (s, size s - 1) = #\"b\" then a + 70001 else a + size s)\n\
       fun main () = f (\"abc\", 21, 0)";
    value "a loop entered from two places and left from two"
      "fun f (m : int, k : u32) =\n\
      \  let\n\
      \    fun go (i : int, t : u32) =\n\
      \      if i > m then t\n\
      \      else if t = 0wx12345678 then 0w7\n\
      \      else go (i + 1, U32.xorb (t * 0w65599, 0wx12345678))\n\
      \  in if m > 5 then go (0, k) else go (m - 2, k + 0w65599) end\n\
       fun loop (n, a) = if n = 12 then a else loop (n + 1, U32.xorb (a * 0w5, f (n, a)))\n\
       fun main () = U32.toInt (U32.andb (loop (0, 0w0), 0wxffffff))";
    value "a constant both held and passed" 
      "fun f (n : int, a : int, b : int) =\n\
      \  if n = 0 then a - b else f (n - 1, if a > 100000 then b else a + 100000, if n mod 3 = 0 then 100000 else a)\n\
       fun main () = f (17, 100000, 5) + f (0, 100000, 100000)";
    value "more loops than one function tries" (many_loops 40);
    fault "a sum that faults in a pass before the constant is read"
      "fun f (n : int, a : int) = if n = 0 then a else f (n - 1, (a + 1000000000) mod 2000000011)\n\
       fun main () = f (2, 1) + f (9, 1500000000)";
    fault "a division by nothing in a loop entered with its constant"
      "fun f (n : int, a : int) = if a = 123456 then a else f (n - 1, 700000 div n)\n\
       fun main () = f (6, 1)";
  ]
