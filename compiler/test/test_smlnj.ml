(* Tests of the SML/NJ oracle that need no SML/NJ (Smlnj_oracle): the
   classification classifies every public binding of the Basis exactly, and a
   binding planted without an entry, one bound by a tuple pattern among them,
   fails by name; the reader takes exactly one completed answer per case,
   in order, and refuses a missing, extra, foreign, unterminated or
   unmapped one; and an SML/NJ that exits without output, drops the last
   answer or reports a release below the floor fails the run, naming the
   cause (smlnj_stub in its place). *)

let classification () =
  match
    Smlnj_oracle.read_classification
      (In_channel.with_open_bin "smlnj/classification" In_channel.input_all)
  with
  | Ok entries -> entries
  | Error errors -> Alcotest.fail (String.concat "\n" errors)

let parsed text =
  match Parse.program ~path:"planted.sml" text with
  | Ok declarations -> declarations
  | Error error -> Alcotest.fail (Parse.describe error)

let types_of basis =
  match Smlnj_oracle.public_bindings basis with
  | Ok bindings -> bindings
  | Error reason -> Alcotest.fail reason

let test_complete () =
  let basis = Basis.declarations () in
  let findings = Smlnj_oracle.check basis (classification ()) in
  let typed finding =
    (* Each unclassified binding with its type, to write its entry. *)
    match String.split_on_char ' ' finding with
    | [ "unclassified:"; name ] -> (
        match
          List.find_opt
            (fun (b : Smlnj_oracle.binding) -> b.name = name)
            (types_of basis)
        with
        | Some b -> finding ^ " : " ^ b.ty
        | None -> finding)
    | _ -> finding
  in
  Alcotest.(check (list string))
    "findings" [] (List.map typed findings)

(* A structure added to the Basis without entries: each of its bindings
   is named, the two a tuple pattern binds included, and the helper its
   [local] hides is not. *)
let test_planted () =
  let planted =
    parsed
      "structure Planted = struct\n\
      \  val (left, right) = (1, 2)\n\
      \  local fun hidden x = x in fun shown x = hidden x end\n\
       end\n"
  in
  let basis = Basis.declarations () @ planted in
  Alcotest.(check (list string))
    "findings"
    [
      "unclassified: Planted.left";
      "unclassified: Planted.right";
      "unclassified: Planted.shown";
    ]
    (List.sort compare (Smlnj_oracle.check basis (classification ())))

let test_stray_entry () =
  let entries =
    classification ()
    @ [ { Smlnj_oracle.binding = "List.nowhere"; verdict = Pair { expression = "NJ.List.hd"; inputs = All } } ]
  in
  Alcotest.(check (list string))
    "findings"
    [ "classifies no binding: List.nowhere" ]
    (Smlnj_oracle.check (Basis.declarations ()) entries)

let test_unreadable_line () =
  match Smlnj_oracle.read_classification "List.hd pair NJ.List.hd\nList.tl\nList.null maybe x\n" with
  | Ok _ -> Alcotest.fail "an unreadable line was read"
  | Error errors ->
      Alcotest.(check (list string))
        "errors"
        [ "line 2: not NAME VERDICT TEXT"; "line 3: not NAME VERDICT TEXT" ]
        errors

(* The reader *)

let frame = Smlnj_oracle.frame
let expected =
  List.map
    (fun label -> Smlnj_oracle.Case_answer label)
    [ "a/0/basis"; "a/0/smlnj"; "b/1/basis" ]

let read output =
  match Smlnj_oracle.read_answers ~expected output with
  | Ok answers ->
      "ok "
      ^ String.concat "|"
          (List.map (fun (_, answer) -> Smlnj_oracle.shown answer) answers)
  | Error failure -> Smlnj_oracle.describe_failure failure

let expect_read name expected output =
  Alcotest.(check string) name expected (read output)

let test_reader () =
  let banner = "Standard ML of New Jersey\n[opening driver.sml]\n" in
  let all =
    frame "a/0/basis" "complete" "value 1\ncalls "
    ^ "noise\n"
    ^ frame "a/0/smlnj" "complete" "value 1\ncalls "
    ^ frame "b/1/basis" "complete" ""
  in
  (* Answers come back only as untrusted text, shown escaped. *)
  expect_read "three answers" "ok value 1\\ncalls |value 1\\ncalls |"
    (banner ^ all);
  (* An answer holding a marker and a forged frame is read whole, by its
     length. *)
  let forged = frame "a/0/smlnj" "complete" "x" in
  expect_read "a forged frame inside an answer"
    ("ok "
    ^ String.concat "\\n" (String.split_on_char '\n' forged)
    ^ "|y|z")
    (frame "a/0/basis" "complete" forged
    ^ frame "a/0/smlnj" "complete" "y"
    ^ frame "b/1/basis" "complete" "z");
  expect_read "the last answer dropped"
    "SML/NJ gave no answer for case b/1/basis; its output ends: noise\\n"
    (frame "a/0/basis" "complete" "1" ^ frame "a/0/smlnj" "complete" "1" ^ "noise\n");
  expect_read "an extra answer" "SML/NJ gave an answer after the last case"
    (all ^ frame "c" "complete" "");
  expect_read "an answer out of order"
    "SML/NJ's answer for case a/0/basis is broken: an answer for case \
     a/0/smlnj came instead"
    (frame "a/0/smlnj" "complete" "1");
  expect_read "an unterminated answer"
    "SML/NJ's answer for case a/0/basis is broken: it is not completed"
    "@@smlnj-oracle-begin a/0/basis 2\n12 and no end";
  expect_read "a length that does not read"
    "SML/NJ's answer for case a/0/basis is broken: its length does not read"
    "@@smlnj-oracle-begin a/0/basis 99999999999\n";
  expect_read "an unmapped exception"
    "case a/0/basis raised exception Fail\\x1b[2J, which no fault maps"
    (frame "a/0/basis" "unmapped" "exception Fail\027[2J")

(* SML/NJ replaced by the stub *)

let stub ?(seconds = 600.0) mode =
  {
    Smlnj_oracle.program = "./smlnj_stub.exe";
    environment = [ "SMLNJ_STUB=" ^ mode ];
    seconds;
  }

let cases =
  [
    { Smlnj_oracle.binding = "List.length"; printer = "Oracle.int"; arguments = [ "[1, 2]" ] };
    { binding = "List.rev"; printer = "Oracle.list Oracle.int"; arguments = [ "[1, 2]" ] };
  ]

(* The comparison of [cases] on the stub in [mode], once it qualifies:
   a qualified installation is the only kind compare_parts takes. *)
let compared ?(cases = cases) mode =
  match Smlnj_oracle.qualify (stub mode) with
  | Error failure -> "not qualified: " ^ Smlnj_oracle.describe_failure failure
  | Ok qualified -> (
      match
        Smlnj_oracle.compare_parts ~size:(max 1 (List.length cases)) ~at_once:1
          qualified
          (Smlnj_oracle.sources ~directory:"smlnj" ~basis:Basis_text.files)
          (classification ()) cases
      with
      | [ (_, result) ] -> (
          match result with
          | Ok _ -> "agreed"
          | Error failure -> Smlnj_oracle.describe_failure failure)
      | parts -> Printf.sprintf "%d parts" (List.length parts))

let qualified mode =
  match Smlnj_oracle.qualify (stub mode) with
  | Ok _ -> "qualified"
  | Error failure -> Smlnj_oracle.describe_failure failure

let test_silent () =
  Alcotest.(check string)
    "comparison" "SML/NJ did not finish loading frame.sml; its output ends: "
    (compared "silent");
  Alcotest.(check string)
    "qualifying" "SML/NJ reported no version: " (qualified "no_banner")

(* A Basis file that does not load fails the run by its name, never as
   cases without answers, and never lets SML/NJ's List answer. *)
let test_stop_in_basis () =
  let failure = compared "stop_in_basis" in
  let has text = Option.is_some (Smlnj_oracle.find_from failure text 0) in
  Alcotest.(check bool)
    ("names list.sml: " ^ failure)
    true
    (has "SML/NJ did not finish loading basis" && has "-list.sml;")

let test_no_cases () =
  Alcotest.(check string)
    "comparison" "there are no cases to compare" (compared ~cases:[] "silent")

let test_drop_last () =
  Alcotest.(check string)
    "comparison"
    "SML/NJ gave no answer for case List.rev/1/smlnj; its output ends: Standard ML of New Jersey [Version 2026.3; 64-bit]\\n"
    (compared "drop_last")

(* Five cases in parts of two, two at once, on the stub failing only in
   the part that holds a case of the binding named: each part's verdict,
   the failing part named, wherever it stands, and no other affected. *)
let part_cases =
  List.map
    (fun binding ->
      { Smlnj_oracle.binding; printer = "Oracle.int"; arguments = [ "[1]" ] })
    [ "List.length"; "List.length"; "List.rev"; "List.rev"; "List.nth" ]

let verdicts ?seconds mode =
  match Smlnj_oracle.qualify (stub ?seconds mode) with
  | Error failure -> [ "not qualified: " ^ Smlnj_oracle.describe_failure failure ]
  | Ok qualified ->
      Smlnj_oracle.compare_parts ~size:2 ~at_once:2 qualified
        (Smlnj_oracle.sources ~directory:"smlnj" ~basis:Basis_text.files)
        (classification ()) part_cases
      |> List.map (fun (part, result) ->
             Smlnj_oracle.describe_part part ^ ": "
             ^
             match result with
             | Error failure -> Smlnj_oracle.describe_failure failure
             | Ok outcomes ->
                 let agree =
                   List.filter
                     (fun (o : Smlnj_oracle.outcome) ->
                       Smlnj_oracle.same_answer o.basis o.smlnj)
                     outcomes
                 in
                 Printf.sprintf "%d of %d agree" (List.length agree)
                   (List.length outcomes))

let test_parts () =
  let first = "part 1 of 3 (2 cases, List.length to List.length): "
  and middle = "part 2 of 3 (2 cases, List.rev to List.rev): "
  and last = "part 3 of 3 (1 cases, List.nth to List.nth): " in
  let expect ?seconds what expected mode =
    Alcotest.(check (list string)) what expected (verdicts ?seconds mode)
  in
  expect "differs in the first"
    [ first ^ "0 of 2 agree"; middle ^ "2 of 2 agree"; last ^ "1 of 1 agree" ]
    "differ@List.length";
  expect "differs in the middle"
    [ first ^ "2 of 2 agree"; middle ^ "0 of 2 agree"; last ^ "1 of 1 agree" ]
    "differ@List.rev";
  expect "differs in the last"
    [ first ^ "2 of 2 agree"; middle ^ "2 of 2 agree"; last ^ "0 of 1 agree" ]
    "differ@List.nth";
  expect "crashes in the middle"
    [
      first ^ "2 of 2 agree";
      middle ^ "SML/NJ was ended by signal SIGSEGV";
      last ^ "1 of 1 agree";
    ]
    "crash@List.rev";
  expect "an answer short in the last"
    [
      first ^ "2 of 2 agree";
      middle ^ "2 of 2 agree";
      last
      ^ "SML/NJ gave no answer for case List.nth/0/smlnj; its output ends: Standard ML of New Jersey [Version 2026.3; 64-bit]\\n";
    ]
    "drop_last@List.nth";
  expect ~seconds:5.0 "hangs in the first"
    [
      first ^ "SML/NJ ran past its deadline";
      middle ^ "2 of 2 agree";
      last ^ "1 of 1 agree";
    ]
    "hang@List.length"

(* The minimum SML/NJ release is 2026.3, the first release with PackReal64's byte
   orders right; FreeBSD's port, 110.99.6.1, and the year-numbered release
   before the floor are both refused by the version, before any probe. *)
let test_below_floor () =
  Alcotest.(check string)
    "the 110 series" "SML/NJ 110.99.6.1 is below the floor 2026.3"
    (qualified "old");
  Alcotest.(check string)
    "a year-numbered release" "SML/NJ 2026.2 is below the floor 2026.3"
    (qualified "old_year")

(* An SML/NJ that never finishes is killed at its deadline and reported as
   past it, never as a verdict. *)
let test_hang () =
  Alcotest.(check string)
    "qualifying" "SML/NJ ran past its deadline"
    (match Smlnj_oracle.qualify (stub ~seconds:0.3 "hang") with
    | Ok _ -> "qualified"
    | Error failure -> Smlnj_oracle.describe_failure failure)

(* An installation whose probe finds no Int64 fails the qualifying step,
   naming the capability. *)
let test_no_int64 () =
  Alcotest.(check string)
    "qualifying"
    "SML/NJ lacks the capability Int64; its output ends: "
    (String.sub (qualified "no_int64") 0
       (String.length "SML/NJ lacks the capability Int64; its output ends: "))

(* Two [same] entries naming each other leave both bindings uncompared
   and unexcluded: each is a finding. *)
let test_same_cycle () =
  let entries =
    List.map
      (fun (e : Smlnj_oracle.entry) ->
        match e.binding with
        | "Int.abs" -> { e with verdict = Same "I32.abs" }
        | "I32.abs" -> { e with verdict = Same "Int.abs" }
        | _ -> e)
      (classification ())
  in
  Alcotest.(check (list string))
    "findings"
    [
      "I32.abs names Int.abs, which is neither paired nor excluded";
      "Int.abs names I32.abs, which is neither paired nor excluded";
    ]
    (Smlnj_oracle.check (Basis.declarations ()) entries)

let generated () =
  match Smlnj_inputs.cases (Basis.declarations ()) (classification ()) with
  | Ok cases -> cases
  | Error errors -> Alcotest.fail (String.concat "\n" errors)

(* Every paired binding has cases, the same on every run, and no i32
   argument lies outside 32 bits: SML/NJ's int would carry it where
   SMLMicro cannot (tracker smlnj_oracle_review_followups). *)
let test_generated () =
  let cases = generated () in
  let paired =
    List.filter_map
      (fun (e : Smlnj_oracle.entry) ->
        match e.verdict with
        | Pair _ -> Some e.binding
        | Same _ | Excluded _ -> None)
      (classification ())
  in
  let covered =
    List.sort_uniq compare
      (List.map (fun (c : Smlnj_oracle.case) -> c.binding) cases)
  in
  Alcotest.(check (list string)) "covered" (List.sort compare paired) covered;
  Alcotest.(check bool) "the same on a second run" true (cases = generated ());
  let outside text =
    (* Each decimal literal of the arguments, read as an int. *)
    let numbers =
      String.split_on_char ' '
        (String.map
           (fun c -> match c with '0' .. '9' | '~' -> c | _ -> ' ')
           text)
    in
    List.exists
      (fun word ->
        match int_of_string_opt (String.map (fun c -> if c = '~' then '-' else c) word) with
        | Some n -> n < -2147483648 || n > 2147483647
        | None -> false)
      numbers
  in
  let i32_only (c : Smlnj_oracle.case) =
    List.for_all
      (fun a -> not (String.contains a ':' || String.contains a '"'))
      c.arguments
  in
  List.iter
    (fun (c : Smlnj_oracle.case) ->
      if i32_only c && List.exists outside c.arguments then
        Alcotest.failf "%s has an int argument outside 32 bits: %s" c.binding
          (String.concat " " c.arguments))
    cases

let () =
  Alcotest.run "smlnj"
    [
      ( "inputs",
        [ Alcotest.test_case "every paired binding" `Quick test_generated ] );
      ( "classification",
        [
          Alcotest.test_case "complete" `Quick test_complete;
          Alcotest.test_case "a planted binding" `Quick test_planted;
          Alcotest.test_case "a stray entry" `Quick test_stray_entry;
          Alcotest.test_case "same entries in a cycle" `Quick test_same_cycle;
          Alcotest.test_case "an unreadable line" `Quick test_unreadable_line;
        ] );
      ("answers", [ Alcotest.test_case "reader" `Quick test_reader ]);
      ( "failing SML/NJ",
        [
          Alcotest.test_case "exits without output" `Quick test_silent;
          Alcotest.test_case "drops the last answer" `Quick test_drop_last;
          Alcotest.test_case "stops in a Basis file" `Quick test_stop_in_basis;
          Alcotest.test_case "no cases" `Quick test_no_cases;
          Alcotest.test_case "below the floor" `Quick test_below_floor;
          Alcotest.test_case "never finishes" `Quick test_hang;
          Alcotest.test_case "no Int64" `Quick test_no_int64;
          Alcotest.test_case "in one part of three" `Quick test_parts;
        ] );
    ]
