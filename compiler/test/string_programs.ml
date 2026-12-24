(* String_programs: programs over [string] values, for the differential
   test.  Each program's [main] gives an [int] digest of the texts,
   characters and comparisons it computed (Bit_programs.digests), so a
   text of another length, at another place or of other bytes shows. *)

type outcome = Value | Bounds

type program = { name : string; text : string; outcome : outcome }

let digests =
  Bit_programs.digests
  ^ {|fun digest (s : string, h : int) = digest_bytes (String.toBytes s, (h * 31 + size s) mod 1000003)
fun digest_all (texts : string list, h : int) =
  case texts of [] => h | s :: rest => digest_all (rest, digest (s, h))
fun rank (c : order) = case c of LESS => 1 | EQUAL => 2 | GREATER => 3
fun bit (b : bool) = if b then 1 else 0
fun operators (s : string, t : string) =
  ((((bit (s = t) * 2 + bit (s <> t)) * 2 + bit (s < t)) * 2 + bit (s <= t)) * 2 + bit (s > t)) * 2
  + bit (s >= t)
|}

let program ?(outcome = Value) name body = { name; text = digests ^ body; outcome }

(* A text as a literal of the source. *)
let literal text =
  match Source_text.of_utf_8 text with
  | Some text -> "\"" ^ Source_text.escaped text ^ "\""
  | None -> invalid_arg "String_programs: a literal that is not UTF-8"

let compared a b =
  digests
  ^ Printf.sprintf
      "val held = %s\n\
       fun f (s : string, t : string, from : int) =\n\
      \  let val u = substring (held, from, size s) in\n\
      \  (rank (String.compare (s, t)) * 10 + rank (String.compare (t, u))) * 10\n\
      \  + rank (String.compare (s, u)) end\n\
       fun g (s : string, t : string, from : int) =\n\
      \  let val u = substring (held, from, size s) val j = t ^ u in\n\
      \  digest (j, digest (u ^ t, combine ([operators (s, t), operators (t, u), operators (u, s),\n\
      \    operators (j, t ^ s), operators (s ^ t, j)], 0))) end\n\
       fun main () = f (%s, %s, 3) + 1000 * g (%s, %s, 3)\n"
      (literal ("xyz" ^ a ^ "w"))
      (literal a) (literal b) (literal a) (literal b)

let matched ~literals subject =
  let rules =
    List.mapi (fun index text -> Printf.sprintf "%s => %d" (literal text) (index + 1)) literals
  in
  digests
  ^ Printf.sprintf
      "fun f (s : string) = case s of %s | _ => 0\n\
       val held = %s\n\
       fun main () = f (%s) * 100 + f (substring (held, 1, size held - 2))\n"
      (String.concat " | " rules)
      (literal ("(" ^ subject ^ ")"))
      (literal subject)

let faulting =
  List.map
    (fun (name, call) ->
      program ~outcome:Bounds name
        (Printf.sprintf "fun f (s : string) = %s\nfun main () = f (\"a\\195\\169\\226\\130\\172z\")\n" call))
    [
      ("a character before the text", "Char.ord (String.sub (s, ~1))");
      ("a character at the text's size", "Char.ord (String.sub (s, size s))");
      ("a character at the least index", "Char.ord (String.sub (s, ~2147483648))");
      ("a character at the greatest index", "Char.ord (String.sub (s, 2147483647))");
      ("a character of the empty text", "Char.ord (String.sub (substring (s, 0, 0), 0))");
      ( "a character whose position wraps to one inside",
        "Char.ord (String.sub (s, 536870912))" );
      ("a substring from before the text", "size (substring (s, ~1, 1))");
      ("a substring of a negative count", "size (substring (s, 1, ~1))");
      ("a substring from past the text", "size (substring (s, 8, 0))");
      ("a substring one byte too long", "size (substring (s, 6, 2))");
      ("a substring whose end is past an int", "size (substring (s, 1, 2147483647))");
      ("a substring from inside a character", "size (substring (s, 2, 1))");
      ("a substring that ends inside a character", "size (substring (s, 0, 4))");
      ("an empty substring inside a character", "size (substring (s, 4, 0))");
    ]

let written_programs =
  [
    program "texts of one owner: the same place, places of equal and of other characters, two sizes"
      {|fun pairs (l : string list, h : int) =
  case l of
    [] => h
  | s :: rest => List.foldl (fn (t, h) => (h * 67 + operators (s, t)) mod 1000003) (pairs (rest, h)) l
fun main () =
  let
    val t = implode [#"a", #"b", #"a", #"b", #"a", #"b", #"c", #"a", #"b", #"a", #"b", #"a"]
    fun from (n, i) = if i + n > size t then [] else substring (t, i, n) :: from (n, i + 1)
  in
    pairs ("" :: t :: t :: from (0, 0) @ from (1, 0) @ from (4, 0) @ from (5, 0), 1)
  end
|};
    program "the operators on two texts"
      "fun main () = combine ([operators (\"\", \"\"), operators (\"\", \"a\"), operators (\"a\", \"\"),\n\
      \  operators (\"abcd\", \"abcd\"), operators (\"abcde\", \"abcdf\"), operators (\"abc\", \"abd\"),\n\
      \  operators (\"b\", \"ab\"), operators (\"\\127\", \"\\195\\169\"), operators (\"abcdefgh\", \"abcdefg\")], 7)\n";
    program "the operators as values"
      "fun apply (f, s : string, t : string) = f (s, t)\n\
       fun member (same, s, texts) = case texts of [] => false | t :: rest => same (s, t) orelse member (same, s, rest)\n\
       fun f (s, t) = combine ([bit (apply (op =, s, t)), bit (apply (op <>, s, t)), bit (apply (op <, s, t)),\n\
      \  bit (apply (op <=, s, t)), bit (apply (op >, s, t)), bit (apply (op >=, s, t)),\n\
      \  bit (member (op =, s, [\"x\", t, \"ab\"]))], digest (apply (op ^, s, t), 3))\n\
       fun main () = combine ([f (\"ab\", \"ac\"), f (\"ac\", \"ab\"), f (\"q\", \"q\")], 0)\n";
    program "a text against a literal, on either side"
      "fun f (s : string) = combine ([bit (s = \"\"), bit (\"\" = s), bit (s <> \"\"), bit (\"\" <> s),\n\
      \  bit (s = \"index\"), bit (\"index\" = s), bit (s <> \"index\"), bit (\"index\" <> s),\n\
      \  if s = \"index\" andalso size s = 5 then 3 else 4, bit (\"a\" = \"a\"), bit (\"a\" <> \"a\"),\n\
      \  bit (s < \"index\"), bit (\"index\" <= s)], 0)\n\
       fun main () = combine ([f \"\", f \"index\", f \"indey\", f (substring (\"xindexx\", 1, 5)), f \"indexx\"], 0)\n";
    (let long = String.init 40 (fun i -> Char.chr (97 + (i mod 26))) in
     let at_the_limit = String.sub long 0 32 and past_it = String.sub long 0 33 in
     let last_changed text = String.sub text 0 (String.length text - 1) ^ "!" in
     let compared text =
       Printf.sprintf
         "bit (s = \"%s\"), bit (\"%s\" = s), bit (s <> \"%s\"), bit (\"%s\" <> s)" text text text text
     in
     program "a text against literals around the longest one matched"
       (Printf.sprintf
          "fun f (s : string) = combine ([%s, %s], 0)\n\
           fun main () = combine ([f \"%s\"], 0)\n"
          (compared at_the_limit) (compared past_it)
          (String.concat "\", f \""
             [ at_the_limit; past_it; last_changed at_the_limit; last_changed past_it; long; "" ])));
    program "a faulting operand beside a literal"
      ~outcome:Bounds
      "fun f (s : string) = substring (s, 3, 9) = \"abc\"\nfun main () = bit (f \"abc\")\n";
    program "an abstract type that holds a text"
      "structure Name :> sig eqtype t val make : string -> t end = struct\n\
      \  type t = string\n\
      \  fun make s = s ^ \"!\" end\n\
       fun main () = bit (Name.make \"a\" = Name.make \"a\") * 2 + bit (Name.make \"a\" <> Name.make \"b\")\n";
    program "the texts of a list joined"
      "val greeting = String.concat [\"hello\", \", \", \"\", \"world\"]\n\
       fun digits (n, l) = if n = 0 then l else digits (n div 10, substring (\"0123456789\", n mod 10, 1) :: l)\n\
       fun held (x : u16) = region r limit 128 in\n\
      \  case String.fromBytes (Bytes.buildIn (r, <<x:u16>>)) of\n\
      \    SOME s => String.concat ((s :: ((\"-\" :: ((s :: ((substring (s, 1, 1) :: []) at r)) at r)) at r)) at r) | NONE => \"\" end\n\
       fun main () = digest_all (greeting :: String.concat [] :: String.concat [\"\", \"\"] ::\n\
      \  held 0wx4142 :: String.concat (digits (9081726, [])) ::\n\
      \  String.concat [\"a\", substring (\"\\195\\169z\", 0, 2)] ::\n\
      \  map String.concat [[\"ab\"], [\"c\", \"de\"], []], 1)\n";
    program "texts joined"
      "fun repeat (s, n) = if n = 0 then \"\" else s ^ repeat (s, n - 1)\n\
       fun main () = digest_all ([\"\" ^ \"\", \"a\" ^ \"\", \"\" ^ \"a\", \"ab\" ^ \"cde\", repeat (\"xyz\", 9),\n\
      \  substring (\"abcdef\", 1, 3) ^ substring (\"\\195\\169z\", 0, 2), foldl (fn (s, t) => t ^ s) \">\" [\"p\", \"qr\", \"\"]], 1)\n";
    program "joined texts that only the join holds"
      "fun f (n : int, held : string) = if n = 0 then digest (held, 5)\n\
      \  else f (n - 1, (held ^ \"a\") ^ (substring (held, 0, 1) ^ \"b\"))\n\
       fun main () = f (6, \"-\" ^ \"=\")\n";
    program "texts of a region compared and joined"
      "fun f (x : u32, y : u32) =\n\
      \  region r limit 64 in\n\
      \    case (String.fromBytes (Bytes.buildIn (r, <<x:u32>>)), String.fromBytes (Bytes.buildIn (r, <<y:u32>>))) of\n\
      \      (SOME s, SOME t) => digest (s ^ t, operators (s, t) * 2 + bit (s = \"abcd\"))\n\
      \    | _ => 0\n\
      \  end\n\
       fun main () = combine ([f (0wx61626364, 0wx61626364), f (0wx61626364, 0wx61626365), f (0wx62626364, 0wx61626364)], 0)\n";
    program "a joined text that leaves its operand's region"
      "fun f (x : u16) = region r limit 64 in\n\
      \  case String.fromBytes (Bytes.buildIn (r, <<x:u16>>)) of SOME s => s ^ \"!\" | NONE => \"\" end\n\
       fun main () = digest (f 0wx6162, 2)\n";
    program "operators in top-level values"
      "val greeting = \"hello, \" ^ \"world\"\n\
       val flags = [greeting = \"hello, world\", \"a\" < \"b\", \"a\" > \"b\", greeting <> \"\"]\n\
       val join = op ^\n\
       fun main () = combine (map bit flags, digest (join (greeting, \".\"), 1))\n";
    program "a literal" "fun main () = digest (\"abc\", 7)\n";
    program "the empty literal and one of every kind of byte"
      "fun main () = digest_all ([\"\", \"\\000\\001\\127\", \"\\195\\169\", \
       \"\\240\\159\\152\\128\", \"a\\\"\\\\\\n\"], 7)\n";
    program "texts as arguments, results and parts of tuples and records"
      "fun swap (s : string, t : string) = (t, s)\n\
       fun f (s : string, n : int) = let val (a, b) = swap (s, \"right\")\n\
      \  val r = {left = b, n = n, right = a} in digest (#left r, digest (#right r, #n r)) end\n\
       fun main () = f (\"left\", 5)\n";
    program "texts in options, datatypes, lists, refs, arrays and vectors"
      "datatype tree = Leaf | Node of tree * string * tree\n\
       fun insert (t, s) = case t of Leaf => Node (Leaf, s, Leaf)\n\
      \  | Node (l, u, r) => (case String.compare (s, u) of LESS => Node (insert (l, s), u, r)\n\
      \    | GREATER => Node (l, u, insert (r, s)) | EQUAL => t)\n\
       fun fold (t, h) = case t of Leaf => h | Node (l, s, r) => fold (r, digest (s, fold (l, h)))\n\
       fun opt (s : string option) = case s of NONE => 3 | SOME t => digest (t, 1)\n\
       fun main () = let val cell = ref \"first\" val a = Array.array (3, \"fill\")\n\
      \  val t = List.foldl (fn (s, t) => insert (t, s)) Leaf [\"pear\", \"fig\", \"apple\", \"fig\", \"\"]\n\
      \  val v = Vector.fromList [\"v0\", \"v1\"]\n\
      \  in (cell := \"second\"; Array.update (a, 1, !cell);\n\
      \  combine ([fold (t, 7), opt (SOME \"x\"), opt NONE, digest (Array.sub (a, 1), 0),\n\
      \    digest (Array.sub (a, 2), 0), digest (Vector.sub (v, 1), 0)], 0)) end\n";
    program "a closure over a text, and polymorphic functions at string"
      "fun twice f x = f (f x)\nfun pick (b, x, y) = if b then x else y\n\
       fun main () = let val s = \"captured\" val f = fn t => if size t > 3 then s else t\n\
      \  in digest (twice f \"seed\", digest (pick (size s = 8, \"yes\", \"no\"), 7)) end\n";
    program "a closure stored with the text it holds"
      "fun main () = let val fs = List.map (fn s => fn n => size s + n) [\"a\", \"bcd\"]\n\
      \  in List.foldl (fn (f, n) => f (n * 10)) 0 fs end\n";
    program "top-level texts, one a part of another"
      "val names = [\"one\", \"two\", \"three\"]\nval whole = \"abcdef\"\n\
       val part = substring (whole, 2, 3)\nval pair = (part, SOME whole)\n\
       val held = Vector.fromList names\n\
       fun main () = digest_all (part :: names, case pair of (p, SOME w) => digest (w, digest (p, 1))\n\
      \  | _ => 0) + digest (Vector.sub (held, 2), 0)\n";
    program "texts that stay live over allocations"
      "fun go (n : int, l : (int * string) list) = if n = 0 then l\n\
      \  else go (n - 1, (n, substring (\"abcdefghij\", n mod 7, n mod 4)) :: l)\n\
       fun sum (l : (int * string) list, h) = case l of [] => h | (n, s) :: r => sum (r, digest (s, h + n))\n\
       fun main () = sum (go (20, []), 7)\n";
    program "a text cut from a build, checked, in the heap"
      "fun f (x : u8, n : int) = case String.fromBytes (Bytes.buildHeap <<x:u8, 0x62:u8, n:i24>>) of\n\
      \  SOME s => digest (substring (s, 1, 3), 7) | NONE => 5\n\
       fun main () = combine ([f (0w65, 0x636465), f (0w200, 0), f (0w65, ~1)], 0)\n";
    program "a text in a region"
      "fun f (x : u16) = region r limit 64 in\n\
      \  case String.fromBytes (Bytes.buildIn (r, <<x:u16, 0x7A:u8>>)) of\n\
      \    SOME s => digest (s, rank (String.compare (s, \"abz\"))) | NONE => 9 end\n\
       fun main () = combine ([f 0wx6162, f 0wx6161, f 0wxFFFF], 0)\n";
    program "every character of a text"
      "fun f (s : string, i : int, h : int) = if i = size s then h\n\
      \  else f (s, i + 1, (h * 257 + Char.ord (String.sub (s, i))) mod 1000003)\n\
       fun main () = f (\"a\\127\\195\\191z\", 0, 7) + f (substring (\"012345\", 2, 3), 0, 1)\n";
    program "every substring of a text"
      "fun f (s : string, i : int, n : int, h : int) =\n\
      \  if i > size s then h else if i + n > size s then f (s, i + 1, 0, h)\n\
      \  else f (s, i, n + 1, digest (substring (s, i, n), h))\n\
       fun main () = f (\"abcdef\", 0, 0, 7) + f (substring (\"xabcy\", 1, 3), 0, 0, 7)\n";
    program "characters contained"
      "fun b x = if x then 1 else 2\n\
       fun main () = combine ([b (Char.contains \"abc\" #\"c\"), b (Char.contains \"abc\" #\"d\"),\n\
      \  b (Char.contains \"\" #\"a\"), b (Char.notContains \"abc\" #\"a\"),\n\
      \  b (Char.contains (substring (\"abc\", 0, 2)) #\"c\")], 0)\n";
    program "literal patterns that share lengths and bytes"
      "fun f (s : string) = case s of \"GET\" => 1 | \"PUT\" => 2 | \"POST\" => 3 | \"PATCH\" => 4\n\
      \  | \"\" => 5 | \"PUSH\" => 6 | \"G\" => 7 | \"OPTIONS-LONG\" => 8 | \"OPTIONS-LONE\" => 9 | _ => 0\n\
       fun main () = combine (List.map f [\"GET\", \"PUT\", \"POST\", \"PATCH\", \"\", \"PUSH\", \"G\",\n\
      \  \"OPTIONS-LONG\", \"OPTIONS-LONE\", \"OPTIONS-LONf\", \"PUTT\", \"GEt\", \"P\", \"\\000\"], 0)\n";
    program "literal patterns beside others, under guards and in clauses"
      "fun f (\"a\", SOME \"b\") = 1 | f (\"a\", NONE) = 2 | f (s, SOME \"\\195\\169\") = 3 + size s\n\
      \  | f (_, SOME (t as \"tt\")) = 20 + size t | f _ = 9\n\
       fun g (s : string, n : int) = case s of \"k\" if n > 3 => 1 | \"k\" => 2 | t if size t = n => 3 | _ => 4\n\
       fun main () = combine ([f (\"a\", SOME \"b\"), f (\"a\", NONE), f (\"xy\", SOME \"\\195\\169\"),\n\
      \  f (\"b\", SOME \"tt\"), f (\"b\", NONE), g (\"k\", 4), g (\"k\", 1), g (\"abc\", 3), g (\"abc\", 4)], 0)\n";
    program "commands read from lines"
      "datatype command = Get of string | Put of string * int | Unknown\n\
       fun command_of (line : string) =\n\
      \  let val rest = if size line > 4 then substring (line, 4, size line - 4) else \"\"\n\
      \  in case if size line >= 3 then substring (line, 0, 3) else line of\n\
      \    \"GET\" => Get rest | \"PUT\" => Put (rest, size rest) | _ => Unknown end\n\
       fun score (c : command) = case c of Get name => if String.compare (name, \"/index\") = EQUAL then 1 else 2\n\
      \  | Put (name, n) => Char.ord (String.sub (name, 0)) + n | Unknown => 0\n\
       fun received (word : u32) = case String.fromBytes (Bytes.buildHeap <<word:u32, 0x2F:u8, word:u32>>) of\n\
      \  SOME line => score (command_of line) | NONE => 9\n\
       fun main () = score (command_of \"GET /index\") * 1000000 + score (command_of \"PUT /a\") * 1000\n\
      \  + received 0wx47455420 * 10 + received 0wxFF455420\n";
    program "the UTF-8 forms"
      "fun b (x : bytes) = case String.fromBytes x of SOME s => 1 + size s | NONE => 0\n\
       fun main () = combine ([b (Bytes.buildHeap <<>>), b (Bytes.buildHeap <<0x61626364:u32, 0x65:u8>>),\n\
      \  b (Bytes.buildHeap <<0x6162C3A9:u32>>), b (Bytes.buildHeap <<0xC3:u8>>),\n\
      \  b (Bytes.buildHeap <<0xC080:u16>>), b (Bytes.buildHeap <<0xE0A080:u24>>),\n\
      \  b (Bytes.buildHeap <<0xE09F80:u24>>), b (Bytes.buildHeap <<0xED9F80:u24>>),\n\
      \  b (Bytes.buildHeap <<0xEDA080:u24>>), b (Bytes.buildHeap <<0xF0908080:u32>>),\n\
      \  b (Bytes.buildHeap <<0xF0808080:u32>>), b (Bytes.buildHeap <<0xF48FBFBF:u32>>),\n\
      \  b (Bytes.buildHeap <<0xF4908080:u32>>), b (Bytes.buildHeap <<0xF5808080:u32>>),\n\
      \  b (Bytes.buildHeap <<0x80:u8>>), b (Bytes.buildHeap <<0x616263C3:u32, 0xA9:u8>>)], 0)\n";
  ]
  @ faulting

(* Texts of more bytes together than a byte string holds, each far below
   it. *)
let past_the_limit =
  let doubled join =
    digests
    ^ Printf.sprintf
        "fun double (s : string, n : int) = if n = 0 then s else double (%s, n - 1)\n\
         fun main () = size (double (\"x\", 18))\n"
        join
  in
  [
    ("a joined text above the limit of a byte string", doubled "s ^ s");
    ("a text of a list above the limit of a byte string", doubled "String.concat [s, s]");
    ("texts above the limit with their separators", doubled "String.concatWith s [\"\", \"\", \"\"]");
  ]

(* Texts of a few characters, so that pairs share prefixes, of one, two
   and three bytes, on both sides of 128. *)
let generated_programs =
  let state = Random.State.make [| 7_606 |] in
  let text () =
    String.concat ""
      (List.init (Random.State.int state 11) (fun _ ->
           match Random.State.int state 8 with
           | 0 -> "b"
           | 1 -> "\xC3\xA9"
           | 2 -> "\xE2\x82\xAC"
           | 3 -> "\x7F"
           | _ -> "a"))
  in
  List.concat
    (List.init 40 (fun index ->
         let a = text () and b = text () in
         let literals =
           List.sort_uniq String.compare (List.init 6 (fun _ -> text ()) @ [ b ])
         in
         [
           { name = Printf.sprintf "comparison %d" index; text = compared a b; outcome = Value };
           {
             name = Printf.sprintf "literals %d" index;
             text = matched ~literals (if index mod 2 = 0 then b else a);
             outcome = Value;
           };
         ]))
