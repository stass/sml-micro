(* Tests of Match_check: programs whose matches are exhaustive and free of
   redundant rules, each accepted; the exact diagnostic of each missing
   value and redundant rule or clause, its example worked out by hand from
   the patterns; every refusal of a program, in source order; the literal
   domains (256 characters, 2^bits values of an integer type, unbounded
   strings); the bounds on depth, work and the refusals reported; and a
   property that the check answers every generated program that types,
   twice the same. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let typed_exn program =
  match Basis_fixture.infer program with
  | Ok typed -> typed
  | Error error -> Alcotest.fail (Type_error.describe error)

let checked text = Match_check.program (typed_exn (parse_exn text))

(* The diagnostics of [errors], one line each. *)
let described errors =
  String.concat "\n" (List.map Match_check.describe errors)

let option = "datatype 'a option = NONE | SOME of 'a\n"

(* Accepted *)

let accepted_cases =
  [ "fun f b = case b of true => 1 | false => 0";
    (* A guarded rule covers nothing, so the rule after it with the same
       pattern is not redundant. *)
    "fun f b = case b of true if b => 1 | true => 2 | false => 0";
    "fun f x if x > 0 = 1 | f _ = 0";
    "fun f b = case b of false => 0 | _ => 1";
    "val (a, b) = (1, true)";
    "val {x = a, y = b} = {y = 2, x = 1}";
    "val _ = 1";
    (* a record pattern with [...] leaves its other fields to any value *)
    "fun f (r : {x : int, y : bool}) = case r of {y = true, ...} => 0 | {y = \
     false, ...} => 1";
    (* a word literal pattern, on an integer type other than int *)
    "fun f (n : u32) = case n of 0w0 => 0 | _ => 1";
    "fun f l = case l of [] => 0 | x :: _ => x";
    "fun f l = case l of [] => 0 | [x] => x | x :: y :: _ => y";
    option
    ^ "fun f x = case x of NONE => 0 | SOME true => 1 | SOME false => 2";
    option ^ "fun f NONE _ = 0 | f (SOME _) true = 1 | f _ false = 2";
    "datatype color = Red | Green | Blue\n\
     fun f c = case c of Red => 0 | Green => 1 | Blue => 2";
    "datatype tree = Leaf | Node of forest and forest = Nil | Cons of tree * \
     forest\n\
     fun f t = case t of Leaf => 0 | Node Nil => 1 | Node (Cons _) => 2";
    "fun f r = case r of {a = true, b = _} => 0 | {b = true, a = false} => 1 \
     | {a = false, b = false} => 2";
    "fun f (x as (true, _)) = x | f (false, y) = (y, y)";
    "fun f n = case n of 0 => 1 | ~1 => 2 | _ => 3";
    "fun f s = case s of \"a\" => 1 | _ => 2";
    (* A datatype a signature specifies is matched on outside as inside,
       sealed once or again. *)
    "structure P :> sig datatype e = Short | Bad of int end = struct \
     datatype e = Short | Bad of int end \
     structure Q :> sig datatype e = Bad of int | Short end = P \
     fun f x = case x of P.Bad n => n | P.Short => 0 \
     fun g x = case x of Q.Bad n => n | Q.Short => 0";
    (* Two sealed structures share a datatype, matched through either. *)
    "structure E = struct datatype e = Short | Bad of int end \
     structure P :> sig datatype e = datatype E.e end = E \
     structure Q :> sig datatype e = datatype E.e end = E \
     fun f x = case x of P.Bad n => n | Q.Short => 0";
    "val rec g = fn [] => 0 | _ :: rest => 1";
    "val f = fn () => 0";
    (* inner matches are checked too, and these are exhaustive *)
    "fun f x = let val y = case x of true => 1 | false => 0 in fn z => z + y \
     end" ]

let accepted_test text =
  Alcotest.test_case text `Quick (fun () ->
      match checked text with
      | Ok () -> ()
      | Error errors -> Alcotest.fail (described errors))

(* Refused *)

let diagnostic text =
  match checked text with
  | Ok () -> Alcotest.fail "accepted, expected a refusal"
  | Error errors -> described errors

let missing example =
  "this match is not exhaustive: no rule matches " ^ example

let missing_clause example =
  "the clauses of this function are not exhaustive: no clause matches "
  ^ example

let redundant_rule =
  "this rule is redundant: the rules before it match every value it matches"

let redundant_clause =
  "this clause is redundant: the clauses before it match all the arguments \
   it matches"

(* Each source and the exact diagnostics of its refusals. *)
let refused_cases =
  [ ( "structure P :> sig datatype e = Short | Bad of int end = struct \
       datatype e = Short | Bad of int end\n\
       fun f x = case x of P.Short => 0",
      "test.sml:2:11: " ^ missing "Bad _" );
    ( "signature S = sig datatype e = Short | Bad of int end\n\
       structure P : sig structure E : S end = struct structure E :> S = \
       struct datatype e = Short | Bad of int end end\n\
       fun f x = case x of P.E.Short => 0 | P.E.Bad n => n | P.E.Short => 1",
      "test.sml:3:55: " ^ redundant_rule );
    ( "structure E = struct datatype e = Short | Bad of int end\n\
       structure P :> sig datatype e = datatype E.e end = E\n\
       fun f x = case x of P.Short => 0",
      "test.sml:3:11: " ^ missing "Bad _" );
    ( "datatype u = A | B datatype t = datatype u\n\
       fun f x = case x of A => 0 | B => 1 | A => 2",
      "test.sml:2:39: " ^ redundant_rule );
    ( "fun f b = case b of true => 1",
      "test.sml:1:11: " ^ missing "false" );
    (* A guarded rule may fail on every value its pattern matches. *)
    ( "fun f b = case b of true if b => 1 | false => 0",
      "test.sml:1:11: " ^ missing "true" );
    ( "fun f b = case b of _ => 0 | true if b => 1",
      "test.sml:1:30: " ^ redundant_rule );
    ( option ^ "fun f x = case x of SOME y => y",
      "test.sml:2:11: " ^ missing "NONE" );
    (* The initial basis's own `option` and `result`. *)
    ("fun f x = case x of SOME y => y", "test.sml:1:11: " ^ missing "NONE");
    ("fun f r = case r of Ok x => x", "test.sml:1:11: " ^ missing "Err _");
    ( "fun f r = case r of Ok (SOME x) => x | Err _ => 0",
      "test.sml:1:11: " ^ missing "Ok NONE" );
    (* The pattern of a `val*` covers every value its `Ok` holds; the
       diagnostic names the `val*`, not the `case` it means. *)
    ( "fun f r = let val* SOME x = r in Ok x end",
      "test.sml:1:20: this val* pattern does not match every value its \
       `Ok` can hold: it does not match Ok NONE; match the result with \
       case instead" );
    ( option ^ "fun f x = case x of NONE => 0 | SOME true => 1",
      "test.sml:2:11: " ^ missing "SOME false" );
    ("fun f l = case l of [] => 0", "test.sml:1:11: " ^ missing "_ :: _");
    ( "fun f l = case l of [] => 0 | [x] => x",
      "test.sml:1:11: " ^ missing "_ :: _ :: _" );
    ("fun f l = case l of x :: _ => x", "test.sml:1:11: " ^ missing "[]");
    ( "fun f l = case l of [] => 0 | [true] => 1 | _ :: _ :: _ => 2",
      "test.sml:1:11: " ^ missing "[false]" );
    ( "fun f p = case p of (true, (false, _)) => 0 | (false, _) => 1",
      "test.sml:1:11: " ^ missing "(true, (true, _))" );
    ( "fun f r = case r of {a = true, b = _} => 0 | {b = true, a = false} \
       => 1",
      "test.sml:1:11: " ^ missing "{a = false, b = false}" );
    ( "datatype tree = Leaf | Node of forest and forest = Nil | Cons of tree * \
       forest\n\
       fun f t = case t of Leaf => 0 | Node Nil => 1 | Node (Cons (Leaf, _)) \
       => 2",
      "test.sml:2:11: " ^ missing "Node (Cons (Node _, _))" );
    ( "datatype color = Red | Green | Blue\n\
       fun f c = case c of Red => 0 | Blue => 2",
      "test.sml:2:11: " ^ missing "Green" );
    ( option ^ "fun f true NONE = 0 | f false _ = 1",
      "test.sml:2:5: " ^ missing_clause "true (SOME _)" );
    ( "val rec g = fn [] => 0",
      "test.sml:1:16: " ^ missing_clause "_ :: _" );
    ("val g = fn true => 0", "test.sml:1:9: " ^ missing "false");
    ( option ^ "val SOME x = SOME 1",
      "test.sml:2:5: this val pattern does not match every value: it \
       does not match NONE; match the value with case instead" );
    ( "val [x] = [1]",
      "test.sml:1:5: this val pattern does not match every value: it \
       does not match []; match the value with case instead" );
    (* a match inside another is checked *)
    ( "fun f x = case x of true => (fn [] => 0) | false => (fn _ => 1)",
      "test.sml:1:30: " ^ missing "_ :: _" );
    (* records and tuples nested in constructors *)
    ( option
      ^ "fun f x = case x of NONE => 0 | SOME {a = (true, _), b = _} => 1",
      "test.sml:2:11: " ^ missing "SOME {a = (false, _), b = _}" );
    (* parentheses in examples *)
    ( option ^ "fun f x = case x of NONE => 0 | SOME [] => 1",
      "test.sml:2:11: " ^ missing "SOME (_ :: _)" );
    ( "fun f l = case l of [] => 0 | [] :: _ => 1",
      "test.sml:1:11: " ^ missing "(_ :: _) :: _" );
    (* a datatype of a local declaration *)
    ( "local datatype t = A | B in fun f x = case x of A => 0 end",
      "test.sml:1:39: " ^ missing "B" );
    (* redundancy *)
    ( "fun f n = case n of 1 => 0 | 0x1 => 1 | _ => 2",
      "test.sml:1:30: " ^ redundant_rule );
    ( "fun f (n : u32) = case n of 0w1 => 0 | 0wx1 => 1 | _ => 2",
      "test.sml:1:40: " ^ redundant_rule );
    ( "fun f b = case b of _ => 0 | true => 1",
      "test.sml:1:30: " ^ redundant_rule );
    ( "fun f n = case n of 1 => 0 | 2 => 1 | 1 => 2 | _ => 3",
      "test.sml:1:39: " ^ redundant_rule );
    ( "fun f n = case n of 0 => 0 | ~0 => 1 | _ => 2",
      "test.sml:1:30: " ^ redundant_rule );
    ( "fun f [] = 0 | f (x :: _) = x | f [y] = y",
      "test.sml:1:33: " ^ redundant_clause );
    ( option
      ^ "fun f x = case x of SOME _ => 0 | NONE => 1 | SOME (SOME _) => 2",
      "test.sml:2:47: " ^ redundant_rule );
    ( "fun f (r : {x : int, y : bool}) = case r of {y = true, ...} => 0",
      "test.sml:1:35: " ^ missing "{x = _, y = false}" );
    (* a datatype declared inside [let] *)
    ( "fun f x = let datatype t = A | B in case A of A => 0 end",
      "test.sml:1:37: " ^ missing "B" );
    (* exhaustiveness is reported before redundancy *)
    ( "fun f b = case b of true => 0 | true => 1",
      "test.sml:1:11: " ^ missing "false" ^ "\ntest.sml:1:33: "
      ^ redundant_rule );
    (* literal domains: an int has 2^32 values and a string no bound, so
       both need a wildcard here; the example is the first value of 0, 1,
       2, ... or "", "0", "1", ... not listed *)
    ( "fun f n = case n of 0 => 0 | 1 => 1",
      "test.sml:1:11: " ^ missing "2" );
    ("fun f n = case n of ~3 => 0", "test.sml:1:11: " ^ missing "0");
    ( "fun f s = case s of \"\" => 0 | \"0\" => 1",
      "test.sml:1:11: " ^ missing "\"1\"" );
    ( "fun f c = case c of #\"\\000\" => 0",
      "test.sml:1:11: " ^ missing "#\"\\001\"" ) ]

let refused_test (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.(check string) text expected (diagnostic text))

(* Bit patterns: a subject's length is read exactly, and every other check
   that is not static may pass or fail, the same test alike in every
   clause. *)

let over_bytes rules = "fun f (b : bytes) = case b of " ^ rules
let over_bits rules = "fun f (b : bits) = case b of " ^ rules
let loop = "<<x:u8, rest:bytes>> => 0 | <<>> => 1"

let tested_note =
  " (the patterns that admit its length test what it holds or a size read \
   from it, and such a test may fail: a last rule such as `_` covers it)"

(* Two clauses that differ in one part of what names a test: each makes a
   test the other does not, so neither is redundant.  Were the same-test
   relation to ignore that part, the second would be. *)
let differing_tests =
  [ ("<<x:u8, 0:u8, r:bytes>>", "<<x:i8, 0:u8, r:bytes>>");
    ("<<x:u16, 0:u8, r:bytes>>", "<<x:u16le, 0:u8, r:bytes>>");
    ("<<x:u8, 0:u8, r:bytes>>", "<<x:u4, y:u4, 0:u8, r:bytes>>");
    ("<<n:u8, p:bits(n), r:bits>>", "<<n:u8, _:pad(n), r:bits>>");
    ("<<n:u8, p:bytes(n max 4), r:bytes>>", "<<n:u8, p:bytes(n), r:bytes>>");
    ("<<~1:i8, r:bytes>>", "<<1:i8, r:bytes>>");
    ("<<^pa:u8, r:bytes>>", "<<^pb:u8, r:bytes>>");
    ("<<n:u8, m:u8, x:bytes(n), r:bytes>>", "<<n:u8, m:u8, x:bytes(m), r:bytes>>");
    ("<<n:u8, x:bytes(n), 0:u8, r:bytes>>", "<<n:u8, x:bytes(k), 0:u8, r:bytes>>") ]

let differing_test_case (first, second) =
  "val k = 2\nfun f (pa : u8) (pb : u8) (b : bytes) = case b of " ^ first
  ^ " => 0 | " ^ second ^ " => 1 | _ => 2"

let accepted_bit_cases =
  [ over_bytes loop;
    (* a clause whose dynamic checks can never pass compiles, and does not
       hide the clause after it *)
    over_bytes
      "<<n:u8, _:pad(8 * n + 1), p:bytes(1)>> => 0 | <<x:u8, rest:bytes>> => \
       1 | _ => 2";
    over_bytes "<<t:u8, 0:u8, rest:bytes>> => 0 | <<t:u8, 1:u8, rest:bytes>> \
                => 1 | _ => 2";
    over_bits "<<0:u1, r:bits>> => 0 | <<1:u1, r:bits>> => 1 | <<>> => 2 | _ \
               => 3";
    over_bytes "<<n:u8, p:bytes(n), r:bytes>> => 0 | <<>> => 1 | _ => 2";
    (* the same tests with other binder names: the second is redundant
       only under the first, so the first ahead of a different one is not *)
    over_bytes
      "<<n:u8, p:bytes(n), 0:u8, r:bytes>> => 0 | <<m:u8, q:bytes(m), 1:u8, \
       s:bytes>> => 1 | _ => 2";
    (* a remainder of bits over bytes takes whole bytes *)
    over_bytes "<<x:u4, r:bits>> => 0 | <<>> => 1";
    (* a bit column beside another *)
    "fun f (b : bytes) c = case (b, c) of (<<x:u8, r:bytes>>, _) => 0 | \
     (<<>>, true) => 1 | (<<>>, false) => 2" ]

let refused_bit_cases =
  [ (over_bytes (loop ^ " | _ => 2"), "test.sml:1:71: " ^ redundant_rule);
    (* renamed binders, a size naming one among them: the same tests *)
    ( over_bytes
        "<<n:u8, p:bytes(n), 0:u8, r:bytes>> => 0 | <<m:u8, q:bytes(m), 0:u8, \
         s:bytes>> => 1 | _ => 2",
      "test.sml:1:74: " ^ redundant_rule );
    (* only a test leaves the length uncovered in one column: the note
       says so only where it is true *)
    ( "fun f (b : bytes) c = case (b, c) of (<<1:u8>>, true) => 0 | \
       (<<_:u8>>, true) => 1 | (<<>>, _) => 2 | (<<_:u8, _:u8, _:bytes>>, _) \
       => 3",
      "test.sml:1:23: " ^ missing "(<<_:bytes(1)>>, false)" );
    ( over_bits "<<x:u8, rest:bits>> => 0 | <<>> => 1",
      "test.sml:1:20: " ^ missing "<<_:bits(1)>>" );
    ( over_bytes
        "<<t:u8, 0:u8, rest:bytes>> => 0 | <<u:u8, 0:u8, more:bytes>> => 1 | \
         _ => 2",
      "test.sml:1:65: " ^ redundant_rule );
    ( over_bits "<<0:u1, r:bits>> => 0 | <<1:u1, r:bits>> => 1 | <<>> => 2",
      "test.sml:1:20: " ^ missing "<<_:bits(1)>>" ^ tested_note );
    ( over_bytes "<<n:u8, p:bytes(n), r:bytes>> => 0 | <<>> => 1",
      "test.sml:1:21: " ^ missing "<<_:bytes(1)>>" ^ tested_note );
    (* no length of a [bytes] subject reaches the clause *)
    ( over_bytes "<<x:u8, y:u4>> => 0 | _ => 1",
      "test.sml:1:31: " ^ redundant_rule );
    ( "fun f (b : bytes) c = case (b, c) of (<<x:u8, r:bytes>>, _) => 0 | \
       (<<>>, true) => 1",
      "test.sml:1:23: " ^ missing "(<<>>, false)" );
    ( "fun f (b : bytes) (c : bytes) = case (b, c) of (<<1:u8>>, _) => 0 | \
       (_, <<1:u8>>) => 1 | (<<1:u8>>, <<1:u8>>) => 2 | _ => 3",
      "test.sml:1:90: " ^ redundant_rule ) ]

(* The matches of the specification of bit syntax, each with its complete
   verdicts: every clause it finds redundant and whether it finds the match
   not exhaustive.  Each match is a function of its subject, with each
   variable in scope a parameter before it and each constant a top-level
   [val]; its clauses stand one to a line, so a refusal's line names its
   clause. *)

type spec_match = {
  match_id : string;
  subject : string;
  parameters : string list;
  constants : string list;
  clauses : string list;
  verdicts : string list;
}

let no_match =
  { match_id = ""; subject = ""; parameters = []; constants = [];
    clauses = []; verdicts = [] }

let read_match_line current line =
  let rest_after prefix =
    let skip = String.length prefix in
    String.sub line skip (String.length line - skip)
  in
  match String.split_on_char ' ' line with
  | [ "match"; file; id; subject ] ->
      { no_match with match_id = file ^ "/" ^ id; subject }
  | [ "variable"; name; ty ] ->
      { current with
        parameters = current.parameters @ [ Printf.sprintf "(%s : %s)" name ty ] }
  | [ "constant"; name; ty; value ] ->
      let value =
        if String.starts_with ~prefix:"-" value then
          "~" ^ String.sub value 1 (String.length value - 1)
        else value
      in
      { current with
        constants =
          current.constants @ [ Printf.sprintf "val %s : %s = %s" name ty value ] }
  | "clause" :: _ -> { current with clauses = current.clauses @ [ rest_after "clause " ] }
  | [ "redundant"; _ ] | [ "not_exhaustive" ] ->
      { current with verdicts = current.verdicts @ [ line ] }
  | _ -> Alcotest.failf "bit_matches.txt: unreadable line %S" line

let spec_matches () =
  let step (matches, current) line =
    match line with
    | "end" -> (current :: matches, no_match)
    | _ -> (matches, read_match_line current line)
  in
  let lines = In_channel.with_open_text "bit_matches.txt" In_channel.input_lines in
  List.rev (fst (List.fold_left step ([], no_match) lines))

(* The program of [m]: the [case] on line [first], clause [k] on line
   [first + 1 + k]. *)
let match_program m =
  let header =
    Printf.sprintf "fun the_test %s (the_subject : %s) ="
      (String.concat " " m.parameters) m.subject
  in
  let clauses =
    List.mapi
      (fun k clause ->
        Printf.sprintf "  %s %s => %d" (if k = 0 then " " else "|") clause k)
      m.clauses
  in
  let lines = m.constants @ [ header; "case the_subject of" ] @ clauses in
  (String.concat "\n" lines, List.length m.constants + 2)

let match_verdicts m =
  let text, case_line = match_program m in
  let verdict (error : Match_check.error) =
    match error.problem with
    | Not_exhaustive _ -> "not_exhaustive"
    | Redundant_rule ->
        Printf.sprintf "redundant %d" (error.span.start.line - case_line - 1)
    | Redundant_clause | Beyond_bound _ ->
        Alcotest.failf "%s: %s\n%s" m.match_id (Match_check.describe error) text
  in
  match checked text with
  | Ok () -> []
  | Error errors -> List.sort_uniq compare (List.map verdict errors)

let specification_matches () =
  let matches = spec_matches () in
  let differs m =
    let got = match_verdicts m in
    if got = m.verdicts then None
    else
      Some
        (Printf.sprintf "%s: specification [%s], match check [%s]" m.match_id
           (String.concat "; " m.verdicts) (String.concat "; " got))
  in
  Alcotest.check Alcotest.(list string) "matches whose verdicts differ" []
    (List.filter_map differs matches);
  Alcotest.check Alcotest.bool "the cases hold redundant clauses and \
                                non-exhaustive matches" true
    (List.exists (fun m -> List.mem "not_exhaustive" m.verdicts) matches
    && List.exists
         (fun m -> List.exists (String.starts_with ~prefix:"redundant") m.verdicts)
         matches)

(* Characters: a [char] has 256 values, so a rule for each covers it. *)

let character_rules ~skip =
  List.init 256 Fun.id
  |> List.filter (fun ordinal -> not (Int.equal ordinal skip))
  |> List.map (fun ordinal ->
         Printf.sprintf "#\"\\%03d\" => %d" ordinal ordinal)
  |> String.concat " | "

let all_characters () =
  match checked ("fun f c = case c of " ^ character_rules ~skip:(-1)) with
  | Ok () -> ()
  | Error errors -> Alcotest.fail (described errors)

let one_character_missing () =
  Alcotest.(check string)
    "missing"
    ("test.sml:1:11: " ^ missing "#\"a\"")
    (diagnostic ("fun f c = case c of " ^ character_rules ~skip:97))

(* Integers: a missing example is a value of the type.  An [i8] match over
   0 to 127 misses only negative values, and one over all 256 values is
   exhaustive. *)
let integer_rules ~low ~high =
  List.init (high - low + 1) (fun offset ->
      let value = low + offset in
      if value < 0 then Printf.sprintf "~%d => 0" (-value)
      else Printf.sprintf "%d => 0" value)
  |> String.concat " | "

let signed_example () =
  Alcotest.(check string)
    "missing"
    ("test.sml:1:18: " ^ missing "~1")
    (diagnostic
       ("fun f (n : i8) = case n of " ^ integer_rules ~low:0 ~high:127));
  match
    checked
      ("fun f (n : i8) = case n of " ^ integer_rules ~low:(-128) ~high:127)
  with
  | Ok () -> ()
  | Error errors -> Alcotest.fail (described errors)

(* The same at the other widths and at an unsigned type: a [u8] match is
   exhaustive over 0 to 255, an [i16] one misses only ~1 below 0 to 32767.
   The redundancy check of a match of 32,768 rules or more then passes the
   budget (tracker match_check_rule_count), whose refusal follows. *)
let beyond_budget span =
  Printf.sprintf
    "\ntest.sml:%s: the matches of this program up to this one take more \
     than %d steps to check: they have too many cases"
    span Match_check.max_steps

let integer_widths () =
  (match
     checked ("fun f (n : u8) = case n of " ^ integer_rules ~low:0 ~high:255)
   with
  | Ok () -> ()
  | Error errors -> Alcotest.fail (described errors));
  Alcotest.(check string)
    "missing"
    ("test.sml:1:19: " ^ missing "~1" ^ beyond_budget "1:19")
    (diagnostic
       ("fun f (n : i16) = case n of " ^ integer_rules ~low:0 ~high:32767));
  Alcotest.(check string)
    "missing"
    ("test.sml:1:19: " ^ missing "0" ^ beyond_budget "1:19")
    (diagnostic
       ("fun f (n : u16) = case n of " ^ integer_rules ~low:1 ~high:65535))

let wildcard_after_all_characters () =
  let text =
    "fun f c = case c of " ^ character_rules ~skip:(-1) ^ " | _ => 0"
  in
  Alcotest.(check bool)
    "redundant"
    true
    (String.ends_with ~suffix:redundant_rule (diagnostic text))

(* Every refusal of a program, in source order: a match that is not
   exhaustive, a redundant rule after it, and another match that is not
   exhaustive. *)
let every_refusal () =
  Alcotest.(check string)
    "diagnostics"
    (String.concat "\n"
       [ "test.sml:1:11: " ^ missing "false";
         "test.sml:2:46: " ^ redundant_rule;
         "test.sml:3:11: " ^ missing "_ :: _" ])
    (diagnostic
       "fun f b = case b of true => 0\n\
        fun g b = case b of true => 0 | false => 1 | _ => 2\n\
        fun h l = case l of [] => 0\n")

(* Nested matches, in source order too: a [case] before the [case] its
   subject holds, and a match in a rule's body before a later redundant
   rule. *)
let nested_in_source_order () =
  Alcotest.(check string)
    "diagnostics"
    (String.concat "\n"
       [ "test.sml:1:11: " ^ missing "1";
         "test.sml:1:17: " ^ missing "false";
         "test.sml:2:11: " ^ missing "2";
         "test.sml:2:27: " ^ missing "0";
         "test.sml:2:56: " ^ redundant_rule ])
    (diagnostic
       "fun g y = case (case y of true => 1) of 0 => 1\n\
        fun f x = case x of 0 => (case x of 1 => 2) | 1 => 3 | 1 => 4\n")

(* Bounds *)

(* A function of [width] boolean parameters whose clauses fix each one to
   [true] and to [false] in turn: exhaustive, and the search splits on
   every column, 2^width ways. *)
let splitting_function width =
  let clause column value =
    List.init width (fun index ->
        if Int.equal index column then value else "_")
    |> String.concat " "
    |> Printf.sprintf "f %s = 0"
  in
  List.init width (fun column ->
      [ clause column "true"; clause column "false" ])
  |> List.concat
  |> String.concat " | "
  |> Printf.sprintf "fun %s"

let too_much_work () =
  Alcotest.(check string)
    "work"
    (Printf.sprintf
       "test.sml:1:5: the matches of this program up to this one take \
        more than %d steps to check: they have too many cases"
       Match_check.max_steps)
    (diagnostic (splitting_function 30))

(* The budget ends the check: its refusal comes after those found before
   it. *)
let found_then_too_much_work () =
  Alcotest.(check string)
    "work"
    (Printf.sprintf
       "test.sml:1:11: %s\n\
        test.sml:2:5: the matches of this program up to this one take more \
        than %d steps to check: they have too many cases"
       (missing "false") Match_check.max_steps)
    (diagnostic
       ("fun g b = case b of true => 0\n" ^ splitting_function 30))

(* The check reports [max_refusals] refusals, then stops at the next. *)
let too_many_refusals () =
  let line index = Printf.sprintf "test.sml:%d:11: " (index + 1) in
  Alcotest.(check string)
    "refusals"
    (String.concat "\n"
       (List.init Match_check.max_refusals (fun index ->
            line index ^ missing "false")
       @ [ line Match_check.max_refusals
           ^ Printf.sprintf
               "the check of this program's matches stops here: it has \
                reported %d refusals before this one"
               Match_check.max_refusals ]))
    (diagnostic
       (String.concat ""
          (List.init (Match_check.max_refusals + 1) (fun _ ->
               "fun f b = case b of true => 0\n"))))

let splitting_within () =
  Alcotest.(check bool)
    "redundant"
    true
    (String.ends_with
       ~suffix:redundant_clause
       (diagnostic (splitting_function 8)))

(* Two list patterns of [length] elements: the second is redundant, which
   the search finds only at the end of both. *)
let long_lists length =
  let list =
    "[" ^ String.concat ", " (List.init length (fun _ -> "_")) ^ "]"
  in
  Printf.sprintf "fun f l = case l of %s => 0 | %s => 1 | _ => 2" list list

let too_deep () =
  Alcotest.(check string)
    "depth"
    (Printf.sprintf
       "test.sml:1:11: the patterns of this match are too large to check: \
        the search for an unmatched value goes more than %d levels deep"
       Match_check.max_depth)
    (diagnostic (long_lists 40_000))

let deep_but_within () =
  Alcotest.(check bool)
    "redundant"
    true
    (String.ends_with ~suffix:redundant_rule (diagnostic (long_lists 10_000)))

(* An example is cut short after 40 nodes: a tuple of 60 components. *)
let long_example () =
  let trues = String.concat ", " (List.init 60 (fun _ -> "true")) in
  let underscores = String.concat "" (List.init 38 (fun _ -> ", _")) in
  Alcotest.(check string)
    "example"
    ("test.sml:1:11: " ^ missing ("(false" ^ underscores ^ ", ...)"))
    (diagnostic (Printf.sprintf "fun f t = case t of (%s) => 0" trues))

(* The check reads a datatype's constructors from the datatype, never from
   a declaration met earlier in its walk: with the declaration taken out
   of the typed tree, as for a datatype of the initial basis or of another
   unit, the match on it is still judged. *)
let without_declaration () =
  let typed =
    typed_exn (parse_exn "datatype t = A | B fun f x = case x of A => 0")
  in
  let not_datatype (dec : Typed_tree.dec) =
    match dec.desc with
    | Datatype _ -> false
    | Val _ | Fun _ | Local _ -> true
  in
  let answer =
    match Match_check.program (List.filter not_datatype typed) with
    | Ok () -> "accepted"
    | Error errors -> described errors
  in
  Alcotest.(check string)
    "diagnostic"
    ("test.sml:1:30: " ^ missing "B")
    answer

(* The check answers every generated program that types, with no
   exception, and twice the same. *)
let answer program =
  match Basis_fixture.infer program with
  | Error _ -> "untyped"
  | Ok typed -> (
      match Match_check.program typed with
      | Ok () -> "accepted"
      | Error errors -> described errors)

let generated_answers =
  QCheck2.Test.make
    ~name:"the match check answers a generated program, the same each time"
    ~count:2_000
    ~print:Pretty.program
    Ast_gen.program
    (fun program -> String.equal (answer program) (answer program))

let () =
  Alcotest.run
    "match check"
    [ ("accepted", List.map accepted_test accepted_cases);
      ("refused", List.map refused_test refused_cases);
      ( "bit patterns",
        List.map accepted_test accepted_bit_cases
        @ List.map accepted_test (List.map differing_test_case differing_tests)
        @ List.map refused_test refused_bit_cases
        @ [ Alcotest.test_case "the matches of the specification" `Quick
              specification_matches ] );
      ( "every refusal",
        [ Alcotest.test_case "in source order" `Quick every_refusal;
          Alcotest.test_case "nested" `Quick nested_in_source_order ] );
      ( "characters",
        [ Alcotest.test_case "all 256" `Quick all_characters;
          Alcotest.test_case "one missing" `Quick one_character_missing;
          Alcotest.test_case "wildcard after all" `Quick
            wildcard_after_all_characters ] );
      ( "integers",
        [ Alcotest.test_case "signed example" `Quick signed_example;
          Alcotest.test_case "widths" `Quick integer_widths ] );
      ( "bounds",
        [ Alcotest.test_case "too much work" `Quick too_much_work;
          Alcotest.test_case "too many refusals" `Quick too_many_refusals;
          Alcotest.test_case "found, then too much work" `Quick
            found_then_too_much_work;
          Alcotest.test_case "splitting within" `Quick splitting_within;
          Alcotest.test_case "too deep" `Quick too_deep;
          Alcotest.test_case "deep but within" `Quick deep_but_within;
          Alcotest.test_case "long example" `Quick long_example ] );
      ( "datatypes",
        [ Alcotest.test_case "without its declaration" `Quick
            without_declaration ] );
      ( "generated",
        [ QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 34 |])
            generated_answers ] ) ]
