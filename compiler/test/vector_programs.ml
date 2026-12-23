(* The programs over vectors and arrays (see the interface).  An answer is a
   digest that weighs each element by its place, so a lost, repeated or
   misplaced element changes it. *)

type program = { name : string; answer : Program_gen.ty; text : string }

let int : Program_gen.ty = Integer I32
let ints n : Program_gen.ty = Tuple (List.init n (fun _ -> int))

let digest =
  "fun digest v =\n\
  \  Vector.foldl (fn (x, sum) => (sum * 31 + read x) mod 1000003) (Vector.length v + 7) v\n"

(* The concatenations of vectors whose element at place [i] of a run is
   [element], an expression over [i], which [read] turns to a number.  Truth
   values, the datatype and units give one number at several places, so what
   they check is chiefly how their elements are laid out. *)
let concatenations (kind, element, read) =
  {
    name = "Vector.concat of " ^ kind;
    answer = ints 6;
    text =
      Printf.sprintf "fun element (i : int) = %s\nfun read x = %s\n%s" element read digest
      ^ {|fun run (from, n) = Vector.tabulate (n, fn i => element (from + i))
fun singles (0, l) = l | singles (n, l) = singles (n - 1, run (n, 1) :: l)
fun main () =
  let
    val none = run (0, 0)
    val five = run (1, 5)
  in
    (digest (Vector.concat []), digest (Vector.concat [none]), digest (Vector.concat [five]),
     digest (Vector.concat [none, run (1, 3), none, run (4, 1), run (5, 4), none]),
     digest (Vector.concat [five, five]), digest (Vector.concat (singles (40, []))))
  end
|};
  }

let kinds =
  let integer name ty = (name, Printf.sprintf "%s.fromInt (i * 3 - 60)" ty, ty ^ ".toInt x + 300") in
  [
    integer "i8" "I8"; integer "i16" "I16";
    ("u8", "U8.fromInt (i * 3)", "U8.toInt x"); ("u16", "U16.fromInt (i * 900)", "U16.toInt x");
    ("int", "i * 40000 - 7", "x");
    ("u32", "U32.fromInt (i * 40000)", "U32.toInt x");
    ("i64", "I64.fromInt i * 5000000000", "I64.toInt (x div 5000000000)");
    ("u64", "U64.fromInt i * 0w5000000000", "U64.toInt (x div 0w5000000000)");
    ("f32", "F32.fromInt i / 2.0", "F32.trunc (x * 4.0)");
    ("real", "Real.fromInt i / 2.0", "Real.trunc (x * 4.0)");
    ("char", "Char.chr (40 + i)", "Char.ord x");
    ("bool", "i mod 3 = 0", "(if x then 1 else 0)");
    ("references", "ref (i * 7)", "!x");
    ("records of two sizes of word", "{whole = i, half = Real.fromInt i / 2.0}",
     "(case x of {whole, half} => whole * 100 + Real.trunc (half * 2.0))");
    ("pairs with a reference", "(i, ref (i * 2))", "(case x of (a, b) => a * 100 + !b)");
    ("texts", "Int.toString (i * 11)", "size x * 100 + Char.ord (String.sub (x, size x - 1))");
    ("vectors", "Vector.tabulate (i mod 4, fn k => i + k)",
     "Vector.foldl (fn (a, sum) => sum * 3 + a) 1 x");
    ("a datatype", "if i mod 2 = 0 then NONE else SOME i",
     "(case x of NONE => 0 | SOME a => a)");
    ("units", "(fn _ => ()) i", "(case x of () => 1)");
  ]

let written =
  [
    {
      name = "the references of a concatenation are those of its parts";
      answer = ints 3;
      text =
        {|fun main () =
  let
    val a = Vector.fromList [ref 1, ref 2]
    val b = Vector.fromList [ref 3]
    val c = Vector.concat [a, b, a]
  in
    Vector.sub (a, 1) := 20;
    Vector.sub (c, 2) := 30;
    (!(Vector.sub (c, 1)), !(Vector.sub (b, 0)), !(Vector.sub (c, 4)))
  end
|};
    };
    {
      name = "a table joined before the program runs";
      answer = ints 2;
      text =
        {|val table = Vector.concat [Vector.fromList [3, 5], Vector.fromList [], Vector.fromList [8]]
fun main () = (Vector.length table, Vector.foldl (fn (x, sum) => sum * 10 + x) 0 table)
|};
    };
    {
      name = "Array.copy and copyVec write one range and no other element";
      answer = ints 4;
      text =
        {|fun digest a = Array.foldl (fn (x, sum) => (sum * 31 + x) mod 1000003) 7 a
fun main () =
  let
    val dst = Array.array (9, 1)
    val () = Array.copy {src = Array.tabulate (4, fn i => i + 20), dst = dst, di = 0}
    val first = digest dst
    val () = Array.copy {src = Array.tabulate (3, fn i => i + 30), dst = dst, di = 6}
    val second = digest dst
    val () = Array.copyVec {src = Vector.tabulate (3, fn i => i + 40), dst = dst, di = 3}
    val third = digest dst
    val () = Array.copyVec {src = Vector.tabulate (0, fn i => i), dst = dst, di = 9}
    val () = Array.copy {src = dst, dst = dst, di = 0}
  in
    (first, second, third, digest dst)
  end
|};
    };
    {
      name = "the folds of vectors and arrays apply their function in order";
      answer = ints 5;
      text =
        {|fun main () =
  let
    val seen = ref 0
    fun note x = seen := (!seen * 7 + x) mod 1000003
    val v = Vector.fromList [3, 1, 4, 1, 5]
    val a = Array.tabulate (5, fn i => i * i)
    val left = Vector.foldli (fn (i, x, sum) => (note (i * 10 + x); sum * 2 + x)) 1 v
    val right = Vector.foldri (fn (i, x, sum) => (note (i * 10 + x); sum * 2 + x)) 1 v
    val up = Array.foldli
      (fn (i, x, sum) => (note x; if i < 4 then Array.update (a, i + 1, x + 1) else (); sum + x)) 0 a
    val down = Array.foldri
      (fn (i, x, sum) => (note x; if i > 0 then Array.update (a, i - 1, x + 2) else (); sum + x)) 0 a
  in
    (left, right, up, down, !seen)
  end
|};
    };
    {
      name = "a fold whose function faults at its third element";
      answer = int;
      text =
        "fun main () = Vector.foldl (fn (x, sum) => sum + 10 div x) 0 (Vector.fromList [1, 2, 0, 5])\n";
    };
    {
      name = "Vector.collate and Array.collate";
      answer = ints 7;
      text =
        {|fun number LESS = 1 | number EQUAL = 2 | number GREATER = 3
fun vectors (a, b) = number (Vector.collate Int.compare (Vector.fromList a, Vector.fromList b))
fun main () =
  let
    val a = Array.fromList [1, 2, 3]
    val b = Array.fromList [1, 2, 3]
    val calls = ref 0
    (* Each comparison writes the last element of a. *)
    fun compare (x, y) = (calls := !calls + 1; Array.update (a, 2, 9); Int.compare (x, y))
    val order = number (Array.collate compare (a, b))
  in
    (vectors ([], []), vectors ([], [1]), vectors ([1, 2], [1]), vectors ([1, 2], [1, 3, 0]),
     vectors ([4, 5], [4, 5]), order, !calls)
  end
|};
    };
  ]

let programs = List.map concatenations kinds @ written

let past_the_limit =
  [
    (* A real takes two words, and a vector holds 65535. *)
    ( "a concatenation past the largest vector of its element",
      "val half = Vector.tabulate (16384, Real.fromInt)\n\
       fun main () = Vector.length (Vector.concat [half, half])\n" );
    (* An element of no word: only the count bounds such a vector. *)
    ( "a concatenation whose lengths together leave int",
      "val long = Vector.tabulate (1000000, fn _ => ())\n\
       fun copies (0, l) = l | copies (n : int, l) = copies (n - 1, long :: l)\n\
       fun main () = Vector.length (Vector.concat (copies (2200, [])))\n" );
  ]

let moved_parts =
  "val part = Vector.fromList [2, 3, 5]\n\
   fun parts (0, l) = l | parts (n, l) = parts (n - 1, part :: l)\n\
   fun main () = let val v = Vector.concat (parts (5, [])) in Vector.sub (v, Vector.length v - 1) end\n"

let concatenation ~times ~parts ~elements =
  Printf.sprintf
    "fun made (0, l) = l\n\
    \  | made (n, l) = made (n - 1, Vector.tabulate (%d, fn i => i + n) :: l)\n\
     fun again (0, _, n) = n\n\
    \  | again (times : int, parts, n) =\n\
    \      again (times - 1, parts, n + Vector.length (Vector.concat parts))\n\
     fun main () = again (%d, made (%d, []), 0)\n"
    elements times parts
