(* Tests of the reference evaluator (Eval): the value of every top-level
   binder of small programs, each worked out by hand from SMLMicro's
   dynamic rules; each language fault at its span, at the edges of every
   integer width; evaluation order observed through which of two faulting
   operands stops first; the refusals of what the evaluator does not run
   yet; and the bound on its nesting against a tail-recursive loop that
   runs past it. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

(* A program as the elaboration stage leaves it: typed and match-checked. *)
let closed_exn text =
  let closed =
    match Basis_fixture.closed (parse_exn text) with
    | Ok closed -> closed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  match Match_check.program closed.typed with
  | Ok () -> closed
  | Error errors ->
      Alcotest.fail
        (String.concat "\n" (List.map Match_check.describe errors))

let checked_exn text = (closed_exn text).typed

(* A program, and the binder its environment gives [main], the entry. *)
let with_main text =
  let closed = closed_exn text in
  match Env.find closed.environment "main" with
  | Some (Value { var; scheme = _ }) -> (closed.typed, var)
  | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) | None ->
      Alcotest.fail "no value named main"

(* Each binder of the program as "name = value", then the stop, if
   any. *)
let run text =
  let outcome = Eval.program (checked_exn text) in
  let bound =
    List.map
      (fun (binding : Eval.binding) ->
        Value_var.name binding.var ^ " = " ^ Value_text.describe binding.value)
      (Basis_fixture.program_bindings outcome.bindings)
  in
  match outcome.stopped with
  | None -> bound
  | Some stopped -> bound @ [ Eval.describe_stop stopped ]

let case (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.(check (list string)) text expected (run text))

(* The first stop, from [Eval.describe_stop], after the given bindings. *)
let at ~line ~column ~declaration why =
  Printf.sprintf
    "%s at test.sml:%d:%d, in the declaration at test.sml:1:%d"
    why
    line
    column
    declaration

let constructs =
  [ ("val x = 1 + 2", [ "x = 3" ]);
    (* A guard on a rule of `fn` sees the pattern's variable, and a false
       one goes on with the next rule; a guard that faults stops the
       program, so the fault marks which guards ran. *)
    ( "val f = fn (SOME x) if 10 div x > 1 => x | _ => 0 \
       val r = (f NONE, f (SOME 20), f (SOME 2)) val s = f (SOME 0)",
      [ "f = fn"; "r = (0, 0, 2)";
        at ~line:1 ~column:24 ~declaration:93 "fault DivideByZero" ] );
    (* A structure's body runs where it stands; qualified names, an alias
       and `open` name the same binders. *)
    ( "structure A = struct val x = 1 structure B = struct val y = x + 1 end \
       end structure C = A val z = C.B.y + A.x val w = let open A in SOME x \
       end",
      [ "x = 1"; "y = 2"; "z = 3"; "w = SOME 1" ] );
    (* Structures in a [local] run where they stand, hidden or visible;
       the hidden part's bindings are listed with the visible part's. *)
    ( "local val one = 1 structure H = struct val k = one + 2 end in \
       structure A = struct val a = H.k + one end val b = H.k end",
      [ "one = 1"; "k = 3"; "a = 4"; "b = 3" ] );
    (* A structure in the hidden part, opened in the visible part: its
       binder is listed once, and the visible part reads it. *)
    ( "local structure A = struct val x = 1 end in open A end val y = x + 1",
      [ "x = 1"; "y = 2" ] );
    ("val u = ()", [ "u = ()" ]);
    ( "val p = (1, true, #\"c\", \"s\")",
      [ "p = (1, true, #\"c\", \"s\")" ] );
    ("val r = {b = 2, a = 1}", [ "r = (1, 2)" ]);
    ("val r = {b = 2, a = 1} val s = #a r", [ "r = (1, 2)"; "s = 1" ]);
    ("val t = #2 (1, 2)", [ "t = 2" ]);
    ("val {a, b} = {b = 2, a = 1}", [ "a = 1"; "b = 2" ]);
    ("val (a, (b, c)) = (1, (2, 3))", [ "a = 1"; "b = 2"; "c = 3" ]);
    (* Binders are listed in the order elaboration met them: a layered
       pattern's inner pattern before its name. *)
    ("val p as (a, _) = (1, 2)", [ "a = 1"; "p = (1, 2)" ]);
    ( "datatype color = Red | Green | Blue val c = Green val same = c = Green \
       val other = c <> Blue",
      [ "c = Green"; "same = true"; "other = true" ] );
    ( "datatype shape = Circle of int | Rect of int * int \
       fun area (Circle r) = 3 * r * r | area (Rect (w, h)) = w * h \
       val a = area (Rect (2, 3)) val b = area (Circle 2)",
      [ "area = fn"; "a = 6"; "b = 12" ] );
    ( "datatype t = A of int | B of t val x = B (B (A ~1))",
      [ "x = B (B (A ~1))" ] );
    ( "val l = [1, 2, 3] val m = 0 :: l",
      [ "l = [1, 2, 3]"; "m = [0, 1, 2, 3]" ] );
    ("val e = [] : int list", [ "e = []" ]);
    ( "fun length [] = 0 | length (_ :: xs) = 1 + length xs \
       val n = length [1, 2, 3]",
      [ "length = fn"; "n = 3" ] );
    ( "val n = case [1, 2] of [] => 0 | [x] => x | [x, y] => x + y \
       | _ => 99",
      [ "n = 3" ] );
    ("fun add x y = x + y val s = add 1 2", [ "add = fn"; "s = 3" ]);
    ("val v = let val a = 1 val b = a + 1 in a * b end", [ "v = 2" ]);
    ( "val v = let fun twice x = x + x in twice 4 end",
      [ "v = 8" ] );
    (* The first rule that matches wins, though a later one matches too. *)
    ( "val v = case (1, 2) of (1, _) => 1 | (_, 2) => 2 | _ => 3",
      [ "v = 1" ] );
    ( "val v = if 1 < 2 andalso 2 <= 3 then 1 else 0",
      [ "v = 1" ] );
    (* andalso and orelse leave their right operand unevaluated. *)
    ("val w = false andalso 1 div 0 = 0", [ "w = false" ]);
    ("val w = true orelse 1 div 0 = 0", [ "w = true" ]);
    ("val f = fn x => x + 1 val y = f 2", [ "f = fn"; "y = 3" ]);
    ( "local val h = 2 in val v = h * 3 end",
      [ "h = 2"; "v = 6" ] );
    ( "val rec fact = fn 0 => 1 | n => n * fact (n - 1) val f5 = fact 5",
      [ "fact = fn"; "f5 = 120" ] );
    ( "fun even 0 = true | even n = odd (n - 1) \
       and odd 0 = false | odd n = even (n - 1) val e = even 10",
      [ "even = fn"; "odd = fn"; "e = true" ] );
    ( "val lt = #\"a\" < #\"b\" val ge = #\"a\" >= #\"b\"",
      [ "lt = true"; "ge = false" ] );
    ("val n = case \"a\" of \"a\" => 1 | _ => 2", [ "n = 1" ]);
    ("val n = case #\"z\" of #\"a\" => 1 | _ => 2", [ "n = 2" ]);
    ("val v = (1; 2)", [ "v = 2" ]);
    ("val w = while false do ()", [ "w = ()" ]);
    ("val w = 0w5", [ "w = 5" ]);
    ("val n = case 0w5 of 0w5 => 1 | _ => 2", [ "n = 1" ]);
    (* A partial application is a function value until its last argument. *)
    ( "fun add3 x y z = x + y + z val v = let val f = add3 1 2 in f 3 end",
      [ "add3 = fn"; "v = 6" ] );
    (* A loop written as tail recursion runs past the nesting bound. *)
    ( "fun count (0, acc) = acc | count (n, acc) = count (n - 1, acc + 1) \
       val c = count (300000, 0)",
      [ "count = fn"; "c = 300000" ] );
    ( "fun deep 0 = 0 | deep n = 1 + deep (n - 1) val d = deep 1000",
      [ "deep = fn"; "d = 1000" ] ) ]

let overflow = "fault Overflow"

let divide_by_zero = "fault DivideByZero"

(* Each integer width at its edges: a signed type faults just past them, an
   unsigned type wraps. *)
let widths =
  [ ("val x = 2147483647 + 0", [ "x = 2147483647" ]);
    ( "val x = 2147483647 + 1",
      [ at ~line:1 ~column:9 ~declaration:1 overflow ] );
    ( "val x = ~2147483648 - 1",
      [ at ~line:1 ~column:9 ~declaration:1 overflow ] );
    ( "val x = 65536 * 32768",
      [ at ~line:1 ~column:9 ~declaration:1 overflow ] );
    ("val x = 65536 * ~32768", [ "x = ~2147483648" ]);
    ("val x : i8 = 127 val y : i8 = ~128", [ "x = 127"; "y = ~128" ]);
    ( "val x : i8 = 127 + 1",
      [ at ~line:1 ~column:14 ~declaration:1 overflow ] );
    ( "val x : i8 = ~128 - 1",
      [ at ~line:1 ~column:14 ~declaration:1 overflow ] );
    ( "val x : i16 = 32767 + 1",
      [ at ~line:1 ~column:15 ~declaration:1 overflow ] );
    ("val x : i16 = ~32768 + 0", [ "x = ~32768" ]);
    ( "val x : i64 = 9223372036854775807 + 1",
      [ at ~line:1 ~column:15 ~declaration:1 overflow ] );
    ( "val x : i64 = ~9223372036854775808 - 1",
      [ at ~line:1 ~column:15 ~declaration:1 overflow ] );
    ( "val x : i64 = 4294967296 * 4294967296",
      [ at ~line:1 ~column:15 ~declaration:1 overflow ] );
    ( "val x : i64 = 4294967296 * ~2147483648",
      [ "x = ~9223372036854775808" ] );
    ("val x : u8 = 255 + 1", [ "x = 0" ]);
    ("val x : u8 = 0 - 1", [ "x = 255" ]);
    ("val x : u8 = 16 * 17", [ "x = 16" ]);
    ("val x : u16 = 65535 + 1", [ "x = 0" ]);
    ("val x = 0w0 - 0w1", [ "x = 4294967295" ]);
    ("val x : u32 = 4294967295 + 2", [ "x = 1" ]);
    ("val x : u64 = 18446744073709551615 + 1", [ "x = 0" ]);
    ("val x : u64 = 0 - 1", [ "x = 18446744073709551615" ]);
    ("val x : u64 = 4294967296 * 4294967296", [ "x = 0" ]);
    ( "val x : u64 = 18446744073709551615 * 18446744073709551615",
      [ "x = 1" ] ) ]

(* div and mod floor; a zero divisor faults; the signed minimum divided by
   ~1 overflows, and modulo ~1 is 0. *)
let division =
  [ ( "val a = ~7 div 2 val b = ~7 mod 2 val c = 7 div ~2 val d = 7 mod ~2",
      [ "a = ~4"; "b = 1"; "c = ~4"; "d = ~1" ] );
    ( "val a = 7 div 2 val b = ~7 div ~2 val c = ~7 mod ~2",
      [ "a = 3"; "b = 3"; "c = ~1" ] );
    ( "val a = 1 div 0",
      [ at ~line:1 ~column:9 ~declaration:1 divide_by_zero ] );
    ( "val a = 1 mod 0",
      [ at ~line:1 ~column:9 ~declaration:1 divide_by_zero ] );
    ( "val a : u8 = 1 div 0",
      [ at ~line:1 ~column:14 ~declaration:1 divide_by_zero ] );
    ( "val a = ~2147483648 div ~1",
      [ at ~line:1 ~column:9 ~declaration:1 overflow ] );
    ("val a = ~2147483648 mod ~1", [ "a = 0" ]);
    ( "val a : i64 = ~9223372036854775808 div ~1",
      [ at ~line:1 ~column:15 ~declaration:1 overflow ] );
    ( "val a : u64 = 18446744073709551615 div 2",
      [ "a = 9223372036854775807" ] ) ]

(* Left to right, observed through the fault that stops first. *)
let order =
  [ ( "val v = (1 div 0) + (2147483647 + 1)",
      [ at ~line:1 ~column:10 ~declaration:1 divide_by_zero ] );
    ( "val v = (2147483647 + 1) + (1 div 0)",
      [ at ~line:1 ~column:10 ~declaration:1 overflow ] );
    ( "val t = (1 div 0, 2147483647 + 1)",
      [ at ~line:1 ~column:10 ~declaration:1 divide_by_zero ] );
    ( "val r = {b = 2147483647 + 1, a = 1 div 0}",
      [ at ~line:1 ~column:14 ~declaration:1 overflow ] );
    ( "val l = [1, 1 div 0, 2147483647 + 1]",
      [ at ~line:1 ~column:13 ~declaration:1 divide_by_zero ] );
    (* = on unit evaluates both operands, left to right. *)
    ("val b = () = ()", [ "b = true" ]);
    ( "val b = () = (1 div 0; ())",
      [ at ~line:1 ~column:15 ~declaration:1 divide_by_zero ] );
    ( "val b = (2147483647 + 1; ()) <> (1 div 0; ())",
      [ at ~line:1 ~column:10 ~declaration:1 overflow ] );
    (* The bindings before a stop keep their values; none after it runs. *)
    ( "val a = 1 val b = 1 div 0 val c = 3",
      [ "a = 1";
        "fault DivideByZero at test.sml:1:19, in the declaration at \
         test.sml:1:11" ] );
    (* A function's argument is evaluated before it is applied. *)
    ( "fun f x = 0 val v = f (1 div 0)",
      [ "f = fn";
        "fault DivideByZero at test.sml:1:24, in the declaration at \
         test.sml:1:13" ] ) ]

(* A function value may sit in data: `o` applies `General.compose` to the
   pair of its operands, two functions (lowering refuses such a value only where
   a function needs a constant). *)
let functions_in_data =
  [ ( "val h = (fn x => x + 1) o (fn x => x * 2) val v = h 3",
      [ "h = fn"; "v = 7" ] );
    ( "val h = Option.compose (fn x => x + 1, fn x => SOME (x * 2)) val v = \
       h 3 val w = h 0",
      [ "h = fn"; "v = SOME 7"; "w = SOME 1" ] );
    ( "val p = (fn x => x + 1, 1) val v = #1 p (#2 p)",
      [ "p = (fn, 1)"; "v = 2" ] );
    ( "datatype f = F of int -> int val v = F (fn x => x) val w = case v of \
       F g => g 4",
      [ "v = F fn"; "w = 4" ] );
    ( "val l = [fn x => x + 1, fn x => x * 2] val v = map (fn f => f 5) l",
      [ "l = [fn, fn]"; "v = [6, 10]" ] ) ]

(* What [main ()] gives when the program runs, after its top-level
   values (Eval.program's entry): its value, or why it stopped.
   [run_entry] runs a program already typed, with [main] its entry. *)
let run_entry typed main =
  match (Eval.program ~entry:main typed).entry with
  | Some (Ok value) -> Value_text.describe value
  | Some (Error stopped) -> Eval.describe_stop stopped
  | None -> Alcotest.fail "the top-level declarations stopped"

let run_main text =
  let typed, main = with_main text in
  run_entry typed main

(* Opaque ascription leaves no trace: a call through a signature, at an
   instance of the declared scheme, runs the structure's own function. *)
let signatures =
  [ ( "structure S :> sig val twice : (int -> int) -> int -> int \
       val step : int -> int end = struct fun bump x = x + 1 \
       fun step n = bump n fun twice f x = f (f x) end \
       fun main () = S.twice S.step 40",
      "42" );
    (* An abstract type runs as its representation, and a constructor met
       by a value specification builds as itself. *)
    ( "structure T :> sig type t val zero : t val add : t * int -> t \
       val total : t -> int end = struct type t = int * int \
       val zero = (0, 0) fun add ((s, c), n) = (s + n, c + 1) \
       fun total (s, c) = s * 100 + c end \
       structure K :> sig type t val A : t val B : int -> t \
       val size : t -> int end = struct datatype t = A | B of int \
       fun size A = 0 | size (B n) = n end \
       fun main () = T.total (T.add (T.add (T.zero, 3), 4)) + K.size (K.B 5)",
      "707" );
    ( "structure P :> sig eqtype pin val led : pin val next : pin -> pin \
       end = struct type pin = int val led = 13 fun next p = p + 1 end \
       fun main () = if P.next (P.next P.led) <> P.led then 1 else 0",
      "1" );
    (* Transparent ascription and nested structures leave no trace
       either: a client of a nested structure's type uses its
       representation. *)
    ( "structure Outer : sig structure Inner : sig type t \
       val make : int -> t val get : t -> int end \
       val twice : Inner.t -> int end = struct structure Inner = struct \
       type t = int * int fun make n = (n, n) fun get (a, b) = a + b end \
       fun twice t = 2 * Inner.get t end \
       fun main () = Outer.twice (Outer.Inner.make 5) + #1 (Outer.Inner.make 1)",
      "21" );
    (* A datatype an [include]d signature specifies is matched on by its
       constructors. *)
    ( "signature ERR = sig datatype err = Short | Bad of int end \
       structure P :> sig include ERR val check : int -> (int, err) result \
       end = struct datatype err = Short | Bad of int fun check n = \
       if n < 0 then Err (Bad n) else if n < 10 then Err Short else Ok n end \
       fun code r = case r of Ok n => n | Err P.Short => 1 \
       | Err (P.Bad n) => n \
       fun main () = code (P.check 42) + code (P.check 3) + code (P.check ~7)",
      "36" );
    (* A structure two levels down, its error datatype sealed twice, each
       time with its constructors in another order. *)
    ( "structure Outer :> sig structure A : sig structure B : sig \
       datatype error = Bad of int | Short val check : int -> error end end \
       end = struct structure A = struct structure B :> sig \
       datatype error = Short | Bad of int val check : int -> error end = \
       struct datatype error = Short | Bad of int \
       fun check n = if n < 10 then Short else Bad n end end end \
       fun code Outer.A.B.Short = 1 | code (Outer.A.B.Bad n) = n \
       fun main () = code (Outer.A.B.check 3) + code (Outer.A.B.check 40)",
      "41" ) ]


let main_case (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.(check string) text expected (run_main text))

(* A top-level value may not create, read or update a ref; a function that would
   is a value, and a branch not taken refuses nothing. *)
let state_replacement =
  " (create the state in the process that uses it; for a table, a vector \
   built by Vector.tabulate or Vector.fromList)"

let refs_at_build_time =
  [ ( "val c = ref 0",
      [ at ~line:1 ~column:9 ~declaration:1
          ("unsupported: creating a ref, which build-time evaluation may not \
            run" ^ state_replacement) ] );
    ( "fun incr r = r := !r + 1 val v = if true then 1 else !(ref 2)",
      [ "incr = fn"; "v = 1" ] ) ]

(* Builds and parse forms at build time: a heap build's three phases, each
   phase's fault at its segment, and a parse form's three arms with their
   binders, the reason a constructor of Parse.failure. *)
let builds_at_build_time =
  [ ( "val b = Bytes.buildHeap <<1:u8, 0x0203:u16, ~1:i4, 5:u4>> \
       val n = parse b with <<1:u8, _:u16, rest:bytes>> of Done u => u \
       | Need k => k | Bad (_, i) => i",
      [ "b = <<0x1:u8, 0x2:u8, 0x3:u8, 0xF5:u8>>"; "n = 32" ] );
    ( "val b = Bytes.buildHeap <<7:u8>> \
       val n = parse b with <<_:u8, y:u16>> of Done u => u | Need k => k \
       | Bad (_, i) => i",
      [ "b = <<0x7:u8>>"; "n = 16" ] );
    ( "val b = Bytes.buildHeap <<7:u8>> \
       val r = parse b with <<3:u8>> of Done _ => NONE | Need _ => NONE \
       | Bad (r, i) => SOME (r, i)",
      [ "b = <<0x7:u8>>"; "r = SOME (Literal, 0)" ] );
    (* An integer outside its field. *)
    ( "fun f (x : u8) = Bytes.buildHeap <<x:u4, 0:u4>> val b = f 0w16",
      [ "f = fn"; at ~line:1 ~column:36 ~declaration:49 "fault Overflow" ] );
    (* A size whose name's value does not fit int, then one that divides
       by zero: the first phase, before the later operands. *)
    ( "fun f (n : u32) = Bytes.buildHeap <<0:u8, _:pad(n)>> \
       val b = f 0w3000000000",
      [ "f = fn"; at ~line:1 ~column:45 ~declaration:54 "fault Overflow" ] );
    ( "fun f (z : int) = Bytes.buildHeap <<_:pad(8 div z)>> val b = f 0",
      [ "f = fn";
        at ~line:1 ~column:39 ~declaration:54 "fault DivideByZero" ] );
    (* A negative size, then a value that is not whole bytes. *)
    ( "fun f (n : int) = Bytes.buildHeap <<_:pad(n)>> val b = f ~1",
      [ "f = fn"; at ~line:1 ~column:39 ~declaration:48 "fault Bounds" ] );
    ( "fun f (n : int) = Bytes.buildHeap <<_:pad(n)>> val b = f 4",
      [ "f = fn"; at ~line:1 ~column:19 ~declaration:48 "fault Bounds" ] );
    ( "fun f (b : bytes) = parse b with <<x:u8>> of Done n => n | Need k => \
       k | Bad (_, i) => i val r = Parse.Length",
      [ "f = fn"; "r = Length" ] ) ]

(* Refs as the program runs them: one cell per [ref], shared by every
   value that names it, [:=] after both operands, a closure that keeps
   its cell, and a cycle through a ref. *)
let refs_at_run_time =
  [ ( "fun counter () = let val c = ref 0 in fn () => (c := !c + 1; !c) end \
       fun main () = let val a = counter () val b = counter () in (a (), a \
       (), b ()) end",
      "(1, 2, 1)" );
    ("fun main () = let val r = ref 1 val s = r in s := 5; !r end", "5");
    (* The entry is the binder the program's environment names: a later
       [main] in a [local]'s hidden part, or in a structure, is not it. *)
    ( "fun main () = 1 local fun main () = 2 in val two = main () end",
      "1" );
    ("fun main () = 1 structure S = struct fun main () = 2 end", "1");
    ( "fun main () = let val r = ref 1 val s = ref 1 in s := 5; (!r, !s) end",
      "(1, 5)" );
    ("fun main () = let val r = ref 0 in r := (r := 1; 2); !r end", "2");
    ( "fun main () = let val r = ref (SOME 3) in case r of ref NONE => 0 | \
       ref (SOME x) => x end",
      "3" );
    ( "fun main () = let val r = ref [1] in General.assign (r, 2 :: !r); r \
       end",
      "ref [2, 1]" );
    ( "datatype node = Node of int * node option ref fun main () = let val r \
       = ref NONE val n = Node (1, r) in r := SOME n; n end",
      "Node (1, ref (SOME (Node (1, ref ...))))" );
    ( "fun main () = let val r = ref 1 in !r div 0 end",
      "fault DivideByZero at test.sml:1:36, in the declaration at \
       test.sml:1:5" ) ]

(* Vectors at build time: the evaluator's own
   [fromList], [tabulate], [sub] and [length], [tabulate] applying its
   function in increasing index order, [Bounds] where SML raises
   [Subscript] or [Size], a vector inside other
   values, and Basis code over them: an update, a map, a concatenation
   and a fold, and an update outside the vector. *)
let vectors =
  [ ( "val v = Vector.fromList [1, 2, 3] val n = Vector.length v val x = \
       Vector.sub (v, 2)",
      [ "v = vector [1, 2, 3]"; "n = 3"; "x = 3" ] );
    ( "val v = Vector.tabulate (4, fn i => i * i)",
      [ "v = vector [0, 1, 4, 9]" ] );
    ("val e : int vector = vector []", [ "e = vector []" ]);
    ( "val p = (vector [SOME 1, NONE], [vector [true]])",
      [ "p = (vector [SOME 1, NONE], [vector [true]])" ] );
    ( "val v = vector [vector [1], vector []] val n = Vector.length \
       (Vector.sub (v, 1))",
      [ "v = vector [vector [1], vector []]"; "n = 0" ] );
    ( "val v = vector [1] val x = Vector.sub (v, 1)",
      [ "v = vector [1]";
        at ~line:1 ~column:28 ~declaration:20 "fault Bounds" ] );
    ( "val v = vector [1] val x = Vector.sub (v, ~1)",
      [ "v = vector [1]";
        at ~line:1 ~column:28 ~declaration:20 "fault Bounds" ] );
    ( "val v = Vector.tabulate (~1, fn i => i)",
      [ at ~line:1 ~column:9 ~declaration:1 "fault Bounds" ] );
    ( "val v = Vector.tabulate (3, fn 1 => 1 div 0 | 2 => Option.valOf NONE | \
       i => i)",
      [ at ~line:1 ~column:37 ~declaration:1 "fault DivideByZero" ] );
    ( "val v = Vector.update (vector [1, 2, 3], 1, 9) val w = Vector.map (fn \
       x => x * 2) v val c = Vector.concat [v, w] val s = Vector.foldr (fn \
       (x, a) => x :: a) [] c",
      [ "v = vector [1, 9, 3]"; "w = vector [2, 18, 6]";
        "c = vector [1, 9, 3, 2, 18, 6]"; "s = [1, 9, 3, 2, 18, 6]" ] );
    ( "val v = Vector.update (vector [1], 1, 0)",
      [ "fault Bounds at basis/vector.sml:135:42, in the declaration at \
         test.sml:1:1" ] ) ]

(* Arrays at build time: creating one is refused with a diagnostic that names
   its replacement; a function that would is a value. *)
let arrays_at_build_time =
  [ ( "val a = Array.array (3, 0)",
      [ at ~line:1 ~column:9 ~declaration:1
          ("unsupported: creating an array, which build-time evaluation may \
            not run" ^ state_replacement) ] );
    ( "val a = Array.fromList [1]",
      [ at ~line:1 ~column:9 ~declaration:1
          ("unsupported: creating an array, which build-time evaluation may \
            not run" ^ state_replacement) ] );
    ( "val a = Array.tabulate (2, fn i => i)",
      [ at ~line:1 ~column:9 ~declaration:1
          ("unsupported: creating an array, which build-time evaluation may \
            not run" ^ state_replacement) ] );
    ( "fun f n = Array.length (Array.array (n, 0)) val v = if false then f 1 \
       else 2",
      [ "f = fn"; "v = 2" ] ) ]

(* Arrays and vectors as the program runs them: one array per creation,
   shared by every value that names it, [Bounds] outside it or for a
   negative length, a vector that the array's later updates leave
   alone, the Basis builders and copies, and a copy past the
   destination's end. *)
let arrays_at_run_time =
  [ ( "fun main () = let val a = Array.array (3, 0) in Array.update (a, 1, \
       5); (Array.sub (a, 1), Array.length a, a) end",
      "(5, 3, Array.fromList [0, 5, 0])" );
    ( "fun main () = let val a = Array.array (2, 0) val b = a in Array.update \
       (b, 0, 7); Array.sub (a, 0) end",
      "7" );
    ( "fun main () = let val a = Array.array (2, 0) val v = Vector.tabulate \
       (2, fn i => Array.sub (a, i)) in Array.update (a, 0, 1); (v, a) end",
      "(vector [0, 0], Array.fromList [1, 0])" );
    ( "fun main () = let val a = Array.array (2, 0) in (a, a) end",
      "(Array.fromList [0, 0], Array.fromList ...)" );
    ( "fun main () = Array.sub (Array.array (3, 0), 3)",
      "fault Bounds at test.sml:1:15, in the declaration at test.sml:1:5" );
    ( "fun main () = Array.update (Array.array (3, 0), ~1, 0)",
      "fault Bounds at test.sml:1:15, in the declaration at test.sml:1:5" );
    ( "fun main () = Array.array (~1, 0)",
      "fault Bounds at test.sml:1:15, in the declaration at test.sml:1:5" );
    ( "fun main () = Vector.sub (Vector.tabulate (3, fn i => i + 1), 2)",
      "3" );
    ( "fun main () = let val a = Array.fromList [1, 2, 3] val b = \
       Array.tabulate (4, fn i => i * 10) in Array.copy {src = a, dst = b, di \
       = 1}; (Array.vector b, a) end",
      "(vector [0, 1, 2, 3], Array.fromList [1, 2, 3])" );
    ( "fun main () = Array.copy {src = Array.array (2, 0), dst = Array.array \
       (2, 0), di = 1}",
      "fault Bounds at basis/array.sml:83:56, in the declaration at \
       test.sml:1:5" ) ]

let unsupported =
  [ (* The operands are evaluated before the Basis function is reached. *)
    ( "val l = [1 div 0] @ [2]",
      [ at ~line:1 ~column:10 ~declaration:1 divide_by_zero ] );
    (* A branch not taken refuses nothing. *)
    ("val v = if true then [1] else [1] @ [2]", [ "v = [1]" ]) ]

(* A float literal is its pattern, rounded once into the format its type
   selects; the conversion's own vectors are
   in test_float_literal.  The operations run at the type typing gives
   them; their own vectors are in test_float_arithmetic. *)
let floats =
  [ ( "val r = 1.5 val f : f32 = 1.5 val z = ~0.0",
      [ "r = Real.fromBits 0wx3FF8000000000000";
        "f = F32.fromBits 0wx3FC00000";
        "z = Real.fromBits 0wx8000000000000000" ] );
    (* Just below a binary32 midpoint that binary64 holds: one rounding
       gives 3F800001, two would give 3F800002. *)
    ( "val f : f32 = 1.00000017881393432617187499 val r = \
       1.00000017881393432617187499",
      [ "f = F32.fromBits 0wx3F800001";
        "r = Real.fromBits 0wx3FF0000030000000" ] );
    ( "val p = (SOME 4.9E~324, [1E~400 : f32])",
      [ "p = (SOME (Real.fromBits 0wx0000000000000001), \
         [F32.fromBits 0wx00000000])" ] );
    ( "fun id (x : f32) = x val v = id 3.4028235E38",
      [ "id = fn"; "v = F32.fromBits 0wx7F7FFFFF" ] );
    ( "val v = 1.0 + 2.0 val w : f32 = 0.1 + 0.2 val x = 0.1 + 0.2",
      [ "v = Real.fromBits 0wx4008000000000000";
        "w = F32.fromBits 0wx3E99999A";
        "x = Real.fromBits 0wx3FD3333333333334" ] );
    (* An f32 operation rounds into f32 when its type comes from a binder's
       annotation, not from a literal's. *)
    ( "fun third (x : f32) = x / 3.0 val t = third 1.0",
      [ "third = fn"; "t = F32.fromBits 0wx3EAAAAAB" ] );
    (* Never a fault: infinities, a canonical NaN, and negative zero. *)
    ( "val i = 1.0 / ~0.0 val n = 0.0 / 0.0 val z = ~0.0 + 0.0 val m = 0.0 \
       * ~1.0 val g : f32 = 3.4028235E38 * 2.0",
      [ "i = Real.fromBits 0wxFFF0000000000000";
        "n = Real.fromBits 0wx7FF8000000000000";
        "z = Real.fromBits 0wx0000000000000000";
        "m = Real.fromBits 0wx8000000000000000";
        "g = F32.fromBits 0wx7F800000" ] );
    (* `~` and `abs` act on the sign bit alone, so `~` of the canonical NaN
       is a negative NaN; arithmetic on it gives the canonical NaN back. *)
    ( "val n = ~ (0.0 / 0.0) val p = n * 1.0 val a = abs ~1.5 val z : f32 = \
       ~ 0.0",
      [ "n = Real.fromBits 0wxFFF8000000000000";
        "p = Real.fromBits 0wx7FF8000000000000";
        "a = Real.fromBits 0wx3FF8000000000000";
        "z = F32.fromBits 0wx80000000" ] );
    (* Ordering: false with a NaN on either side; the zeros are equal. *)
    ( "val nan = 0.0 / 0.0 val a = nan < 1.0 val b = nan >= nan val c = ~0.0 \
       < 0.0 val d = ~0.0 <= 0.0 val e = (1.0 : f32) > 0.5",
      [ "nan = Real.fromBits 0wx7FF8000000000000";
        "a = false";
        "b = false";
        "c = false";
        "d = true";
        "e = true" ] ) ]

(* `@` runs the Basis's own `List.append`, whatever `List` means where it
   is written. *)
let fixed_names =
  [ ("val l = [1] @ [2, 3]", [ "l = [1, 2, 3]" ]);
    ( "structure List = struct fun append (x, _) = x end val l = [1] @ [2]",
      [ "append = fn"; "l = [1, 2]" ] );
    ("val x = 1 before ()", [ "x = 1" ]) ]

(* `val*`: the `case` it means binds an
   `Ok` and passes an `Err` on, with the initial `result`'s constructors
   whatever the program binds under their names. *)
let val_star =
  [ ( "fun first b = if b > 0 then Ok b else Err b fun second a = Ok (a * \
       2) val r = let val* a = first 3 val* c = second a val d = c + 1 in Ok \
       (a, c, d) end",
      [ "first = fn"; "second = fn"; "r = Ok (3, 6, 7)" ] );
    (* An `Err` from the first ends the `let`: the second's definition,
       which faults when evaluated, is not. *)
    ( "fun first b = if b > 0 then Ok b else Err b val r = let val* a = \
       first ~1 val* c = Ok (a div 0) in Ok (a, c) end",
      [ "first = fn"; "r = Err ~1" ] );
    ( "fun fail x = Err x fun succeed x = Ok x datatype mine = Ok | Err \
       type r = (int, int) result val r : r = let val* a = fail 5 in \
       succeed a end val s : r = let val* a = succeed 1 in succeed (a + 1) \
       end",
      [ "fail = fn"; "succeed = fn"; "r = Err 5"; "s = Ok 2" ] );
    ( "val r = let val* x = Result.fromOption 0 (SOME 4) in Ok (x + 1) end \
       val s = let val* x = Result.fromOption 7 (NONE : int option) in Ok x \
       end",
      [ "r = Ok 5"; "s = Err 7" ] );
    (* `val*?` is `val` before the identifier `*?`, as in SML. *)
    ( "val r : (int, int) result = let val*? = Err 1 in Ok 0 end",
      [ "r = Ok 0" ] ) ]

(* The declarations after a `val*` and the body stand in the `Ok` rule, in
   tail position: a loop through a `val*` that calls itself last runs a
   million iterations, ten times the evaluator's bound on open
   evaluations.  It fails when the body is placed outside the `Ok` rule.
   Its steps pass the step bound, which this test lifts. *)
let val_star_loop () =
  let text =
    "fun loop 0 = Ok 0 | loop n = let val* m = Ok (n - 1) in loop m end val \
     r : (int, int) result = loop 1000000"
  in
  let outcome = Eval.program ~step_bound:max_int (checked_exn text) in
  Alcotest.(check (list string))
    "values"
    [ "loop = fn"; "r = Ok 0" ]
    (List.map
       (fun (binding : Eval.binding) ->
         Value_var.name binding.var ^ " = " ^ Value_text.describe binding.value)
       (Basis_fixture.program_bindings outcome.bindings));
  Alcotest.(check bool) "ended" true (Option.is_none outcome.stopped)

let too_deep () =
  let text =
    "fun deep 0 = 0 | deep n = 1 + deep (n - 1) val d = deep 1000000"
  in
  match run text with
  | [ "deep = fn"; stop ] ->
      let expected =
        Printf.sprintf "more than %d evaluations open" Eval.max_depth
      in
      Alcotest.(check bool)
        stop
        true
        (String.starts_with ~prefix:expected stop)
  | other -> Alcotest.failf "unexpected: %s" (String.concat "; " other)

(* The host stack an evaluation level takes does not grow with the width
   of a tuple: a recursion through the last component of a tuple 2000
   wide, 1000 deep, runs within a host stack of 32 MiB, far less than
   OCaml's default.  It fails when the components of a tuple are
   evaluated by a recursion that keeps a host frame per component. *)
let wide_components () =
  let zeros = String.concat ", " (List.init 1999 (fun _ -> "0")) in
  let text =
    Printf.sprintf
      "fun f 0 = 0 | f n = #2000 (%s, f (n - 1)) val d = f 1000"
      zeros
  in
  let program = checked_exn text in
  let default = Gc.get () in
  Gc.set { default with stack_limit = 4 * 1024 * 1024 };
  let outcome =
    Fun.protect
      ~finally:(fun () -> Gc.set default)
      (fun () -> Eval.program program)
  in
  Alcotest.(check (list string))
    "values"
    [ "f = fn"; "d = 0" ]
    (List.map
       (fun (binding : Eval.binding) ->
         Value_var.name binding.var ^ " = " ^ Value_text.describe binding.value)
       (Basis_fixture.program_bindings outcome.bindings))

(* The build-time step bound, over all declarations together,
   reached here with a smaller bound so that nothing runs long; the
   endless loop at the real bound is the end-to-end test's, which a
   deadline guards. *)

let steps_of program = (Eval.program program).steps

let program_values (outcome : Eval.outcome) =
  List.map
    (fun (binding : Eval.binding) ->
      Value_var.name binding.var ^ " = " ^ Value_text.describe binding.value)
    (Basis_fixture.program_bindings outcome.bindings)
  @ Option.to_list (Option.map Eval.describe_stop outcome.stopped)

let step_bound_met_and_exceeded () =
  let one = checked_exn "val x = 1" and two = checked_exn "val x = 1 val y = 2" in
  (* The declaration, the literal and the pattern. *)
  Alcotest.(check int) "steps of val y = 2" 3 (steps_of two - steps_of one);
  let needed = steps_of two in
  Alcotest.(check (list string))
    "the bound met"
    [ "x = 1"; "y = 2" ]
    (program_values (Eval.program ~step_bound:needed two));
  (* The second declaration's pattern is its last step. *)
  Alcotest.(check (list string))
    "one step past"
    [ "x = 1";
      at ~line:1 ~column:15 ~declaration:11
        (Printf.sprintf
           "more than %d steps, the build-time step bound of all top-level \
            values together (do less work at build time, or compute the \
            value in the process)"
           (needed - 1)) ]
    (program_values (Eval.program ~step_bound:(needed - 1) two))

(* What one step may allocate, the figure behind the bound's limit on
   memory: a list that grows without end and a chain of closures, each
   run to a bound of 1,000,000 steps, allocate at most 400 bytes a step on
   the host, garbage included. *)
let allocation_per_step text () =
  let program = checked_exn text in
  let bound = 1_000_000 in
  let before = Gc.allocated_bytes () in
  let outcome = Eval.program ~step_bound:bound program in
  let per_step = (Gc.allocated_bytes () -. before) /. float_of_int bound in
  Alcotest.(check (option int))
    "the step bound met"
    (Some bound)
    (Option.bind outcome.stopped (fun (stopped : Eval.stopped) ->
         match stopped.stop with
         | Step_bound b -> Some b
         | Fault _ | Unsupported _ | Too_deep | Region_ended _
         | Region_stored _ ->
             None));
  if per_step > 400. then
    Alcotest.failf "%.1f bytes allocated a step, above 400" per_step

(* A short text compared with a long one is of the work of the short one. *)
let ordered_beside_a_long_text =
  Printf.sprintf
    "val big = \"%s\" val x = let fun go (n : int, less : bool) : int = go (n + 1, \"b\" < big) \
     in go (0, true) end"
    (String.make 100_000 'a')

let joined_without_end =
  "val x = let fun grow (s : string) : int = grow (s ^ s) in grow \"ab\" end"

let endless_list =
  "val x = let fun grow (n : int, acc : int list) : int list = grow (n + 1, \
   n :: acc) in grow (0, []) end"

let closure_chain =
  "val x = let fun chain (g : int -> int) (n : int) : int = chain (fn y => g \
   (y + n)) (n + 1) in chain (fn y => y) 0 end"

(* Evaluating a literal makes no copy of its text, whatever its length. *)
let long_literal =
  Printf.sprintf
    "val x = let fun keep (n : int, acc : string list) : int = keep (n + 1, \
     [\"%s\"]) in keep (0, []) end"
    (String.make 100_000 'z')

(* A length is charged as steps before anything of that length is
   allocated, so a huge one meets the step bound and allocates nothing. *)
let huge_lengths () =
  (* The Basis's steps and a thousand more. *)
  let bound = steps_of (checked_exn "val v = 0") + 1000 in
  Alcotest.(check (list string))
    "a huge vector at build time"
    [ at ~line:1 ~column:9 ~declaration:1
        (Printf.sprintf
           "more than %d steps, the build-time step bound of all top-level \
            values together (do less work at build time, or compute the \
            value in the process)"
           bound) ]
    (program_values
       (Eval.program ~step_bound:bound
          (checked_exn "val v = Vector.tabulate (2000000000, fn i => i)")));
  let typed, main =
    with_main "fun main () = Array.length (Array.array (2000000000, 0))"
  in
  match (Eval.program ~step_bound:bound ~entry:main typed).entry
  with
  | Some (Error stopped) -> (
      match stopped.stop with
      | Step_bound b when b = bound -> ()
      | Step_bound _ | Fault _ | Unsupported _ | Too_deep | Region_ended _
      | Region_stored _ ->
          Alcotest.fail (Eval.describe_stop stopped))
  | Some (Ok value) -> Alcotest.fail (Value_text.describe value)
  | None -> Alcotest.fail "the top-level declarations stopped"

(* [Vector.fromList] takes a step per element; the function
   [Vector.tabulate] applies is evaluated one deeper, so a recursion
   through it meets the depth bound. *)
let vector_work () =
  let ten = "val l = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10] " in
  Alcotest.(check int)
    "steps of fromList over ten elements"
    10
    (steps_of (checked_exn (ten ^ "val v : int vector = Vector.fromList l"))
    - steps_of (checked_exn (ten ^ "val v : int vector = Vector.fromList []")));
  match
    (Eval.program
       (checked_exn
          "fun f n = Vector.length (Vector.tabulate (1, fn _ => f (n + 1))) \
           val v = f 0"))
      .stopped
  with
  | Some stopped -> (
      match stopped.stop with
      | Too_deep -> ()
      | Fault _ | Unsupported _ | Step_bound _ | Region_ended _
      | Region_stored _ ->
          Alcotest.fail (Eval.describe_stop stopped))
  | None -> Alcotest.fail "no stop"

(* Every object a run builds (a constructed value, a vector, a function
   value) holds a stamp no other object holds: two objects with one stamp
   are one object, here a vector shared by half the list, and the separate
   ones built alike each hold their own.  It fails when two objects get
   one stamp, which would make lowering write them as one constant. *)
let stamps () =
  let outcome =
    Eval.program
      (checked_exn
         "val shared = Vector.fromList [1]\n\
          val v = List.tabulate (200, fn i => if i mod 2 = 0 then shared \
          else Vector.fromList [1])\n\
          val fs = List.tabulate (50, fn _ => (SOME : int -> int option))\n\
          val cs = List.tabulate (50, fn _ => SOME 1)\n")
  in
  let objects = Hashtbl.create 512 in
  let met stamp (value : Value.t) =
    match Hashtbl.find_opt objects stamp with
    | Some found ->
        if found != value then Alcotest.failf "two objects with stamp %d" stamp;
        false
    | None ->
        Hashtbl.add objects stamp value;
        true
  in
  let rec walk (value : Value.t) =
    match value with
    | Constructed { arg; stamp; _ } ->
        if met stamp value then Option.iter walk arg
    | Vector { elements; stamp; home = _ } ->
        if met stamp value then Iarray.iter walk (elements :> Value.t iarray)
    | Function { stamp; _ } -> ignore (met stamp value)
    | Record fields -> Iarray.iter walk fields
    | Ref cell -> walk (cell.contents :> Value.t)
    | Array { slots; home = _ } ->
        Array.iter (fun slot -> walk (slot : Value.global :> Value.t)) slots
    | Integer _ | Float _ | Char _ | String _ | Process _ | Region _ | Writer _ | Bit_string _ -> ()
  in
  List.iter
    (fun (binding : Eval.binding) -> walk binding.value)
    (Basis_fixture.program_bindings outcome.bindings);
  (* The shared vector, the 100 built apart, the 300 list cells, the 50
     function values and the 50 constructed values. *)
  Alcotest.(check bool) "objects" true (Hashtbl.length objects >= 501)

(* Regions as the program runs them, each lifetime rule with a program
   that keeps it and one that breaks it: a block's result, an object
   placed with [at] ([ref] and a [fn] among them), a heap value that holds
   a placed one, a closure through what its code names, a region passed
   to a function, nested blocks, and a store into each kind of mutable
   storage and into a vector, of a region's value and of a heap one. *)
let tree = "datatype tree = Leaf | Node of tree * int * tree "
let size = "fun size Leaf = 0 | size (Node (l, n, r)) = size l + n + size r "

(* The column of the first [needle] in [text], counted from 1. *)
let column text needle =
  let width = String.length needle in
  let rec from i =
    if i + width > String.length text then
      Alcotest.failf "no %S in the program" needle
    else if String.sub text i width = needle then i + 1
    else from (i + 1)
  in
  from 0

(* A one-line program and the stop of a use after its region [name]
   ended: at the first [use] in its text, or at the block of [name] when
   [use] is not given, in the entry [main]. *)
let dangling ?use ~name text =
  let block = "region " ^ name in
  ( text,
    at
      ~line:1
      ~column:(column text (Option.value use ~default:block))
      ~declaration:(column text "main")
      (Printf.sprintf
         "a value of region %s (the block at test.sml:1:%d) used after the \
          block ended"
         name
         (column text block)) )

(* A one-line program and the stop of a store of a value of region [name]
   into [into] ("a ref", "an array" or "a vector"): at the first [store] in
   its text, in the entry [main]. *)
let stored ~name ~store ~into text =
  let block = "region " ^ name in
  ( text,
    at
      ~line:1
      ~column:(column text store)
      ~declaration:(column text "main")
      (Printf.sprintf
         "a value of region %s (the block at test.sml:1:%d) stored into %s, \
          which may hold only values that reach no region"
         name
         (column text block)
         into) )

let regions =
  [ (* A value built in a region, and a view cut from it by a parse. *)
    ( "fun main () = region r limit 64 in parse Bytes.buildIn (r, <<1:u8, \
       2:u8>>) with <<_:u8, rest:bytes>> of Done u => u | Need k => k | Bad \
       (_, i) => i end",
      "16" );
    dangling ~name:"r"
      "fun main () = region r limit 64 in Bytes.buildIn (r, <<1:u8>>) end";
    dangling ~name:"r"
      "fun main () = region r limit 64 in parse Bytes.buildIn (r, <<1:u8, \
       2:u8>>) with <<_:u8, rest:bytes>> of Done _ => SOME rest | Need _ => \
       NONE | Bad (_, _) => NONE end";
    (* A block's result. *)
    ( tree ^ size
      ^ "fun main () = region r limit 64 in size (Node (Leaf, 1, Leaf) at r) \
         end",
      "1" );
    dangling ~name:"r"
      (tree ^ "fun main () = region r limit 64 in Node (Leaf, 1, Leaf) at r end");
    (* A heap object holding a placed one. *)
    dangling ~name:"r"
      (tree ^ "fun main () = region r limit 64 in SOME (Node (Leaf, 1, Leaf) at \
              r) end");
    (* [ref] placed. *)
    ( "fun main () = region r limit 16 in let val c = ref 1 at r in c := 2; \
       !c end end",
      "2" );
    dangling ~name:"r"
      "fun main () = region r limit 16 in ref 1 at r end";
    (* A [fn] placed. *)
    ( "fun main () = region r limit 16 in let val f = (fn x => x + 1) at r in \
       f 2 end end",
      "3" );
    dangling ~name:"r"
      "fun main () = (region r limit 16 in (fn x => x + 1) at r end) 2";
    (* A vector built in a region. *)
    ( "fun main () = region r limit 64 in Vector.sub (Vector.tabulateIn (r, 3, \
       fn i => i * 2), 2) + Vector.length (Vector.fromListIn (r, [1])) end",
      "5" );
    dangling ~name:"r"
      "fun main () = region r limit 64 in Vector.fromListIn (r, [1, 2]) end";
    dangling ~name:"r"
      "fun main () = region r limit 64 in Bytes.concatIn (r, [Bytes.buildHeap <<1:u8>>]) end";
    dangling ~name:"r"
      "fun main () = region r limit 64 in Vector.tabulateIn (r, 1, fn i => i) end";
    (* A heap closure reaches what its code names, and only that. *)
    ( tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r val n = size t in fn () => n end end) ()",
      "1" );
    dangling ~name:"r"
      (tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r in fn () => size t end end) ()");
    (* A [fun] used as a value: its group reaches what its clauses name. *)
    dangling ~name:"r"
      (tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r fun g () = size t in g end end) ()");
    ( tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r fun g () = 7 in g end end) ()",
      "7" );
    (* A member of a group reaches what the members its calls reach name,
       directly or through another member, and not what a sibling it never
       calls names. *)
    ( tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r fun f () = 7 and g () = size t + f () in f end end) ()",
      "7" );
    dangling ~name:"r"
      (tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r fun f () = g () and g () = size t in f end end) ()");
    dangling ~name:"r"
      (tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r fun f () = h () and h () = g () and g () = size t in f end end) \
         ()");
    dangling ~name:"r"
      (tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r fun f () = g () and g () = if size t > 0 then 1 else f () in f \
         end end) ()");
    dangling ~name:"r"
      (tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r fun f () = let val k = g in 7 end and g () = size t in f end end) \
         ()");
    (* A [fun] declared inside a closure's code adds to it only what the
       members that code calls or uses reach. *)
    ( tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r in fn () => let fun h () = size t in 7 end end end) ()",
      "7" );
    dangling ~name:"r"
      (tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r in fn () => let fun h () = size t in h () end end end) ()");
    dangling ~name:"r"
      (tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r in fn () => let fun g () = size t fun h () = g () in h end end \
         end) ()");
    ( tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r in fn () => let fun g () = size t fun h () = 7 in h () end end \
         end) ()",
      "7" );
    dangling ~name:"r"
      (tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r in fn () => let fun h () = size t val k = h in 7 end end end) ()");
    dangling ~name:"r"
      (tree ^ size
      ^ "fun main () = (region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r in fn () => let fun g () = size t in let local fun l () = g () \
         in fun h () = l () end in h () end end end end) ()");
    (* A region a closure receives as its parameter is not one it
       captures, so the closure may leave the block. *)
    ( tree ^ size
      ^ "fun main () = let val f = region r limit 64 in fn s => Node (Leaf, \
         1, Leaf) at s end in region q limit 64 in size (f q) end end",
      "1" );
    (* A region passed to a function that places its result there. *)
    ( tree ^ size
      ^ "fun leaf (x, r) = Node (Leaf, x, Leaf) at r fun main () = region r \
         limit 64 in size (leaf (5, r)) end",
      "5" );
    dangling ~name:"r"
      (tree ^ size
      ^ "fun leaf (x, r) = Node (Leaf, x, Leaf) at r fun main () = region r \
         limit 64 in leaf (5, r) end");
    (* Nested blocks: the outer region's objects outlive the inner block,
       the inner's do not. *)
    ( tree ^ size
      ^ "fun main () = region r limit 64 in let val a = Node (Leaf, 1, Leaf) \
         at r val n = region s limit 32 in size (Node (a, 2, Leaf) at s) end \
         in n + size a end end",
      "4" );
    dangling ~name:"s"
      (tree ^ size
      ^ "fun main () = region r limit 64 in let val a = region s limit 32 in \
         Node (Leaf, 2, Leaf) at s end in size a end end");
    dangling ~name:"s"
      (tree ^ size
      ^ "fun main () = region r limit 64 in let val a = Node (Leaf, 1, Leaf) \
         at r val b = region s limit 32 in Node (a, 2, Leaf) at s end in size \
         b end end");
    (* Mutable storage and vectors hold only values that reach no region:
       a store of one that does stops at the store, while its region is
       still open, at each place a value enters a ref, an array or a
       vector. *)
    stored ~name:"r" ~store:"h :=" ~into:"a ref"
      (tree ^ size
      ^ "fun main () = let val h = ref Leaf in region r limit 64 in h := \
         (Node (Leaf, 1, Leaf) at r); size (!h) end end");
    stored ~name:"r" ~store:"ref (Node" ~into:"a ref"
      (tree
      ^ "fun main () = region r limit 64 in let val h = ref (Node (Leaf, 1, \
         Leaf) at r) in 0 end end");
    (* A cell placed in the region holds only global values too. *)
    stored ~name:"r" ~store:"ref (Node" ~into:"a ref"
      (tree
      ^ "fun main () = region r limit 64 in let val h = ref (Node (Leaf, 1, \
         Leaf) at r) at r in 0 end end");
    stored ~name:"r" ~store:"Array.array" ~into:"an array"
      (tree
      ^ "fun main () = region r limit 64 in let val a = Array.array (1, Node \
         (Leaf, 1, Leaf) at r) in 0 end end");
    stored ~name:"r" ~store:"Array.fromList" ~into:"an array"
      (tree
      ^ "fun main () = region r limit 64 in let val a = Array.fromList [Node \
         (Leaf, 1, Leaf) at r] in 0 end end");
    stored ~name:"r" ~store:"Array.tabulate" ~into:"an array"
      (tree
      ^ "fun main () = region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r val a = Array.tabulate (1, fn _ => t) in 0 end end");
    stored ~name:"r" ~store:"Array.update" ~into:"an array"
      (tree
      ^ "fun main () = let val a = Array.array (1, Leaf) in region r limit 64 \
         in Array.update (a, 0, Node (Leaf, 1, Leaf) at r) end end");
    stored ~name:"r" ~store:"Vector.fromList" ~into:"a vector"
      (tree
      ^ "fun main () = Vector.length (region r limit 64 in Vector.fromList \
         [Node (Leaf, 1, Leaf) at r] end)");
    stored ~name:"r" ~store:"Vector.tabulate" ~into:"a vector"
      (tree
      ^ "fun main () = Vector.length (region r limit 64 in let val t = Node \
         (Leaf, 1, Leaf) at r in Vector.tabulate (1, fn _ => t) end end)");
    (* The youngest region a value reaches is the one named. *)
    stored ~name:"s" ~store:"h :=" ~into:"a ref"
      (tree
      ^ "fun main () = let val h = ref Leaf in region r limit 64 in let val \
         a = Node (Leaf, 1, Leaf) at r in region s limit 32 in h := (Node \
         (a, 2, Leaf) at s) end end end end");
    (* A heap value is stored at every one of those places while a region is
       open, a cell placed in the region included. *)
    ( tree ^ size
      ^ "fun main () = region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         val h = ref Leaf val p = ref t at r val a = Array.array (1, t) val b \
         = Array.fromList [t] val c = Array.tabulate (1, fn _ => t) val v = \
         Vector.fromList [t] val w = Vector.tabulate (1, fn _ => t) in h := \
         t; Array.update (a, 0, t); size (!h) + size (!p) + size (Array.sub \
         (a, 0)) + size (Array.sub (b, 0)) + size (Array.sub (c, 0)) + size \
         (Vector.sub (v, 0)) + size (Vector.sub (w, 0)) end end",
      "7" );
    (* A nullary constructor and a scalar reach no region, whatever they
       were computed from. *)
    ( tree ^ size
      ^ "fun main () = region r limit 64 in let val t = Node (Leaf, 1, Leaf) \
         at r val h = ref (Leaf, 0, #\"a\") val a = Array.array (1, 0) val v = \
         Vector.fromList [(Leaf, size t)] in h := (Leaf, size t, #\"b\"); \
         Array.update (a, 0, size t); let val (_, n, _) = !h val (_, m) = \
         Vector.sub (v, 0) in n + m + Array.sub (a, 0) end end end",
      "3" );
    (* A member of a [fun] group that names no region's value is stored,
       as a sibling that names one is not. *)
    ( tree ^ size
      ^ "fun main () = let val h = ref (fn () => 0) in (region r limit 64 in \
         let val t = Node (Leaf, 1, Leaf) at r fun f () = 7 and g () = size t \
         + f () in h := f end end); (!h) () end",
      "7" );
    stored ~name:"r" ~store:"h :=" ~into:"a ref"
      (tree ^ size
      ^ "fun main () = let val h = ref (fn () => 0) in (region r limit 64 in \
         let val t = Node (Leaf, 1, Leaf) at r fun f () = 7 and g () = size t \
         + f () in h := g end end); (!h) () end");
    (* A curried function's arguments held so far. *)
    dangling ~name:"r"
      (tree ^ size
      ^ "fun pick t u = size t + u fun main () = (region r limit 64 in pick \
         (Node (Leaf, 1, Leaf) at r) end) 2");
    (* A closure placed in an outer region, called in an inner block. *)
    ( "fun main () = region r limit 64 in let val f = (fn x => x + 1) at r \
       in region s limit 32 in f 1 end end end",
      "2" );
    (* A block entered at each turn of a loop. *)
    ( tree ^ size
      ^ "fun main () = let val i = ref 0 val s = ref 0 in while !i < 3 do \
         (region r limit 64 in s := !s + size (Node (Leaf, !i, Leaf) at r) \
         end; i := !i + 1); !s end",
      "3" ) ]

(* [retarget renames program] is [program] with the region after each
   [at] whose binder is called [from] replaced by the binder called [into]
   of the innermost region block around it, for each [(from, into)] of
   [renames].  Typing refuses a [fn] or [fun] that names a region it does
   not receive as a parameter; retargeting a parameter's [at] to an
   enclosing block's region builds such code, for the evaluator, which
   still has to stop a use after that region ended. *)
let retarget renames (program : Typed_tree.program) =
  let rec exp blocks (e : Typed_tree.exp) : Typed_tree.exp =
    let each = List.map (exp blocks) in
    let desc : Typed_tree.exp_desc =
      match e.desc with
      | (Literal _ | Var _ | Con _ | Operation _) as leaf -> leaf
      | Tuple es -> Tuple (each es)
      | Sequence es -> Sequence (each es)
      | List es -> List (each es)
      | Select { label; record } -> Select { label; record = exp blocks record }
      | Record fields ->
          Record
            (List.map
               (fun (field : _ Typed_tree.field) ->
                 { field with value = exp blocks field.value })
               fields)
      | Let { decs; body } ->
          Let { decs = List.map (dec blocks) decs; body = exp blocks body }
      | Apply { func; arg } -> Apply { func = exp blocks func; arg = exp blocks arg }
      | Andalso { left; right } ->
          Andalso { left = exp blocks left; right = exp blocks right }
      | Orelse { left; right } ->
          Orelse { left = exp blocks left; right = exp blocks right }
      | If { condition; consequent; alternative } ->
          If
            { condition = exp blocks condition;
              consequent = exp blocks consequent;
              alternative = exp blocks alternative }
      | While { condition; body } ->
          While { condition = exp blocks condition; body = exp blocks body }
      | Case { subject; rules; written } ->
          Case
            { subject = exp blocks subject;
              rules = List.map (rule blocks) rules;
              written }
      | Fn rules -> Fn (List.map (rule blocks) rules)
      | Region_block { region; limit; body } ->
          Region_block
            { region;
              limit;
              body = exp ((Value_var.name region, region) :: blocks) body }
      | At { exp = placed; region } ->
          let region =
            match List.assoc_opt (Value_var.name region) renames with
            | None -> region
            | Some into -> (
                match List.assoc_opt into blocks with
                | Some block -> block
                | None -> Alcotest.failf "no region block %s around the at" into)
          in
          At { exp = exp blocks placed; region }
      | Build { destination; segments } ->
          let destination, segments =
            Typed_tree_walk.map_build (exp blocks) destination segments
          in
          Build { destination; segments }
      | Parse form ->
          let subject = exp blocks form.subject in
          let on_done = exp blocks form.on_done in
          let on_need = exp blocks form.on_need in
          Parse
            { form with subject; on_done; on_need; on_bad = exp blocks form.on_bad }
    in
    { e with desc }
  and rule blocks (r : Typed_tree.rule) =
    { r with guard = Option.map (exp blocks) r.guard; body = exp blocks r.body }
  and clause blocks (c : Typed_tree.clause Ast.node) =
    { c with
      desc =
        { c.desc with
          clause_guard = Option.map (exp blocks) c.desc.clause_guard;
          clause_body = exp blocks c.desc.clause_body } }
  and dec blocks (d : Typed_tree.dec) : Typed_tree.dec =
    let desc : Typed_tree.dec_desc =
      match d.desc with
      | Val bindings ->
          Val
            (List.map
               (fun (binding : Typed_tree.val_binding) ->
                 { binding with definition = exp blocks binding.definition })
               bindings)
      | Fun { functions; generalized } ->
          Fun
            { functions =
                List.map
                  (fun (binding : Typed_tree.function_binding) ->
                    { binding with clauses = List.map (clause blocks) binding.clauses })
                  functions;
              generalized }
      | Datatype _ as datatype -> datatype
      | Local { hidden; visible } ->
          Local
            { hidden = List.map (dec blocks) hidden;
              visible = List.map (dec blocks) visible }
    in
    { d with desc }
  in
  List.map (dec []) program

(* A closure whose code places an object at a region it captures reaches
   that region: directly, through a [fun] it calls, and as the inner
   region when the closure itself is placed in an outer one.  Each program
   types with a region parameter, which [renames] retargets. *)
let captured_regions =
  [ ( [ ("s", "r") ],
      ( tree ^ size
        ^ "fun main () = region r limit 64 in size ((fn s => Node (Leaf, 1, \
           Leaf) at s) r) end",
        "1" ) );
    ( [ ("s", "r") ],
      dangling ~name:"r"
        (tree ^ size
        ^ "fun main () = let val f = region r limit 64 in fn s => Node (Leaf, \
           1, Leaf) at s end in region q limit 64 in size (f q) end end") );
    ( [ ("t", "r") ],
      dangling ~name:"r"
        (tree ^ size
        ^ "fun main () = let val f = region r limit 64 in fn s => let fun h \
           t = Node (Leaf, 1, Leaf) at t in h s end end in region q limit 64 \
           in size (f q) end end") );
    ( [ ("p", "s"); ("s", "r") ],
      ( tree ^ size
        ^ "fun main () = region r limit 64 in region s limit 32 in let val f \
           = (fn p => Node (Leaf, 1, Leaf) at p) at s in size (f s) end end \
           end",
        "1" ) );
    ( [ ("p", "s"); ("s", "r") ],
      dangling ~name:"s"
        (tree ^ size
        ^ "fun main () = region r limit 64 in let val f = region s limit 32 in \
           (fn p => Node (Leaf, 1, Leaf) at p) at s end in region q limit 32 \
           in size (f q) end end end") ) ]

let captured_case (renames, (text, expected)) =
  Alcotest.test_case text `Quick (fun () ->
      let typed, main = with_main text in
      Alcotest.(check string) text expected (run_entry (retarget renames typed) main))

let regions_at_build_time =
  [ ( "val x = region r limit 8 in 1 end",
      [ at ~line:1 ~column:9 ~declaration:1
          "unsupported: a region block, which build-time evaluation may not \
           run (open the region in the process that uses it)" ] ) ]

let () =
  Alcotest.run
    "eval"
    [ ("constructs", List.map case constructs);
      ("widths", List.map case widths);
      ("fixed names", List.map case fixed_names);
      ("division", List.map case division);
      ("order", List.map case order);
      ("unsupported", List.map case unsupported);
      ("refs at build time", List.map case refs_at_build_time);
      ("builds at build time", List.map case builds_at_build_time);
      ("refs at run time", List.map main_case refs_at_run_time);
      ("vectors", List.map case vectors);
      ("arrays at build time", List.map case arrays_at_build_time);
      ("arrays at run time", List.map main_case arrays_at_run_time);
      ("regions", List.map main_case regions);
      ("signatures", List.map main_case signatures);
      ("captured regions", List.map captured_case captured_regions);
      ("regions at build time", List.map case regions_at_build_time);
      ("functions in data", List.map case functions_in_data);
      ("floats", List.map case floats);
      ( "val*",
        List.map case val_star
        @ [ Alcotest.test_case "a loop in tail position" `Quick val_star_loop ]
      );
      ("stamps", [ Alcotest.test_case "one stamp, one object" `Quick stamps ]);
      ( "depth",
        [ Alcotest.test_case "too deep" `Quick too_deep;
          Alcotest.test_case "wide components" `Quick wide_components ] );
      ( "steps",
        [ Alcotest.test_case "bound met and exceeded" `Quick
            step_bound_met_and_exceeded;
          Alcotest.test_case "a growing list" `Quick
            (allocation_per_step endless_list);
          Alcotest.test_case "a chain of closures" `Quick
            (allocation_per_step closure_chain);
          Alcotest.test_case "a long literal in a loop" `Quick
            (allocation_per_step long_literal);
          Alcotest.test_case "a short text ordered with a long one" `Quick
            (allocation_per_step ordered_beside_a_long_text);
          Alcotest.test_case "texts joined without end" `Quick
            (allocation_per_step joined_without_end);
          Alcotest.test_case "huge lengths" `Quick huge_lengths;
          Alcotest.test_case "vector work" `Quick vector_work ] ) ]
