(* Tests of lowering (Lower): the core program of small programs, one for
   each construct, listed exactly as Core_print writes it and each
   accepted by Core_check, every listing worked out by hand from the rules of
   the core IR and of lowering; the refusals at their spans, each just past its
   bound and accepted at it; the counting test that lowering builds no value the
   program did not write; and, over the programs of the generator (Program_gen),
   that every one lowers to a program Core_check accepts, the same each time,
   with exactly the constructions its source writes; and the primitives, through
   the Basis's names of them, each lowered to the computations lowering gives
   it. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

(* A program as the elaboration stage leaves it: typed and match-checked,
   here without the Basis, so a listing shows the program's own code. *)
let checked_exn ?(basis = false) text =
  let program = parse_exn text in
  let closed =
    match
      if basis then Basis_fixture.closed program
      else Infer.program ~basis:[] program
    with
    | Ok closed -> closed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  match Match_check.closed closed with
  | Ok checked -> checked
  | Error errors ->
      Alcotest.fail
        (String.concat "\n" (List.map Match_check.describe errors))

(* [text] with the app's entry, [fun main () = call], after it: the lines
   of [text] keep their numbers. *)
let with_main call text = text ^ "fun main () = " ^ call ^ "\n"

(* The evaluator's values, written back into the typed tree. *)
let written_back (closed : Match_check.checked) =
  match Write_back.program closed with
  | Ok written -> written
  | Error stopped -> Alcotest.fail (Eval.describe_stop stopped)

(* The evaluator's values, the instances reached from the entry [main]
   and the lowered program of a closed program, or the first refusal. *)
let lower_with_names (closed : Match_check.checked) =
  let written = written_back closed in
  let names, authority = Core_name.program_names () in
  match Mono.program names written [ { qualifiers = []; name = "main" } ] with
  | Error (Entry _ as error) -> Error (Mono.describe_error error)
  | Error (Walk _ as error) ->
      Error ("monomorphization: " ^ Mono.describe_error error)
  | Ok mono -> (
      match
        Lower.program authority
          (Combinator_expansion.of_checked closed)
          mono
      with
      | Error error -> Error ("lowering: " ^ Lower.describe_error error)
      | Ok program -> Ok (names, mono, program))

let lower closed =
  Result.map (fun (_, mono, program) -> (mono, program)) (lower_with_names closed)

(* The program lowered from [closed] with its bit patterns made code. *)
let lower_bits closed =
  Result.map
    (fun (names, _, program) -> Bit_rule.program names Every_field program)
    (lower_with_names closed)

(* The listing of a program Core_check accepts. *)
let checked_listing program =
  match Core_check.check program with
  | Ok checked -> Ok (Core_print.program (Core_check.program checked))
  | Error failure ->
      Error
        (Printf.sprintf "Core_check refuses (%s: %s):\n%s"
           (Core_check.invariant_name failure.invariant)
           failure.what (Core_print.program program))

let listing ?basis ~call text =
  match lower (checked_exn ?basis (with_main call text)) with
  | Error message -> Alcotest.fail message
  | Ok (_, program) -> (
      match checked_listing program with
      | Ok listing -> listing
      | Error message -> Alcotest.fail message)

(* Marks reach the core program: [keep] used as a value is a closure of
   its marked type, the mark on its tuple spread over both leaves and
   dropped on the [int]; its code carries the same marks, or validation
   would refuse the closure. *)
let marks_in_the_core_program () =
  let text =
    listing ~call:"f 1"
      "fun keep (r : local (int ref * int)) = #2 r\n\
       fun f (x : int) = let val k = keep in k (ref x, x) end\n"
  in
  let has needle =
    let n = String.length needle and h = String.length text in
    let rec from i = i + n <= h && (String.sub text i n = needle || from (i + 1)) in
    from 0
  in
  if not (has "(local int ref * int) -> int") then
    Alcotest.failf "no marked function type in:\n%s" text

let check_listing ?basis ~call text expected =
  let actual = listing ?basis ~call text in
  (match Sys.getenv_opt "LISTINGS" with
  | Some path ->
      let out = open_out_gen [ Open_append; Open_creat ] 0o644 path in
      output_string out (actual ^ "=====\n");
      close_out out
  | None -> ());
  Alcotest.(check string) "listing" (String.concat "\n" expected ^ "\n") actual

(* Two addresses compared: the slots with each other and the generations with
   each other, in one comparison. *)
let addresses_compared () =
  check_listing ~basis:true ~call:"f ()"
    "fun other (a : int Process.pid, b) = a <> b\n\
     fun f () = other (General.unreachable (), General.unreachable ())\n"
    [
      "fun main.0 () : (bool) =";
      "  let t.3 : bool = call f.1 ()";
      "  in (t.3)";
      "fun f.1 () : (bool) =";
      "  let t.4 : u32, t.5 : u32 = fault Unreachable";
      "  let t.6 : u32, t.7 : u32 = fault Unreachable";
      "  let t.8 : bool = call other.2 (t.4, t.5, t.6, t.7)";
      "  in (t.8)";
      "fun other.2 (a.9 : u32, a.10 : u32, b.11 : u32, b.12 : u32) : (bool) =";
      "  let t.13 : u32 = xorb@u32 a.9 b.11";
      "  let t.14 : u32 = xorb@u32 a.10 b.12";
      "  let t.15 : u32 = orb@u32 t.13 t.14";
      "  let t.16 : bool = ne@u32 t.15 0:u32";
      "  in (t.16)";
    ]

(* Marks of each arrow of a curried fun: [add] used with one argument is
   the wrapper, whose closure takes the marked ref. *)
let marks_of_a_curried_fun () =
  check_listing ~call:"f 1"
    "fun add (n : int) (r : local (int ref)) = n\n\
     fun f (x : int) = let val p = add x in p (ref x) end\n"
    [
      "fun main.0 () : (int) =";
      "  let t.3 : int = call f.1 (1:int)";
      "  in (t.3)";
      "fun f.1 (x.4 : int) : (int) =";
      "  let p.9 : (local int ref -> int) = fn add.8 (x.4)";
      "  let t.10 : int ref = ref (x.4)";
      "  let t.11 : int = call value p.9 (t.10)";
      "  in (t.11)";
      "fun add.8 (arg.5 : int ref, arg.6 : int) : (int) =";
      "  let add.7 : int = call add.2 (arg.6, arg.5)";
      "  in (add.7)";
      "fun add.2 (n.12 : int, r.13 : int ref) : (int) =";
      "  in (n.12)";
    ]

(* A val rec member is known code with the marks of its fn's type. *)
let marks_of_a_val_rec_member () =
  check_listing ~call:"f 1"
    "val rec get = fn (r : local (int ref)) => 0\n\
     fun f (x : int) = let val k = get in k (ref x) end\n"
    [
      "fun main.0 () : (int) =";
      "  let t.3 : int = call f.1 (1:int)";
      "  in (t.3)";
      "fun f.1 (x.4 : int) : (int) =";
      "  let t.9 : int ref = ref (x.4)";
      "  let t.10 : int = call value object 0:(local int ref -> int) (t.9)";
      "  in (t.10)";
      "fun get.7 (arg.5 : int ref) : (int) =";
      "  let get.6 : int = call get.2 (arg.5)";
      "  in (get.6)";
      "fun get.2 (r.11 : int ref) : (int) =";
      "  in (0:int)";
    ]

(* A mark written on an enumeration, which holds no reference, is
   dropped from the closure's type. *)
let marks_dropped_on_an_enumeration () =
  check_listing ~call:"f 1"
    "datatype color = Red | Green\n\
     fun pick (c : local color) = c\n\
     fun f (x : int) = let val p = pick in p Red end\n"
    [
      "datatype color.0 =";
      "  | Red";
      "  | Green";
      "fun main.0 () : (color.0) =";
      "  let t.3 : color.0 = call f.1 (1:int)";
      "  in (t.3)";
      "fun f.1 (x.4 : int) : (color.0) =";
      "  let t.9 : color.0 = call value object 0:(color.0 -> color.0) (Red)";
      "  in (t.9)";
      "fun pick.7 (arg.5 : color.0) : (color.0) =";
      "  let pick.6 : color.0 = call pick.2 (arg.5)";
      "  in (pick.6)";
      "fun pick.2 (c.10 : color.0) : (color.0) =";
      "  in (c.10)";
    ]

(* The verdict on the limits of a call (Call_limits) of [program],
   lowered from [mono], which Core_check must accept. *)
let call_limits mono program =
  match Core_check.check program with
  | Error failure -> Alcotest.fail failure.what
  | Ok checked -> Call_limits.check (Mono.layout mono) checked

(* The refusal of a walk of monomorphization, of lowering, or of the
   verdict on the limits of a call that follows it, as its message and
   span. *)
let refusal ?basis ~call text =
  let closed = checked_exn ?basis (with_main call text) in
  let written = written_back closed in
  let names, authority = Core_name.program_names () in
  match Mono.program names written [ { qualifiers = []; name = "main" } ] with
  | Error (Walk walk as error) -> (Mono.describe_error error, walk.span)
  | Error (Entry _ as error) -> Alcotest.fail (Mono.describe_error error)
  | Ok mono -> (
      match Lower.program authority
          (Combinator_expansion.of_checked closed)
          mono with
      | Error error -> (Lower.describe_error error, error.span)
      | Ok program -> (
          match call_limits mono program with
          | Ok () -> Alcotest.fail ("accepted:\n" ^ Core_print.program program)
          | Error error -> (Call_limits.describe_error error, error.span)))

(* A refusal's message and the line and column its span starts at. *)
let check_refusal ?basis ~call text ~line ~column expected =
  let message, (span : Span.t) = refusal ?basis ~call text in
  Alcotest.(check string) "message" expected message;
  Alcotest.(check (pair int int))
    "start" (line, column)
    (span.start.line, span.start.column)

(* [text] lowers, Core_check accepts it, and so does the verdict on the
   limits of a call. *)
let accepted ?basis ~call text =
  match lower (checked_exn ?basis (with_main call text)) with
  | Error message -> Alcotest.fail message
  | Ok (mono, program) -> (
      match call_limits mono program with
      | Ok () -> ()
      | Error error -> Alcotest.fail (Call_limits.describe_error error))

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
      "  in (A (3:int, true), t.7, object 0:list.1, SOME (#\"c\"))";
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
  \  let fun g (x : i64, y : i64) = a + b + c + d + e + x + y\n\
  \  in g (a, b) + g (b, a) end\n"

(* The limits of a call, counted in the words of layout: each
   at the bound and one past it.  A function refused is entered from two
   places that continue differently, so it has no one continuation. *)
let capture_words () =
  check_refusal ~call:"f (1, 2, 3, 4, 5)" over_words_nested ~line:2 ~column:11
    "g uses a (2 words), b (2 words), c (2 words), d (2 words), e (2 words) \
     of enclosing functions, which with its own 4 words are 14 argument \
     words, more than the 12 a call passes; use fewer of them, group them in \
     a datatype, call g from one place, or write g as a val-bound fn, which holds them in a closure";
  accepted ~call:"f (1, 2, 3, 4)"
    "fun f (a : i64, b : i64, c : i64, d : i64) =\n\
    \  let fun g (x : i64, y : i64) = a + b + c + d + x + y in g (a, b) end\n";
  (* A tag and one word each: 7 words, which counting a datatype as four
     words refused. *)
  accepted ~call:"f (U, U, T 1, true)"
    "datatype t = T of int | U\n\
     fun f (a : t, b : t, c : t, d : bool) =\n\
    \  let fun g () = (a, b, c, d) in g () end\n";
  (* A tag and two words each: 12 at the bound, 13 past it. *)
  accepted ~call:"f (U, U, U, U)"
    "datatype t = T of int * int | U\n\
     fun f (a : t, b : t, c : t, d : t) =\n\
    \  let fun g () = (a, b, c, d) in g () end\n";
  check_refusal ~call:"f (U, U, U, U)"
    "datatype t = T of int * int | U\n\
     fun f (a : t, b : t, c : t, d : t) =\n\
    \  let val e = 1 < 2\n\
    \      fun g () = if e then (a, b, c, d) else (d, c, b, a)\n\
    \  in (g (); g ()) end\n"
    ~line:4 ~column:11
    "g uses a (3 words), b (3 words), c (3 words), d (3 words), e (1 word) \
     of enclosing functions, which with its own 0 words are 13 argument \
     words, more than the 12 a call passes; use fewer of them, group them in \
     a datatype, call g from one place, or write g as a val-bound fn, which holds them in a closure";
  (* A nested flat datatype brings its tag: [u32 option option] is three
     words, so four of them are 12. *)
  accepted ~call:"f (NONE, NONE, NONE, NONE)"
    "fun f (a : u32 option option, b : u32 option option, c : u32 option \
     option, d : u32 option option) =\n\
    \  let fun g () = (a, b, c, d) in g () end\n";
  (* An enumeration is one word: 8 + 4 is at the bound. *)
  accepted ~call:"f (1, 2, 3, 4, X, Y, X, Y)"
    "datatype e = X | Y\n\
     fun f (a : i64, b : i64, c : i64, d : i64, p : e, q : e, r : e, s : e) =\n\
    \  let fun g () = (a, b, c, d, p, q, r, s) in g () end\n";
  (* A recursive datatype is one reference. *)
  accepted ~call:"f (1, 2, 3, 4, 5, [])"
    "fun f (a : i64, b : i64, c : i64, d : i64, e : int, l : int list) =\n\
    \  let fun g () = (a, b, c, d, e, l) in g () end\n"

(* Mono marks the instances of the Basis [option]: [int list option] is
   one nullable reference, a datatype of the same shape a tag and a
   reference.  And a cycle entered at an [option] is laid out. *)
let option_words () =
  accepted ~call:"f (1, 2, 3, 4, 5)"
    "fun f (a : i64, b : i64, c : i64, d : i64, e : int) =\n\
    \  let val p : int list option = NONE\n\
    \      val q : int list option = NONE\n\
    \      fun g () =\n\
    \        if e = 0 then (case p of NONE => a | SOME _ => b)\n\
    \        else (case q of NONE => c | SOME _ => d)\n\
    \  in g () end\n";
  check_refusal ~call:"f (1, 2, 3, 4, 5)"
    "datatype 'a opt = N | S of 'a\n\
     fun f (a : i64, b : i64, c : i64, d : i64, e : int) =\n\
    \  let val p : int list opt = N\n\
    \      val q : int list opt = N\n\
    \      fun g () =\n\
    \        if e = 0 then (case p of N => a | S _ => b)\n\
    \        else (case q of N => c | S _ => d)\n\
    \  in g () + g () end\n"
    ~line:5 ~column:11
    "g uses a (2 words), b (2 words), c (2 words), d (2 words), e (1 word), \
     p (2 words) and 1 more of enclosing functions, which with its own 0 \
     words are 13 argument words, more than the 12 a call passes; use fewer \
     of them, group them in a datatype, call g from one place, or write g as a val-bound fn, which \
     holds them in a closure";
  (* Closure code takes its captures from its closure, not from a call:
     the code of [k], over 14 captured words and its own 2, and the code of
     the [fn] of the last argument of [add6], which holds the five before
     it and the captured [a], are never refused for them. *)
  accepted ~call:"f 1"
    "fun f (a : i64) =\n\
    \  let val b = a + 1\n\
    \      val c = b + 1\n\
    \      val d = c + 1\n\
    \      val e = d + 1\n\
    \      val g = e + 1\n\
    \      val h = g + 1\n\
    \      val k = fn (x : i64) => a + b + c + d + e + g + h + x\n\
    \  in k 1 + k 2 end\n";
  accepted ~call:"f 1"
    "fun f (a : i64) =\n\
    \  let fun add6 (p : i64) (q : i64) (r : i64) (s : i64) (t : i64) (u : i64) =\n\
    \        a + p + q + r + s + t + u\n\
    \      val k = add6 1\n\
    \  in k 2 3 4 5 6 end\n";
  accepted ~call:"f V"
    "datatype t = T of t option option\n\
     datatype w = W of t option | V\n\
     fun f (x : w) = 0\n"

let own_words
 () =
  accepted ~call:"f (1, 2, 3, 4, 5, 6)"
    "fun f (a : i64, b : i64, c : i64, d : i64, e : i64, g : i64) = a\n";
  check_refusal ~call:"(f (1, 2, 3, 4, 5, 6, 7); f (7, 6, 5, 4, 3, 2, 1))"
    "fun f (a : i64, b : i64, c : i64, d : i64, e : i64, g : i64, h : int) = \
     a\n"
    ~line:1 ~column:5
    "f takes 13 argument words, more than the 12 a call passes; pass some of \
     them in a datatype";
  accepted ~call:"#1 (f 1)" "fun f (x : i64) = (x, x, x, x, x, x)\n";
  check_refusal ~call:"#1 (f 1) + #1 (f 2)"
    "fun f (x : i64) = (x, x, x, x, x, x, 0)\n"
    ~line:1 ~column:5
    "f returns 13 result words, more than the 12 a call returns; return some \
     of them in a datatype"

let thirteen = "int * int * int * int * int * int * int * int * int * int * int * int * int"
let twelve = "int * int * int * int * int * int * int * int * int * int * int * int"
let thirteen_values = "(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12)"

(* A call through a function value whose type is over the limits of a
   call is not refused: no value of that type exists, so the call never
   runs ([dead_value_call]).  A function of that type is still refused at
   its declaration, with the refusal of [own_words], here a fun used as a
   value, at the use whose closure code takes the type's words. *)
let value_call_words () =
  accepted ~call:"f NONE"
    ("fun f (opt : (" ^ thirteen ^ " -> int) option) =\n\
     \  case opt of NONE => 0 | SOME g => g " ^ thirteen_values ^ "\n");
  accepted ~call:"f NONE"
    ("fun f (opt : (unit -> " ^ thirteen ^ ") option) =\n\
     \  case opt of NONE => 0 | SOME g => #1 (g ())\n");
  accepted ~call:"f NONE"
    ("fun f (opt : (" ^ twelve ^ " -> " ^ twelve ^ ") option) =\n\
     \  case opt of NONE => 0 | SOME g => #1 (g (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11))\n");
  check_refusal ~call:"f (SOME g)"
    ("fun g (a : int, b : int, c : int, d : int, e : int, h : int, i : int, \
      j : int, k : int, l : int, m : int, n : int, p : int) = a\n\
      fun f (opt : (" ^ thirteen ^ " -> int) option) =\n\
     \  case opt of NONE => 0 | SOME g => g " ^ thirteen_values ^ "\n")
    ~line:4 ~column:23
    "g takes 13 argument words, more than the 12 a call passes; pass some of \
     them in a datatype"

(* A function with one continuation is never refused for its words: step
   4 builds it as blocks of the function its calls return to.  A [while]
   is one, and so is a nested function called once; the second refused
   case of [option_words] with [g] called once is accepted, and so is a
   function of 13 own words and one of 13 result words called once. *)
let one_continuation_words () =
  accepted ~call:"f (1, 2, 3, 4, 5)"
    "datatype 'a opt = N | S of 'a\n\
     fun f (a : i64, b : i64, c : i64, d : i64, e : int) =\n\
    \  let val p : int list opt = N\n\
    \      val q : int list opt = N\n\
    \      fun g () =\n\
    \        if e = 0 then (case p of N => a | S _ => b)\n\
    \        else (case q of N => c | S _ => d)\n\
    \  in g () end\n";
  accepted ~call:"f (1, 2, 3, 4, 5, 6, 7)"
    "fun f (a : i64, b : i64, c : i64, d : i64, e : i64, g : i64, h : int) = \
     a\n";
  accepted ~call:"#1 (f 1)" "fun f (x : i64) = (x, x, x, x, x, x, 0)\n"

let while_words () =
  accepted ~call:"f (1, 2, 3, 4, 5, 6)"
    "fun f (a : i64, b : i64, c : i64, d : i64, e : i64, g : i64) =\n\
    \  let val h = a + b in (while a + b + c + d + e + g + h < 0 do (); 0) \
     end\n"

(* Function values from lowering: each program lowers to a core program
   that Core_check accepts, every function in the role its uses give it
   and its listing holding the forms named, and the refusal of function
   values before the conversion to SSA then refuses it. *)
let function_values () =
  let contains text part =
    let n = String.length part in
    let rec from i =
      i + n <= String.length text && (String.sub text i n = part || from (i + 1))
    in
    from 0
  in
  let seen = ref [] in
  let roles ?basis ~call text ~forms expected =
    match lower (checked_exn ?basis (with_main call text)) with
    | Error message -> Alcotest.fail message
    | Ok (_, program) -> (
        match Core_check.check program with
        | Error failure -> Alcotest.fail failure.what
        | Ok checked -> (
            let role (func : Core_ir.func) =
              Core_name.func_text func.name
              ^
              match Core_check.role checked func.name with
              | Direct -> " direct"
              | Closure -> " closure"
            in
            seen := (expected, List.map role program.functions) :: !seen;
            let listing = Core_print.program program in
            List.iter
              (fun form ->
                if not (contains listing form) then
                  Alcotest.failf "no %S in:\n%s" form listing)
              forms))
  in
  (* A [fn] applied where it stands is called directly, with the closure it
     builds as its environment. *)
  roles ~call:"f 1" "fun f (x : int) = (fn y => y + x) 2\n"
    ~forms:[ "fn "; " with " ]
    [ "main.0 direct"; "f.1 direct"; "fn.7 closure" ];
  (* So is a placed one. *)
  roles ~call:"f 1"
    "fun f (x : int) =\n\
    \  region r limit 64 in ((fn (y : int) => y + x) at r) 2 end\n"
    ~forms:[ "fn "; " with " ]
    [ "main.0 direct"; "f.1 direct"; "fn.8 closure" ];
  (* A known binding of a [fn] is called directly, with the binding as its
     environment. *)
  roles ~call:"f 1" "fun f (x : int) = let val g = fn y => y + x in g 2 end\n"
    ~forms:[ "fn "; " with " ]
    [ "main.0 direct"; "f.1 direct"; "g.7 closure" ];
  (* A function value passed as an argument is called through.  Its [fn]
     captures nothing, so it is the program's constant closure of its
     code, built by no [fn]. *)
  roles ~call:"f 1"
    "fun app (h : int -> int, x : int) = h x\n\
     fun f (x : int) = app (fn y => y * 2, x)\n"
    ~forms:[ "object 0:(int -> int)"; "call value " ]
    [ "main.0 direct"; "f.1 direct"; "fn.7 closure"; "app.2 direct" ];
  (* The arguments past a known function's arity apply the value it
     answers. *)
  roles ~call:"f 1"
    "fun add (x : int) = fn y => x + y\nfun f (x : int) = add x 2\n"
    ~forms:[ "fn "; "call value " ]
    [ "main.0 direct"; "f.1 direct"; "add.2 direct"; "fn.11 closure" ];
  (* A [fn] inside a [fn] captures what the outer one captured. *)
  roles ~call:"f 1"
    "fun f (x : int) = ((fn a => fn (b : int) => a + b + x) 1) 2\n"
    ~forms:[ "fn "; "call value " ]
    [ "main.0 direct"; "f.1 direct"; "fn.11 closure"; "fn.13 closure" ];
  (* The value a primitive answers, applied further, is called through. *)
  roles ~basis:true ~call:"f 1"
    "fun f (x : int) = let val r = ref (fn y => y + x) in (!r) 3 end\n"
    ~forms:[ "fn "; "call value " ]
    [ "main.0 direct"; "f.1 direct"; "fn.7 closure" ];
  (* A [fun] used both ways is two functions: the function, direct code its
     call enters, and the code of the [fn] of its use as a value, which
     calls it.  That [fn] captures nothing, so the value is the program's
     constant closure of its code. *)
  roles ~call:"f 1"
    "fun inc (x : int) = x + 1\n\
     fun app (h : int -> int, x : int) = h x\n\
     fun f (x : int) = app (inc, inc x)\n"
    ~forms:
      [ "call inc.3 (arg.6)"; "call inc.3 (x.5)";
        "call app.2 (object 0:(int -> int), t.10)" ]
    [ "main.0 direct"; "f.1 direct"; "inc.8 closure"; "app.2 direct";
      "inc.3 direct" ];
  (* A partial application builds one closure over the argument given, of
     the [fn] of the missing one; bound by [val] to no [fn], it is called
     through its value. *)
  roles ~call:"f 1"
    "fun add (x : int) (y : int) = x + y\n\
     fun f (x : int) = let val g = add x in g 2 end\n"
    ~forms:
      [ "fn add.8 (x.4)"; "call value g.9 (2:int)";
        "call add.2 (arg.6, arg.5)" ]
    [ "main.0 direct"; "f.1 direct"; "add.8 closure"; "add.2 direct" ];
  (* A type constraint ends an application: [add x] builds the closure,
     which is applied to [2]. *)
  roles ~call:"f 1"
    "fun add (x : int) (y : int) = x + y\n\
     fun f (x : int) = (add x : int -> int) 2\n"
    ~forms:
      [ "fn add.8 (x.4)"; "call value t.9 (2:int)";
        "call add.2 (arg.6, arg.5)" ]
    [ "main.0 direct"; "f.1 direct"; "add.8 closure"; "add.2 direct" ];
  (* Of three arguments, one given: the code of the second argument's [fn]
     builds the closure of the third's over both, which calls the
     function. *)
  roles ~call:"f 1"
    "fun add3 (x : int) (y : int) (z : int) = x + y + z\n\
     fun f (x : int) = let val g = add3 x in g 2 3 end\n"
    ~forms:
      [ "fn add3.13 (x.4)"; "call value g.14 (2:int)";
        "fn add3.11 (arg.6, arg.5)"; "call add3.2 (arg.8, arg.9, arg.7)";
        "call value t.15 (3:int)" ]
    [ "main.0 direct"; "f.1 direct"; "add3.11 closure"; "add3.13 closure";
      "add3.2 direct" ];
  (* A member of a recursive group used as a value, with the variable of
     the enclosing function it captures, through its value wrapper, and
     called directly by its sibling and by [f]. *)
  roles ~call:"f 1"
    "fun app (h : int -> bool, x : int) = h x\n\
     fun f (x : int) =\n\
    \  let fun even (n : int) = if n = x then true else odd (n - 1)\n\
    \      and odd (n : int) = if n = x then false else even (n - 1)\n\
    \  in app (even, 3) andalso odd 2 end\n"
    ~forms:
      [ "fn even.10 (x.6)"; "call even.3 (arg.7, x.8)";
        "call odd.4 (2:int, x.6)" ]
    [ "main.0 direct"; "f.1 direct"; "even.10 closure"; "app.2 direct";
      "even.3 direct"; "odd.4 direct" ];
  (* A constructor used as a value, [SOME] and one of the program's, is
     the constant closure of the code that applies it. *)
  roles ~call:"f 1"
    "datatype t = T of int | U\n\
     fun app (h : int -> int option, k : int -> t, x : int) = (h x, k x)\n\
     fun f (x : int) =\
     \ case app (SOME, T, x) of (SOME y, T z) => y + z | _ => 0\n"
    ~forms:
      [ "object 0:(int -> option.0), object 1:(int -> t.1)"; "SOME (arg.5)";
        "T (arg.9)" ]
    [ "main.0 direct"; "f.1 direct"; "SOME.7 closure"; "T.11 closure";
      "app.2 direct" ];
  (* A primitive used as a value is the constant closure of the code that
     applies it. *)
  roles ~basis:true ~call:"f 1"
    "fun app (h : int * int -> int, x : int) = h (x, x)\n\
     fun f (x : int) = app (op +, x)\n"
    ~forms:[ "object 0:((int * int) -> int)"; "add@int arg.5 arg.6" ]
    [ "main.0 direct"; "f.1 direct"; "t.8 closure"; "app.2 direct" ];
  (* A known binding of a [fn] that a nested function and another [fn]
     capture is called directly there too, through the capture known to
     hold it. *)
  roles ~call:"f 1"
    "fun f (x : int) =\n\
    \  let val g = fn y => y + x\n\
    \      fun h (z : int) = g z\n\
    \  in h 1 + h 2 + (fn z => g z) 3 end\n"
    ~forms:
      [ "call h.2 (1:int, g.9)"; "fn fn.16 (g.9)"; "call g.8 with g.13 (z.14)";
        "call g.8 with g.20 (z.21)" ]
    [ "main.0 direct"; "f.1 direct"; "g.8 closure"; "fn.16 closure";
      "h.2 direct" ];
  (* A captured known binding reaches [h] from several sites, each passing
     another closure of [g]'s code: [k]'s two calls through its own known
     capture, and the code of [h]'s use as a value.  [e] has two instances,
     each with its own code of [g], its own [h] and [k]; every site agrees
     on the code within an instance, so [h] calls [g] directly in both and
     Core_check accepts every site. *)
  roles ~call:"f 1"
    "fun app (h : int -> int, x : int) = h x\n\
     fun e v (x : int) =\n\
    \  let val g = fn y => y + x\n\
    \      fun h (z : int) = g z\n\
    \      fun k (z : int) = h z + h (z + 1)\n\
    \  in app (h, k 1) end\n\
     fun f (x : int) = e 1 x + e true x\n"
    ~forms:
      [
        "call k.6 (1:int, g.20)"; "fn h.24 (g.20)"; "call h.5 (arg.21, g.22)";
        "call g.19 with g.45 (z.46)"; "call h.5 (t.51, g.48)";
        "call g.33 with g.54 (z.55)"; "call h.7 (t.60, g.57)";
      ]
    [
      "main.0 direct"; "f.1 direct"; "e.2 direct"; "g.19 closure";
      "h.24 closure"; "e.3 direct"; "g.33 closure"; "h.38 closure";
      "app.4 direct"; "h.5 direct";
      "k.6 direct"; "h.7 direct"; "k.8 direct";
    ];
  (* The closure of a partial application of a nested function holds the
     variables it captures, then the arguments given, in the order they
     were bound; its code passes the function's own arguments, then the
     captured ones. *)
  roles ~call:"f 1"
    "fun f (x : int) =\n\
    \  let fun add (y : int) (z : int) = x + y + z\n\
    \      val g = add 1\n\
    \  in g 2 end\n"
    ~forms:
      [
        "fn add.9 (x.4, 1:int)";
        "fun add.9 (arg.5 : int, x.7 : int, arg.6 : int)";
        "call add.2 (arg.6, arg.5, x.7)";
      ]
    [ "main.0 direct"; "f.1 direct"; "add.9 closure"; "add.2 direct" ];
  (* A nested function calling itself passes its capture on: the capture is
     still known, and its call through it direct. *)
  roles ~call:"f 1"
    "fun f (x : int) =\n\
    \  let val g = fn y => y + x\n\
    \      fun h (z : int) = if z = 0 then g z else h (z - 1)\n\
    \  in h 3 end\n"
    ~forms:
      [ "call h.2 (3:int, g.9)"; "call g.8 with g.11 (z.12)";
        "call h.2 (t.14, g.11)" ]
    [ "main.0 direct"; "f.1 direct"; "g.8 closure"; "h.2 direct" ];
  (* A polymorphic local [val] is lowered at each of its value instances,
     each with its own code of [k] and its own instance of the nested [g]:
     each [g] has one site, which passes a closure of one code, so its
     capture of [k] is known and its call through it is direct. *)
  roles ~call:"f 1"
    "fun f (n : int) =\n\
    \  let val p = fn z => let val k = fn (x : int) => x + n\n\
    \                          fun g (y : int) = k y\n\
    \                      in (g 1; z) end\n\
    \  in (p 1; p true; 0) end\n"
    ~forms:
      [
        "fn k.11 (n.6)"; "fn k.21 (n.16)"; "call k.11 with k.28 (y.29)";
        "call k.21 with k.31 (y.32)";
      ]
    [
      "main.0 direct"; "f.1 direct"; "k.11 closure"; "p.14 closure";
      "k.21 closure"; "p.24 closure"; "g.2 direct"; "g.3 direct";
    ];
  (* The same with [k] a partial application, a closure of the code of the
     [fn] of [add]'s missing argument, made at each value instance. *)
  roles ~call:"f 1"
    "fun add (x : int) (y : int) = x + y\n\
     fun f (n : int) =\n\
    \  let val p = fn z => let val k = add n\n\
    \                          fun g (y : int) = k y\n\
    \                      in (g 1; z) end\n\
    \  in (p 1; p true; 0) end\n"
    ~forms:[]
    [
      "main.0 direct"; "f.1 direct"; "add.12 closure"; "p.15 closure";
      "add.22 closure"; "p.25 closure"; "add.2 direct"; "g.3 direct";
      "g.4 direct";
    ];
  Alcotest.(check (list (list string)))
    "roles"
    (List.rev_map fst !seen)
    (List.rev_map snd !seen)

(* Lowering's refusal of a function value in a top-level value that has
   no constant form in 0.1. *)
let keeps_values =
  "this top-level value holds a function that 0.1 cannot write as a \
   constant: a partial application, a fun declared inside a let or a \
   function, a fn that reads a binder of a let or of a function around it, \
   or a fn that a function's body made; a function in a top-level value \
   compiles only as a top-level fun, a constructor, a primitive or a fn \
   that reads no binder but top-level ones, so write a top-level fun \
   instead"

let hidden_value () =
  (* A value of a [local]'s hidden part is a constant as a visible one
     is. *)
  check_listing ~call:"f 1"
    "local val h = 5 in fun f (x : int) = x + h end\n"
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (1:int)";
      "  in (t.2)";
      "fun f.1 (x.3 : int) : (int) =";
      "  let t.4 : int = add@int x.3 5:int";
      "  in (t.4)";
    ];
  check_refusal ~call:"f 1"
    "fun add x y = x + y\nval p = (add 1, 1)\nfun f (y : int) = #2 p + y\n"
    ~line:3 ~column:22 keeps_values

(* The element bound.  No operation on an object compiles yet, so each
   program names its array or vector type at a value that [make] never
   returns. *)
let make = "fun make () = make ()\n"

let reals n = String.concat " * " (List.init n (fun _ -> "real"))

let element_refused words collection =
  Printf.sprintf
    "the element of %s is %d words, more than the 12 an element holds; \
     declare a datatype of one constructor that carries the element and \
     store its values, so each element is a one-word reference to an object"
    collection words

(* [text] lowers, and Core_check and the verdict on the limits of a call
   and on elements accept it. *)
let elements_accepted ?basis ~call text =
  match lower (checked_exn ?basis (with_main call text)) with
  | Error message -> Alcotest.fail message
  | Ok (mono, program) -> (
      match call_limits mono program with
      | Error error -> Alcotest.fail (Call_limits.describe_error error)
      | Ok () -> (
          match Core_check.check program with
          | Error failure -> Alcotest.fail failure.what
          | Ok _ -> ()))

(* Line 2 of [named_at ty] binds a value of [ty]; the call of [make]
   that defines it is the position a refusal names. *)
let binding_text ty = "fun f () = let val a : " ^ ty ^ " = "

let named_at ty = make ^ binding_text ty ^ "make () in () end\n"

let make_column ty = String.length (binding_text ty) + 1

let wide_elements () =
  let seven = "(" ^ reals 7 ^ ")" in
  let refused ty collection =
    check_refusal ~call:"f ()" (named_at ty) ~line:2 ~column:(make_column ty)
      (element_refused 14 collection)
  in
  refused (seven ^ " array") (seven ^ " array");
  refused (seven ^ " vector") (seven ^ " vector");
  (* Nested: the outer elements are one reference word each, and the
     inner array is judged through the vector and the ref. *)
  refused (seven ^ " array vector ref") (seven ^ " array");
  (* A payload is judged at its datatype's declaration. *)
  check_refusal ~call:"f ()"
    ("datatype t = T of " ^ seven ^ " vector\n" ^ named_at "t")
    ~line:1 ~column:1
    (element_refused 14 (seven ^ " vector"));
  (* Six reals are 12 words, at the bound: the verdict accepts them. *)
  elements_accepted ~call:"f ()" (named_at ("(" ^ reals 6 ^ ") vector"));
  (* A top-level vector, written as a constant object: refused at the use
     that reaches it, and accepted at six reals. *)
  let table tuple =
    "val table = Vector.fromList [" ^ tuple ^ "]\n\
     fun f () = Vector.length table\n"
  in
  check_refusal ~basis:true ~call:"f ()"
    (table "(1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0)")
    ~line:2 ~column:26
    (element_refused 14 (seven ^ " vector"));
  elements_accepted ~basis:true ~call:"f ()" (table "(1.0, 2.0, 3.0, 4.0, 5.0, 6.0)")

(* Layout.shapes refuses a ref whose cell exceeds the limit of a shape
   with a reference bitmap, 256 payload words: 128
   reals are 256 words and accepted, 129 are 258.  The refusal names the
   ref type where the program names it, there or in an object type
   holding it. *)
let ref_cell_too_large () =
  let ty count = "(" ^ reals count ^ ") ref" in
  let shapes ty =
    match lower (checked_exn (with_main "f ()" (named_at ty))) with
    | Error message -> Alcotest.fail message
    | Ok (mono, program) ->
        Layout.shapes (Mono.layout mono) ~messages:[] (Result.get_ok (Core_check.check program))
  in
  (match shapes (ty 128) with
  | Ok _ -> ()
  | Error _ -> Alcotest.fail "a ref of 256 words refused");
  let refused named =
    match shapes named with
    | Error too_large ->
        Alcotest.(check string)
          "message"
          ("the type " ^ ty 129
         ^ " needs a cell of 258 payload words, more than the 256 a ref's \
            cell may hold")
          (Layout.describe_too_large_object too_large);
        Alcotest.(check (pair int int))
          "start" (2, make_column named)
          (too_large.span.start.line, too_large.span.start.column)
    | Ok _ -> Alcotest.fail "a ref of 258 words accepted"
  in
  refused (ty 129);
  refused (ty 129 ^ " array")

(* Layout.shapes refuses a closure whose captures exceed the same 256
   payload words: a fn capturing 256 ints is accepted, one capturing 257
   is refused at the fn, line 4 column 8 of [captured_by_fn]'s text (the
   span starts at the [fn] keyword). *)
let closure_too_large () =
  let captured_by_fn count =
    let names = List.init count (Printf.sprintf "a%d") in
    let vals = List.map (fun n -> "val " ^ n ^ " = x + 1") names in
    "fun app (f : unit -> int) = f ()\n\
     fun f (x : int) =\n\
    \  let " ^ String.concat " " vals
    ^ " in\n  app (fn () => " ^ String.concat " + " names ^ ")\n  end\n"
  in
  let shapes count =
    match lower (checked_exn (with_main "f 1" (captured_by_fn count))) with
    | Error message -> Alcotest.fail message
    | Ok (mono, program) ->
        Layout.shapes (Mono.layout mono) ~messages:[]
          (Result.get_ok (Core_check.check program))
  in
  (match shapes 256 with
  | Ok _ -> ()
  | Error _ -> Alcotest.fail "a closure of 256 words refused");
  match shapes 257 with
  | Error too_large ->
      Alcotest.(check string)
        "message"
        "this function value captures 257 words, more than the 256 a \
         closure may hold"
        (Layout.describe_too_large_object too_large);
      Alcotest.(check (pair int int))
        "start" (4, 8)
        (too_large.span.start.line, too_large.span.start.column)
  | Ok _ -> Alcotest.fail "a closure of 257 words accepted"

(* Lowering refuses a [ref] pattern, which the core program cannot
   express yet. *)
let object_operations () =
  check_refusal ~call:"f (make ())" (make ^ "fun f (ref (n : int)) = n\n")
    ~line:2 ~column:8 "a ref pattern is not compiled yet"

(* The checks, the reversals and the build of [text]'s listing, in order,
   each without the variables it defines. *)
let build_lines ~call text =
  let line_of line =
    match String.index_opt line '=' with
    | None -> None
    | Some equals ->
        let computation = String.trim (String.sub line (equals + 1) (String.length line - equals - 1)) in
        let starts prefix = String.starts_with ~prefix computation in
        if List.exists starts [ "check@"; "reverse@"; "build " ] then Some computation else None
  in
  List.filter_map line_of (String.split_on_char '\n' (listing ~basis:true ~call text))

(* A build's checks stand in source order, its reversals after all of
   them, and the build, one computation, last. *)
let build_order () =
  Alcotest.(check (list string))
    "checks, reversals, build"
    [
      "check@u8 u8 a.5"; "check@u16 u12 b.6"; "check@u8 u4 5:u8"; "check@i64 i40 d.7";
      "reverse@u64 5 bits.8";
      "build bytes of 64:int (a.5:8, b.6:12, 5:u8:4, bits.9:40)";
    ]
    (build_lines ~call:"f (0w1, 0w2, 3)"
       "fun f (a : u8, b : u16, d : i64) = Bytes.buildHeap <<a:u8, b:u12, 5:u4, d:i40le>>\n")

(* What is not compiled yet, each at what it cannot do, and a build of
   more bits than a string holds. *)
let build_refusals () =
  check_refusal ~basis:true ~call:"f 0w1"
    (Printf.sprintf
       "val words : int = 1024\nfun f (x : u8) = Bytes.buildHeap <<x:u8, _:pad(words * %d)>>\n"
       (Core_ir.string_bits_max / 1024 + 1))
    ~line:2 ~column:18
    (Printf.sprintf
       "this build makes a value of %d bits, more than the %d a `bytes` or `bits` value holds; \
        instantiation path: main.0 -> f.1 (used at test.sml:3:15)"
       (8 + (1024 * (Core_ir.string_bits_max / 1024 + 1)))
       Core_ir.string_bits_max);
  (* A source of so many fields takes a minute to type. *)
  let position : Span.position = { line = 1; column = 1 } in
  let span : Span.t = { file = Source_text.path "test.sml"; start = position; stop = position } in
  let word : unit Typed_tree.build_segment =
    {
      operand = Build_literal { negative = false; magnitude = 0L };
      field_format = Bit_integer { signed = false; width = 64; endian = Big_endian };
      static_width = Some 64;
      operand_span = span;
      field_format_span = span;
    }
  in
  let refusal fields = Mono.build_refusal span Bytes_heap (List.init fields (fun _ -> word)) in
  let longest = Core_ir.string_bits_max / 64 in
  Alcotest.(check bool) "the longest build of words" true (refusal longest = None);
  match refusal (longest + 1) with
  | None -> Alcotest.fail "a build above the limit is accepted"
  | Some (reason, span) ->
      Alcotest.(check string)
        "message"
        (Printf.sprintf
           "this build makes a value of %d bits, more than the %d a `bytes` or `bits` value holds"
           (64 * (longest + 1)) Core_ir.string_bits_max)
        (Mono.describe_error (Walk { reason; span; path = [] }))

(* [t<n>] pairs [t<n-1>] with itself: n evaluation steps, a tree of
   2^(n+1) - 1 constants where a function uses it. *)
let shared_chain n =
  String.concat ""
    ("datatype t = L | N of t * t\nval t0 = L\n"
    :: List.init n (fun i ->
           Printf.sprintf "val t%d = N (t%d, t%d)\n" (i + 1) i i))
  ^ Printf.sprintf "fun f (x : int) = (t%d, x)\n" n

let refused_text =
  "the top-level values used up to this one hold more than 65536 \
   constants, more than a program's top-level values may hold"

let constant_too_large () =
  (* A boxed datatype's values are objects written once each, so a chain
     of bindings that each pair the previous one costs one object a
     binding, and neither its paths nor its uses multiply it. *)
  accepted ~call:"f 1" (shared_chain 15);
  accepted ~call:"f 1" (shared_chain 16);
  let twice =
    String.concat ""
      ("datatype t = L | N of t * t\nval t0 = L\n"
      :: List.init 15 (fun i ->
             Printf.sprintf "val t%d = N (t%d, t%d)\n" (i + 1) i i))
    ^ "fun f (x : int) = (t15, t15, x)\n"
  in
  accepted ~call:"f 1" twice;
  (* A table makes a constant a cell: one table of 40,000 cells fits, and
     its second use references the same object; a second table of as many
     cells passes the bound, which covers all uses together, so a short
     source cannot multiply one large value by its uses.  The walk of the
     uses refuses it, before lowering writes any. *)
  let table name =
    Printf.sprintf "val %s = Vector.tabulate (40000, fn i => i)\n" name
  in
  accepted ~basis:true ~call:"f 1"
    (table "a"
    ^ "fun f (x : int) = Vector.sub (a, x) + Vector.sub (a, x + 1)\n");
  check_refusal ~basis:true ~call:"f 1"
    (table "a" ^ table "b"
    ^ "fun f (x : int) = Vector.sub (a, x) + Vector.sub (b, x)\n")
    ~line:3 ~column:51
    (refused_text
    ^ "; instantiation path: main.0 -> f.1 (used at test.sml:4:15)")

(* A float conversion is one conversion; a float's [~] and [abs] are
   its pattern's sign bit flipped or cleared by one integer operation
   between [toBits] and [fromBits]. *)
let float_primitives () =
  check_listing ~basis:true ~call:"f (1.5, 2)"
    "fun f (x : real, n : int) =\n\
    \  (~x, abs (F32.fromReal x), Real.fromInt n, Real.floor x,\n\
    \   F32.toLarge (F32.fromLargeInt (Int.toLarge n)))\n"
    [
      "fun main.0 () : (real, f32, real, int, real) =";
      "  let t.2 : real, t.3 : f32, t.4 : real, t.5 : int, t.6 : real = call \
       f.1 (0x3ff8000000000000:real, 2:int)";
      "  in (t.2, t.3, t.4, t.5, t.6)";
      "fun f.1 (x.7 : real, n.8 : int) : (real, f32, real, int, real) =";
      "  let bits.9 : u64 = bits@real>u64 x.7";
      "  let masked.10 : u64 = xorb@u64 bits.9 9223372036854775808:u64";
      "  let t.11 : real = bits@u64>real masked.10";
      "  let t.12 : f32 = convert@real>f32 x.7";
      "  let bits.13 : u32 = bits@f32>u32 t.12";
      "  let masked.14 : u32 = andb@u32 bits.13 2147483647:u32";
      "  let t.15 : f32 = bits@u32>f32 masked.14";
      "  let t.16 : real = convert@int>real n.8";
      "  let t.17 : int = floor@real>int x.7";
      "  let t.18 : i64 = convert@int>i64 n.8";
      "  let t.19 : f32 = convert@i64>f32 t.18";
      "  let t.20 : real = convert@f32>real t.19";
      "  in (t.11, t.15, t.16, t.17, t.20)";
    ]

(* Constructs the generator does not write, each accepted by Core_check;
   their results are checked only once the differential test runs them (tracker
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

(* Primitives: each through a name the program or the Basis gives it,
   lowered to the computations lowering states, at i8, u16,
   i32 and u64 among the integer types. *)

let negate_and_absolute () =
  check_listing ~call:"f (1, 0w2, 3, 0w4)"
    "fun f (a : i8, b : u16, c : int, d : u64) = (~a, ~b, abs c, ~d)\n"
    [
      "fun main.0 () : (i8, u16, int, u64) =";
      "  let t.2 : i8, t.3 : u16, t.4 : int, t.5 : u64 = call f.1 (1:i8, \
       2:u16, 3:int, 4:u64)";
      "  in (t.2, t.3, t.4, t.5)";
      "fun f.1 (a.6 : i8, b.7 : u16, c.8 : int, d.9 : u64) : (i8, u16, int, \
       u64) =";
      "  let t.10 : i8 = sub@i8 0:i8 a.6";
      "  let t.11 : u16 = sub@u16 0:u16 b.7";
      "  let negative.12 : bool = lt@int c.8 0:int";
      "  let t.14 : int = match (negative.12)";
      "    | true =>";
      "      let t.13 : int = sub@int 0:int c.8";
      "      in (t.13)";
      "    | false =>";
      "      in (c.8)";
      "  let t.15 : u64 = sub@u64 0:u64 d.9";
      "  in (t.10, t.11, t.14, t.15)";
    ]

let integer_operations () =
  check_listing ~basis:true ~call:"f (1, 2, 0w3, 0w4)"
    "fun f (a : i8, b : int, c : u16, d : u64) =\n\
    \  (I8.quot (a, a), Int.rem (b, b), U16.andb (c, c), U16.orb (c, c),\n\
    \   U16.xorb (c, c), U16.notb c, U64.shiftLeft (U64.notb d, 0w1),\n\
    \   U64.shiftRight (d, 0w1), U64.shiftRightArithmetic (d, 0w1))\n"
    [
      "fun main.0 () : (i8, int, u16, u16, u16, u16, u64, u64, u64) =";
      "  let t.2 : i8, t.3 : int, t.4 : u16, t.5 : u16, t.6 : u16, t.7 \
       : u16, t.8 : u64, t.9 : u64, t.10 : u64 = call f.1 (1:i8, \
       2:int, 3:u16, 4:u64)";
      "  in (t.2, t.3, t.4, t.5, t.6, t.7, t.8, t.9, t.10)";
      "fun f.1 (a.11 : i8, b.12 : int, c.13 : u16, d.14 : u64) : (i8, \
       int, u16, u16, u16, u16, u64, u64, u64) =";
      "  let t.15 : i8 = quot@i8 a.11 a.11";
      "  let t.16 : int = rem@int b.12 b.12";
      "  let t.17 : u16 = andb@u16 c.13 c.13";
      "  let t.18 : u16 = orb@u16 c.13 c.13";
      "  let t.19 : u16 = xorb@u16 c.13 c.13";
      "  let t.20 : u16 = xorb@u16 c.13 65535:u16";
      "  let t.21 : u64 = xorb@u64 d.14 18446744073709551615:u64";
      "  let t.22 : u64 = shl@u64 t.21 1:u32";
      "  let t.23 : u64 = shr@u64 d.14 1:u32";
      "  let t.24 : u64 = ashr@u64 d.14 1:u32";
      "  in (t.15, t.16, t.17, t.18, t.19, t.20, t.22, t.23, t.24)";
    ]

(* Each form carries the operand type typing decided (Primitive.t), so
   lowering never reads an operation's type from its operand's leaves. *)
let forms_carry_decided_types () =
  let check name (expected : Primitive_lowering.form)
      (primitive : Primitive.t) =
    Alcotest.(check bool) name true (Primitive_lowering.form primitive = expected)
  in
  check "< at char"
    Primitive_lowering.(
      Operation { operation = Infix.(Ordering Less_than); at = Core_type.Char })
    Primitive.(
      Overloaded
        (Operator (Ordering { ordering = Infix.Less_than; at = Ordered_char })));
  check "+ at u16"
    Primitive_lowering.(
      Operation
        { operation = Infix.(Arithmetic Add); at = Core_type.Integer U16 })
    Primitive.(
      Overloaded (Operator (Ring { operation = Add; at = Integer_number U16 })));
  check "= at bool"
    Primitive_lowering.(Constructor_equality Infix.Equal_to)
    Primitive.(
      Overloaded
        (Operator (Equality { equality = Infix.Equal_to; at = Equal_constructor })));
  check "= at pid"
    Primitive_lowering.(Address_equality Infix.Equal_to)
    Primitive.(
      Overloaded
        (Operator (Equality { equality = Infix.Equal_to; at = Equal_address })));
  check "<> at unit"
    Primitive_lowering.(Unit_equality Infix.Not_equal_to)
    Primitive.(
      Overloaded
        (Operator (Equality { equality = Infix.Not_equal_to; at = Equal_unit })));
  check "<= at string"
    Primitive_lowering.(Body "stringAtMost")
    Primitive.(
      Overloaded
        (Operator (Ordering { ordering = Infix.Less_or_equal; at = Ordered_string })));
  check "quot at i8"
    Primitive_lowering.(
      Integer_operation { operation = Core_ir.Quotient; at = Types.I8 })
    Primitive.(Named (Quotient I8));
  check "charToU8"
    Primitive_lowering.(
      Convert
        {
          from = Core_type.Char;
          into = Core_type.Integer U8;
          misfit = Core_ir.Fault_overflow;
        })
    Primitive.(Named Char_to_u8)

let conversions () =
  check_listing ~basis:true ~call:"f (0w1, 2, 3, #\"c\")"
    "fun f (a : u8, b : int, c : i8, e : char) =\n\
    \  (U8.toInt a, U16.fromInt b, Int.toU8 b, U8.toI8 a, I8.toI32 c,\n\
    \   I8.toU64 c, Char.fromU8 (Char.toU8 e))\n"
    [
      "datatype option.0 =";
      "  | NONE";
      "  | SOME of u8";
      "datatype option.1 =";
      "  | NONE";
      "  | SOME of i8";
      "datatype option.2 =";
      "  | NONE";
      "  | SOME of int";
      "datatype option.3 =";
      "  | NONE";
      "  | SOME of u64";
      "fun main.0 () : (int, u16, option.0, option.1, option.2, \
       option.3, char) =";
      "  let t.2 : int, t.3 : u16, t.4 : option.0, t.5 : option.1, t.6 \
       : option.2, t.7 : option.3, t.8 : char = call f.1 (1:u8, 2:int, \
       3:i8, #\"c\")";
      "  in (t.2, t.3, t.4, t.5, t.6, t.7, t.8)";
      "fun f.1 (a.9 : u8, b.10 : int, c.11 : i8, e.12 : char) : (int, \
       u16, option.0, option.1, option.2, option.3, char) =";
      "  let t.13 : int = convert@u8>int a.9";
      "  let t.14 : u16 = convert@int>u16 b.10";
      "  let fits.15 : bool = ge@int b.10 0:int";
      "  let fits.16 : bool = le@int b.10 255:int";
      "  let t.19 : option.0 = match (fits.15, fits.16)";
      "    | true, true =>";
      "      let converted.17 : u8 = convert@int>u8 b.10";
      "      let t.18 : option.0 = SOME (converted.17)";
      "      in (t.18)";
      "    | _, _ =>";
      "      in (NONE)";
      "  let fits.20 : bool = le@u8 a.9 127:u8";
      "  let t.23 : option.1 = match (fits.20)";
      "    | true =>";
      "      let converted.21 : i8 = convert@u8>i8 a.9";
      "      let t.22 : option.1 = SOME (converted.21)";
      "      in (t.22)";
      "    | _ =>";
      "      in (NONE)";
      "  let converted.24 : int = convert@i8>int c.11";
      "  let t.25 : option.2 = SOME (converted.24)";
      "  let fits.26 : bool = ge@i8 c.11 0:i8";
      "  let t.29 : option.3 = match (fits.26)";
      "    | true =>";
      "      let converted.27 : u64 = convert@i8>u64 c.11";
      "      let t.28 : option.3 = SOME (converted.27)";
      "      in (t.28)";
      "    | _ =>";
      "      in (NONE)";
      "  let t.30 : u8 = convert@char>u8 e.12";
      "  let t.31 : char = convert@u8>char t.30";
      "  in (t.13, t.14, t.19, t.23, t.25, t.29, t.31)";
    ]

(* [truncate] is one conversion that keeps the low bits, [toLarge] and a
   signed [fromLarge] one conversion each, so [truncate (toLarge x)] is
   two. *)
let large_conversions () =
  check_listing ~basis:true ~call:"f (1, 0w2, 3, 0w4)"
    "fun f (a : i8, b : u16, c : i64, d : u64) =\n\
    \  (I8.truncate (I8.toLarge a), U16.truncate (U16.toLarge b),\n\
    \   I8.fromLarge c, Int.truncate c, U8.truncate d)\n"
    [
      "fun main.0 () : (i8, u16, i8, int, u8) =";
      "  let t.2 : i8, t.3 : u16, t.4 : i8, t.5 : int, t.6 : u8 = call f.1 \
       (1:i8, 2:u16, 3:i64, 4:u64)";
      "  in (t.2, t.3, t.4, t.5, t.6)";
      "fun f.1 (a.7 : i8, b.8 : u16, c.9 : i64, d.10 : u64) : (i8, u16, i8, \
       int, u8) =";
      "  let t.11 : i64 = convert@i8>i64 a.7";
      "  let t.12 : i8 = truncate@i64>i8 t.11";
      "  let t.13 : u64 = convert@u16>u64 b.8";
      "  let t.14 : u16 = truncate@u64>u16 t.13";
      "  let t.15 : i8 = convert@i64>i8 c.9";
      "  let t.16 : int = truncate@i64>int c.9";
      "  let t.17 : u8 = truncate@u64>u8 d.10";
      "  in (t.12, t.14, t.15, t.16, t.17)";
    ]

(* The core function whose source name is [name], at any instance. *)
let core_function (program : Core_ir.program) name =
  match
    List.find_opt
      (fun (func : Core_ir.func) ->
        String.starts_with ~prefix:(name ^ ".")
          (Core_name.func_text func.name))
      program.functions
  with
  | Some func -> func
  | None -> Alcotest.failf "no function %s" name

let lowered_exn ?basis ~call text =
  match lower (checked_exn ?basis (with_main call text)) with
  | Error message -> Alcotest.fail message
  | Ok (_, program) -> (
      match checked_listing program with
      | Ok _ -> program
      | Error message -> Alcotest.fail message)

(* A closure over values of no leaf (a captured unit; a unit argument
   given before the rest) passes no operand, so no function records a
   capture and the closure is one constant closure Core_check accepts. *)
let captured_no_leaf () =
  List.iter
    (fun (name, text) ->
      let program = lowered_exn ~call:"run ()" text in
      List.iter
        (fun (func : Core_ir.func) ->
          Alcotest.(check int)
            (name ^ ": captures of " ^ Core_name.func_text func.name)
            0 (List.length func.captured))
        program.functions;
      Alcotest.(check bool)
        (name ^ ": a constant closure") true
        (List.exists
           (fun (constant : Core_ir.constant_object) ->
             match constant.contents with
             | Closure _ -> true
             | Elements _ | Construction _ | Singleton _ | Byte_string _ -> false)
           program.objects))
    [
      ( "a captured unit",
        "fun run () = let val u = () val f = fn () => (u; 7) in f () end\n" );
      ( "a unit argument given",
        "fun addOne () x = x + 1\n\
         fun run () = let val f = addOne () in f 3 end\n" );
    ]

(* The bindings of a block and of the blocks of its matches and joins. *)
let rec bindings (block : Core_ir.block) =
  List.concat_map
    (fun (binding : Core_ir.binding) ->
      match binding.computation with
      | Match { rules; _ } ->
          binding
          :: List.concat_map
               (fun (rule : Core_ir.rule) -> bindings rule.body)
               rules
      | Decide { joins; _ } ->
          binding
          :: List.concat_map
               (fun (join : Core_ir.join) -> bindings join.join_body)
               joins
      | Fn _ | Call_value _ | Call_with_environment _ ->
          invalid_arg "Test_lower: a function value is not compiled yet"
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Region_block _ | Scoped_call _ ->
          [ binding ])
    block.bindings

let computations block =
  List.map (fun (binding : Core_ir.binding) -> binding.computation)
    (bindings block)

(* [ref] of two leaves is one new ref, [:=] one write of each leaf in
   order and [!] one read of each, after the operands ran; nothing else
   is computed but the addition. *)
let ref_operations () =
  let program =
    lowered_exn ~basis:true ~call:"f 3"
      "fun f (x : int) =\n\
      \  let val r = ref (x, 2.5) in r := (x + 1, 3.5); #1 (!r) end\n"
  in
  let kinds =
    List.filter_map
      (fun (computation : Core_ir.computation) ->
        match computation with
        | New_ref { contents; placement = _ } -> Some (Printf.sprintf "new %d" (List.length contents))
        | Read_ref { leaf; _ } -> Some (Printf.sprintf "read %d" leaf)
        | Write_ref { leaf; _ } -> Some (Printf.sprintf "write %d" leaf)
        | Operation _ -> Some "operation"
        | Fn _ | Call_value _ | Call_with_environment _ ->
            invalid_arg "Test_lower: a function value is not compiled yet"
        | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | Match _
        | Decide _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
        | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Region_block _ | Scoped_call _ ->
            None)
      (computations (core_function program "f").body)
  in
  Alcotest.(check (list string))
    "computations"
    [ "new 2"; "operation"; "write 0"; "write 1"; "read 0"; "read 1" ]
    kinds

(* Array.array, sub, update and length: a new array of the length and
   the initial element's leaves, an element read defining both leaves,
   an element write taking both, a length. *)
let array_operations () =
  let program =
    lowered_exn ~basis:true ~call:"f 3"
      "fun f (x : int) =\n\
      \  let val a = Array.array (x, (x, 2.5)) in\n\
      \  Array.update (a, 1, (x + 1, 3.5)); #1 (Array.sub (a, 0)) + Array.length a end\n"
  in
  let kinds =
    List.filter_map
      (fun (binding : Core_ir.binding) ->
        match binding.computation with
        | New_array { initial; _ } -> Some (Printf.sprintf "new %d" (List.length initial))
        | Read_element _ -> Some (Printf.sprintf "read %d" (List.length binding.defined))
        | Write_element { value; _ } -> Some (Printf.sprintf "write %d" (List.length value))
        | Length _ | Load_window _ | Reverse_bytes _ -> Some "length"
        | Check_field _ | Build _ | Build_step _ | Message_step _ -> Alcotest.fail "a build in a program without one"
        | Operation _ -> Some "operation"
        | Fn _ | Call_value _ | Call_with_environment _ ->
            invalid_arg "Test_lower: a function value is not compiled yet"
        | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | Match _
        | Decide _ | New_ref _ | Read_ref _ | Write_ref _ | New_zeroed_array _ | Freeze _ | Region_block _ | Scoped_call _ ->
            None)
      (core_function program "f").body.bindings
  in
  Alcotest.(check (list string))
    "computations"
    [ "new 2"; "operation"; "write 2"; "read 2"; "length"; "operation" ]
    kinds

(* The element bound reached through operations: Array.array of a
   seven-real tuple is refused with the advice to wrap it, and the same
   tuple wrapped in a datatype of one constructor, or six reals, lower
   and pass the verdict. *)
let element_bound_through_operations () =
  let seven = "(" ^ reals 7 ^ ")" in
  let text tuple = "fun f (x : real) = Array.length (Array.array (2, " ^ tuple ^ "))\n" in
  let sevens = "(x, x, x, x, x, x, x)" in
  check_refusal ~basis:true ~call:"f 1.0" (text sevens) ~line:1 ~column:34
    (element_refused 14 (seven ^ " array"));
  accepted ~basis:true ~call:"f 1.0"
    ("datatype w = W of " ^ seven ^ "\n" ^ text ("W " ^ sevens));
  accepted ~basis:true ~call:"f 1.0" (text "(x, x, x, x, x, x)")

let count predicate block =
  List.length (List.filter predicate (computations block))

let is_call : Core_ir.computation -> bool = function
  | Call _ -> true
  | Fn _ | Call_value _ | Call_with_environment _ ->
      invalid_arg "Test_lower: a function value is not compiled yet"
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
  | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      false

let is_convert : Core_ir.computation -> bool = function
  | Convert _ -> true
  | Fn _ | Call_value _ | Call_with_environment _ ->
      invalid_arg "Test_lower: a function value is not compiled yet"
  | Operation _ | Integer_operation _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
  | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      false

let is_fault (wanted : Core_ir.fault) : Core_ir.computation -> bool =
  function
  | Fault fault -> fault = wanted
  | Fn _ | Call_value _ | Call_with_environment _ ->
      invalid_arg "Test_lower: a function value is not compiled yet"
  | Operation _ | Integer_operation _ | Convert _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
  | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      false

(* [U8.toInt x] is the primitive applied, one
   conversion and no call, through the Basis's name or the program's own
   binding of it.  Fails when a primitive binding is compiled as a
   function value or a call. *)
let primitive_binding_no_call () =
  List.iter
    (fun text ->
      let program = lowered_exn ~basis:true ~call:"f 0w7" text in
      let f = core_function program "f" in
      Alcotest.(check int) "calls" 0 (count is_call f.body);
      Alcotest.(check int) "conversions" 1 (count is_convert f.body);
      Alcotest.(check int) "computations" 1 (List.length (computations f.body));
      Alcotest.(check int) "functions" 2 (List.length program.functions))
    [
      "fun f (x : u8) = U8.toInt x\n";
      "val toInt = U8.toInt\nfun f (x : u8) = toInt x\n";
    ]

(* Builders: [Vector.fromList] is compiled as its body, a function of the
   Basis that no visible name reaches. *)

let callee_of : Core_ir.computation -> string option = function
  | Call { callee; _ } -> Some (Core_name.func_text callee)
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Construct _
  | Fn _ | Call_value _ | Call_with_environment _ ->
      invalid_arg "Test_lower: a function value is not compiled yet"
  | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
  | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      None

let body_instances (program : Core_ir.program) =
  List.filter
    (fun (func : Core_ir.func) ->
      String.starts_with ~prefix:"vectorFromList." (Core_name.func_text func.name))
    program.functions

(* An app's alias of [Vector.fromList] reaches the body as the name does:
   the application of [make] in [f] and of [Vector.fromList] in [g], at
   the same element, are each one direct call of the one instance of the
   body.  It fails when the body stands in for the name and not for the
   primitive: [make] then reaches lowering as a primitive with no
   computations. *)
let builder_alias () =
  let program =
    lowered_exn ~basis:true ~call:"(f [1]; g [2]; ())"
      "val make = Vector.fromList\n\
       fun f (xs : int list) = make xs\n\
       fun g (xs : int list) = Vector.fromList xs\n"
  in
  match body_instances program with
  | [ body ] ->
      let instance = Core_name.func_text body.name in
      List.iter
        (fun name ->
          let callees =
            List.filter_map callee_of (computations (core_function program name).body)
          in
          Alcotest.(check (list string)) name [ instance ] callees)
        [ "f"; "g" ]
  | bodies -> Alcotest.failf "%d instances of the body" (List.length bodies)

(* A builder used only in a top-level value leaves no instance of its
   body: the evaluator computed the value, and the tree holds its
   constant.  It fails when monomorphization walks the definition of a
   top-level value. *)
let builder_in_top_level_value () =
  let program =
    lowered_exn ~basis:true ~call:"f ()"
      "val n = Vector.length (Vector.fromList [1, 2, 3])\nfun f () = n\n"
  in
  Alcotest.(check int) "instances of the body" 0 (List.length (body_instances program))

(* The ids of the constant objects [constants] reference, in order. *)
let rec referenced_objects (constants : Core_ir.constant list) =
  List.concat_map
    (fun (constant : Core_ir.constant) ->
      match constant with
      | Object { object_id; object_type = _ } -> [ object_id ]
      | Constructed { payload; constructor = _ } -> referenced_objects payload
      | Integer _ | Float _ | Bool _ | Char _ -> [])
    constants

(* The integers of a constant object whose elements are each one integer. *)
let object_integers (constant_object : Core_ir.constant_object) =
  List.map
    (fun (element : Core_ir.constant list) ->
      match element with
      | [ Integer { value; integer = _ } ] -> Exact.to_string value
      | [ (Float _ | Bool _ | Char _ | Constructed _ | Object _) ] | [] | _ :: _ :: _ ->
          Alcotest.fail "an element other than one integer")
    (match constant_object.contents with
    | Elements elements -> elements
    | Construction _ | Singleton _ | Closure _ | Byte_string _ ->
        Alcotest.fail "a constructor's object, a closure or bytes, no vector")

(* A top-level table a function reads is the vector the evaluator built,
   written as one constant object, and the program holds no instance of
   the body that built it.  It fails when a use of [table] is compiled as
   its definition and not as its constant: the body then has an instance,
   and the vector is built at run time. *)
let top_level_table () =
  let program =
    lowered_exn ~basis:true ~call:"f 0"
      "val table = Vector.fromList [1, 2, 3]\n\
       fun f (i : int) = Vector.sub (table, i)\n"
  in
  Alcotest.(check int) "instances of the body" 0 (List.length (body_instances program));
  match program.objects with
  | [ table ] ->
      Alcotest.(check (list string)) "elements" [ "1"; "2"; "3" ] (object_integers table)
  | objects -> Alcotest.failf "%d constant objects" (List.length objects)

(* Sharing in a top-level value is kept: a vector reached through an
   alias and a pair is one object; a vector of vectors writes each inner
   vector once, before the outer one that references it; and a chain of
   ten vectors that each hold the previous one twice is eleven objects,
   not the 2047 its paths number; two equal vectors built apart stay
   two, the empty ones included.  It fails when lowering writes an
   object at each path that reaches it, or merges equal vectors. *)
let constant_sharing () =
  let objects call text =
    (lowered_exn ~basis:true ~call text).objects
  in
  let shared =
    objects "f ()"
      "val shared = Vector.fromList [10, 20, 30]\n\
       val alias = shared\n\
       val both = (shared, alias)\n\
       fun f () = (Vector.sub (#1 both, 0), Vector.sub (#2 both, 2), Vector.sub (alias, 1))\n"
  in
  Alcotest.(check int) "objects of a vector reached by several paths" 1
    (List.length shared);
  let rows =
    objects "f ()"
      "val row = Vector.fromList [1, 2]\n\
       val rows = Vector.fromList [row, Vector.fromList [3, 4, 5], row]\n\
       fun f () = Vector.sub (Vector.sub (rows, 2), 1)\n"
  in
  (match rows with
  | [ first; second; outer ] ->
      Alcotest.(check (list string)) "first row" [ "1"; "2" ] (object_integers first);
      Alcotest.(check (list string)) "second row" [ "3"; "4"; "5" ]
        (object_integers second);
      Alcotest.(check (list int))
        "rows referenced" [ first.object_id; second.object_id; first.object_id ]
        (referenced_objects
           (match outer.contents with
           | Elements elements -> List.concat elements
           | Construction _ | Singleton _ | Closure _ | Byte_string _ -> []));
      Alcotest.(check bool) "inner rows before the outer" true
        (first.object_id < outer.object_id && second.object_id < outer.object_id)
  | objects -> Alcotest.failf "%d objects of a vector of vectors" (List.length objects));
  let chain =
    "val v0 = Vector.fromList [1]\n"
    ^ String.concat ""
        (List.init 10 (fun i ->
             Printf.sprintf "val v%d = Vector.fromList [v%d, v%d]\n" (i + 1) i i))
    ^ "fun f () = Vector.length v10\n"
  in
  Alcotest.(check int) "objects of a chain" 11 (List.length (objects "f ()" chain));
  (* Two equal vectors built apart stay two objects. *)
  let apart =
    objects "f ()"
      "val a = Vector.fromList [1]\n\
       val b = Vector.fromList [1]\n\
       fun f () = Vector.sub (a, 0) + Vector.sub (b, 0)\n"
  in
  Alcotest.(check int) "objects of equal vectors built apart" 2
    (List.length apart);
  let empty_apart =
    objects "f ()"
      "val a = Vector.fromList ([] : int list)\n\
       val b = Vector.fromList ([] : int list)\n\
       val c = a\n\
       fun f () = Vector.length a + Vector.length b + Vector.length c\n"
  in
  Alcotest.(check int) "objects of empty vectors built apart" 2
    (List.length empty_apart)

(* A top-level list of [n] one-element vectors, every vector and every
   cell an object of its own that no structure tells apart from the
   others. *)
let many_vectors n =
  Printf.sprintf
    "val v = List.tabulate (%d, fn _ => Vector.fromList [0])\n\
     fun f () = Vector.length (List.hd v)\n" n

(* Lowering a large top-level value takes time linear in its objects: ten
   times the vectors take well under thirty times the processor time (a
   table whose lookups walk the objects met before takes about a hundred
   times).  It fails when the constant tables key objects by a hash of
   their structure, which puts every vector of one length, and every cell
   of a list of equal elements, in one bucket. *)
let constant_objects_linear () =
  let lowering_time n =
    let started = Sys.time () in
    let program = lowered_exn ~basis:true ~call:"f ()" (many_vectors n) in
    let time = Sys.time () -. started in
    Alcotest.(check int)
      (Printf.sprintf "vector objects of %d vectors" n)
      n
      (List.length
         (List.filter
            (fun (constant_object : Core_ir.constant_object) ->
              match constant_object.contents with
              | Elements _ -> true
              | Construction _ | Singleton _ | Closure _ | Byte_string _ -> false)
            program.objects));
    time
  in
  let fastest n = Float.min (lowering_time n) (lowering_time n) in
  let small = fastest 2_000 and large = fastest 20_000 in
  if large > 30. *. small then
    Alcotest.failf "20,000 vectors took %.3f s, 2,000 took %.3f s" large small

(* An i8 table is a constant object of i8 elements, negative values
   kept. *)
let i8_table () =
  let program =
    lowered_exn ~basis:true ~call:"f 0"
      "val signed = Vector.fromList [(1 : i8), ~2, ~128, 127]\n\
       fun f (i : int) = Vector.sub (signed, i)\n"
  in
  match program.objects with
  | [ signed ] ->
      Alcotest.(check bool) "an i8 vector" true
        (Core_type.equal signed.object_type (Vector [ Integer I8 ]));
      Alcotest.(check (list string))
        "elements" [ "1"; "~2"; "~128"; "127" ] (object_integers signed)
  | objects -> Alcotest.failf "%d constant objects" (List.length objects)

(* The written-back body of the top-level function [name] of [written],
   whose one clause it is. *)
let clause_body written name =
  let found =
    List.concat_map
      (fun (dec : Typed_tree.dec) ->
        match dec.desc with
        | Fun { functions; _ } ->
            List.concat_map
              (fun (binding : Typed_tree.function_binding) ->
                if Value_var.name binding.var = name then
                  List.map
                    (fun (clause : Typed_tree.clause Ast.node) -> clause.desc.clause_body)
                    binding.clauses
                else [])
              functions
        | Val _ | Datatype _ | Local _ -> [])
      (Write_back.typed written)
  in
  match found with
  | [ body ] -> body
  | _ -> Alcotest.failf "%d clauses of %s" (List.length found) name

(* The argument of an application. *)
let argument (exp : Typed_tree.exp) =
  match exp.desc with
  | Apply { arg; func = _ } -> arg
  | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | Sequence _ | List _ | Let _ | Andalso _ | Orelse _ | If _ | While _
  | Case _ | Fn _ | Region_block _ | At _ | Build _
  | Parse _ ->
      Alcotest.fail "not an application"

(* The name of the binder [exp] uses, if it is a use of a binder. *)
let binder_name (exp : Typed_tree.exp) =
  match exp.desc with
  | Var var -> Some (Value_var.name var)
  | Literal _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
  | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _
  | Parse _ ->
      None

(* A builder used as a value, by its public name in [h] and through an
   alias in [k], is a use of the body's binder at the type of the use in
   the tree monomorphization reads, as an application is, and lowers to a
   core program Core_check accepts.  It fails when the
   write-back rewrites only applied uses: the argument of [ignore] is then
   the primitive. *)
let builder_as_value () =
  let text =
    "val make = Vector.fromList\n\
     fun ignore (f : int list -> int vector) = 0\n\
     fun h () = ignore Vector.fromList\n\
     fun k () = ignore make\n"
  in
  let closed = checked_exn ~basis:true (with_main "h () + k ()" text) in
  let written = written_back closed in
  List.iter
    (fun name ->
      let arg = argument (clause_body written name) in
      Alcotest.(check (option string))
        name (Some "vectorFromList") (binder_name arg);
      Alcotest.(check (list string))
        (name ^ " type") [ "int list -> int vector" ] (Types.describe [ arg.ty ]))
    [ "h"; "k" ];
  match lower closed with
  | Error message -> Alcotest.fail message
  | Ok (_, program) -> (
      match Core_check.check program with
      | Error failure -> Alcotest.fail failure.what
      | Ok _ -> ())

(* The computations of [block] that make or call a function value, the
   blocks of its matches and joins included. *)
let rec function_value_computations (block : Core_ir.block) =
  List.fold_left
    (fun count (binding : Core_ir.binding) ->
      match binding.computation with
      | Fn _ | Call_value _ | Call_with_environment _ -> count + 1
      | Match { rules; _ } ->
          List.fold_left
            (fun count (rule : Core_ir.rule) -> count + function_value_computations rule.body)
            count rules
      | Decide { joins; _ } ->
          List.fold_left
            (fun count (join : Core_ir.join) -> count + function_value_computations join.join_body)
            count joins
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _
      | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Region_block _ | Scoped_call _ ->
          count)
    0 block.bindings

(* A top-level [val f = fn ...] is the function [f], and [val g = f] that
   function too: [f 2] and [g 3] are two direct calls of [f]'s one
   instance, and no function of the program makes a closure or calls
   through a value (a counting test).  It fails when the write-back
   leaves the [val] a value: each use is then refused as a top-level
   value holding a function value. *)
let top_level_fn_called_directly () =
  let program =
    lowered_exn ~call:"f 2 + g 3" "val f = fn (x : int) => x + 1\nval g = f\n"
  in
  List.iter
    (fun (func : Core_ir.func) ->
      Alcotest.(check int)
        (Core_name.func_text func.name ^ " function values")
        0 (function_value_computations func.body))
    program.functions;
  let callees =
    List.filter_map
      (fun (computation : Core_ir.computation) ->
        match computation with
        | Call { callee; _ } -> Some (Core_name.func_text callee)
        | Operation _ | Integer_operation _ | Convert _ | Fault _ | Construct _ | Fn _
        | Call_value _ | Call_with_environment _ | New_ref _ | Read_ref _ | Write_ref _
        | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
        | Length _
        | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
            None)
      (computations (core_function program "main").body)
  in
  Alcotest.(check (list string)) "direct calls in main" [ "f.1"; "f.1" ] callees

(* A function value that keeps values of the code that made it has no
   constant form and stays refused in 0.1, with a diagnostic that names
   the rule and proposes a top-level fun: a [fn] that captured a binder
   of its definition's [let], alone or in a list, and a partial
   application in a tuple.  It fails when such a function is lifted out
   of its definition, which would lose the value it read.  A local [fun]
   that reads only itself, and a [fn] a top-level function's body made,
   keep nothing yet are refused with the same diagnostic, which names
   them. *)
let top_level_function_value_refused () =
  check_refusal ~basis:true ~call:"h 2"
    "val h = let val t = Vector.fromList [1, 2, 3] in fn i => Vector.sub (t, i) end\n"
    ~line:2 ~column:15 keeps_values;
  check_refusal ~basis:true ~call:"List.length fs"
    "val fs = let val t = 3 in [fn (x : int) => x + t] end\n" ~line:2
    ~column:27 keeps_values;
  check_refusal ~call:"f 1"
    "fun add x y = x + y\nval p = (add 1, 1)\nfun f (y : int) = #2 p + y\n"
    ~line:3 ~column:22 keeps_values;
  check_refusal ~call:"f 1"
    "val g = let fun loop (i : int) = if i = 0 then 0 else loop (i - 1) \
     in loop end\nfun f (y : int) = g y\n"
    ~line:2 ~column:19 keeps_values;
  check_refusal ~basis:true ~call:"f 1"
    "fun mk () = fn (x : int) => x + 1\nval g = [mk ()]\n\
     fun f (y : int) = hd g y\n"
    ~line:3 ~column:22 keeps_values

(* Function values with an empty environment in top-level values: a [fn]
   in a list, a [fn] beside a top-level [fun] and a constructor in a
   tuple, each the one constant closure of its code, so no function of the
   program builds a closure at run time (a counting test).  It fails when
   a [fn] of a value's definition is not lifted out (the use is refused)
   or when its closure is built where the value is used. *)
let function_values_in_constants () =
  let program =
    lowered_exn ~basis:true ~call:"(List.length fs, #1 ops 2 + #2 ops 3)"
      "fun double (x : int) = x * 2\n\
       val fs = [fn (x : int) => x + 1, fn (x : int) => x * 3]\n\
       val ops = (fn (x : int) => x - 1, double, SOME)\n"
  in
  List.iter
    (fun (func : Core_ir.func) ->
      Alcotest.(check int)
        (Core_name.func_text func.name ^ " closures built")
        0
        (List.length
           (List.filter
              (fun (binding : Core_ir.binding) ->
                match binding.computation with
                | Fn _ -> true
                | Operation _ | Integer_operation _ | Convert _ | Fault _
                | Construct _ | Call _ | Call_value _ | Call_with_environment _
                | New_ref _ | Read_ref _ | Write_ref _ | New_array _
                | New_zeroed_array _ | Freeze _ | Read_element _
                | Write_element _ | Length _
                | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
                    false)
              (Core_tree.bindings func.body))))
    program.functions

(* An app's own [vectorFromList] is ordinary code: its application calls
   the app's function, and [Vector.fromList] beside it calls the body's
   one instance, a different callee.  It fails when the body's name is
   resolved where it is used rather than among the Basis's functions. *)
let builder_name_of_an_app () =
  let program =
    lowered_exn ~basis:true ~call:"(f [1]; g [2]; ())"
      "fun vectorFromList (xs : int list) = 7\n\
       fun f (xs : int list) = vectorFromList xs\n\
       fun g (xs : int list) = Vector.fromList xs\n"
  in
  let callees name =
    List.filter_map callee_of (computations (core_function program name).body)
  in
  let freezes callee =
    let func =
      List.find
        (fun (func : Core_ir.func) -> String.equal (Core_name.func_text func.name) callee)
        program.functions
    in
    List.exists
      (fun (computation : Core_ir.computation) ->
        match computation with
        | Freeze _ -> true
        | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _
        | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
        | Read_element _ | Write_element _ | Length _
        | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Fn _
        | Call_value _ | Call_with_environment _ | Region_block _ | Scoped_call _ ->
            false)
      (computations func.body)
  in
  match (callees "f", callees "g") with
  | [ own ], [ builder ] ->
      Alcotest.(check bool) "f calls another function than g" false (String.equal own builder);
      Alcotest.(check bool) "g calls the body" true (freezes builder);
      Alcotest.(check bool) "f calls the app's function" false (freezes own)
  | f, g -> Alcotest.failf "f calls %d functions, g calls %d" (List.length f) (List.length g)

(* The body and its helper are local to the Basis: an app naming either
   gets the diagnostic for an unbound name.  It fails when the
   environment the Basis leaves keeps them. *)
let builder_body_hidden () =
  List.iter
    (fun name ->
      match
        Infer.program ~basis:(Basis.declarations ())
          (parse_exn ("fun main () = " ^ name ^ "\n"))
      with
      | Ok _ -> Alcotest.failf "%s is visible to an app" name
      | Error error ->
          let message = Type_error.describe error in
          Alcotest.(check bool) message true
            (String.ends_with ~suffix:": this name is not bound" message))
    [ "vectorFromList"; "fillFrom" ]

(* The texts of the Basis's files, [vector.sml]'s through [change]. *)
let basis_with change =
  List.concat_map
    (fun (file, text) ->
      let text = if file = "basis/vector.sml" then change text else text in
      match Parse.program ~path:file text with
      | Ok program -> program
      | Error error -> Alcotest.fail (Parse.describe error))
    Basis_text.files

(* [Internal_error.Stop]'s text when [f ()] stops with it. *)
let internal_error f =
  match f () with
  | () -> Alcotest.fail "no internal error"
  | exception Internal_error.Stop { what; span = _ } -> what

(* A use written as the primitive itself, in Basis code an entry reaches,
   is a use of the body too: [direct]'s application of
   [Primitive.vectorFromList] is one direct call of the body's instance.
   Fails when the write-back keeps a use written as the primitive: the
   head is then the primitive, and lowering stops with an internal
   error. *)
let builder_written_as_primitive () =
  let basis =
    basis_with (fun text ->
        "fun direct (xs : int list) = Primitive.vectorFromList xs\n" ^ text)
  in
  let program = parse_exn "fun main () = (direct [1]; ())\n" in
  let checked =
    match Infer.program ~basis program with
    | Error error -> Alcotest.fail (Type_error.describe error)
    | Ok closed -> (
        match Match_check.closed closed with
        | Ok checked -> checked
        | Error _ -> Alcotest.fail "match check")
  in
  match lower checked with
  | Error message -> Alcotest.fail message
  | Ok (_, program) -> (
      match body_instances program with
      | [ body ] ->
          let callees =
            List.filter_map callee_of
              (computations (core_function program "direct").body)
          in
          Alcotest.(check (list string))
            "direct" [ Core_name.func_text body.name ] callees
      | bodies -> Alcotest.failf "%d instances of the body" (List.length bodies))

(* A body whose type scheme is not its primitive's fails the Basis build,
   naming the primitive.  With the check removed, monomorphization stops
   at the body's use with its own internal error, a use whose type is no
   instance of its binder's. *)
let builder_scheme_checked () =
  let sound = "fun vectorFromList xs =" in
  let seeded = "fun vectorFromList (xs, _ : int) =" in
  let basis =
    basis_with (fun text ->
        match String.split_on_char '\n' text with
        | lines when List.mem sound (List.map String.trim lines) ->
            String.concat "\n"
              (List.map (fun line -> if String.trim line = sound then seeded else line) lines)
        | _ -> Alcotest.fail "vector.sml declares no vectorFromList")
  in
  let what =
    internal_error (fun () ->
        match Infer.program ~basis (parse_exn "fun main () = Vector.fromList [1]\n") with
        | Error error -> Alcotest.fail (Type_error.describe error)
        | Ok closed -> (
            match Match_check.closed closed with
            | Error _ -> Alcotest.fail "match check"
            | Ok checked ->
                ignore
                  (Mono.program (fst (Core_name.program_names ())) (written_back checked)
                     [ { qualifiers = []; name = "main" } ])))
  in
  Alcotest.(check string) "internal error"
    "the Basis's body vectorFromList of the primitive Primitive.vectorFromList has a \
     type scheme other than the primitive's"
    what

(* No visible name of the Basis reaches a body-only primitive except
   through a primitive with a body: a structure the Basis adds whose function
   makes the array of zeros or takes a step of an open build, directly,
   through a helper or through an alias, fails the Basis build, naming the
   path.  With the check removed the Basis builds, and an app can make an
   array whose elements hold no value or open a build. *)
let body_only_reachability () =
  List.iter
    (fun (primitive, added, path) ->
      let basis = Basis.declarations () @ parse_exn added in
      let what =
        internal_error (fun () -> ignore (Infer.program ~basis (parse_exn "")))
      in
      Alcotest.(check string) added
        ("the Basis reaches the body-only primitive " ^ primitive
       ^ " other than through a primitive with a body: " ^ path)
        what)
    [
      ( "arrayZeroed",
        "structure Zeros = struct fun make n = Primitive.arrayZeroed n end\n",
        "Zeros.make -> arrayZeroed" );
      ( "arrayZeroed",
        "local fun helper n = Primitive.arrayZeroed n in\n\
         structure Zeros = struct fun make n = helper n end end\n",
        "Zeros.make -> helper -> arrayZeroed" );
      ( "arrayZeroed",
        "local val zeros = Primitive.arrayZeroed in\n\
         structure Zeros = struct fun make n = zeros (n + 0) end end\n",
        "Zeros.make -> zeros -> arrayZeroed" );
      ( "bytesReserve",
        "structure Open = struct fun make n = Primitive.bytesReserve n end\n",
        "Open.make -> bytesReserve" );
      ( "bytesCopy",
        "local fun each [] = () | each (b :: rest) = (Primitive.bytesCopy b; each rest) in\n\
         structure Open = struct fun copy l = each l end end\n",
        "Open.copy -> each -> bytesCopy" );
      ( "bytesPutU8",
        "structure Open = struct fun put byte = Primitive.bytesPutU8 byte end\n",
        "Open.put -> bytesPutU8" );
      ( "bytesSealIn",
        "local val seal = Primitive.bytesSealIn in\n\
         structure Open = struct fun close r = seal r end end\n",
        "Open.close -> seal -> bytesSealIn" );
    ]

(* [List.nth] faults with [Bounds] where its source applies
   [Primitive.boundsFault]: twice. *)
let bounds_fault () =
  let program =
    lowered_exn ~basis:true ~call:"f [1]"
      "fun f (l : int list) = List.nth (l, 0)\n"
  in
  Alcotest.(check int)
    "faults" 2
    (List.fold_left
       (fun sum (func : Core_ir.func) ->
         sum + count (is_fault Bounds) func.body)
       0 program.functions)

(* The deliberate fault: [General.unreachable ()] is the
   primitive applied where the program writes it, one [Unreachable] fault
   in [f] located on its line, and no call.  Fails when [General] wraps
   the primitive in a function, whose fault is located in
   basis/general.sml. *)
let unreachable_at_the_use () =
  let program =
    lowered_exn ~basis:true ~call:"f 1"
      "fun f (n : int) =\n\
      \  case n of\n\
      \    1 => 0\n\
      \  | _ => General.unreachable ()\n"
  in
  let faults =
    List.concat_map
      (fun (func : Core_ir.func) ->
        List.filter
          (fun (binding : Core_ir.binding) ->
            is_fault Unreachable binding.computation)
          (bindings func.body))
      program.functions
  in
  Alcotest.(check (list string))
    "faults" [ "test.sml:4:10" ]
    (List.map
       (fun (binding : Core_ir.binding) -> Span.describe binding.span)
       faults);
  Alcotest.(check int)
    "calls" 0
    (count is_call (core_function program "f").body)

(* A call through a function value over the limits of a call, which no
   value can reach: one [Unreachable] fault located at the call, and no
   call through a value left in [f].  Fails when the call is kept, or
   refused as [value_call_words] once pinned. *)
let dead_value_call () =
  let program =
    lowered_exn ~call:"f NONE"
      ("fun f (opt : (" ^ thirteen ^ " -> int) option) =\n\
       \  case opt of NONE => 0 | SOME g => g " ^ thirteen_values ^ "\n")
  in
  let body = (core_function program "f").body in
  Alcotest.(check (list string))
    "faults" [ "test.sml:2:37" ]
    (List.filter_map
       (fun (binding : Core_ir.binding) ->
         if is_fault Unreachable binding.computation then
           Some (Span.describe binding.span)
         else None)
       (bindings body));
  Alcotest.(check int)
    "value calls" 0
    (List.length
       (List.filter
          (fun (binding : Core_ir.binding) ->
            match binding.computation with
            | Call_value _ -> true
            | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
            | Call_with_environment _ | Fn _ | Construct _ | New_ref _
            | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
            | Freeze _ | Read_element _ | Write_element _ | Length _
            | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
            | Decide _ | Region_block _ | Scoped_call _ ->
                false)
          (bindings body)));
  (* A fn of that type given to [Option.map], whose expansion calls the
     code of the fn directly, once: the call stays a call in [main], with
     no fault.  Fails when lowering makes the fault before the expansion,
     which leaves [main] faulting where the evaluator gives [SOME 0]. *)
  let program =
    lowered_exn ~basis:true
      ~call:("Option.map (fn (a : int, b : int, c : int, d : int, e : int, \
              h : int, i : int, j : int, k : int, l : int, m : int, n : int, \
              p : int) => a) (SOME " ^ thirteen_values ^ ")")
      ""
  in
  let main = (core_function program "main").body in
  Alcotest.(check (pair int int))
    "faults and calls in main" (0, 1)
    (count (is_fault Unreachable) main, count is_call main)

(* The integer types, each with the structure holding its conversions and
   the name of the conversion into it. *)
let integer_structures : (Types.integer * string * string) list =
  [
    (I8, "I8", "toI8");
    (I16, "I16", "toI16");
    (I32, "Int", "toI32");
    (I64, "I64", "toI64");
    (U8, "U8", "toU8");
    (U16, "U16", "toU16");
    (U32, "U32", "toU32");
    (U64, "U64", "toU64");
  ]

let integer_bound integer ~negative =
  let { Types.negative_limit; positive_limit } = Types.integer_range integer in
  match
    Integer_arithmetic.literal integer ~negative
      (if negative then negative_limit else positive_limit)
  with
  | Some value -> value
  | None -> Alcotest.fail "a type's own bound"

let holds (operation : Infix.operation) order =
  match operation with
  | Ordering Less_than -> order < 0
  | Ordering Greater_than -> order > 0
  | Ordering Less_or_equal -> order <= 0
  | Ordering Greater_or_equal -> order >= 0
  | Equality Equal_to -> order = 0
  | Equality Not_equal_to -> order <> 0
  | Arithmetic _ -> Alcotest.fail "an arithmetic test"

let is_some (computation : Core_ir.computation) =
  match computation with
  | Construct { constructor; _ } -> constructor.index = Constructor.some.index
  | Fn _ | Call_value _ | Call_with_environment _ ->
      invalid_arg "Test_lower: a function value is not compiled yet"
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Match _
  | Decide _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Region_block _ | Scoped_call _ ->
      false

(* Whether the lowered option conversion [func] of [x] gives [SOME]: its
   tests run on [x], and its match takes the first rule, the one that
   builds [SOME], when every test holds.  Any other shape fails. *)
let gives_some (func : Core_ir.func) x =
  let bound (operand : Core_ir.operand) =
    match operand with
    | Constant (Integer { value; _ }) -> value
    | Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) | Var _ ->
        Alcotest.fail "a bound of another shape"
  in
  let test (binding : Core_ir.binding) =
    match binding.computation with
    | Operation { operation; right; _ } ->
        holds operation (Exact.compare x (bound right))
    | Fn _ | Call_value _ | Call_with_environment _ ->
        invalid_arg "Test_lower: a function value is not compiled yet"
    | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
    | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
        Alcotest.fail "a test of another shape"
  in
  let shape () = Alcotest.fail "an option conversion of another shape" in
  match List.rev func.body.bindings with
  | [] -> shape ()
  | last :: before -> (
      match (last.computation, before) with
      (* No test: every value of the operand's type fits. *)
      | Construct _, [ converted ] ->
          (is_convert converted.computation && is_some last.computation)
          || shape ()
      | Match { rules = [ first; second ]; _ }, tests ->
          let all_true =
            List.for_all
              (fun pattern -> pattern = Core_ir.Pat_constant (Bool true))
              first.patterns
          in
          let otherwise =
            List.for_all
              (fun pattern -> pattern = Core_ir.Pat_wildcard)
              second.patterns
          in
          if not (all_true && otherwise && List.exists is_some
                    (computations first.body))
          then shape ();
          List.for_all test tests
      | ( ( Construct _ | Match _ | Operation _ | Integer_operation _
          | Convert _ | Fault _ | Call _ | Decide _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
          | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
          | Call_with_environment _ | Fn _ | Call_value _ | Region_block _ | Scoped_call _ ),
          _ ) ->
          shape ())

(* Every option conversion between two integer types, at the bounds of
   both types, one past each bound of the target and at 0, against the
   evaluator's rule (Integer_arithmetic.fits): fails when a bound test is
   missing, off by one or turned the wrong way. *)
let option_conversions () =
  let one = Exact.of_int 1 in
  List.iter
    (fun (from, structure, _) ->
      List.iter
        (fun (into, _, conversion) ->
          if from <> into then
            let f =
              core_function
                (lowered_exn ~basis:true ~call:"f 0"
                   (Printf.sprintf "fun f (x : %s) = %s.%s x\n"
                      (Types.integer_name from) structure conversion))
                "f"
            in
            let around bound =
              [ Exact.subtract bound one; bound; Exact.add bound one ]
            in
            List.iter
              (fun x ->
                if Integer_arithmetic.fits from x then
                  Alcotest.(check bool)
                    (Printf.sprintf "%s.%s of %s" structure conversion
                       (Exact.to_string x))
                    (Integer_arithmetic.fits into x)
                    (gives_some f x))
              (Exact.zero
              :: around (integer_bound from ~negative:true)
              @ around (integer_bound from ~negative:false)
              @ around (integer_bound into ~negative:true)
              @ around (integer_bound into ~negative:false)))
        integer_structures)
    integer_structures

(* Counting *)

let constructions (program : Core_ir.program) =
  let rec in_block (block : Core_ir.block) =
    List.fold_left
      (fun sum binding -> sum + in_binding binding)
      0 block.bindings
  and in_binding (binding : Core_ir.binding) =
    match binding.computation with
    | Construct _ | New_ref _ -> 1
    | Match { rules; _ } ->
        List.fold_left
          (fun sum (rule : Core_ir.rule) -> sum + in_block rule.body)
          0 rules
    | Decide { joins; _ } ->
        List.fold_left
          (fun sum (join : Core_ir.join) -> sum + in_block join.join_body)
          0 joins
    | Fn _ | Call_value _ | Call_with_environment _ ->
        invalid_arg "Test_lower: a function value is not compiled yet"
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Read_ref _
    | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Region_block _ | Scoped_call _ ->
        0
  in
  List.fold_left
    (fun sum (func : Core_ir.func) -> sum + in_block func.body)
    0 program.functions

(* Each constant of [constants] as text: an integer's value, a
   constructor of no object its number and payload, an object [#id]. *)
let rec constants_text (constants : Core_ir.constant list) =
  String.concat " "
    (List.map
       (fun (constant : Core_ir.constant) ->
         match constant with
         | Integer { value; integer = _ } -> Exact.to_string value
         | Constructed { constructor; payload } ->
             Printf.sprintf "(%d %s)" constructor.index (constants_text payload)
         | Object { object_id; object_type = _ } ->
             Printf.sprintf "#%d" object_id
         | Float _ | Bool _ | Char _ -> "?")
       constants)

(* Each constant object of a constructor as text: its number, the
   constructor's number and its payload; a vector as [vector]; a byte
   string as [bytes] and its bytes, escaped. *)
let objects_text (program : Core_ir.program) =
  List.map
    (fun (constant_object : Core_ir.constant_object) ->
      match constant_object.contents with
      | Construction { constructor; payload } ->
          Printf.sprintf "#%d: %d %s" constant_object.object_id
            constructor.index (constants_text payload)
      | Singleton constructor ->
          Printf.sprintf "#%d: %d singleton" constant_object.object_id
            constructor.index
      | Elements _ -> Printf.sprintf "#%d: vector" constant_object.object_id
      | Byte_string bytes ->
          Printf.sprintf "#%d: bytes %S" constant_object.object_id bytes
      | Closure code ->
          Printf.sprintf "#%d: closure of %s" constant_object.object_id
            (Core_name.func_text code))
    program.objects

(* A top-level value of a boxed datatype is constant objects read by
   reference: a list literal is its cons cells, each after the cell its
   tail references, its last tail null, and the program builds none of
   them (counting test); a tail two lists share is written once; an image
   singleton such as [M] in [N | M | C of int * l] is one object, however
   many values, uses or source expressions reach it.  It fails when
   lowering writes a boxed constant as a [Constructed] one, or an object at
   each path that reaches it. *)
let boxed_constants () =
  let literal = lowered_exn ~call:"f ()" "val l = [1, 2, 3]\nfun f () = l\n" in
  Alcotest.(check int)
    "constructions of a constant list" 0 (constructions literal);
  Alcotest.(check (list string))
    "cells"
    [ "#0: 1 3 (0 )"; "#1: 1 2 #0"; "#2: 1 1 #1" ]
    (objects_text literal);
  let shared =
    lowered_exn ~call:"f ()"
      "val t = [2, 3]\nval a = 1 :: t\nval b = 0 :: t\nfun f () = (a, b)\n"
  in
  Alcotest.(check (list string))
    "a shared tail"
    [ "#0: 1 3 (0 )"; "#1: 1 2 #0"; "#2: 1 1 #1"; "#3: 1 0 #1" ]
    (objects_text shared);
  let singleton =
    lowered_exn ~call:"f ()"
      "datatype l = N | M | C of int * l\n\
       val x = C (1, M)\nval y = [M, M]\n\
       fun f () = (x, y, M, C (2, M))\n"
  in
  Alcotest.(check (list string))
    "one singleton"
    [ "#0: 1 singleton"; "#1: 2 1 #0"; "#2: 1 #0 (0 )"; "#3: 1 #0 #2" ]
    (objects_text singleton);
  Alcotest.(check int) "constructions" 1 (constructions singleton)

(* One object for each distinct literal text, wherever a literal of it
   stands and however often build-time evaluation reached it: in code, in
   two top-level values, in a list a loop built; a text cut from another
   names the other's. *)
let text_objects () =
  let program =
    lowered_exn ~basis:true ~call:"f ()"
      "val a = \"hello\"\nval l = List.tabulate (9, fn i => if i mod 2 = 0 then \"hello\" else \"x\")\n\
       val cut = substring (a, 1, 3)\nfun f () = (l, \"hello\", cut, \"x\", a)\n"
  in
  let texts =
    List.filter_map
      (fun (constant_object : Core_ir.constant_object) ->
        match constant_object.contents with
        | Byte_string bytes -> Some bytes
        | Elements _ | Construction _ | Singleton _ | Closure _ -> None)
      program.objects
  in
  Alcotest.(check (slist string compare)) "the texts written" [ "hello"; "x" ] texts

(* An image singleton whose constructor has a payload of no word ([C of
   unit], [D of u] with [datatype u = U]) is its one object however the
   program builds it: a top-level value, a construction at run time, a
   constructor applied to a variable, its payload the one value of its
   types, never spelled out.  Only [P] is built at run time.  It fails
   when lowering decides
   singleton-ness by the absence of a payload rather than by layout: the
   top-level values become objects of their own and the run-time ones
   constructions selection cannot make. *)
let wordless_singletons () =
  let program =
    lowered_exn ~call:"f ()"
      "datatype u = U\n\
       datatype l = N | C of unit | D of u | P of int * l\n\
       val x = C ()\nval y = D U\n\
       fun g (v : unit) = C v\n\
       fun h (v : u) = D v\n\
       fun f () = (x, y, C (), D U, g (), h U, P (1, C ()))\n"
  in
  Alcotest.(check (list string))
    "one object each"
    [ "#0: 1 singleton"; "#1: 2 singleton" ]
    (objects_text program);
  Alcotest.(check int) "constructions" 1 (constructions program)

(* [nested_wordless levels]: [t0] has one value, of no word, and each
   [ti] pairs the one below with itself, so its one value has 2^i leaves;
   [S] of [tn] is an image singleton built at run time. *)
let nested_wordless levels =
  let text = Buffer.create 1024 in
  Buffer.add_string text "datatype t0 = Z\n";
  for i = 1 to levels do
    Printf.bprintf text "datatype t%d = C%d of t%d * t%d\n" i i (i - 1) (i - 1)
  done;
  Printf.bprintf text "datatype node = N | S of t%d | C of node\n" levels;
  Buffer.add_string text "fun f () =\n  let\n    val v0 = Z\n";
  for i = 1 to levels do
    Printf.bprintf text "    val v%d = C%d (v%d, v%d)\n" i i (i - 1) (i - 1)
  done;
  Printf.bprintf text "  in\n    S v%d\n  end\n" levels;
  Buffer.contents text

(* The nodes of the program's constant objects: each object, constant
   and payload constant one. *)
let object_nodes (program : Core_ir.program) =
  let rec nodes (constant : Core_ir.constant) =
    match constant with
    | Constructed { payload; _ } -> 1 + all payload
    | Integer _ | Float _ | Bool _ | Char _ | Object _ -> 1
  and all constants = List.fold_left (fun sum c -> sum + nodes c) 0 constants in
  List.fold_left
    (fun sum (constant_object : Core_ir.constant_object) ->
      sum + 1
      +
      match constant_object.contents with
      | Elements elements ->
          List.fold_left (fun sum e -> sum + all e) 0 elements
      | Construction { payload; _ } -> all payload
      | Singleton _ | Closure _ | Byte_string _ -> 0)
    0 program.objects

(* An image singleton whose payload's types nest deep is one node, its
   constructor, at any depth: lowering's work stays proportional to the
   declarations.  It fails when lowering spells the payload's one value
   out: 2^12 leaves at 12 levels. *)
let nested_wordless_singleton () =
  List.iter
    (fun levels ->
      let program = lowered_exn ~call:"f ()" (nested_wordless levels) in
      Alcotest.(check int)
        (Printf.sprintf "object nodes at %d levels" levels)
        1 (object_nodes program))
    [ 12; 16 ]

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
      all (List.map (fun { Typed_tree.value; _ } -> value) fields)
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
  | Case { subject; rules; written = _ } ->
      written subject
      + all (List.map (fun (rule : Typed_tree.rule) -> rule.body) rules)
  | Region_block { body; _ } -> written body
  | At { exp; _ } -> written exp
  | Build { destination; segments } ->
      all (Typed_tree_walk.build_exps destination segments)
  | Parse { subject; on_done; on_need; on_bad; _ } ->
      all [ subject; on_done; on_need; on_bad ]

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
  | Fun _ | Datatype _ -> 0

(* A polymorphic [val] is built once for each of its value instances. *)
let written_by mono =
  List.fold_left
    (fun sum instance ->
      let times (binding : Typed_tree.val_binding) =
        match binding.generalized with
        | [] -> 1
        | _ :: _ ->
            List.length
              (Mono.value_instances mono (Mono.function_place instance) binding)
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
let unreached_bit_patterns () =
  ignore
    (lowered_exn ~call:"f 1"
       "fun f (x : int) =\n\
       \  let fun h (s : bytes) = case s of <<_:u8>> => 1 | _ => 0\n\
       \      val g = fn y => fn (<<_:u8>> : bytes) => y | _ => y\n\
       \  in x end\n")

(* The operations of [program] at [int], counted by the operation each
   makes, guards included; the length patterns of its rules, the exact
   ones and the lower bounds; and the reads of an object's elements or
   length, which a pattern that only cuts never makes. *)
let int_operations (program : Core_ir.program) =
  let counts = Hashtbl.create 8 in
  let reads = ref 0 in
  let exactly = ref 0 and at_least = ref 0 in
  let rec in_pattern (pattern : Core_ir.pattern) =
    match pattern with
    | Pat_length { bound = Exactly _; _ } -> incr exactly
    | Pat_length { bound = At_least _; _ } -> incr at_least
    | Pat_bind { pattern; _ } -> in_pattern pattern
    | Pat_constructor { payload; _ } -> List.iter in_pattern payload
    | Pat_wildcard | Pat_constant _ -> ()
    | Pat_bits _ -> Alcotest.fail "a bit pattern left in a program without them"
  in
  let bump key = Hashtbl.replace counts key (1 + Option.value ~default:0 (Hashtbl.find_opt counts key)) in
  let rec in_block (block : Core_ir.block) = List.iter in_binding block.bindings
  and in_binding (binding : Core_ir.binding) =
    match binding.computation with
    | Operation { operation; at; _ } ->
        if Core_type.equal at (Integer I32) then bump operation
    | Read_element _ | Length _ | Load_window _ | Reverse_bytes _ -> incr reads
    | Check_field _ | Build _ | Build_step _ | Message_step _ -> Alcotest.fail "a build in a program that only matches"
    | Match { rules; _ } ->
        List.iter
          (fun (rule : Core_ir.rule) ->
            List.iter in_pattern rule.patterns;
            Option.iter (fun (guard : Core_ir.guard) -> in_block guard.test) rule.guard;
            in_block rule.body)
          rules
    | Decide { joins; _ } ->
        List.iter (fun (join : Core_ir.join) -> in_block join.join_body) joins
    | Region_block _ | Scoped_call _ ->
        invalid_arg "Test_lower: a region block among cuts"
    | Integer_operation _ | Convert _ | Fault _ | Call _
    | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
    | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
    | Write_element _ ->
        ()
  in
  List.iter (fun (func : Core_ir.func) -> in_block func.body) program.functions;
  let count operation = Option.value ~default:0 (Hashtbl.find_opt counts operation) in
  (count, (!exactly, !at_least), !reads)

(* The counting test of bit patterns that only cut their subject: each
   clause's length is one pattern on its subject's length leaf (none for
   the last, [_]), and no rule compares it; a field its body uses is cut
   by one checked addition to the offset, none at start 0, and an
   unsized last field's length by one subtraction; a binder the body
   does not use and a skipped field cut nothing; nothing reads the
   input. *)
let cut_counts () =
  let lowered text =
    match lower_bits (checked_exn ~basis:true (with_main "f frame" text)) with
    | Ok lowered -> lowered
    | Error message -> Alcotest.fail message
  in
  let program =
    lowered
      "val frame = Bytes.buildHeap <<1:u8, 2:u8, 3:u8>>\n\
       fun g (b : bytes) = 1\n\
       fun h (b : bits) = 2\n\
       fun f (b : bytes) =\n\
      \  case b of\n\
      \    <<_:u8, x:bytes(1), unused:bytes(1)>> => g x\n\
      \  | <<y:bits(4), _:pad(4), z:bytes>> => g z * h y\n\
      \  | _ => 0\n"
  in
  let count, (exactly, at_least), reads = int_operations program in
  Alcotest.(check int) "length equal" 1 exactly;
  Alcotest.(check int) "length at least" 1 at_least;
  Alcotest.(check int) "comparisons" 0
    (count (Equality Equal_to) + count (Ordering Greater_or_equal));
  Alcotest.(check int) "offset additions" 2 (count (Arithmetic Add));
  Alcotest.(check int) "remainder subtractions" 1 (count (Arithmetic Subtract));
  Alcotest.(check int) "reads" 0 reads

(* A rule whose guard and body read one field cuts it once, in the
   guard, which gives the body the offset it computed: the rule's body
   reads the leaf the guard gives, and the field's offset is one
   addition however many readers it has.  A field only the guard reads
   is cut there and given to nothing. *)
let guard_gives_cuts () =
  let program =
    match
      lower_bits
        (checked_exn ~basis:true
           (with_main "f frame"
              "val frame = Bytes.buildHeap <<1:u8, 2:u8, 3:u8>>\n\
               fun g (b : bytes) = 1\n\
               fun f (b : bytes) =\n\
              \  case b of\n\
              \    <<_:u8, x:bytes(1), y:bytes(1)>> if g x = g y => g x\n\
              \  | _ => 0\n"))
    with
    | Ok lowered -> lowered
    | Error message -> Alcotest.fail message
  in
  let count, _, _ = int_operations program in
  Alcotest.(check int) "offset additions" 2 (count (Arithmetic Add));
  let guards =
    List.concat_map
      (fun (func : Core_ir.func) ->
        List.concat_map
          (fun (binding : Core_ir.binding) ->
            match binding.computation with
            | Match { rules; _ } -> List.filter_map (fun (rule : Core_ir.rule) -> rule.guard) rules
            | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
            | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
            | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
            | Read_element _ | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
            | Decide _ | Region_block _ | Scoped_call _ ->
                [])
          func.body.bindings)
      program.functions
  in
  match guards with
  | [ { test; gives = [ offset ] } ] ->
      Alcotest.(check int) "the test's result" 2 (List.length test.result);
      Alcotest.(check bool) "an int" true
        (Core_type.equal (Core_name.var_type offset) (Integer I32))
  | _ -> Alcotest.fail "not one guard giving one leaf"

(* [program] with [f] of the bit pattern on each subject of the matches
   its functions' own blocks hold. *)
let map_bit_patterns f (program : Core_ir.program) =
  let rec pattern : Core_ir.pattern -> Core_ir.pattern = function
    | Pat_bits bits -> Pat_bits (f bits)
    | Pat_bind { var; pattern = inner } -> Pat_bind { var; pattern = pattern inner }
    | (Pat_wildcard | Pat_constant _ | Pat_constructor _ | Pat_length _) as other -> other
  in
  let rule (rule : Core_ir.rule) = { rule with patterns = List.map pattern rule.patterns } in
  let binding (binding : Core_ir.binding) =
    match binding.computation with
    | Match { subjects; rules } ->
        { binding with computation = Match { subjects; rules = List.map rule rules } }
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
    | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _
    | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
    | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Decide _ | Region_block _ | Scoped_call _
      ->
        binding
  in
  let func (func : Core_ir.func) =
    Core_ir.updated func ~bindings:(List.map binding func.body.bindings)
  in
  { program with functions = List.map func program.functions }

(* A bit pattern names each field as what reads it needs: a value, a
   view's offset and length where they are not in scope already, a pin's
   operand; the listing shows them; and the checker refuses each way a
   pattern can name something else. *)
let bit_pattern_named () =
  let program =
    match
      lower
        (checked_exn ~basis:true
           (with_main "f (frame, 1)"
              "val frame = Bytes.buildHeap <<1:u8, 2:u8, 3:u8>>\n\
               val k = 2\n\
               fun g (b : bytes) = 1\n\
               fun f (b : bytes, p : word) =\n\
              \  case b of\n\
              \    <<n:u8, 7:i16le, ^p:u32, x:bytes(n + k max 4), y:u8, z:bytes>> if y = 3 => g x + g z\n\
              \  | _ => 0\n"))
    with
    | Ok (_, program) -> program
    | Error message -> Alcotest.fail message
  in
  let line =
    String.split_on_char '\n' (Core_print.program program)
    |> List.find_opt (fun line -> List.mem "matches" (String.split_on_char ' ' line))
    |> Option.map String.trim
  in
  Alcotest.(check (option string)) "the listing"
    (Some
       "| owner.8, offset.9, length.10 as (bytes owner.8, offset.9, length.10 matches \
        <<_n:u8, 7:i16le, ^p.7:u32, [x.11, x.12]:bytes((n + k) max 4), y.13:u8, \
        [z.14, z.15]:bytes>>) if")
    line;
  let refused what expected f =
    let answer =
      match Core_check.check (map_bit_patterns f program) with
      | Ok _ -> "accepted"
      | Error failure -> Core_check.invariant_name failure.invariant
    in
    Alcotest.(check string) what expected answer
  in
  let named f (bits : Core_ir.bit_pattern) = { bits with fields = List.map f bits.fields } in
  refused "unchanged" "accepted" Fun.id;
  refused "an owner that is an int" "operand type" (fun bits -> { bits with owner = bits.offset });
  refused "the offset for the length" "operand type" (fun bits ->
      { bits with length = bits.offset });
  refused "a field too few" "exact leaves" (fun bits -> { bits with fields = List.tl bits.fields });
  refused "a pin of another type" "operand type"
    (named (function
      | Pinned _ -> Pinned (Constant (Bool true))
      | (No_leaf | Value _ | View _) as other -> other));
  refused "a pin with no operand" "exact leaves"
    (named (function
      | Pinned _ -> No_leaf
      | (No_leaf | Value _ | View _) as other -> other));
  refused "a value named as a view" "exact leaves"
    (named (function
      | Value var -> View { offset = Some var; length = None }
      | (No_leaf | View _ | Pinned _) as other -> other));
  refused "a size's constant with no value" "scope" (fun bits -> { bits with constants = [] });
  refused "a value no field binds" "scope"
    (named (function
      | Value _ -> No_leaf
      | (No_leaf | View _ | Pinned _) as other -> other));
  refused "one variable for an offset and a length" "one definition"
    (named (function
      | View { offset; _ } -> View { offset; length = offset }
      | (No_leaf | Value _ | Pinned _) as other -> other))

(* The window loads of [program], guards and nested matches included,
   each as its width and displacement, and the number of its rules that
   have a guard. *)
let window_loads (program : Core_ir.program) =
  let loads = ref [] and guarded = ref 0 in
  let rec in_block (block : Core_ir.block) = List.iter in_binding block.bindings
  and in_binding (binding : Core_ir.binding) =
    match binding.computation with
    | Load_window { width; displacement; _ } -> loads := (width, displacement) :: !loads
    | Match { rules; _ } ->
        List.iter
          (fun (rule : Core_ir.rule) ->
            Option.iter
              (fun (guard : Core_ir.guard) ->
                incr guarded;
                in_block guard.test)
              rule.guard;
            in_block rule.body)
          rules
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
    | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
    | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
    | Read_element _ | Write_element _ | Length _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Decide _
    | Region_block _ | Scoped_call _ ->
        ()
  in
  List.iter (fun (func : Core_ir.func) -> in_block func.body) program.functions;
  (List.rev !loads, !guarded)

(* The windows a layout's fields with a value are read through, each one
   load: the telemetry header with its literals in one, a field without
   a value spanned, a 64-bit field at bit 1 alone, fields past 64 bits in
   a second window, a window after a size read from the input loaded at
   a computed base.  A rule whose pattern checks nothing beyond its
   length loads in its body and has no guard. *)
let integer_field_loads () =
  let loads ?(main = "f frame") text =
    match lower_bits (checked_exn ~basis:true (with_main main text)) with
    | Ok program -> window_loads program
    | Error message -> Alcotest.fail message
  in
  let frame = "val frame = Bytes.buildHeap <<1:u8, 2:u8, 3:u8>>\n" in
  let windows name expected (found, guarded) =
    Alcotest.(check (list (pair int int))) name expected found;
    guarded
  in
  let guarded =
    windows "telemetry header" [ (48, 0) ]
      (loads
         (frame
         ^ "fun f (b : bytes) =\n\
           \  case b of\n\
           \    <<0xA7:u8, 1:u3, flags:u5, n:u16, t:i16le, body:bytes(n max 512)>> =>\n\
           \      U8.toInt flags + U16.toInt n + I16.toInt t\n\
           \  | _ => 0\n"))
  in
  Alcotest.(check int) "telemetry guard" 1 guarded;
  let guarded =
    windows "a field without a value spanned" [ (48, 0) ]
      (loads
         (frame
         ^ "fun f (b : bytes) =\n\
           \  case b of <<a:u8, body:bytes(4), c:u8>> => U8.toInt a + U8.toInt c | _ => 0\n"))
  in
  Alcotest.(check int) "no check beyond the length, no guard" 0 guarded;
  ignore
    (windows "a 64-bit field at bit 1" [ (64, 1) ]
       (loads
          (frame
          ^ "fun f (b : bytes) =\n\
            \  case b of <<_:u1, x:u64, _:bits>> => U64.toInt (U64.andb (x, 0w1)) | _ => 0\n")));
  ignore
    (windows "a second window past 64 bits" [ (64, 0); (8, 64) ]
       (loads
          (frame
          ^ "fun f (b : bytes) =\n\
            \  case b of <<a:u32, c:u32, d:u8>> => U32.toInt (U32.andb (a, c)) + U8.toInt d\n\
            \  | _ => 0\n")));
  ignore
    (windows "a window after a size read from the input" [ (8, 0); (16, 0) ]
       (loads
          (frame
          ^ "fun f (b : bytes) =\n\
            \  case b of <<n:u8, _:bytes(n), x:u16>> => U16.toInt x | _ => 0\n")))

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

(* The counting test of the compiler's costs for polymorphic local values:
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

(* A use inside a polymorphic value's definition is lowered at that value
   instance, as Mono settled it: a known function used there, alone or
   through an alias, at the value's leaves (int, a tuple, real), and a
   function or a value declared in the definition at the instance it is
   nested in.  Each lowers to a program Core_check accepts. *)
let uses_in_values () =
  let accepted ~call text =
    let _, program = lowered_exn ~call text in
    match checked_listing program with
    | Ok _ -> ()
    | Error message -> Alcotest.fail message
  in
  accepted ~call:"t ()"
    "fun id x = x\n\
     fun t () =\n\
    \  let val f = id val g = f val h = fn x => id x\n\
    \  in (f 1, g (2, 3), h 2.5) end\n";
  accepted ~call:"t ()"
    "fun t () =\n\
    \  let val f = fn x => let fun ret () = x in ret () end\n\
    \  in (f 1, f true, f (1, 2.5)) end\n";
  accepted ~call:"t ()"
    "fun t () =\n\
    \  let\n\
    \    val f = fn x =>\n\
    \      let val g = fn y => (x, y) fun pair y = (x, y)\n\
    \      in (g 1, g 2.5, pair true) end\n\
    \  in (f true, f 3, f (1, 2.5)) end\n"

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
      match Match_check.closed closed with
      | Ok checked -> checked
      | Error errors ->
          QCheck2.Test.fail_report
            (String.concat "\n" (List.map Match_check.describe errors)))

(* Every generated program whose top-level values the evaluator computes
   lowers to a program Core_check accepts, the same twice, with exactly
   the constructions its source writes.  One whose evaluation faults is
   refused by the build before lowering. *)
let lowered_count = ref 0

let lowers_and_checks generated =
  let closed = generated_closed generated in
  match (Eval.program (Match_check.closed_program closed).typed).stopped with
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
       (Program_gen.generate ~floats:true ~objects:false) lowers_and_checks)

(* Regions.  A region is a name with no leaf: a block opens one, [at]
   places the object a constructor, [ref] or [fn] builds in the
   innermost one open, a call passes the innermost one where its callee's
   type passes one, and code takes one exactly where its type passes
   one. *)

(* A region block and [at] on each allocation it places: a ref, a
   construction and a closure, all in the block's region. *)
let region_block_and_at () =
  check_listing ~basis:true ~call:"f 1"
    "datatype t = Leaf | Node of t * int\n\
     fun f (x : int) =\n\
    \  region r limit 64 in\n\
    \    let val c = ref x at r\n\
    \        val n = Node (Leaf, x) at r\n\
    \        val k = (fn (y : int) => y + x) at r\n\
    \    in !c + k 1 end\n\
    \  end\n"
    [
      "datatype t.0 =";
      "  | Leaf";
      "  | Node of t.0, int";
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (1:int)";
      "  in (t.2)";
      "fun f.1 (x.3 : int) : (int) =";
      "  let t.15 : int = region r.4 limit 64";
      "    let c.5 : int ref = ref (x.3) at r.4";
      "    let n.6 : t.0 = Node (Leaf, x.3) at r.4";
      "    let k.11 : (int -> int) = fn k.10 (x.3) at r.4";
      "    let t.12 : int = read c.5.0";
      "    let t.13 : int = call k.10 with k.11 (1:int)";
      "    let t.14 : int = add@int t.12 t.13";
      "    in (t.14)";
      "  in (t.15)";
      "fun k.10 (y.8 : int, x.7 : int) : (int) =";
      "  let t.9 : int = add@int y.8 x.7";
      "  in (t.9)";
    ]

(* What a region's limit lowers to, as the listing gives it: the count a
   constant limit states, an integer literal or the name of a top-level
   [val], brought to a count at build time, and [computed] for any other,
   a local name bound to a literal among them. *)
let region_limits_stated_and_computed () =
  let suffix_after key line =
    let n = String.length key and m = String.length line in
    let rec find i =
      if i + n > m then None
      else if String.equal (String.sub line i n) key then
        Some (String.sub line (i + n) (m - i - n))
      else find (i + 1)
    in
    find 0
  in
  let limit text =
    let lines = String.split_on_char '\n' (listing ~call:"f 1" (text ^ "\n")) in
    match List.filter_map (suffix_after " = region ") lines with
    | [ opening ] -> (
        match suffix_after " limit " opening with
        | Some limit -> limit
        | None -> Alcotest.fail ("no limit in " ^ opening))
    | [] | _ :: _ :: _ -> Alcotest.fail ("not one region block in " ^ text)
  in
  let computed limit =
    String.length limit > 9 && String.equal (String.sub limit 0 9) "computed "
  in
  List.iter
    (fun (name, text, expected) ->
      Alcotest.(check string) name expected (limit text))
    [
      ("a literal", "fun f (x : int) = region r limit 64 in x end", "64");
      ("a negative literal", "fun f (x : int) = region r limit ~1 in x end", "0");
      ( "a top-level val",
        "val size = 4096 fun f (x : int) = region r limit size in x end",
        "4096" );
      ( "a top-level val beyond 32 bits",
        "val size : i64 = 4294967312 fun f (x : int) = region r limit size in x end",
        "4294967295" );
    ];
  List.iter
    (fun (name, text) ->
      Alcotest.(check bool) name true (computed (limit text)))
    [
      ( "a local name",
        "fun f (x : int) = let val k = 64 in region r limit k in x end end" );
      ("an argument", "fun f (x : int) = region r limit x in x end");
      ("a computation", "fun f (x : int) = region r limit x * 2 in x end");
    ]

(* A function's region parameter, whole or a component of its argument
   tuple, is no parameter leaf; a call passes the caller's innermost
   region, the block's in [f] and the region parameter in [twice]. *)
let region_parameters_and_calls () =
  check_listing ~basis:true ~call:"f 1"
    "fun cell (r : region, x : int) = !(ref x at r)\n\
     fun twice x r = cell (r, x) + cell (r, x)\n\
     fun f (x : int) = region r limit 64 in twice x r end\n"
    [
      "fun main.0 () : (int) =";
      "  let t.4 : int = call f.1 (1:int)";
      "  in (t.4)";
      "fun f.1 (x.5 : int) : (int) =";
      "  let t.8 : int = region r.6 limit 64";
      "    let t.7 : int = call twice.2 (x.5) passing r.6";
      "    in (t.7)";
      "  in (t.8)";
      "fun twice.2 region r.9 (x.10 : int) : (int) =";
      "  let t.11 : int = call cell.3 (x.10) passing r.9";
      "  let t.12 : int = call cell.3 (x.10) passing r.9";
      "  let t.13 : int = add@int t.11 t.12";
      "  in (t.13)";
      "fun cell.3 region r.14 (x.15 : int) : (int) =";
      "  let t.16 : int ref = ref (x.15) at r.14";
      "  let t.17 : int = read t.16.0";
      "  in (t.17)";
    ]

(* Function values whose type passes a region: a [fn] taking one, a known
   function used as a value and one applied to all arguments but its
   last, the region; each one's code takes a region parameter, and each
   call through it passes the block's region. *)
let function_types_passing_a_region () =
  check_listing ~basis:true ~call:"f 1"
    "fun cell (r : region, x : int) = !(ref x at r)\n\
     fun twice x r = cell (r, x) + cell (r, x)\n\
     fun f (x : int) =\n\
    \  region r limit 64 in\n\
    \    let val k = cell\n\
    \        val g = fn (s : region, y : int) => !(ref y at s)\n\
    \        val h = twice x\n\
    \    in k (r, x) + g (r, x) + h r end\n\
    \  end\n"
    [
      "fun main.0 () : (int) =";
      "  let t.4 : int = call f.1 (1:int)";
      "  in (t.4)";
      "fun f.1 (x.5 : int) : (int) =";
      "  let t.28 : int = region r.6 limit 64";
      "    let h.22 : (region -> int) = fn twice.21 (x.5)";
      "    let t.23 : int = call value object 0:((region * int) -> int) (x.5) passing r.6";
      "    let t.24 : int = call g.16 with object 1:((region * int) -> int) (x.5) passing r.6";
      "    let t.25 : int = add@int t.23 t.24";
      "    let t.26 : int = call value h.22 () passing r.6";
      "    let t.27 : int = add@int t.25 t.26";
      "    in (t.27)";
      "  in (t.28)";
      "fun cell.10 region r.8 (arg.7 : int) : (int) =";
      "  let cell.9 : int = call cell.2 (arg.7) passing r.8";
      "  in (cell.9)";
      "fun g.16 region r.13 (y.12 : int) : (int) =";
      "  let t.14 : int ref = ref (y.12) at r.13";
      "  let t.15 : int = read t.14.0";
      "  in (t.15)";
      "fun twice.21 region r.19 (arg.18 : int) : (int) =";
      "  let twice.20 : int = call twice.3 (arg.18) passing r.19";
      "  in (twice.20)";
      "fun cell.2 region r.29 (x.30 : int) : (int) =";
      "  let t.31 : int ref = ref (x.30) at r.29";
      "  let t.32 : int = read t.31.0";
      "  in (t.32)";
      "fun twice.3 region r.33 (x.34 : int) : (int) =";
      "  let t.35 : int = call cell.2 (x.34) passing r.33";
      "  let t.36 : int = call cell.2 (x.34) passing r.33";
      "  let t.37 : int = add@int t.35 t.36";
      "  in (t.37)";
    ]

(* A loop that names the region open around it takes it as its region
   parameter, passed on entry and by its self call; one that names none
   takes none. *)
let while_naming_its_region_text =
  "fun f (x : int) =\n\
  \  region r limit 64 in\n\
  \    let val c = ref 0 in\n\
  \      while !c < x do (ref 1 at r; c := !c + 1);\n\
  \      while !c > x do c := !c - 1;\n\
  \      !c\n\
  \    end\n\
  \  end\n"

let while_naming_its_region () =
  check_listing ~basis:true ~call:"f 1" while_naming_its_region_text
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (1:int)";
      "  in (t.2)";
      "fun f.1 (x.3 : int) : (int) =";
      "  let t.24 : int = region r.4 limit 64";
      "    let c.5 : int ref = ref (0:int)";
      "    let () = call while.8 (x.3, c.5) passing r.4";
      "    let () = call while.17 (x.3, c.5)";
      "    let t.23 : int = read c.5.0";
      "    in (t.23)";
      "  in (t.24)";
      "fun while.8 region r.9 (x.6 : int, c.7 : int ref) : () =";
      "  let t.10 : int = read c.7.0";
      "  let t.11 : bool = lt@int t.10 x.6";
      "  let () = match (t.11)";
      "    | true =>";
      "      let t.12 : int ref = ref (1:int) at r.9";
      "      let t.13 : int = read c.7.0";
      "      let t.14 : int = add@int t.13 1:int";
      "      let () = write c.7.0 t.14";
      "      let () = call while.8 (x.6, c.7) passing r.9";
      "      in ()";
      "    | false =>";
      "      in ()";
      "  in ()";
      "fun while.17 (x.15 : int, c.16 : int ref) : () =";
      "  let t.19 : int = read c.16.0";
      "  let t.20 : bool = gt@int t.19 x.15";
      "  let () = match (t.20)";
      "    | true =>";
      "      let t.21 : int = read c.16.0";
      "      let t.22 : int = sub@int t.21 1:int";
      "      let () = write c.16.0 t.22";
      "      let () = call while.17 (x.15, c.16)";
      "      in ()";
      "    | false =>";
      "      in ()";
      "  in ()";
    ]

(* A loop around a loop that names the region takes it to pass it on; a
   block inside a loop is the loop's own, and naming it is no naming of
   the region around the loop. *)
let nested_loops_and_blocks () =
  check_listing ~basis:true ~call:"f 1"
    "fun f (x : int) =\n\
    \  region r limit 64 in\n\
    \    let val c = ref 0 in\n\
    \      while !c < x do\n\
    \        (while !c < 0 do (ref 1 at r; ());\n\
    \         while !c < 0 do (region s limit 16 in ref 2 at s; () end);\n\
    \         c := !c + 1);\n\
    \      !c\n\
    \    end\n\
    \  end\n"
    [
      "fun main.0 () : (int) =";
      "  let t.2 : int = call f.1 (1:int)";
      "  in (t.2)";
      "fun f.1 (x.3 : int) : (int) =";
      "  let t.28 : int = region r.4 limit 64";
      "    let c.5 : int ref = ref (0:int)";
      "    let () = call while.8 (x.3, c.5) passing r.4";
      "    let t.27 : int = read c.5.0";
      "    in (t.27)";
      "  in (t.28)";
      "fun while.13 region r.14 (c.12 : int ref) : () =";
      "  let t.15 : int = read c.12.0";
      "  let t.16 : bool = lt@int t.15 0:int";
      "  let () = match (t.16)";
      "    | true =>";
      "      let t.17 : int ref = ref (1:int) at r.14";
      "      let () = call while.13 (c.12) passing r.14";
      "      in ()";
      "    | false =>";
      "      in ()";
      "  in ()";
      "fun while.19 (c.18 : int ref) : () =";
      "  let t.21 : int = read c.18.0";
      "  let t.22 : bool = lt@int t.21 0:int";
      "  let () = match (t.22)";
      "    | true =>";
      "      let () = region s.23 limit 16";
      "        let t.24 : int ref = ref (2:int) at s.23";
      "        in ()";
      "      let () = call while.19 (c.18)";
      "      in ()";
      "    | false =>";
      "      in ()";
      "  in ()";
      "fun while.8 region r.9 (x.6 : int, c.7 : int ref) : () =";
      "  let t.10 : int = read c.7.0";
      "  let t.11 : bool = lt@int t.10 x.6";
      "  let () = match (t.11)";
      "    | true =>";
      "      let () = call while.13 (c.7) passing r.9";
      "      let () = call while.19 (c.7)";
      "      let t.25 : int = read c.7.0";
      "      let t.26 : int = add@int t.25 1:int";
      "      let () = write c.7.0 t.26";
      "      let () = call while.8 (x.6, c.7) passing r.9";
      "      in ()";
      "    | false =>";
      "      in ()";
      "  in ()";
    ]

(* The seed: the loop function left without its region parameter, as a
   lifting that dropped it would leave it, is refused by validation,
   while the program as lowered is accepted. *)
let loop_without_its_region_refused () =
  let program =
    match
      lower
        (checked_exn ~basis:true (with_main "f 1" while_naming_its_region_text))
    with
    | Error message -> Alcotest.fail message
    | Ok (_, program) -> (
        match checked_listing program with
        | Ok _ -> program
        | Error message -> Alcotest.fail message)
  in
  let _, authority = Core_name.program_names () in
  let seeded =
    {
      program with
      functions =
        List.map
          (fun (func : Core_ir.func) ->
            if String.starts_with ~prefix:"while."
                 (Core_name.func_text func.name)
               && Option.is_some func.region
            then
              Core_ir.func authority ~region:None ~name:func.name ~parameters:func.parameters
                ~captured:func.captured ~results:func.results ~marks:func.marks
                ~annotations:func.annotations ~body:func.body
            else func)
          program.functions;
    }
  in
  match Core_check.check seeded with
  | Ok _ -> Alcotest.fail "the loop without its region parameter is accepted"
  | Error failure ->
      Alcotest.(check string)
        "invariant"
        "region passing: the call passes r.4 to while.8, which takes no region"
        (Core_check.invariant_name failure.invariant ^ ": " ^ failure.what)

(* [at] on a constructor that builds no object is refused at its
   instance: a unit constructor, an image singleton. *)
let placement_without_object_refused () =
  check_refusal ~basis:true ~call:"f 1"
    "datatype s = Sentinel of unit | Big of int * int\n\
     fun f (x : int) = region r limit 64 in (Sentinel () at r; x) end\n"
    ~line:2 ~column:41
    "`Sentinel` of the datatype instance s builds no object: its values \
     fill slots or are one object of the image, so they have no storage of \
     their own and need no placement; write the expression without `at`"

let () =
  Alcotest.run "lower"
    [
      ( "regions",
        [
          Alcotest.test_case "region block and at" `Quick region_block_and_at;
          Alcotest.test_case "region limits stated and computed" `Quick
            region_limits_stated_and_computed;
          Alcotest.test_case "region parameters and calls" `Quick
            region_parameters_and_calls;
          Alcotest.test_case "function types passing a region" `Quick
            function_types_passing_a_region;
          Alcotest.test_case "while naming its region" `Quick
            while_naming_its_region;
          Alcotest.test_case "nested loops and blocks" `Quick
            nested_loops_and_blocks;
          Alcotest.test_case "loop without its region refused" `Quick
            loop_without_its_region_refused;
          Alcotest.test_case "placement without object refused" `Quick
            placement_without_object_refused;
        ] );
      ( "constructs",
        [
          Alcotest.test_case "operations" `Quick operations;
          Alcotest.test_case "marks in the core program" `Quick marks_in_the_core_program;
          Alcotest.test_case "addresses compared" `Quick addresses_compared;
          Alcotest.test_case "marks of a curried fun" `Quick marks_of_a_curried_fun;
          Alcotest.test_case "marks of a val rec member" `Quick marks_of_a_val_rec_member;
          Alcotest.test_case "marks dropped on an enumeration" `Quick
            marks_dropped_on_an_enumeration;
          Alcotest.test_case "float primitives" `Quick float_primitives;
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
      ( "primitives",
        [
          Alcotest.test_case "negate and absolute" `Quick negate_and_absolute;
          Alcotest.test_case "integer operations" `Quick integer_operations;
          Alcotest.test_case "forms carry decided types" `Quick
            forms_carry_decided_types;
          Alcotest.test_case "conversions" `Quick conversions;
          Alcotest.test_case "large conversions" `Quick large_conversions;
          Alcotest.test_case "primitive binding, no call" `Quick
            primitive_binding_no_call;
          Alcotest.test_case "builder through an alias" `Quick builder_alias;
          Alcotest.test_case "builder as a value" `Quick builder_as_value;
          Alcotest.test_case "top-level fn called directly" `Quick
            top_level_fn_called_directly;
          Alcotest.test_case "top-level function value refused" `Quick
            top_level_function_value_refused;
          Alcotest.test_case "function values in constants" `Quick
            function_values_in_constants;
          Alcotest.test_case "builder written as the primitive" `Quick
            builder_written_as_primitive;
          Alcotest.test_case "builder in a top-level value" `Quick
            builder_in_top_level_value;
          Alcotest.test_case "top-level table" `Quick top_level_table;
          Alcotest.test_case "constant sharing" `Quick constant_sharing;
          Alcotest.test_case "constant objects linear" `Quick
            constant_objects_linear;
          Alcotest.test_case "texts as objects" `Quick text_objects;
          Alcotest.test_case "boxed constants" `Quick boxed_constants;
          Alcotest.test_case "wordless singletons" `Quick wordless_singletons;
          Alcotest.test_case "a nested wordless singleton" `Quick
            nested_wordless_singleton;
          Alcotest.test_case "i8 table" `Quick i8_table;
          Alcotest.test_case "builder's name in an app" `Quick
            builder_name_of_an_app;
          Alcotest.test_case "builder's body hidden" `Quick builder_body_hidden;
          Alcotest.test_case "builder's scheme checked" `Quick
            builder_scheme_checked;
          Alcotest.test_case "body-only reachability" `Quick
            body_only_reachability;
          Alcotest.test_case "bounds fault" `Quick bounds_fault;
          Alcotest.test_case "unreachable at the use" `Quick
            unreachable_at_the_use;
          Alcotest.test_case "option conversions" `Quick option_conversions;
        ] );
      ( "refusals",
        [
          Alcotest.test_case "captured words" `Quick capture_words;
          Alcotest.test_case "option words" `Quick option_words;
          Alcotest.test_case "own words" `Quick own_words;
          Alcotest.test_case "value call words" `Quick value_call_words;
          Alcotest.test_case "dead value call" `Quick dead_value_call;
          Alcotest.test_case "while words" `Quick while_words;
          Alcotest.test_case "one continuation, no limits" `Quick
            one_continuation_words;
          Alcotest.test_case "constant too large" `Quick constant_too_large;
          Alcotest.test_case "more constructs" `Quick more_constructs;
          Alcotest.test_case "hidden value" `Quick hidden_value;
          Alcotest.test_case "function values" `Quick function_values;
          Alcotest.test_case "captured values of no leaf" `Quick captured_no_leaf;
          Alcotest.test_case "wide elements" `Quick wide_elements;
          Alcotest.test_case "ref cell too large" `Quick ref_cell_too_large;
          Alcotest.test_case "closure too large" `Quick closure_too_large;
          Alcotest.test_case "object operations" `Quick object_operations;
          Alcotest.test_case "the order of a build" `Quick build_order;
          Alcotest.test_case "builds refused" `Quick build_refusals;
          Alcotest.test_case "ref operations" `Quick ref_operations;
          Alcotest.test_case "array operations" `Quick array_operations;
          Alcotest.test_case "element bound through operations" `Quick
            element_bound_through_operations;
        ] );
      ( "counting",
        [
          Alcotest.test_case "no allocation added" `Quick no_allocation_added;
          Alcotest.test_case "unreached bit patterns" `Quick
            unreached_bit_patterns;
          Alcotest.test_case "cuts of bit patterns" `Quick cut_counts;
          Alcotest.test_case "a bit pattern names what its fields give" `Quick bit_pattern_named;
          Alcotest.test_case "a guard gives its body the cuts it made" `Quick guard_gives_cuts;
          Alcotest.test_case "loads of integer fields" `Quick integer_field_loads;
          Alcotest.test_case "value constructions" `Quick value_constructions;
          Alcotest.test_case "uses in values" `Quick uses_in_values;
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
