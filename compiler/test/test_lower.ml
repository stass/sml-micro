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

(* A program as the elaboration stage leaves it: typed and match-checked,
   here without the Basis, so a listing shows the program's own code. *)
let checked_exn text =
  let closed =
    match Infer.program ~basis:[] (parse_exn text) with
    | Ok closed -> closed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  match Match_check.program closed.typed with
  | Ok () -> closed
  | Error error -> Alcotest.fail (Match_check.describe error)

(* [text] with the app's entry, [fun main () = call], after it: the lines
   of [text] keep their numbers. *)
let with_main call text = text ^ "fun main () = " ^ call ^ "\n"

(* The evaluator's values, the instances reached from the entry [main]
   and the lowered program of a closed program, or the first refusal. *)
let lower (closed : Infer.closed) =
  let outcome = Eval.program closed.typed in
  let names = Core_name.supply () in
  match Mono.entry closed { qualifiers = []; name = "main" } with
  | Error error -> Error (Mono.describe_entry_error error)
  | Ok entry -> (
      match Mono.program names closed.typed [ entry ] with
      | Error error -> Error ("monomorphization: " ^ Mono.describe_error error)
      | Ok mono -> (
          match Lower.program names mono outcome.bindings with
          | Error error -> Error ("lowering: " ^ Lower.describe_error error)
          | Ok program -> Ok (mono, program)))

(* The listing of a program Core_check accepts. *)
let checked_listing program =
  match Core_check.check program with
  | Ok checked -> Ok (Core_print.program (Core_check.program checked))
  | Error failure ->
      Error
        (Printf.sprintf "Core_check refuses (%s: %s):\n%s"
           (Core_check.invariant_name failure.invariant)
           failure.what (Core_print.program program))

let listing ~call text =
  match lower (checked_exn (with_main call text)) with
  | Error message -> Alcotest.fail message
  | Ok (_, program) -> (
      match checked_listing program with
      | Ok listing -> listing
      | Error message -> Alcotest.fail message)

let check_listing ~call text expected =
  let actual = listing ~call text in
  (match Sys.getenv_opt "LISTINGS" with
  | Some path ->
      let out = open_out_gen [ Open_append; Open_creat ] 0o644 path in
      output_string out (actual ^ "=====\n");
      close_out out
  | None -> ());
  Alcotest.(check string) "listing" (String.concat "\n" expected ^ "\n") actual

let refusal ~call text =
  let closed = checked_exn (with_main call text) in
  let outcome = Eval.program closed.typed in
  let names = Core_name.supply () in
  let entry =
    match Mono.entry closed { qualifiers = []; name = "main" } with
    | Ok entry -> entry
    | Error error -> Alcotest.fail (Mono.describe_entry_error error)
  in
  match Mono.program names closed.typed [ entry ] with
  | Error error -> Alcotest.fail (Mono.describe_error error)
  | Ok mono -> (
      match Lower.program names mono outcome.bindings with
      | Ok program -> Alcotest.fail ("accepted:\n" ^ Core_print.program program)
      | Error error -> error)

(* A refusal's message and the line and column its span starts at. *)
let check_refusal ~call text ~line ~column expected =
  let error = refusal ~call text in
  Alcotest.(check string) "message" expected (Lower.describe_error error);
  Alcotest.(check (pair int int))
    "start" (line, column)
    (error.span.start.line, error.span.start.column)

let accepted ~call text = ignore (listing ~call text)

(* Constructs *)

let operations () =
  check_listing ~call:"f (1, 0w2)"
    "fun f (x : int, y : u8) = (x * 2 + 1, y < 0w3, x = 0)\n"
    [
      "fun main.0 () : (int, bool, bool) =";
      "  let t.2 : int, t.3 : bool, t.4 : bool = call f.1 (1:int, 2:u8)";
      "  in (t.2, t.3, t.4)";
      "fun f.1 (x.5 : int, y.6 : u8) : (int, bool, bool) =";
      "  let t.7 : int = mul@int x.5 2:int";
      "  let t.8 : int = add@int t.7 1:int";
      "  let t.9 : bool = lt@u8 y.6 3:u8";
      "  let t.10 : bool = eq@int x.5 0:int";
      "  in (t.8, t.9, t.10)";
    ]

let tuples_and_records () =
  check_listing ~call:"f ((1, true), {b = #\"c\", a = 2})"
    "fun f (p : int * bool, r : {b : char, a : int}) =\n\
    \  (#b r, #2 p, {b = #1 p, a = #a r}, ())\n"
    [
      "fun main.0 () : (char, bool, int, int) =";
      "  let t.2 : char, t.3 : bool, t.4 : int, t.5 : int = call f.1 \
       (1:int, true, 2:int, #\"c\")";
      "  in (t.2, t.3, t.4, t.5)";
      "fun f.1 (p.6 : int, p.7 : bool, r.8 : int, r.9 : char) : (char, \
       bool, int, int) =";
      "  in (r.9, p.7, r.8, p.6)";
    ]

let let_and_sequence () =
  check_listing ~call:"f 1"
    "fun f (x : int) =\n\
    \  let val y = x + 1 val (a, b) = (y, x) val {p, ...} = {p = a, q = b}\n\
    \  in (a; p) end\n"
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (1:int)";
      "  in (t.2)";
      "fun f.1 (x.3 : int) : (int) =";
      "  let y.4 : int = add@int x.3 1:int";
      "  in (y.4)";
    ]

let if_andalso_orelse () =
  check_listing ~call:"f (true, false, 3)"
    "fun f (a : bool, b : bool, n : int) =\n\
    \  if a andalso b orelse n < 0 then 1 else 2\n"
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (true, false, 3:int)";
      "  in (t.2)";
      "fun f.1 (a.3 : bool, b.4 : bool, n.5 : int) : (int) =";
      "  let t.6 : bool = match (a.3)";
      "    | true =>";
      "      in (b.4)";
      "    | false =>";
      "      in (false)";
      "  let t.8 : bool = match (t.6)";
      "    | true =>";
      "      in (true)";
      "    | false =>";
      "      let t.7 : bool = lt@int n.5 0:int";
      "      in (t.7)";
      "  let t.9 : int = match (t.8)";
      "    | true =>";
      "      in (1:int)";
      "    | false =>";
      "      in (2:int)";
      "  in (t.9)";
    ]

let case_and_constructors () =
  check_listing ~call:"go 3"
    "datatype shape = Circle of int | Square of int * int | Empty\n\
     fun area s = case s of Circle r => r * r | Square (w, h) => w * h \
     | Empty => 0\n\
     fun go (n : int) = (area (Square (n, n)), area Empty)\n"
    [
      "datatype shape.0 =";
      "  | Circle of int";
      "  | Square of int, int";
      "  | Empty";
      "fun main.0 () : (int, int) =";
      "  let t.3 : int, t.4 : int = call go.1 (3:int)";
      "  in (t.3, t.4)";
      "fun go.1 (n.5 : int) : (int, int) =";
      "  let t.6 : shape.0 = Square (n.5, n.5)";
      "  let t.7 : int = call area.2 (t.6)";
      "  let t.8 : int = call area.2 (Empty)";
      "  in (t.7, t.8)";
      "fun area.2 (s.9 : shape.0) : (int) =";
      "  let t.15 : int = match (s.9)";
      "    | Circle (r.10) =>";
      "      let t.11 : int = mul@int r.10 r.10";
      "      in (t.11)";
      "    | Square (w.12, h.13) =>";
      "      let t.14 : int = mul@int w.12 h.13";
      "      in (t.14)";
      "    | Empty =>";
      "      in (0:int)";
      "  in (t.15)";
    ]

let lists () =
  check_listing ~call:"f 1"
    "fun f (x : int) = case [x, x + 1] of [a, b] => a + b | a :: _ => a \
     | [] => 0\n"
    [
      "datatype list.0 =";
      "  | nil";
      "  | :: of int, list.0";
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (1:int)";
      "  in (t.2)";
      "fun f.1 (x.3 : int) : (int) =";
      "  let t.4 : int = add@int x.3 1:int";
      "  let list.5 : list.0 = :: (t.4, nil)";
      "  let list.6 : list.0 = :: (x.3, list.5)";
      "  let t.11 : int = match (list.6)";
      "    | :: (a.7, :: (b.8, nil)) =>";
      "      let t.9 : int = add@int a.7 b.8";
      "      in (t.9)";
      "    | :: (a.10, _) =>";
      "      in (a.10)";
      "    | nil =>";
      "      in (0:int)";
      "  in (t.11)";
    ]

let clauses () =
  check_listing ~call:"fact 5"
    "fun fact (0 : int) = 1 | fact n = n * fact (n - 1)\n"
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call fact.1 (5:int)";
      "  in (t.2)";
      "fun fact.1 (arg.3 : int) : (int) =";
      "  let t.8 : int = match (arg.3)";
      "    | 0:int =>";
      "      in (1:int)";
      "    | n.4 =>";
      "      let t.5 : int = sub@int n.4 1:int";
      "      let t.6 : int = call fact.1 (t.5)";
      "      let t.7 : int = mul@int n.4 t.6";
      "      in (t.7)";
      "  in (t.8)";
    ]

(* A nested function takes the enclosing variables it uses, and those of
   the nested functions it calls; a function nested in it the ones it
   passes on. *)
let nested_functions () =
  check_listing ~call:"f (1, 2)"
    "fun f (x : int, y : int) =\n\
    \  let fun g (z : int) = z + x\n\
    \      fun h (w : int) = let fun k () = g w in k () + y end\n\
    \  in h y end\n"
    [
      "fun main.0 () : (int) =";
      "  let t.5 : int = call f.1 (1:int, 2:int)";
      "  in (t.5)";
      "fun f.1 (x.6 : int, y.7 : int) : (int) =";
      "  let t.8 : int = call h.2 (y.7, x.6, y.7)";
      "  in (t.8)";
      "fun h.2 (w.11 : int, x.9 : int, y.10 : int) : (int) =";
      "  let t.12 : int = call k.3 (x.9, w.11)";
      "  let t.13 : int = add@int t.12 y.10";
      "  in (t.13)";
      "fun k.3 (x.14 : int, w.15 : int) : (int) =";
      "  let t.16 : int = call g.4 (w.15, x.14)";
      "  in (t.16)";
      "fun g.4 (z.18 : int, x.17 : int) : (int) =";
      "  let t.19 : int = add@int z.18 x.17";
      "  in (t.19)";
    ]

let while_loop () =
  check_listing ~call:"f (1, true)"
    "fun f (x : int, b : bool) = (while b andalso x < 0 do (); x)\n"
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (1:int, true)";
      "  in (t.2)";
      "fun f.1 (x.3 : int, b.4 : bool) : (int) =";
      "  let () = call while.7 (x.3, b.4)";
      "  in (x.3)";
      "fun while.7 (x.5 : int, b.6 : bool) : () =";
      "  let t.9 : bool = match (b.6)";
      "    | true =>";
      "      let t.8 : bool = lt@int x.5 0:int";
      "      in (t.8)";
      "    | false =>";
      "      in (false)";
      "  let () = match (t.9)";
      "    | true =>";
      "      let () = call while.7 (x.5, b.6)";
      "      in ()";
      "    | false =>";
      "      in ()";
      "  in ()";
    ]

(* A top-level value enters as constants; a use builds nothing. *)
let top_level_values () =
  check_listing ~call:"f 1"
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
      "fun main.0 () : (t.0, int, list.1, option.2) =";
      "  let t.2 : t.0, t.3 : int, t.4 : list.1, t.5 : option.2 = call \
       f.1 (1:int)";
      "  in (t.2, t.3, t.4, t.5)";
      "fun f.1 (n.6 : int) : (t.0, int, list.1, option.2) =";
      "  let t.7 : int = add@int 42:int n.6";
      "  in (A (3:int, true), t.7, :: (B, nil), SOME (#\"c\"))";
    ]

let instances () =
  check_listing ~call:"go 1"
    "fun pair x = (x, x)\n\
     fun go (a : int) = (pair a, pair (a, true))\n"
    [
      "fun main.0 () : (int, int, int, bool, int, bool) =";
      "  let t.4 : int, t.5 : int, t.6 : int, t.7 : bool, t.8 : int, t.9 \
       : bool = call go.1 (1:int)";
      "  in (t.4, t.5, t.6, t.7, t.8, t.9)";
      "fun go.1 (a.10 : int) : (int, int, int, bool, int, bool) =";
      "  let t.11 : int, t.12 : int = call pair.2 (a.10)";
      "  let t.13 : int, t.14 : bool, t.15 : int, t.16 : bool = call \
       pair.3 (a.10, true)";
      "  in (t.11, t.12, t.13, t.14, t.15, t.16)";
      "fun pair.2 (x.17 : int) : (int, int) =";
      "  in (x.17, x.17)";
      "fun pair.3 (x.18 : int, x.19 : bool) : (int, bool, int, bool) =";
      "  in (x.18, x.19, x.18, x.19)";
    ]

(* Refusals *)

let over_words_nested =
  "fun f (a : i64, b : i64, c : i64, d : i64, e : i64) =\n\
  \  let fun g (x : i64, y : i64) = a + b + c + d + e + x + y in g (a, b) end\n"

let capture_words () =
  check_refusal ~call:"f (1, 2, 3, 4, 5)" over_words_nested ~line:2 ~column:11
    "g uses a (2 words), b (2 words), c (2 words), d (2 words), e (2 words) \
     of enclosing functions, which with its own 4 words are 14 argument \
     words, more than the 12 a call passes, counting a datatype that carries \
     values as 4 words; use fewer of them, group them in a datatype, or \
     write g as a val-bound fn, which holds them in a closure";
  accepted ~call:"f (1, 2, 3, 4)"
    "fun f (a : i64, b : i64, c : i64, d : i64) =\n\
    \  let fun g (x : i64, y : i64) = a + b + c + d + x + y in g (a, b) end\n";
  check_refusal ~call:"f (U, U, T 1, true)"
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
  accepted ~call:"f (1, 2, 3, 4, X, Y, X, Y)"
    "datatype e = X | Y\n\
     fun f (a : i64, b : i64, c : i64, d : i64, p : e, q : e, r : e, s : e) =\n\
    \  let fun g () = (a, b, c, d, p, q, r, s) in g () end\n"

let while_words () =
  check_refusal ~call:"f (1, 2, 3, 4, 5, 6, 7)"
    "fun f (a : i64, b : i64, c : i64, d : i64, e : i64, g : i64, h : i64) =\n\
    \  (while a + b + c + d + e + g + h < 0 do (); 0)\n"
    ~line:2 ~column:4
    "this while loop uses a (2 words), b (2 words), c (2 words), d (2 words), \
     e (2 words), g (2 words) and 1 more of the function it is in, which its \
     loop function takes as 14 argument words, more than the 12 a call \
     passes, counting a datatype that carries values as 4 words; use fewer \
     of them or group them in a datatype";
  accepted ~call:"f (1, 2, 3, 4, 5, 6)"
    "fun f (a : i64, b : i64, c : i64, d : i64, e : i64, g : i64) =\n\
    \  (while a + b + c + d + e + g < 0 do (); 0)\n"

let hidden_value () =
  check_refusal ~call:"f 1"
    "local val h = 5 in fun f (x : int) = x + h end\n"
    ~line:1 ~column:42
    "a value of the hidden part of a top-level local is not compiled yet"

(* Lowering states its fact about each primitive: those it has no
   instructions for yet are refused, by name. *)
let primitive_not_compiled () =
  check_refusal ~call:"f 1" "fun f (x : int) = ~ x\n" ~line:1 ~column:19
    "`~` is not compiled yet"

(* [t<n>] pairs [t<n-1>] with itself: n evaluation steps, a tree of
   2^(n+1) - 1 constants where a function uses it. *)
let shared_chain n =
  String.concat ""
    ("datatype t = L | N of t * t\nval t0 = L\n"
    :: List.init n (fun i ->
           Printf.sprintf "val t%d = N (t%d, t%d)\n" (i + 1) i i))
  ^ Printf.sprintf "fun f (x : int) = (t%d, x)\n" n

let constant_too_large () =
  accepted ~call:"f 1" (shared_chain 15);
  check_refusal ~call:"f 1" (shared_chain 16) ~line:19 ~column:20
    "this top-level value unfolds into more than 65536 constants where it \
     is used; a value that large, or one that shares its parts, is not \
     compiled yet"

(* Constructs the generator does not write, each accepted by Core_check;
   their results are checked only once M4.8 runs them (tracker
   lowering_differential_check). *)
let more_constructs () =
  List.iter
    (fun (call, text) -> accepted ~call text)
    [
      ( "f 1",
        "datatype b = Box of int * bool\n\
         fun f (x : int) = let val Box (a, c) = Box (x, true) in (a, c) end\n"
      );
      ( "f 1",
        "fun f (x : int) =\n\
        \  let fun g (n : int) = if n = 0 then x else h (n - 1)\n\
        \      and h (n : int) = g n\n\
        \  in g 3 end\n" );
      ( "f (1, false)",
        "fun f (x : int, b : bool) =\n\
        \  let fun g (y : int) = (while b do (while b do (); ()); y + x)\n\
        \  in (while b do let fun k () = g x in (k (); ()) end; g 1) end\n" );
      ( "f (0, 1)",
        "fun add (x : int) (y : int) = x + y\n\
         fun f (z as (a, _) : int * int) =\n\
        \  case z of p as (0, _) => add a (#2 p) | _ => add 1 2\n" );
      ( "go 1",
        "fun twice x = let fun both () = (x, x) in both () end\n\
         fun go (a : int) = (twice a, twice true)\n" );
      ( "f 1",
        "val big = (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12)\n\
         fun f (n : int) = #10 big + #2 big + n\n" );
      (* A nested function no one calls uses a polymorphic value: no
         capture for the code that holds it. *)
      ( "f 1",
        "fun f (k : int) = let val e = []\n\
        \  fun g (x : int) = let fun h (y : int) = y :: e in x end\n\
        \  in (g k, 1 :: e) end\n" );
      ( "f 1",
        "fun f (k : int) = let val e = [] in\n\
        \  (while false do let fun h (y : int) = y :: e in () end; k) end\n" );
    ]

(* Polymorphic local values: each built once for each instance its uses
   make, in the order made, and a use reads its own; none for a value no
   use reads. *)
let polymorphic_values () =
  check_listing ~call:"f 1"
    "datatype 'a box = Box of 'a\n\
     fun f (x : int) =\n\
    \  let val b = Box [] val n = NONE val unused = Box []\n\
    \  in (x :: (case b of Box l => l), case b of Box l => true :: l,\n\
    \      case n of NONE => x | SOME y => y) end\n"
    [
      "datatype list.0 =";
      "  | nil";
      "  | :: of int, list.0";
      "datatype list.1 =";
      "  | nil";
      "  | :: of bool, list.1";
      "datatype box.2 =";
      "  | Box of list.0";
      "datatype box.3 =";
      "  | Box of list.1";
      "datatype option.4 =";
      "  | NONE";
      "  | SOME of int";
      "fun main.0 () : (list.0, list.1, int) =";
      "  let t.2 : list.0, t.3 : list.1, t.4 : int = call f.1 (1:int)";
      "  in (t.2, t.3, t.4)";
      "fun f.1 (x.5 : int) : (list.0, list.1, int) =";
      "  let b.6 : box.2 = Box (nil)";
      "  let b.7 : box.3 = Box (nil)";
      "  let t.9 : list.0 = match (b.6)";
      "    | Box (l.8) =>";
      "      in (l.8)";
      "  let t.10 : list.0 = :: (x.5, t.9)";
      "  let t.13 : list.1 = match (b.7)";
      "    | Box (l.11) =>";
      "      let t.12 : list.1 = :: (true, l.11)";
      "      in (t.12)";
      "  let t.15 : int = match (NONE)";
      "    | NONE =>";
      "      in (x.5)";
      "    | SOME (y.14) =>";
      "      in (y.14)";
      "  in (t.10, t.13, t.15)";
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
    | Decide { joins; _ } ->
        List.fold_left
          (fun sum (join : Core_ir.join) -> sum + in_block join.join_body)
          0 joins
    | Operation _ | Call _ -> 0
  in
  List.fold_left
    (fun sum (func : Core_ir.func) -> sum + in_block func.body)
    0 program.functions

(* The constructions a function's text writes, outside the functions
   nested in it: each constructor applied and each cell of a list
   expression, those of a [val]'s definition [times binding] times. *)
let rec written times (exp : Typed_tree.exp) =
  let written = written times in
  let written_dec = written_dec times in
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

and written_dec times (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.fold_left
        (fun sum (binding : Typed_tree.val_binding) ->
          sum + (times binding * written times binding.definition))
        0 bindings
  | Local { hidden; visible } ->
      List.fold_left
        (fun sum dec -> sum + written_dec times dec)
        0 (hidden @ visible)
  | Fun _ | Datatype _ | Abbreviation | Open -> 0

(* A polymorphic [val] is built once for each of its value instances. *)
let written_by mono =
  List.fold_left
    (fun sum instance ->
      let times (binding : Typed_tree.val_binding) =
        match binding.generalized with
        | [] -> 1
        | _ :: _ -> List.length (Mono.value_instances mono instance binding)
      in
      List.fold_left
        (fun sum (clause : Typed_tree.clause Ast.node) ->
          sum + written times clause.desc.clause_body)
        sum (Mono.binding instance).clauses)
    0 (Mono.functions mono)

let lowered_exn ~call text =
  match lower (checked_exn (with_main call text)) with
  | Ok lowered -> lowered
  | Error message -> Alcotest.fail message

(* Four constructions written (SOME, two list cells, C), none made for a
   tuple, a nullary constructor, a top-level value or a match. *)
let no_allocation_added () =
  let mono, program =
    lowered_exn ~call:"f 1"
      "datatype t = C of int * int | D\n\
       val table = [C (1, 2), D]\n\
       fun f (x : int) =\n\
      \  let val p = (x, x) val q = (SOME x, [x, x], C p, D, table)\n\
      \  in case p of (0, _) => q | _ => q end\n"
  in
  Alcotest.(check int) "constructions" 4 (constructions program);
  Alcotest.(check int) "written" 4 (written_by mono)

(* The counting test of design 8's costs for polymorphic local values:
   [s] builds its [SOME] once for each of its two instances, [n] and [e]
   build nothing, [u] has no instance, and [SOME e] is written once. *)
let value_constructions () =
  let mono, program =
    lowered_exn ~call:"f 1"
      "fun head (SOME (x :: _)) d = x | head _ d = d\n\
       fun f (k : int) =\n\
      \  let val s = SOME [] val n = NONE val e = [] val u = SOME []\n\
      \  in (head s k, head s true, head s 2, head n 3, head n false,\n\
      \      head (SOME e) 4) end\n"
  in
  Alcotest.(check int) "constructions" 3 (constructions program);
  Alcotest.(check int) "written" 3 (written_by mono)

let deterministic () =
  let text =
    "datatype t = A of int | B\n\
     fun f (x : int) = let fun g (y : int) = A (x + y) in (g 1, g 2, B) end\n"
  in
  Alcotest.(check string)
    "listing" (listing ~call:"f 1" text) (listing ~call:"f 1" text)

(* Generated programs *)

let generated_closed (generated : Program_gen.t) =
  match Infer.program ~basis:[] generated.program with
  | Error error -> QCheck2.Test.fail_report (Type_error.describe error)
  | Ok closed -> (
      match Match_check.program closed.typed with
      | Ok () -> closed
      | Error error -> QCheck2.Test.fail_report (Match_check.describe error))

(* Every generated program whose top-level values the evaluator computes
   lowers to a program Core_check accepts, the same twice, with exactly
   the constructions its source writes.  One whose evaluation faults is
   refused by the build before lowering (design 8, "Top-level values"). *)
let lowered_count = ref 0

let lowers_and_checks generated =
  let closed = generated_closed generated in
  match (Eval.program closed.typed).stopped with
  | Some _ -> true
  | None -> (
      incr lowered_count;
      let lowered () =
        match lower closed with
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
          Alcotest.test_case "polymorphic values" `Quick polymorphic_values;
        ] );
      ( "refusals",
        [
          Alcotest.test_case "captured words" `Quick capture_words;
          Alcotest.test_case "while words" `Quick while_words;
          Alcotest.test_case "constant too large" `Quick constant_too_large;
          Alcotest.test_case "more constructs" `Quick more_constructs;
          Alcotest.test_case "hidden value" `Quick hidden_value;
          Alcotest.test_case "primitive not compiled" `Quick
            primitive_not_compiled;
        ] );
      ( "counting",
        [
          Alcotest.test_case "no allocation added" `Quick no_allocation_added;
          Alcotest.test_case "value constructions" `Quick value_constructions;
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
