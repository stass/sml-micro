(* Range_programs: programs whose tests, conversions and widths the ranges
   of their integers decide, run by the differential test like the builds.

   Each puts values at both ends of a range and beside them, and the
   lengths at both sides of the size they give, where an interval one too
   narrow, a low end forgotten, a sign misread or a product taken in 32
   bits gives another answer.  The arguments come from loops, so no stage
   knows them. *)

open Build_programs

let lengths =
  "fun length (b : bytes) = case b of <<_:u8, r:bytes>> => 1 + length r | _ => 0\n\
   fun bit_length (b : bits) = case b of <<_:u1, r:bits>> => 1 + bit_length r | _ => 0\n"

let value name text = { name; text = lengths ^ text; outcome = Value }
let fault name text = { name; text = lengths ^ text; outcome = Fault }

(* [f] of every number from [first] to [last], in one hash. *)
let over first last f_of_i =
  Printf.sprintf
    "fun go (i : int, h : int) = if i > %s then h else go (i + 1, h * 31 mod 65521 + (%s))\n\
     fun main () = go (%s, 7)\n"
    last f_of_i first

(* What rule takes a frame, for each head byte and each count of bytes
   after it. *)
let frames ~heads:(first, last) ~most arms =
  "fun take (b : bytes) = case b of " ^ arms ^ " | _ => ~1\n\
   fun lengths (n : int, k : int, h : int) = if k > " ^ most ^ " then h\n\
  \  else lengths (n, k + 1, h * 31 mod 65521 + take (Bytes.buildHeap <<n:i32, _:pad(k * 8)>>))\n"
  ^ over first last "lengths (i, 0, 1)"

(* Each result of a parse of [layout]: [result] where it is done, and how
   many bits are missing or where it is bad. *)
let parses ~heads:(first, last) ~most layout result =
  "fun take (b : bytes) = parse b with " ^ layout ^ " of Done used => used + " ^ result
  ^ " | Need n => ~1 - n | Bad (_, place) => ~1000 - place\n\
     fun lengths (n : int, k : int, h : int) = if k > " ^ most ^ " then h\n\
    \  else lengths (n, k + 1, h * 31 mod 65521 + take (Bytes.buildHeap <<n:i32, _:pad(k * 8)>>))\n"
  ^ over first last "lengths (i, 0, 1)"

let programs =
  [
    value "a size of a nibble that can be negative, computed twice"
      (frames ~heads:("0", "15") ~most:"42"
         "<<_:u28, w:u4, r:bytes(w * 4 - 20), s:bytes(w * 4 - 20 + 1)>> => \
          length r * 100 + length s \
          | <<_:u28, w:u4, r:bytes(w * 4), _:bytes>> => 5 + length r");
    value "a size of a signed byte"
      (frames ~heads:("~130", "130") ~most:"6"
         "<<_:u24, n:i8, r:bytes(n), _:bytes>> => length r \
          | <<_:u24, n:i8, r:bytes(n + 128), _:bytes>> => 10 + length r");
    value "a size that a divisor and a remainder bound"
      (frames ~heads:("0", "40") ~most:"6"
         "<<_:u24, n:u8, r:bytes(12 div n), _:bytes>> => length r \
          | <<_:u24, n:u8, r:bytes(n mod 5 - 1), _:bytes>> => 20 + length r");
    value "sizes of bits that are no whole byte"
      (frames ~heads:("0", "70") ~most:"9"
         "<<_:u24, n:u8, _:pad(n), r:bytes>> => length r \
          | <<_:u24, n:u8, r:bits(n * 2 - 3), _:bits>> => 100 + bit_length r");
    value "a product of two sizes beyond int"
      "fun take (b : bytes) = case b of \
       <<m:u16, n:u16, r:bytes(m * n + 131075), _:bytes>> => length r \
       | <<m:u16, n:u16, r:bytes(m * n - 2147418112), _:bytes>> => 50 + length r \
       | _ => ~1\n\
       fun f (m : int, n : int) = take (Bytes.buildHeap <<(U16.fromInt m):u16, (U16.fromInt n):u16, _:pad(64)>>)\n\
       fun go (i : int, h : int) = if i > 65535 then h\n\
      \  else go (i + 1, h * 31 mod 65521 + f (i, 65535) + f (i, 32768) + f (32768, i) + f (i, i))\n\
       fun main () = go (65400, 7)\n";
    value "a size of a word at the ends of int"
      "fun take (b : bytes) = case b of <<n:u32, r:bytes(n - 2147483645), _:bytes>> => length r \
       | <<n:u32, r:bytes(n max 3), _:bytes>> => 10 + length r | _ => ~1\n\
       fun near (n : u32) = take (Bytes.buildHeap <<n:u32, _:pad(32)>>)\n\
       fun go (i : int, h : int) = if i > 5 then h else go (i + 1, h * 31 mod 65521 \
       + near (U32.fromInt i) + near (0w2147483643 + U32.fromInt i) + near (0w4294967291 + U32.fromInt i))\n\
       fun main () = go (0, 7)\n";
    value "a parse whose extent a nibble bounds"
      (parses ~heads:("0", "15") ~most:"42"
         "<<_:u28, w:u4, r:bytes(w * 4 - 20), 0:u8, s:bytes(w * 4 - 20 max 24)>>"
         "length r * 100 + length s");
    value "a comparison at each end of a byte"
      ("fun f (x : u8) = (if x >= 0w255 then 1 else 0) + (if x > 0w254 then 2 else 0) \
        + (if x < 0w1 then 4 else 0) + (if x <= 0w0 then 8 else 0) + (if x = 0w255 then 16 else 0) \
        + (if x <> 0w0 then 32 else 0)\n\
        fun g (x : i8) = (if x >= 127 then 1 else 0) + (if x > 126 then 2 else 0) \
        + (if x < ~127 then 4 else 0) + (if x <= ~128 then 8 else 0) + (if x < 0 then 16 else 0)\n"
      ^ over "0" "255" "f (U8.fromInt i) * 100 + g (I8.fromInt (i - 128))");
    value "fields read at their greatest"
      ("fun f (b : bytes) = case b of <<x:u8, y:u4, z:u4, w:u16le, v:i8>> => \
        (if x > 0w254 then 1 else 0) + (if y >= 0w15 then 2 else 0) + (if z = 0w15 then 4 else 0) \
        + (if w > 0w65534 then 8 else 0) + (if v < ~127 then 16 else 0) | _ => 32\n"
      ^ over "254" "255"
          "f (Bytes.buildHeap <<(U8.fromInt i):u8, (U8.fromInt i):u8, (U16.fromInt (i * 257)):u16, \
           (U8.fromInt (i - 127)):u8>>)");
    value "comparisons that hold inside one another"
      ("fun f (x : int, y : int) = if x < y then (if x + 1 <= y then 1 else 2) + (if x = y then 4 else 8)\n\
       \  else if x > 10 then (if x >= 11 then 16 else 32) + (if x <= 11 then 64 else 128)\n\
       \  else if x <> 10 then (if x < 10 then 256 else 512) + (if x > 8 then 1024 else 0) else 2048\n"
      ^ over "0" "224" "f (i div 15, i mod 15)");
    value "conversions at the ends of their types"
      ("fun f (x : int) = U8.toInt (U8.fromInt (x mod 256)) + U8.toInt (U8.truncate (I64.toBits (Int.toLarge x))) * 3 \
        + I8.toInt (I8.fromInt (x mod 256 - 128)) * 5 + I8.toInt (I8.truncate (Int.toLarge (x mod 256))) * 7\n"
      ^ over "~300" "300" "f i mod 9973");
    value "conversions of i64 constants beyond int"
      "fun low (x : i64) = Int.truncate x\n\
       fun pick (b : bool) = Int.truncate (if b then 4294967295 else 4294967295)\n\
       fun main () = low 4294967301 + low 9223372036854775807 + pick true \
       + I8.toInt (I8.truncate 4294967301)\n";
    fault "a checked conversion of an i64 constant beyond int"
      "fun main () = Int.fromLarge 4294967301\n";
    value "numbers of i64 that leave a region"
      ("fun f (x : u8, y : bool) = let val (a, b, c, d) = region r limit 256 in\n\
        \  let val w = Int.toLarge (U8.toInt x) val q = w * 3 + 1\n\
        \  in (U8.toInt x < 256, Int.fromLarge q, q, I8.truncate (w mod 100)) end end\n\
        \  in (if a then b else 0) + Int.fromLarge (c * 2) + I8.toInt d + (if y = a then 1 else 0) end\n"
      ^ over "0" "255" "f (U8.fromInt i, i > 9)");
    value "products and shifts of i64 beside int's bounds"
      "fun f (a : u16, b : u16) = let val x = Int.toLarge (U16.toInt a) val y = Int.toLarge (U16.toInt b) in\n\
      \  (if x * y > 2147483647 then 1 else 0) + (if x * 32768 + 32767 = 2147483647 then 2 else 0)\n\
      \  + (if x * 32768 < 0 then 4 else 0) + (if y * 65536 - 1 < 4294836223 then 8 else 0)\n\
      \  + (if x - y < 0 then 16 else 0) + (if (x - y) * 16 = ~16 then 32 else 0)\n\
      \  + I8.toInt (I8.truncate (x * y)) * 64 end\n\
       fun go (i : int, h : int) = if i > 65535 then h\n\
      \  else go (i + 1, h * 31 mod 65521 + f (U16.fromInt i, U16.fromInt (i div 2)) \
       + f (U16.fromInt (i div 2 - 1), U16.fromInt i) + f (U16.fromInt (i div 2 + 2), U16.fromInt 65535))\n\
       fun main () = go (65500, 7)\n";
    value "a product by a power of two up to int's ends"
      "fun f (x : int) = if x > 1073741823 then 1 else if x < ~1073741824 then 2 else (x * 2) mod 1009\n\
       fun go (i : int, h : int) = if i > 4 then h\n\
      \  else go (i + 1, h * 31 mod 65521 + f (1073741820 + i) + f (~1073741827 + i))\n\
       fun main () = go (0, 7)\n";
    fault "a product by a power of two beyond int"
      "fun f (x : int) = if x > 1073741824 then 1 else x * 2\n\
       fun go (i : int, h : int) = if i > 4 then h else go (i + 1, h mod 7 + f (1073741820 + i) mod 7)\n\
       fun main () = go (0, 7)\n";
    fault "two additions of constants, the first beyond int"
      "fun f (x : int) = x + 5 + ~5\n\
       fun go (i : int, h : int) = if i > 5 then h else go (i + 1, h mod 7 + f (2147483640 + i) mod 7)\n\
       fun main () = go (0, 7)\n";
    value "two additions of constants inside a bound"
      ("fun f (x : int) = if x > 100 then 0 else if x < 0 then 1 else (x + 5 + 2147483542) mod 997\n"
      ^ over "~3" "103" "f i");
    value "constants that arithmetic on constants gives, in each type"
      ("fun rotate (x : u32, n : u32) = U32.orb (U32.shiftLeft (x, n), U32.shiftRight (x, 0w32 - n))\n\
        fun rotate64 (x : u64, n : u32) = U64.orb (U64.shiftLeft (x, n), U64.shiftRight (x, 0w64 - n))\n\
        fun low (x : i64) = I64.toInt (x mod 65521)\n\
        fun wide (x : int, a : i64, b : i64) = low (I64.fromInt x + a * b)\n\
        fun f (x : int) = U32.toInt (rotate (U32.fromInt x, 0w5) mod 0w997)\n\
       \  + U32.toInt (rotate (U32.fromInt x, 0w31) mod 0w991)\n\
       \  + U64.toInt (rotate64 (U64.fromInt x, 0w9) mod 0w983)\n\
       \  + wide (x, 3000000000, ~2) + wide (x, ~46341, 46341)\n"
      ^ over "0" "40" "f (i * 53687091)");
    value "a switch on a number that arithmetic on constants gives"
      ("fun pick (k : int, a : int, x : int) = case k * a - 1 of 0 => x | 5 => x * 3 | ~1 => ~x | _ => 7\n\
        fun f (x : int) = pick (1, 1, x) + 10 * pick (2, 3, x) + 100 * pick (0, 9, x) + 1000 * pick (3, 3, x)\n"
      ^ over "~5" "5" "f i");
    fault "a sum of two constants beyond int, on one path"
      "fun add (a : int, b : int) = a + b\n\
       fun f (x : int) = if x > 3 then add (2147483647, 1) else add (2147483646, 1) - 2147483647\n\
       fun go (i : int, h : int) = if i > 4 then h else go (i + 1, h + f i)\n\
       fun main () = go (0, 7)\n";
    fault "a quotient of constants by zero, its result unread"
      "fun ratio (a : int, b : int) = a div b\n\
       fun f (x : int) = if x > 3 then let val _ = ratio (0, 0) in 1 end else ratio (0, 5)\n\
       fun go (i : int, h : int) = if i > 4 then h else go (i + 1, h + f i)\n\
       fun main () = go (0, 7)\n";
    fault "a quotient that is 0 for every divisor but 0"
      "fun f (x : int) = if x < 0 orelse x > 5 then 1 else 0 div x\n\
       fun go (i : int, h : int) = if i < 0 then h else go (i - 1, h + f i)\n\
       fun main () = go (6, 7)\n";
    fault "the least int divided by minus one"
      "fun ratio (a : int, b : int) = a div b\n\
       fun f (x : int) = if x > 3 then ratio (~2147483648, ~1) else ratio (~2147483647, ~1) - 2147483647\n\
       fun go (i : int, h : int) = if i > 4 then h else go (i + 1, h + f i)\n\
       fun main () = go (0, 7)\n";
    value "a build\'s fields that a remainder bounds"
      ("fun f (x : int, n : u8) = case Bytes.buildHeap <<(U8.fromInt (x mod 16)):u4, (I8.fromInt (x mod 8 - 4)):i4, 9:u8, _:pad(n * 8)>> of\n\
      \  <<a:u4, b:i4, r:bytes>> => U8.toInt a * 100 + I8.toInt b * 10 + length r | _ => ~1\n"
      ^ over "~20" "20" "f (i, U8.fromInt (i mod 7))");
    fault "a build's field one beyond what a remainder bounds"
      "fun f (x : int) = length (Bytes.buildHeap <<(U8.fromInt (x mod 17)):u4, 1:u4>>)\n\
       fun go (i : int, h : int) = if i > 16 then h else go (i + 1, h + f i)\n\
       fun main () = go (0, 0)\n";
    value "a build of a run between fields"
      "fun f (n : u8) = length (Bytes.buildHeap <<n:u8, _:pad(n), 7:u8, 1:u8, 3:u16>>)\n\
       fun go (i : int, h : int) = if i > 255 then h else go (i + 8, h * 31 mod 65521 + f (U8.fromInt i))\n\
       fun main () = go (0, 7)\n";
    value "a number widened and made narrow again"
      ("fun ofWord (x : u32) = U8.toInt (U8.truncate (U32.toLarge x)) * 3\n\
        \  + U16.toInt (U16.truncate (U32.toLarge x)) * 5\n\
        \  + U32.toInt (U32.andb (U32.truncate (U32.toLarge x), 0wxffff)) * 7\n\
        fun ofInt (x : int) = I8.toInt (I8.truncate (I32.toLarge x)) * 3\n\
        \  + I16.toInt (I16.truncate (I32.toLarge x)) * 5 + I32.truncate (I32.toLarge x) mod 1009\n\
        fun ofByte (x : i8) = I16.toInt (I16.truncate (I8.toLarge x)) * 3\n\
        \  + I8.toInt (I8.truncate (I8.toLarge x)) * 5\n\
        fun both (x : u16) = let val wide = U16.toLarge x in\n\
        \  U8.toInt (U8.truncate wide) + (if wide > 0w65279 then 1 else 0) end\n\
        fun f (i : int) = (ofWord (U32.fromInt i * 0w65537) + ofInt (i * 32769 - 16777216)\n\
        \  + ofByte (I8.fromInt (i mod 256 - 128)) + both (U16.fromInt (i + 65000))) mod 65521\n"
      ^ over "0" "520" "f i");
    fault "a widened number that the narrower type does not hold"
      "fun f (x : i8) = U32.toInt (U32.fromInt (I8.toInt x))\n\
       fun go (i : int) = if i < ~3 then 0 else f (I8.fromInt i) + go (i - 1)\n\
       fun main () = go 3\n";
  ]
