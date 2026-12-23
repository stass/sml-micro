(* Text_programs: programs over the functions of [String] that build and cut
   texts and over the texts of integers, for the differential test, of the
   kind Bytes_programs holds. *)

let program ?(outcome = String_programs.Value) name body : String_programs.program =
  { name; text = String_programs.digests ^ body; outcome }

(* [check (tests, value)] is [value] where every test holds, and a fault
   where one does not. *)
let tests =
  {|fun check (tests : bool list, value : int) = if List.all (fn t => t) tests then value else General.unreachable ()
fun same ([] : string list, [] : string list) = true
  | same (s :: ss, t :: ts) = s = t andalso same (ss, ts)
  | same _ = false
|}

let agreeing name body = program name (tests ^ body)

(* The texts of [numbers] by [toString], and each read back. *)
let integers structure ty numbers =
  agreeing
    ("the texts of " ^ structure)
    (Printf.sprintf
       "fun each (x : %s, expected) = let val s = %s.toString x in\n\
       \  s = expected andalso (case %s.fromString s of SOME y => x = y | NONE => false) end\n\
        fun main () = check ([%s], 1)\n"
       ty structure structure
       (String.concat ",\n  "
          (List.map (fun (x, text) -> Printf.sprintf "each (%s, \"%s\")" x text) numbers)))

let decimal texts = List.map (fun text -> (text, text)) texts
let hexadecimal texts = List.map (fun text -> ("0wx" ^ text, text)) texts

let written_programs =
  [
    agreeing "characters to texts and back"
      "fun main () = check ([String.str #\"a\" = \"a\", str #\"\\000\" = \"\\000\", str #\"\\127\" = \"\\127\", str #\"\\\\\" = \"\\\\\", str #\"\\031\" = \"\\031\",\n\
      \  str #\" \" = \" \", str #\"~\" = \"~\", implode [] = \"\", implode [#\"a\", #\"b\", #\"c\"] = \"abc\", implode (explode \"h\\195\\169!\") = \"h\\195\\169!\",\n\
      \  implode (List.rev (explode \"stressed\")) = \"desserts\", List.length (explode \"\\195\\169\") = 2, null (explode \"\")],\n\
      \  digest (implode [#\"\\195\", #\"\\169\"], 1))\n";
    agreeing "every character of one byte as a text"
      "fun from (c, h) = let val s = str c in if size s = 1 andalso String.sub (s, 0) = c then\n\
      \  (if c = #\"\\127\" then h else from (Char.succ c, digest (s, h))) else General.unreachable () end\n\
       fun main () = from (#\"\\000\", 3)\n";
    agreeing "texts mapped and translated, the function called in order"
      "fun main () = let val seen = ref 1 fun note c = seen := (!seen * 31 + Char.ord c) mod 1000003\n\
      \  val up = String.map (fn c => (note c; Char.toUpper c)) \"hello, w\\195\\169\"\n\
      \  val doubled = String.translate (fn c => (note c; if c = #\" \" then \"\" else str c ^ str c)) \"a bc\"\n\
      \  in check ([up = \"HELLO, W\\195\\169\", doubled = \"aabbcc\", String.map Char.toUpper \"\" = \"\",\n\
      \    String.translate (fn _ => \"\\195\\169\") \"ab\" = \"\\195\\169\\195\\169\"], !seen) end\n";
    agreeing "texts joined with a separator"
      "val held = [\"a\", \"\", \"bcd\"]\n\
       fun f (x : u16) = region r limit 128 in\n\
      \  case String.fromBytes (Bytes.buildIn (r, <<x:u16>>)) of\n\
      \    SOME s => String.concatWith \"-\" ((s :: ((s :: []) at r)) at r) | NONE => \"\" end\n\
       fun main () = check ([String.concatWith \", \" held = \"a, , bcd\", String.concatWith \"\" held = \"abcd\", String.concatWith \"x\" [] = \"\",\n\
      \  String.concatWith \"x\" [\"\"] = \"\", String.concatWith \"x\" [\"\", \"\"] = \"x\", f 0wx6162 = \"ab-ab\"],\n\
      \  digest (String.concatWith \"0123456789012345678901234567890123456789\" [\"a\", \"b\", \"c\"], 3))\n";
    agreeing "tokens and fields"
      "fun blank c = c = #\" \"\n\
       fun main () = check ([same (String.tokens blank \" a  bc d \", [\"a\", \"bc\", \"d\"]), same (String.fields blank \" a  bc\", [\"\", \"a\", \"\", \"bc\"]),\n\
      \  same (String.tokens blank \"\", []), same (String.fields blank \"\", [\"\"]), same (String.tokens blank \"  \", []), same (String.fields blank \" \", [\"\", \"\"]),\n\
      \  same (String.tokens blank \"whole\", [\"whole\"]), same (String.fields (fn c => c = #\"=\") \"k=\\195\\169\", [\"k\", \"\\195\\169\"])], 5)\n";
    agreeing "parts of texts found, and texts cut"
      "fun main () = check ([String.isPrefix \"\" \"\", String.isPrefix \"ab\" \"abc\", not (String.isPrefix \"abc\" \"ab\"), not (String.isPrefix \"b\" \"abc\"),\n\
      \  String.isSuffix \"bc\" \"abc\", not (String.isSuffix \"ab\" \"abc\"), String.isSuffix \"\" \"a\", not (String.isSuffix \"abc\" \"bc\"),\n\
      \  String.isSubstring \"cd\" \"abcde\", String.isSubstring \"aab\" \"aaab\", String.isSubstring \"abc\" \"abc\", not (String.isSubstring \"ac\" \"abc\"),\n\
      \  String.isSubstring \"\" \"\", not (String.isSubstring \"a\" \"\"), String.isSubstring \"de\" \"abcde\",\n\
      \  String.extract (\"abcdef\", 2, NONE) = \"cdef\", String.extract (\"abcdef\", 2, SOME 3) = \"cde\", String.extract (\"abc\", 3, NONE) = \"\",\n\
      \  String.collate Char.compare (\"abc\", \"abd\") = LESS, String.collate (fn (a, b) => Char.compare (b, a)) (\"abc\", \"abd\") = GREATER,\n\
      \  String.collate (fn _ => EQUAL) (\"ab\", \"cd\") = EQUAL, String.collate (fn _ => EQUAL) (\"ab\", \"c\") = GREATER, String.maxSize > 65535], 7)\n";
    integers "Int" "int"
      (decimal
         [ "0"; "7"; "~1"; "10"; "99"; "~10"; "1234567"; "99999999"; "~99999999"; "100000000"; "~100000000";
           "100000007"; "1000000000"; "2147483647"; "~2147483648"; "2000000000" ]);
    integers "I64" "i64"
      (decimal
         [ "0"; "~9"; "99999999"; "~99999999"; "100000000"; "1000000010000000"; "9999999999999999"; "~9999999999999999"; "~9999999912345678";
           "10000000000000000"; "~10000000000000000"; "9223372036854775807"; "~9223372036854775808"; "1000000000000000000";
           "~123456789012345678" ]);
    integers "I8" "i8" (decimal [ "0"; "127"; "~128"; "~1" ]);
    integers "I16" "i16" (decimal [ "0"; "32767"; "~32768"; "~100" ]);
    integers "U8" "u8" (hexadecimal [ "0"; "9"; "A"; "F"; "10"; "FF" ]);
    integers "U16" "u16" (hexadecimal [ "0"; "ABCD"; "FFFF" ]);
    integers "U32" "u32" (hexadecimal [ "0"; "DEADBEEF"; "FFFFFFFF"; "10000000"; "FFFFFFF" ]);
    integers "U64" "u64"
      (hexadecimal [ "0"; "FFFFFFFF"; "100000000"; "A00000000000000B"; "FFFFFFFFFFFFFFFF"; "123456789" ]);
    agreeing "integers read from texts that hold more, or none"
      "fun is (SOME (x : int), y) = x = y | is (NONE, _) = false\n\
       fun word (SOME (x : u32), y) = x = y | word (NONE, _) = false\n\
       fun main () = check ([is (Int.fromString \" \\t\\n42abc\", 42), is (Int.fromString \"+7\", 7), is (Int.fromString \"-7 8\", ~7), is (Int.fromString \"~0\", 0),\n\
      \  is (Int.fromString \"007\", 7), is (Int.fromString \"0x1F\", 0), is (Int.fromString \"00000000000000000000000012\", 12),\n\
      \  not (isSome (Int.fromString \"\")), not (isSome (Int.fromString \"  \")), not (isSome (Int.fromString \"~\")), not (isSome (Int.fromString \"- 5\")),\n\
      \  not (isSome (Int.fromString \"abc\")), not (isSome (Int.fromString \"~~5\")),\n\
      \  word (U32.fromString \"0xfF\", 0w255), word (U32.fromString \" 0wXa\", 0w10), word (U32.fromString \"0wx1F rest\", 0w31), word (U32.fromString \"0xg\", 0w0),\n\
      \  word (U32.fromString \"0w12\", 0w0), word (U32.fromString \"00000000000000000000FF\", 0w255), word (U32.fromString \"12\", 0w18), not (isSome (U32.fromString \"x1\")),\n\
      \  not (isSome (U32.fromString \"~1\")), not (isSome (U32.fromString \"\")), not (isSome (U32.fromString \"G\"))], 9)\n";
    agreeing "a report of numbers and names"
      "fun line (name, n) = String.concatWith \" \" [name, \"=\", Int.toString n]\n\
       fun total (lines, sum) = case lines of [] => sum | l :: rest => total (rest, case String.tokens (fn c => c = #\"=\") l of\n\
      \    [_, n] => sum + Option.valOf (Int.fromString n) | _ => sum)\n\
       fun main () = let val text = String.concatWith \"\\n\" (map line [(\"speed\", 120), (\"\\195\\169tat\", ~3), (\"count\", 2147480000)])\n\
      \  in check ([text = \"speed = 120\\n\\195\\169tat = ~3\\ncount = 2147480000\"], total (String.fields (fn c => c = #\"\\n\") text, 0)) end\n";
  ]
  @ List.map
      (fun (name, call) ->
        program ~outcome:Bounds name
          (Printf.sprintf "fun f (s : string) = %s\nfun main () = f \"a\\195\\169z\"\n" call))
      [
        ("a character that is no text", "size (str (String.sub (s, 1)))");
        ("characters that end inside a character", "size (implode [#\"a\", String.sub (s, 1)])");
        ("a text mapped to no text", "size (String.map (fn c => if c = #\"\\169\" then #\"a\" else c) s)");
        ("fields cut inside a character", "List.length (String.fields (fn c => c = #\"\\169\") s)");
        ("a text extracted from inside a character", "size (String.extract (s, 2, NONE))");
        ("an empty field inside a character", "List.length (String.fields (fn c => Char.ord c >= 128) s)");
        ("a text extracted from before the start", "size (String.extract (s, ~2147483648, NONE))");
        ("a text extracted from past the end", "size (String.extract (s, 5, NONE))");
      ]

(* Texts of numbers one past their type, and of the first that is not one. *)
let past_their_type =
  let reads structure text =
    ( Printf.sprintf "%s read from %s" structure text,
      Printf.sprintf "fun main () = case %s.fromString \"%s\" of SOME _ => 1 | NONE => 2\n" structure text )
  in
  [
    reads "Int" "2147483648"; reads "Int" "~2147483649"; reads "Int" "99999999999999999999999";
    reads "I8" "128"; reads "I8" "~129"; reads "I16" "32768"; reads "I64" "9223372036854775808";
    reads "I64" "~9223372036854775809"; reads "U8" "100"; reads "U16" "10000"; reads "U32" "100000000";
    reads "U64" "10000000000000000";
  ]
