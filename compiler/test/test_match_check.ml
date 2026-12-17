(* Tests of Match_check: programs whose matches are exhaustive and free of
   redundant rules, each accepted; the exact diagnostic of each missing
   value and redundant rule or clause, its example worked out by hand from
   the patterns; the literal domains (256 characters, unbounded integers
   and strings); the bounds on depth and work; and a property that the
   check answers every generated program that types, twice the same. *)

let parse_exn text =
  match Parse.program text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let typed_exn program =
  match Basis_fixture.infer program with
  | Ok typed -> typed
  | Error error -> Alcotest.fail (Type_error.describe error)

let checked text = Match_check.program (typed_exn (parse_exn text))

let option = "datatype 'a option = NONE | SOME of 'a\n"

(* Accepted *)

let accepted_cases =
  [ "fun f b = case b of true => 1 | false => 0";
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
    "val rec g = fn [] => 0 | _ :: rest => 1";
    "val f = fn () => 0";
    (* inner matches are checked too, and these are exhaustive *)
    "fun f x = let val y = case x of true => 1 | false => 0 in fn z => z + y \
     end" ]

let accepted_test text =
  Alcotest.test_case text `Quick (fun () ->
      match checked text with
      | Ok () -> ()
      | Error error -> Alcotest.fail (Match_check.describe error))

(* Refused *)

let diagnostic text =
  match checked text with
  | Ok () -> Alcotest.fail "accepted, expected a refusal"
  | Error error -> Match_check.describe error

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

(* Each source and the exact diagnostic of its first refusal. *)
let refused_cases =
  [ ( "fun f b = case b of true => 1",
      "line 1, column 11: " ^ missing "false" );
    ( option ^ "fun f x = case x of SOME y => y",
      "line 2, column 11: " ^ missing "NONE" );
    (* The initial basis's own `option` and `result`. *)
    ("fun f x = case x of SOME y => y", "line 1, column 11: " ^ missing "NONE");
    ("fun f r = case r of Ok x => x", "line 1, column 11: " ^ missing "Err _");
    ( "fun f r = case r of Ok (SOME x) => x | Err _ => 0",
      "line 1, column 11: " ^ missing "Ok NONE" );
    ( option ^ "fun f x = case x of NONE => 0 | SOME true => 1",
      "line 2, column 11: " ^ missing "SOME false" );
    ("fun f l = case l of [] => 0", "line 1, column 11: " ^ missing "_ :: _");
    ( "fun f l = case l of [] => 0 | [x] => x",
      "line 1, column 11: " ^ missing "_ :: _ :: _" );
    ("fun f l = case l of x :: _ => x", "line 1, column 11: " ^ missing "[]");
    ( "fun f l = case l of [] => 0 | [true] => 1 | _ :: _ :: _ => 2",
      "line 1, column 11: " ^ missing "[false]" );
    ( "fun f p = case p of (true, (false, _)) => 0 | (false, _) => 1",
      "line 1, column 11: " ^ missing "(true, (true, _))" );
    ( "fun f r = case r of {a = true, b = _} => 0 | {b = true, a = false} \
       => 1",
      "line 1, column 11: " ^ missing "{a = false, b = false}" );
    ( "datatype tree = Leaf | Node of forest and forest = Nil | Cons of tree * \
       forest\n\
       fun f t = case t of Leaf => 0 | Node Nil => 1 | Node (Cons (Leaf, _)) \
       => 2",
      "line 2, column 11: " ^ missing "Node (Cons (Node _, _))" );
    ( "datatype color = Red | Green | Blue\n\
       fun f c = case c of Red => 0 | Blue => 2",
      "line 2, column 11: " ^ missing "Green" );
    ( option ^ "fun f true NONE = 0 | f false _ = 1",
      "line 2, column 5: " ^ missing_clause "true (SOME _)" );
    ( "val rec g = fn [] => 0",
      "line 1, column 16: " ^ missing_clause "_ :: _" );
    ("val g = fn true => 0", "line 1, column 9: " ^ missing "false");
    ( option ^ "val SOME x = SOME 1",
      "line 2, column 5: this val pattern does not match every value: it \
       does not match NONE; match the value with case instead" );
    ( "val [x] = [1]",
      "line 1, column 5: this val pattern does not match every value: it \
       does not match []; match the value with case instead" );
    (* a match inside another is checked *)
    ( "fun f x = case x of true => (fn [] => 0) | false => (fn _ => 1)",
      "line 1, column 30: " ^ missing "_ :: _" );
    (* records and tuples nested in constructors *)
    ( option
      ^ "fun f x = case x of NONE => 0 | SOME {a = (true, _), b = _} => 1",
      "line 2, column 11: " ^ missing "SOME {a = (false, _), b = _}" );
    (* parentheses in examples *)
    ( option ^ "fun f x = case x of NONE => 0 | SOME [] => 1",
      "line 2, column 11: " ^ missing "SOME (_ :: _)" );
    ( "fun f l = case l of [] => 0 | [] :: _ => 1",
      "line 1, column 11: " ^ missing "(_ :: _) :: _" );
    (* a datatype of a local declaration *)
    ( "local datatype t = A | B in fun f x = case x of A => 0 end",
      "line 1, column 39: " ^ missing "B" );
    (* redundancy *)
    ( "fun f n = case n of 1 => 0 | 0x1 => 1 | _ => 2",
      "line 1, column 30: " ^ redundant_rule );
    ( "fun f (n : u32) = case n of 0w1 => 0 | 0wx1 => 1 | _ => 2",
      "line 1, column 40: " ^ redundant_rule );
    ( "fun f b = case b of _ => 0 | true => 1",
      "line 1, column 30: " ^ redundant_rule );
    ( "fun f n = case n of 1 => 0 | 2 => 1 | 1 => 2 | _ => 3",
      "line 1, column 39: " ^ redundant_rule );
    ( "fun f n = case n of 0 => 0 | ~0 => 1 | _ => 2",
      "line 1, column 30: " ^ redundant_rule );
    ( "fun f [] = 0 | f (x :: _) = x | f [y] = y",
      "line 1, column 33: " ^ redundant_clause );
    ( option
      ^ "fun f x = case x of SOME _ => 0 | NONE => 1 | SOME (SOME _) => 2",
      "line 2, column 47: " ^ redundant_rule );
    ( "fun f (r : {x : int, y : bool}) = case r of {y = true, ...} => 0",
      "line 1, column 35: " ^ missing "{x = _, y = false}" );
    (* a datatype declared inside [let] *)
    ( "fun f x = let datatype t = A | B in case A of A => 0 end",
      "line 1, column 37: " ^ missing "B" );
    (* exhaustiveness is checked before redundancy *)
    ( "fun f b = case b of true => 0 | true => 1",
      "line 1, column 11: " ^ missing "false" );
    (* literal domains: an int has 2^32 values and a string no bound, so
       both need a wildcard here; the example is the first value of 0, 1,
       2, ... or "", "0", "1", ... not listed *)
    ( "fun f n = case n of 0 => 0 | 1 => 1",
      "line 1, column 11: " ^ missing "2" );
    ("fun f n = case n of ~3 => 0", "line 1, column 11: " ^ missing "0");
    ( "fun f s = case s of \"\" => 0 | \"0\" => 1",
      "line 1, column 11: " ^ missing "\"1\"" );
    ( "fun f c = case c of #\"\\000\" => 0",
      "line 1, column 11: " ^ missing "#\"\\001\"" ) ]

let refused_test (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.(check string) text expected (diagnostic text))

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
  | Error error -> Alcotest.fail (Match_check.describe error)

let one_character_missing () =
  Alcotest.(check string)
    "missing"
    ("line 1, column 11: " ^ missing "#\"a\"")
    (diagnostic ("fun f c = case c of " ^ character_rules ~skip:97))

let wildcard_after_all_characters () =
  let text =
    "fun f c = case c of " ^ character_rules ~skip:(-1) ^ " | _ => 0"
  in
  Alcotest.(check bool)
    "redundant"
    true
    (String.ends_with ~suffix:redundant_rule (diagnostic text))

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
       "line 1, column 5: the matches of this program up to this one take \
        more than %d steps to check: they have too many cases"
       Match_check.max_steps)
    (diagnostic (splitting_function 30))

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
       "line 1, column 11: the patterns of this match are too large to check: \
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
    ("line 1, column 11: " ^ missing ("(false" ^ underscores ^ ", ...)"))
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
    | Val _ | Fun _ | Abbreviation | Local _ | Open -> true
  in
  let described =
    match Match_check.program (List.filter not_datatype typed) with
    | Ok () -> "accepted"
    | Error error -> Match_check.describe error
  in
  Alcotest.(check string)
    "diagnostic"
    ("line 1, column 30: " ^ missing "B")
    described

(* The check answers every generated program that types, with no
   exception, and twice the same. *)
let answer program =
  match Basis_fixture.infer program with
  | Error _ -> "untyped"
  | Ok typed -> (
      match Match_check.program typed with
      | Ok () -> "accepted"
      | Error error -> Match_check.describe error)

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
      ( "characters",
        [ Alcotest.test_case "all 256" `Quick all_characters;
          Alcotest.test_case "one missing" `Quick one_character_missing;
          Alcotest.test_case "wildcard after all" `Quick
            wildcard_after_all_characters ] );
      ( "bounds",
        [ Alcotest.test_case "too much work" `Quick too_much_work;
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
