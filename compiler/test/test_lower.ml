(* Tests of lowering (Lower): the core program of small programs, one for
   each construct, listed exactly as Core_print writes it and each
   accepted by Core_check, every listing worked out by hand from design 8,
   "Core IR" and "Lowering"; the refusals at their spans, each just past
   its bound and accepted at it; the counting test that lowering builds
   no value the program did not write; and, over the programs of the
   generator of M3.8, that every one lowers to a program Core_check
   accepts, the same each time, with exactly the constructions its source
   writes. *)

let parse_exn text =
  match Parse.program text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

(* A program as the elaboration stage leaves it: typed and match-checked. *)
let checked_exn text =
  let typed =
    match Infer.program ~basis:[] (parse_exn text) with
    | Ok typed -> typed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  match Match_check.program typed with
  | Ok () -> typed
  | Error error -> Alcotest.fail (Match_check.describe error)

(* The evaluator's values, the instances and the lowered program of a
   typed program, or the first refusal. *)
let lower typed =
  let outcome = Eval.program typed in
  let names = Core_name.supply () in
  match Mono.program names typed with
  | Error error -> Error ("monomorphization: " ^ Mono.describe_error error)
  | Ok mono -> (
      match Lower.program names mono outcome.bindings with
      | Error error -> Error ("lowering: " ^ Lower.describe_error error)
      | Ok program -> Ok (mono, program))

(* The listing of a program Core_check accepts. *)
let checked_listing program =
  match Core_check.check program with
  | Ok checked -> Ok (Core_print.program (Core_check.program checked))
  | Error failure ->
      Error
        (Printf.sprintf "Core_check refuses (%s: %s):\n%s"
           (Core_check.invariant_name failure.invariant)
           failure.what (Core_print.program program))

let listing text =
  match lower (checked_exn text) with
  | Error message -> Alcotest.fail message
  | Ok (_, program) -> (
      match checked_listing program with
      | Ok listing -> listing
      | Error message -> Alcotest.fail message)

let check_listing text expected =
  Alcotest.(check string) "listing"
    (String.concat "\n" expected ^ "\n")
    (listing text)

let refusal text =
  let typed = checked_exn text in
  let outcome = Eval.program typed in
  let names = Core_name.supply () in
  match Mono.program names typed with
  | Error error -> Alcotest.fail (Mono.describe_error error)
  | Ok mono -> (
      match Lower.program names mono outcome.bindings with
      | Ok program -> Alcotest.fail ("accepted:\n" ^ Core_print.program program)
      | Error error -> error)

(* A refusal's message and the line and column its span starts at. *)
let check_refusal text ~line ~column expected =
  let error = refusal text in
  Alcotest.(check string) "message" expected (Lower.describe_error error);
  Alcotest.(check (pair int int))
    "start" (line, column)
    (error.span.start.line, error.span.start.column)

let accepted text = ignore (listing text)

(* Constructs *)

let operations () =
  check_listing "fun f (x : int, y : u8) = (x * 2 + 1, y < 0w3, x = 0)\n"
    [
      "fun f.0 (x.1 : int, y.2 : u8) : (int, bool, bool) =";
      "  let t.3 : int = mul@int x.1 2:int";
      "  let t.4 : int = add@int t.3 1:int";
      "  let t.5 : bool = lt@u8 y.2 3:u8";
      "  let t.6 : bool = eq@int x.1 0:int";
      "  in (t.4, t.5, t.6)";
    ]

let tuples_and_records () =
  check_listing
    "fun f (p : int * bool, r : {b : char, a : int}) =\n\
    \  (#b r, #2 p, {b = #1 p, a = #a r}, ())\n"
    [
      "fun f.0 (p.1 : int, p.2 : bool, r.3 : int, r.4 : char) : (char, bool, \
       int, int) =";
      "  in (r.4, p.2, r.3, p.1)";
    ]

let let_and_sequence () =
  check_listing
    "fun f (x : int) =\n\
    \  let val y = x + 1 val (a, b) = (y, x) val {p, ...} = {p = a, q = b}\n\
    \  in (a; p) end\n"
    [
      "fun f.0 (x.1 : int) : (int) =";
      "  let y.2 : int = add@int x.1 1:int";
      "  in (y.2)";
    ]

let if_andalso_orelse () =
  check_listing
    "fun f (a : bool, b : bool, n : int) =\n\
    \  if a andalso b orelse n < 0 then 1 else 2\n"
    [
      "fun f.0 (a.1 : bool, b.2 : bool, n.3 : int) : (int) =";
      "  let t.4 : bool = match (a.1)";
      "    | true =>";
      "      in (b.2)";
      "    | false =>";
      "      in (false)";
      "  let t.6 : bool = match (t.4)";
      "    | true =>";
      "      in (true)";
      "    | false =>";
      "      let t.5 : bool = lt@int n.3 0:int";
      "      in (t.5)";
      "  let t.7 : int = match (t.6)";
      "    | true =>";
      "      in (1:int)";
      "    | false =>";
      "      in (2:int)";
      "  in (t.7)";
    ]

let case_and_constructors () =
  check_listing
    "datatype shape = Circle of int | Square of int * int | Empty\n\
     fun area s = case s of Circle r => r * r | Square (w, h) => w * h \
     | Empty => 0\n\
     fun main (n : int) = (area (Square (n, n)), area Empty)\n"
    [
      "datatype shape.0 =";
      "  | Circle of int";
      "  | Square of int, int";
      "  | Empty";
      "fun area.0 (s.2 : shape.0) : (int) =";
      "  let t.8 : int = match (s.2)";
      "    | Circle (r.3) =>";
      "      let t.4 : int = mul@int r.3 r.3";
      "      in (t.4)";
      "    | Square (w.5, h.6) =>";
      "      let t.7 : int = mul@int w.5 h.6";
      "      in (t.7)";
      "    | Empty =>";
      "      in (0:int)";
      "  in (t.8)";
      "fun main.1 (n.9 : int) : (int, int) =";
      "  let t.10 : shape.0 = Square (n.9, n.9)";
      "  let t.11 : int = call area.0 (t.10)";
      "  let t.12 : int = call area.0 (Empty)";
      "  in (t.11, t.12)";
    ]

let lists () =
  check_listing
    "fun f (x : int) = case [x, x + 1] of [a, b] => a + b | a :: _ => a \
     | [] => 0\n"
    [
      "datatype list.0 =";
      "  | nil";
      "  | :: of int, list.0";
      "fun f.0 (x.1 : int) : (int) =";
      "  let t.2 : int = add@int x.1 1:int";
      "  let list.3 : list.0 = :: (t.2, nil)";
      "  let list.4 : list.0 = :: (x.1, list.3)";
      "  let t.9 : int = match (list.4)";
      "    | :: (a.5, :: (b.6, nil)) =>";
      "      let t.7 : int = add@int a.5 b.6";
      "      in (t.7)";
      "    | :: (a.8, _) =>";
      "      in (a.8)";
      "    | nil =>";
      "      in (0:int)";
      "  in (t.9)";
    ]

let clauses () =
  check_listing "fun fact (0 : int) = 1 | fact n = n * fact (n - 1)\n"
    [
      "fun fact.0 (arg.1 : int) : (int) =";
      "  let t.6 : int = match (arg.1)";
      "    | 0:int =>";
      "      in (1:int)";
      "    | n.2 =>";
      "      let t.3 : int = sub@int n.2 1:int";
      "      let t.4 : int = call fact.0 (t.3)";
      "      let t.5 : int = mul@int n.2 t.4";
      "      in (t.5)";
      "  in (t.6)";
    ]

(* A nested function takes the enclosing variables it uses, and those of
   the nested functions it calls; a function nested in it the ones it
   passes on. *)
let nested_functions () =
  check_listing
    "fun f (x : int, y : int) =\n\
    \  let fun g (z : int) = z + x\n\
    \      fun h (w : int) = let fun k () = g w in k () + y end\n\
    \  in h y end\n"
    [
      "fun f.0 (x.4 : int, y.5 : int) : (int) =";
      "  let t.6 : int = call h.1 (y.5, x.4, y.5)";
      "  in (t.6)";
      "fun h.1 (w.9 : int, x.7 : int, y.8 : int) : (int) =";
      "  let t.10 : int = call k.2 (x.7, w.9)";
      "  let t.11 : int = add@int t.10 y.8";
      "  in (t.11)";
      "fun k.2 (x.12 : int, w.13 : int) : (int) =";
      "  let t.14 : int = call g.3 (w.13, x.12)";
      "  in (t.14)";
      "fun g.3 (z.16 : int, x.15 : int) : (int) =";
      "  let t.17 : int = add@int z.16 x.15";
      "  in (t.17)";
    ]

let while_loop () =
  check_listing "fun f (x : int, b : bool) = (while b andalso x < 0 do (); x)\n"
    [
      "fun f.0 (x.1 : int, b.2 : bool) : (int) =";
      "  let () = call while.5 (x.1, b.2)";
      "  in (x.1)";
      "fun while.5 (x.3 : int, b.4 : bool) : () =";
      "  let t.7 : bool = match (b.4)";
      "    | true =>";
      "      let t.6 : bool = lt@int x.3 0:int";
      "      in (t.6)";
      "    | false =>";
      "      in (false)";
      "  let () = match (t.7)";
      "    | true =>";
      "      let () = call while.5 (x.3, b.4)";
      "      in ()";
      "    | false =>";
      "      in ()";
      "  in ()";
    ]

(* A top-level value enters as constants; a use builds nothing. *)
let top_level_values () =
  check_listing
    "datatype t = A of int * bool | B\n\
     val v = (A (3, true), 7 * 6, [B], SOME #\"c\")\n\
     fun f (n : int) = (#1 v, #2 v + n, #3 v, #4 v)\n"
    [
      "datatype t.0 =";
      "  | A of int, bool";
      "  | B";
      "datatype list.1 =";
      "  | nil";
      "  | :: of t.0, list.1";
      "datatype option.2 =";
      "  | NONE";
      "  | SOME of char";
      "fun f.0 (n.1 : int) : (t.0, int, list.1, option.2) =";
      "  let t.2 : int = add@int 42:int n.1";
      "  in (A (3:int, true), t.2, :: (B, nil), SOME (#\"c\"))";
    ]

let instances () =
  check_listing
    "fun pair x = (x, x)\n\
     fun main (a : int) = (pair a, pair (a, true))\n"
    [
      "fun main.0 (a.3 : int) : (int, int, int, bool, int, bool) =";
      "  let t.4 : int, t.5 : int = call pair.1 (a.3)";
      "  let t.6 : int, t.7 : bool, t.8 : int, t.9 : bool = call pair.2 (a.3, \
       true)";
      "  in (t.4, t.5, t.6, t.7, t.8, t.9)";
      "fun pair.1 (x.10 : int) : (int, int) =";
      "  in (x.10, x.10)";
      "fun pair.2 (x.11 : int, x.12 : bool) : (int, bool, int, bool) =";
      "  in (x.11, x.12, x.11, x.12)";
    ]

(* Refusals *)

let over_words_nested =
  "fun f (a : i64, b : i64, c : i64, d : i64, e : i64) =\n\
  \  let fun g (x : i64, y : i64) = a + b + c + d + e + x + y in g (a, b) end\n"

let capture_words () =
  check_refusal over_words_nested ~line:2 ~column:11
    "g uses a (2 words), b (2 words), c (2 words), d (2 words), e (2 words) \
     of enclosing functions, which with its own 4 words are 14 argument \
     words, more than the 12 a call passes, counting a datatype that carries \
     values as 4 words; use fewer of them, group them in a datatype, or \
     write g as a val-bound fn, which holds them in a closure";
  accepted
    "fun f (a : i64, b : i64, c : i64, d : i64) =\n\
    \  let fun g (x : i64, y : i64) = a + b + c + d + x + y in g (a, b) end\n";
  check_refusal
    "datatype t = T of int | U\n\
     fun f (a : t, b : t, c : t, d : bool) =\n\
    \  let fun g () = (a, b, c, d) in g () end\n"
    ~line:3 ~column:11
    "g uses a (4 words), b (4 words), c (4 words), d (1 word) of enclosing \
     functions, which with its own 0 words are 13 argument words, more than \
     the 12 a call passes, counting a datatype that carries values as 4 \
     words; use fewer of them, group them in a datatype, or write g as a \
     val-bound fn, which holds them in a closure";
  (* An enumeration is one word: 8 + 4 is at the bound. *)
  accepted
    "datatype e = X | Y\n\
     fun f (a : i64, b : i64, c : i64, d : i64, p : e, q : e, r : e, s : e) =\n\
    \  let fun g () = (a, b, c, d, p, q, r, s) in g () end\n"

let while_words () =
  check_refusal
    "fun f (a : i64, b : i64, c : i64, d : i64, e : i64, g : i64, h : i64) =\n\
    \  (while a + b + c + d + e + g + h < 0 do (); 0)\n"
    ~line:2 ~column:4
    "this while loop uses a (2 words), b (2 words), c (2 words), d (2 words), \
     e (2 words), g (2 words) and 1 more of the function it is in, which its \
     loop function takes as 14 argument words, more than the 12 a call \
     passes, counting a datatype that carries values as 4 words; use fewer \
     of them or group them in a datatype";
  accepted
    "fun f (a : i64, b : i64, c : i64, d : i64, e : i64, g : i64) =\n\
    \  (while a + b + c + d + e + g < 0 do (); 0)\n"

let hidden_value () =
  check_refusal
    "local val h = 5 in fun f (x : int) = x + h end\n"
    ~line:1 ~column:42
    "a value of the hidden part of a top-level local is not compiled yet"

(* [t<n>] pairs [t<n-1>] with itself: n evaluation steps, a tree of
   2^(n+1) - 1 constants where a function uses it. *)
let shared_chain n =
  String.concat ""
    ("datatype t = L | N of t * t\nval t0 = L\n"
    :: List.init n (fun i ->
           Printf.sprintf "val t%d = N (t%d, t%d)\n" (i + 1) i i))
  ^ Printf.sprintf "fun f (x : int) = (t%d, x)\n" n

let constant_too_large () =
  accepted (shared_chain 15);
  check_refusal (shared_chain 16) ~line:19 ~column:20
    "this top-level value unfolds into more than 65536 constants where it \
     is used; a value that large, or one that shares its parts, is not \
     compiled yet"

(* Constructs the generator does not write, each accepted by Core_check;
   their results are checked only once M4.8 runs them (tracker
   lowering_differential_check). *)
let more_constructs () =
  List.iter accepted
    [
      "datatype b = Box of int * bool\n\
       fun f (x : int) = let val Box (a, c) = Box (x, true) in (a, c) end\n";
      "fun f (x : int) =\n\
      \  let fun g (n : int) = if n = 0 then x else h (n - 1)\n\
      \      and h (n : int) = g n\n\
      \  in g 3 end\n";
      "fun f (x : int, b : bool) =\n\
      \  let fun g (y : int) = (while b do (while b do (); ()); y + x)\n\
      \  in (while b do let fun k () = g x in (k (); ()) end; g 1) end\n";
      "fun add (x : int) (y : int) = x + y\n\
       fun f (z as (a, _) : int * int) =\n\
      \  case z of p as (0, _) => add a (#2 p) | _ => add 1 2\n";
      "fun twice x = let fun both () = (x, x) in both () end\n\
       fun main (a : int) = (twice a, twice true)\n";
      "val big = (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12)\n\
       fun f (n : int) = #10 big + #2 big + n\n";
    ]

(* Counting *)

let constructions (program : Core_ir.program) =
  let rec in_block (block : Core_ir.block) =
    List.fold_left
      (fun sum binding -> sum + in_binding binding)
      0 block.bindings
  and in_binding (binding : Core_ir.binding) =
    match binding.computation with
    | Construct _ -> 1
    | Match { rules; _ } ->
        List.fold_left
          (fun sum (rule : Core_ir.rule) -> sum + in_block rule.body)
          0 rules
    | Operation _ | Call _ -> 0
  in
  List.fold_left
    (fun sum (func : Core_ir.func) -> sum + in_block func.body)
    0 program.functions

(* The constructions a function's text writes, outside the functions
   nested in it: each constructor applied and each cell of a list
   expression. *)
let rec written (exp : Typed_tree.exp) =
  let all = List.fold_left (fun sum exp -> sum + written exp) 0 in
  match exp.desc with
  | Literal _ | Var _ | Con _ | Operation _ | Fn _ -> 0
  | Tuple parts | Sequence parts -> all parts
  | List parts -> List.length parts + all parts
  | Select { record; _ } -> written record
  | Record fields ->
      all (List.map (fun (field : _ Ast.field) -> field.value) fields)
  | Let { decs; body } ->
      List.fold_left (fun sum dec -> sum + written_dec dec) 0 decs
      + written body
  | Apply { func = { desc = Con _; _ }; arg } -> 1 + written arg
  | Apply { func; arg } -> all [ func; arg ]
  | Andalso { left; right }
  | Orelse { left; right }
  | While { condition = left; body = right } ->
      all [ left; right ]
  | If { condition; consequent; alternative } ->
      all [ condition; consequent; alternative ]
  | Case { subject; rules } ->
      written subject
      + all (List.map (fun (rule : Typed_tree.rule) -> rule.body) rules)

and written_dec (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.fold_left
        (fun sum (binding : Typed_tree.val_binding) ->
          sum + written binding.definition)
        0 bindings
  | Local { hidden; visible } ->
      List.fold_left
        (fun sum dec -> sum + written_dec dec)
        0 (hidden @ visible)
  | Fun _ | Datatype _ | Abbreviation | Open -> 0

let written_by mono =
  List.fold_left
    (fun sum instance ->
      List.fold_left
        (fun sum (clause : Typed_tree.clause Ast.node) ->
          sum + written clause.desc.clause_body)
        sum (Mono.binding instance).clauses)
    0 (Mono.functions mono)

let lowered_exn text =
  match lower (checked_exn text) with
  | Ok lowered -> lowered
  | Error message -> Alcotest.fail message

(* Four constructions written (SOME, two list cells, C), none made for a
   tuple, a nullary constructor, a top-level value or a match. *)
let no_allocation_added () =
  let mono, program =
    lowered_exn
      "datatype t = C of int * int | D\n\
       val table = [C (1, 2), D]\n\
       fun f (x : int) =\n\
      \  let val p = (x, x) val q = (SOME x, [x, x], C p, D, table)\n\
      \  in case p of (0, _) => q | _ => q end\n"
  in
  Alcotest.(check int) "constructions" 4 (constructions program);
  Alcotest.(check int) "written" 4 (written_by mono)

let deterministic () =
  let text =
    "datatype t = A of int | B\n\
     fun f (x : int) = let fun g (y : int) = A (x + y) in (g 1, g 2, B) end\n"
  in
  Alcotest.(check string) "listing" (listing text) (listing text)

(* Generated programs *)

let generated_typed (generated : Program_gen.t) =
  match Infer.program ~basis:[] generated.program with
  | Error error -> QCheck2.Test.fail_report (Type_error.describe error)
  | Ok typed -> (
      match Match_check.program typed with
      | Ok () -> typed
      | Error error -> QCheck2.Test.fail_report (Match_check.describe error))

(* Every generated program whose top-level values the evaluator computes
   lowers to a program Core_check accepts, the same twice, with exactly
   the constructions its source writes.  One whose evaluation faults is
   refused by the build before lowering (design 8, "Top-level values"). *)
let lowered_count = ref 0

let lowers_and_checks generated =
  let typed = generated_typed generated in
  match (Eval.program typed).stopped with
  | Some _ -> true
  | None -> (
      incr lowered_count;
      let lowered () =
        match lower typed with
        | Error message -> QCheck2.Test.fail_report message
        | Ok (mono, program) -> (
            match checked_listing program with
            | Error message -> QCheck2.Test.fail_report message
            | Ok listing -> (mono, program, listing))
      in
      let mono, program, listing = lowered () in
      let _, _, again = lowered () in
      if listing <> again then QCheck2.Test.fail_report "two listings differ"
      else
        match (constructions program, written_by mono) with
        | made, wrote when made = wrote -> true
        | made, wrote ->
            QCheck2.Test.fail_reportf "%d constructions for %d written:\n%s"
              made wrote listing)

let generated =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 43 |])
    (QCheck2.Test.make
       ~name:"every generated program lowers to a program Core_check accepts"
       ~count:2_000
       ~print:(fun (generated : Program_gen.t) ->
         Pretty.program generated.program)
       Program_gen.program lowers_and_checks)

let () =
  Alcotest.run "lower"
    [
      ( "constructs",
        [
          Alcotest.test_case "operations" `Quick operations;
          Alcotest.test_case "tuples and records" `Quick tuples_and_records;
          Alcotest.test_case "let and sequence" `Quick let_and_sequence;
          Alcotest.test_case "if, andalso, orelse" `Quick if_andalso_orelse;
          Alcotest.test_case "case and constructors" `Quick
            case_and_constructors;
          Alcotest.test_case "lists" `Quick lists;
          Alcotest.test_case "clauses" `Quick clauses;
          Alcotest.test_case "nested functions" `Quick nested_functions;
          Alcotest.test_case "while" `Quick while_loop;
          Alcotest.test_case "top-level values" `Quick top_level_values;
          Alcotest.test_case "instances" `Quick instances;
        ] );
      ( "refusals",
        [
          Alcotest.test_case "captured words" `Quick capture_words;
          Alcotest.test_case "while words" `Quick while_words;
          Alcotest.test_case "constant too large" `Quick constant_too_large;
          Alcotest.test_case "more constructs" `Quick more_constructs;
          Alcotest.test_case "hidden value" `Quick hidden_value;
        ] );
      ( "counting",
        [
          Alcotest.test_case "no allocation added" `Quick no_allocation_added;
          Alcotest.test_case "deterministic" `Quick deterministic;
        ] );
      ( "generated",
        [
          generated;
          (* The property proves little if most programs fault before
             lowering: at least half of them must reach it. *)
          Alcotest.test_case "most generated programs are lowered" `Quick
            (fun () ->
              Alcotest.(check bool)
                (Printf.sprintf "%d of 2000 lowered" !lowered_count)
                true (!lowered_count >= 1_000));
        ] );
    ]
