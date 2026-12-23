(* Bytes_programs: programs over the functions of [Bytes] and [Bits], for the
   differential test, of the kind String_programs holds.  Beside the digest
   the evaluator gives, each states truths of its own. *)

let program ?(outcome = String_programs.Value) name body : String_programs.program =
  { name; text = Bit_programs.digests ^ body; outcome }

(* [check (tests, value)] is [value] where every test holds, and a fault
   where one does not. *)
let tests =
  {|fun check (tests : bool list, value : int) = if List.all (fn t => t) tests then value else General.unreachable ()
fun bytes_of (l : int list) = Bytes.fromList (map U8.fromInt l)
fun list_of (b : bytes) = Bytes.foldr (op ::) [] b
fun digest_list (l : int list, h : int) = combine (l, h)
|}

let agreeing name body = program name (tests ^ body)

let written_programs =
  [
    agreeing "bytes from a list, their length and each of them"
      "val five = bytes_of [1, 2, 3, 254, 255]\n\
       fun main () = check ([Bytes.length five = 5, Bytes.length (bytes_of []) = 0, Bytes.length Bytes.empty = 0,\n\
      \  Bytes.sub (five, 0) = 0w1, Bytes.sub (five, 4) = 0w255, Bytes.sub (bytes_of [9], 0) = 0w9],\n\
      \  digest_bytes (five, digest_bytes (bytes_of [7], digest_bytes (bytes_of [], 1))))\n";
    agreeing "slices of bytes, and of a slice"
      "fun f (b : bytes, i : int, n : int, h : int) =\n\
      \  if i > Bytes.length b then h else if i + n > Bytes.length b then f (b, i + 1, 0, h)\n\
      \  else f (b, i, n + 1, digest_bytes (Bytes.slice (b, i, n), h * 7 mod 1000003))\n\
       fun main () = let val b = bytes_of [10, 20, 30, 40, 50] val inner = Bytes.slice (b, 1, 3)\n\
      \  in check ([Bytes.equal (Bytes.slice (inner, 1, 2), bytes_of [30, 40]), Bytes.length (Bytes.slice (b, 5, 0)) = 0],\n\
      \    f (b, 0, 0, 1) + f (inner, 0, 0, 2)) end\n";
    agreeing "the order and the equality of bytes"
      "fun rank c = case c of LESS => 1 | EQUAL => 2 | GREATER => 3\n\
       fun each (a, b) = rank (Bytes.compare (a, b)) * 2 + (if Bytes.equal (a, b) then 1 else 0)\n\
       fun over ([], _, h) = h | over (a :: rest, all, h) = over (rest, all, combine (map (fn b => each (a, b)) all, h))\n\
       fun main () = let val all = map bytes_of [[], [0], [0, 0], [127], [128], [1, 2, 3, 4], [1, 2, 3, 5], [1, 2, 3, 4, 0],\n\
      \    [1, 2, 3, 4, 200, 6, 7, 8], [1, 2, 3, 4, 100, 6, 7, 8]]\n\
      \  in check ([Bytes.compare (bytes_of [127], bytes_of [128]) = LESS, Bytes.compare (bytes_of [1], bytes_of [1, 0]) = LESS,\n\
      \      Bytes.equal (bytes_of [1, 2, 3, 4, 5], bytes_of [1, 2, 3, 4, 5]), not (Bytes.equal (bytes_of [1], bytes_of [2]))],\n\
      \    over (all, all, 0)) end\n";
    agreeing "walks over bytes, in order"
      "fun main () = let val b = bytes_of [3, 1, 4, 1, 5] val seen = ref []\n\
      \  fun note x = seen := x :: !seen\n\
      \  in Bytes.app (fn x => note (U8.toInt x)) b; Bytes.appi (fn (i, x) => note (i * 1000 + U8.toInt x)) b;\n\
      \    check ([Bytes.foldl (fn (x, n) => n * 10 + U8.toInt x) 0 b = 31415, Bytes.foldr (fn (x, n) => n * 10 + U8.toInt x) 0 b = 51413,\n\
      \      Bytes.foldli (fn (i, x, n) => n + i * U8.toInt x) 0 b = 32, Bytes.foldri (fn (i, x, n) => n * 2 + i + U8.toInt x) 0 b = 207,\n\
      \      Bytes.exists (fn x => x = 0w5) b, not (Bytes.exists (fn x => x = 0w6) b), Bytes.all (fn x => x < 0w6) b,\n\
      \      not (Bytes.all (fn x => x < 0w5) b), Bytes.all (fn _ => false) Bytes.empty, not (Bytes.exists (fn _ => true) Bytes.empty)],\n\
      \      digest_list (!seen, 5)) end\n";
    agreeing "a byte found, first of several, or none"
      "fun found (f, b) = (case Bytes.find f b of NONE => ~1 | SOME x => U8.toInt x) * 100\n\
      \  + (case Bytes.findi (fn (i, x) => f x) b of NONE => ~1 | SOME (i, _) => i)\n\
       fun main () = let val b = bytes_of [3, 41, 4, 15] in\n\
      \  check ([found (fn x => x > 0w10, b) = 4101, found (fn x => x > 0w50, b) = ~101, found (fn _ => true, Bytes.empty) = ~101], 9) end\n";
    agreeing "bytes tabulated and mapped, their function called in order"
      "fun main () = let val seen = ref 1 fun note n = (seen := (!seen * 31 + n) mod 1000003; n)\n\
      \  val a = Bytes.tabulate (7, fn i => U8.fromInt (note i * 3)) val b = Bytes.map (fn x => x + 0w250) a\n\
      \  val c = Bytes.mapi (fn (i, x) => U8.fromInt (note (i + U8.toInt x))) a\n\
      \  in check ([Bytes.equal (a, bytes_of [0, 3, 6, 9, 12, 15, 18]), Bytes.equal (b, bytes_of [250, 253, 0, 3, 6, 9, 12]),\n\
      \    Bytes.equal (c, bytes_of [0, 4, 8, 12, 16, 20, 24]), Bytes.length (Bytes.tabulate (0, fn _ => 0w1)) = 0], !seen) end\n";
    agreeing "bytes collated under an order of the program's"
      "fun rank c = case c of LESS => 1 | EQUAL => 2 | GREATER => 3\n\
       fun low (x : u8, y : u8) = U8.compare (U8.andb (x, 0w15), U8.andb (y, 0w15))\n\
       fun f (a, b) = rank (Bytes.collate low (bytes_of a, bytes_of b))\n\
       fun main () = check ([f ([17, 2], [1, 18]) = 2, f ([1, 2], [1, 3]) = 1, f ([19], [2, 0]) = 3, f ([1], [17, 0]) = 1, f ([], []) = 2], 3)\n";
    agreeing "copies of bytes to the heap and to a region"
      "fun f (x : u32, n : int) = region r limit 256 in\n\
      \  let val b = Bytes.buildIn (r, <<x:u32, 0x07:u8>>) val c = Bytes.copyIn (r, Bytes.slice (b, 1, n))\n\
      \  in (digest_bytes (c, 3), Bytes.copyHeap (Bytes.slice (c, 1, n - 1)), Bytes.equal (c, Bytes.slice (b, 1, n))) end end\n\
       fun main () = let val (h, b, same) = f (0wx01020304, 4) val (_, e, _) = f (0w0, 1) val kept = Bytes.copyHeap b\n\
      \  in check ([same, Bytes.length e = 0, Bytes.equal (b, bytes_of [3, 4, 7]), Bytes.equal (kept, b)], digest_bytes (kept, h)) end\n";
    agreeing "bytes kept over collections"
      "fun go (n : int, held : bytes) = if n = 0 then held\n\
      \  else go (n - 1, Bytes.map (fn x => x + 0w1) (Bytes.fromList (U8.fromInt n :: list_of held)))\n\
       fun main () = digest_bytes (go (12, Bytes.empty), 7)\n";
    agreeing "bits of bytes: length, each bit, slices at any position"
      "fun digest_all (b : bits, i : int, h : int) = if i = Bits.length b then h\n\
      \  else digest_all (b, i + 1, digest_bits (Bits.slice (b, i, (Bits.length b - i) div 2), h))\n\
       fun show (b : bits) = Bits.foldl (fn (x, n) => n * 2 + (if x then 1 else 0)) 1 b\n\
       fun back (b : bits) = Bits.foldr (fn (x, n) => n * 2 + (if x then 1 else 0)) 1 b\n\
       fun main () = let val b = Bytes.toBits (bytes_of [0xA5, 0x3C]) val s = Bits.slice (b, 4, 7) val seen = ref 0 in\n\
      \  Bits.app (fn x => seen := !seen * 3 + (if x then 2 else 1)) (Bits.slice (b, 2, 3));\n\
      \  check ([Bits.length b = 16, Bits.length Bits.empty = 0, Bits.sub (b, 0), not (Bits.sub (b, 1)), Bits.sub (b, 7), not (Bits.sub (b, 15)),\n\
      \    show s = 169, back s = 202, !seen = 22, show Bits.empty = 1, Bits.exists (fn x => x) s, not (Bits.all (fn x => x) s),\n\
      \    Bits.all (fn _ => false) Bits.empty], digest_all (b, 0, back s) + digest_all (s, 0, 1)) end\n";
    agreeing "the order and the equality of bits"
      "fun rank c = case c of LESS => 1 | EQUAL => 2 | GREATER => 3\n\
       fun each (a, b) = rank (Bits.compare (a, b)) * 2 + (if Bits.equal (a, b) then 1 else 0)\n\
       fun over ([], _, h) = h | over (a :: rest, all, h) = over (rest, all, combine (map (fn b => each (a, b)) all, h))\n\
       fun main () = let val b = Bytes.toBits (bytes_of [0x5A, 0x5A, 0x5A, 0x5A, 0x5A, 0x5A, 0x5B])\n\
      \  val all = [Bits.empty, Bits.slice (b, 0, 1), Bits.slice (b, 1, 1), Bits.slice (b, 0, 40), Bits.slice (b, 8, 40), Bits.slice (b, 16, 40),\n\
      \    Bits.slice (b, 0, 32), Bits.slice (b, 1, 33), b]\n\
      \  val low = Bits.slice (Bytes.toBits (bytes_of [1, 35, 69, 103, 137]), 3, 35)\n\
      \  val high = Bits.slice (Bytes.toBits (bytes_of [1, 35, 197, 103, 137]), 3, 35)\n\
      \  in check ([Bits.compare (low, high) = LESS, Bits.compare (high, low) = GREATER, not (Bits.equal (low, high)), Bits.equal (Bits.slice (b, 0, 40), Bits.slice (b, 8, 40)), Bits.compare (Bits.slice (b, 8, 40), Bits.slice (b, 16, 40)) = LESS,\n\
      \    Bits.compare (Bits.slice (b, 0, 32), Bits.slice (b, 0, 40)) = LESS], over (all, all, 0)) end\n";
    agreeing "bits in order, and from a region"
      "fun f (x : u16) = region r limit 64 in\n\
      \  let val b = Bits.buildIn (r, <<x:u16, 5:u3>>) val n = ref 0 val c = Bits.slice (b, 9, 10)\n\
      \  in Bits.app (fn x => n := !n * 3 + (if x then 2 else 1)) c; (!n, Bits.sub (c, 9), Bits.length c) end end\n\
       fun main () = let val (n, last, size) = f 0wx00B7 in check ([last, size = 10], n mod 1000003) end\n";
  ]
  @ List.map
      (fun (name, call) ->
        program ~outcome:Bounds name
          (tests ^ Printf.sprintf "fun f (b : bytes) = %s\nfun main () = f (bytes_of [1, 2, 3])\n" call))
      [
        ("a byte before the value", "U8.toInt (Bytes.sub (b, ~1))");
        ("a byte at the value's length", "U8.toInt (Bytes.sub (b, Bytes.length b))");
        ("a byte past a slice, inside its owner", "U8.toInt (Bytes.sub (Bytes.slice (b, 0, 2), 2))");
        ("a bit past a slice, inside its owner", "if Bits.sub (Bits.slice (Bytes.toBits b, 0, 9), 9) then 1 else 0");
        ("a byte of no bytes", "U8.toInt (Bytes.sub (Bytes.empty, 0))");
        ("a slice one byte too long", "Bytes.length (Bytes.slice (b, 1, 3))");
        ("a slice from past the value", "Bytes.length (Bytes.slice (b, 4, 0))");
        ("a slice of a negative count", "Bytes.length (Bytes.slice (b, 1, ~1))");
        ("bytes tabulated to a negative length", "Bytes.length (Bytes.tabulate (~1, fn _ => 0w0))");
        ("a bit before the value", "if Bits.sub (Bytes.toBits b, ~1) then 1 else 0");
        ("a bit at the value's length", "if Bits.sub (Bytes.toBits b, 24) then 1 else 0");
        ("a slice one bit too long", "Bits.length (Bits.slice (Bytes.toBits b, 1, 24))");
        ("a slice of bits from past the value", "Bits.length (Bits.slice (Bytes.toBits b, 25, 0))");
      ]

let past_the_limit =
  [
    ( "bytes tabulated above the limit of a byte string, before the first is computed",
      "fun main () = Bytes.length (Bytes.tabulate (100000000, fn _ => General.unreachable ()))\n" );
  ]
