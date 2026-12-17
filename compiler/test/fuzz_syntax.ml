(* Fuzz target of Parse, the reader of source text.

   The target takes any text and checks that Parse answers without
   raising, that its diagnostic is one line of ASCII (it quotes nothing
   from the source), and that a text it accepts round-trips: Pretty writes
   text that parses to the same tree, spans aside.  Inputs are random
   bytes; random sequences of the language's words, symbols and literals,
   with blanks or nothing between them; and the corpus programs with a
   piece cut out, replaced or repeated, so that inputs reach past the
   first refusal.  The random state has a fixed seed; the count bounds the
   time a test run spends. *)

module Gen = QCheck2.Gen

let words =
  [ "val"; "fun"; "fn"; "case"; "of"; "if"; "then"; "else"; "let"; "in";
    "end"; "local"; "datatype"; "type"; "withtype"; "and"; "andalso";
    "orelse"; "as"; "op"; "rec"; "while"; "do"; "raise"; "structure";
    "struct"; "open"; "signature"; "A.B"; "x";
    "f"; "SOME"; "List.map"; "Int.+"; "'a"; "''a"; "("; ")"; "["; "]"; "{";
    "}"; ","; ";"; "..."; "_"; "|"; "=>"; "->"; "="; ":"; "::"; "*"; "+";
    "#"; "#1"; "#[" ; "<<"; "~"; "!"; "@"; "0"; "1"; "~7"; "0x1F"; "0w9";
    "1.5"; "1E~9"; "18446744073709551616"; "\"s\\n\""; "\"\\q\""; "#\"c\"";
    "#\"\\233\""; "noheap"; "nosuspend"; "@noalloc"; "(*"; "*)"; "\"";
    "\\"; "\n"; "\xc3\xa9"; "\xff" ]

let separator_gen = Gen.oneof_list [ " "; ""; "\n"; "  " ]

let words_gen =
  let piece = Gen.map2 ( ^ ) (Gen.oneof_list words) separator_gen in
  Gen.map (String.concat "") (Gen.list_size (Gen.int_range 0 40) piece)

(* A corpus program with the bytes from [start] to [start + length] (both
   taken modulo its size) replaced by [insert]. *)
let mutate text start length insert =
  let size = String.length text in
  let start = start mod (size + 1) in
  let length = min length (size - start) in
  String.sub text 0 start ^ insert
  ^ String.sub text (start + length) (size - start - length)

let mutated_gen =
  Gen.map4
    mutate
    (Gen.oneof_list Corpus.programs)
    Gen.nat
    (Gen.int_range 0 12)
    (Gen.oneof [ Gen.return ""; Gen.oneof_list words; words_gen ])

let text_gen =
  Gen.oneof
    [ Gen.string_size (Gen.int_range 0 80); words_gen; mutated_gen ]

let is_ascii_line text =
  String.for_all (fun byte -> byte >= ' ' && byte <= '~') text

(* Pretty escapes literals, and the lexer admits only printable ASCII in
   names and real literals, so printed text is ASCII lines. *)
let is_ascii_lines text =
  List.for_all is_ascii_line (String.split_on_char '\n' text)

let answers_and_round_trips text =
  match Parse.program ~path:"test.sml" text with
  | Error error -> is_ascii_line (Parse.describe error)
  | Ok program -> (
      let printed = Pretty.program program in
      is_ascii_lines printed
      &&
      match Parse.program ~path:"test.sml" printed with
      | Ok reparsed -> Strip.program reparsed = Strip.program program
      | Error _ -> false)

let parse_target =
  QCheck2.Test.make
    ~name:"parse answers any text, and what it reads round-trips"
    ~count:20_000
    ~print:String.escaped
    text_gen
    answers_and_round_trips

let () =
  Alcotest.run
    "fuzz syntax"
    [ ( "targets",
        [ QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 13 |])
            parse_target ] ) ]
