(* Tests of the syntax library: what the grammar makes of each construct
   (observed through Pretty, which parenthesizes every infix operand), the
   spans of nodes, the round trip of the corpus and of generated trees
   through Pretty and Parse, and the exact diagnostic of every refusal and
   problem, including the bounds on size and nesting. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let printed text = Pretty.program (parse_exn text)

(* `at` binds as `:` does, more loosely than any infix operator and than
   the branches of `if`, and Pretty writes no parentheses around its
   operand, so each source is compared with the trees of its two
   parenthesized readings: the outer cons is placed, and only the `else`
   branch. *)
let at_precedence () =
  let tree text = Strip.program (parse_exn text) in
  List.iter
    (fun (source, meant, not_meant) ->
      Alcotest.(check bool) (source ^ " is " ^ meant) true (tree source = tree meant);
      Alcotest.(check bool) (source ^ " is not " ^ not_meant) false (tree source = tree not_meant))
    [ ("val v = x :: xs at r", "val v = (x :: xs) at r", "val v = x :: (xs at r)");
      ( "val v = if c then A x else B y at r",
        "val v = if c then A x else (B y at r)",
        "val v = (if c then A x else B y) at r" ) ]

(* Each source and the text Pretty writes for its tree. *)
let structure_cases =
  [
    ( "fun f () = region r limit Sizes.buffer in 0 end",
      "fun f () = region r limit Sizes.buffer in 0 end\n" );
    ( "fun f b = parse b with <<x:u8>> of Done n => n | Need k => k | Bad \
       (r, i) => i",
      "fun f b = parse b with <<x:u8>> of Done n => n | Need k => k | Bad \
       (r, i) => i\n" );
    (* Every binder of an arm may be `_`; the last arm's body extends as
       far as it can, and a `case` in an earlier arm is parenthesized. *)
    ( "val v = parse s with <<>> of Done _ => (case u of A => 1 | B => 2) \
       | Need _ => 0 | Bad (_, _) => f x : int",
      "val v = parse s with <<>> of Done _ => (case u of A => 1 | B => 2) \
       | Need _ => 0 | Bad (_, _) => f x : int\n" );
 ( "val x = let val* a = f 1 in Ok a end",
      "val x = let val* a = f 1 in Ok a end\n" );
    (* A `val*` scopes over the declarations after it and the body. *)
    ( "val x = let val y = 1 val* a = f y val b = a val* c = g b in Ok c end",
      "val x = let val y = 1 in let val* a = f y in let val b = a in let \
       val* c = g b in Ok c end end end end\n" );
    ("val x = let val* a = f 1; in a; b end",
     "val x = let val* a = f 1 in a; b end\n");
    (* `val*` is one token only with no symbolic character after the `*`. *)
    ( "val x = let val*? = Err 1 in Ok 0 end",
      "val x = let val *? = Err 1 in Ok 0 end\n" );
    ( "val x = let val* (a, b)= f in a end",
      "val x = let val* (a, b) = f in a end\n" );
    ("val x = 1 + 2 * 3", "val x = 1 + (2 * 3)\n");
    ("val x = 1 - 2 - 3", "val x = (1 - 2) - 3\n");
    ("val x = a :: b :: c @ d", "val x = a :: (b :: (c @ d))\n");
    ("val x = a = b andalso c", "val x = a = b andalso c\n");
    ("val x = a andalso b orelse c", "val x = (a andalso b) orelse c\n");
    ("val x = a orelse b andalso c", "val x = a orelse (b andalso c)\n");
    ("val x = f x y + g z", "val x = f x y + g z\n");
    ("val x = f o g before h := 1", "val x = (f o g) before (h := 1)\n");
    ("val x = a < b div c", "val x = a < (b div c)\n");
    ("val x = a ^ b ^ c", "val x = (a ^ b) ^ c\n");
    ("val x = a + b : int", "val x = a + b : int\n");
    ("val x = a andalso b : bool", "val x = a andalso (b : bool)\n");
    ( "val x = if a then b else c andalso d",
      "val x = if a then b else c andalso d\n" );
    ( "val x = (if a then b else c) andalso d",
      "val x = (if a then b else c) andalso d\n" );
    ( "val x = case a of A => case b of B => 1 | C => 2",
      "val x = case a of A => case b of B => 1 | C => 2\n" );
    ( "val x = case a of A => (case b of B => 1) | C => 2",
      "val x = case a of A => (case b of B => 1) | C => 2\n" );
    ("val x = fn x => x : int", "val x = fn x => x : int\n");
    ("val x = op + (1, op div)", "val x = op + (1, op div)\n");
    ("val x = Real.== (1, List.map)", "val x = Real.== (1, List.map)\n");
    ("val x = ((1))", "val x = 1\n");
    ("val x = ()", "val x = ()\n");
    ("val x = {}", "val x = {}\n");
    ("val x = (a; b; c)", "val x = (a; b; c)\n");
    ("val x = let in a; b end", "val x = let in a; b end\n");
    ("val x = let in (a; b) end", "val x = let in a; b end\n");
    ("val x = #1 p + #lab q", "val x = #1 p + #lab q\n");
    ("val x = ~1 + 0x1F + ~0x10 + 007", "val x = ((~1 + 31) + ~16) + 7\n");
    ("val x = 0w10 + 0wx10", "val x = 0w10 + 0w16\n");
    ("val x = 18446744073709551615", "val x = 18446744073709551615\n");
    ("val x = 6.02E~23", "val x = 6.02E~23\n");
    ( {|val s = "a\tb\"\\\065\^@\u00e9\240\159\152\128"|},
      {|val s = "a\009b\"\\A\000\195\169\240\159\152\128"|} ^ "\n" );
    ("val s = \"gap\\  \n  \\ped\"", "val s = \"gapped\"\n");
    ( {|val c = [#"a", #"\233", #"\n", #"\"", #"\^@", #"\u0041", #"\  \b"]|},
      {|val c = [#"a", #"\233", #"\010", #"\"", #"\000", #"A", #"b"]|} ^ "\n"
    );
    ("val c = #\"\\127\"", "val c = #\"\\127\"\n");
    (* A bidi override, an escape and a C1 control are printed as
       escapes, never as themselves. *)
    ( {|val s = "\u202E\027[2J\u0085" val c = #"\155"|},
      {|val s = "\226\128\174\027[2J\194\133"|} ^ "\n"
      ^ {|val c = #"\155"|} ^ "\n" );
    ("@noheap fun f x = x", "@noheap fun f x = x\n");
    ( "@noalloc @nosuspend fun f x = g x and g y = y",
      "@noalloc @nosuspend fun f x = g x and g y = y\n" );
    ("val x = xs @ys @ zs", "val x = xs @ (ys @ zs)\n");
    ("val x = xs@noheapx", "val x = xs @ noheapx\n");
    ("val x = xs @noheap fun f x = x", "val x = xs\n@noheap fun f x = x\n");
    ( "val y = let @nosuspend fun f x = x in f end",
      "val y = let @nosuspend fun f x = x in f end\n" );
    ("val x : t as p = e", "val (x as p) : t = e\n");
    ("val x as p : t = e", "val x as p : t = e\n");
    ("val SOME x :: xs = e", "val SOME x :: xs = e\n");
    ( "val {a, b : int, c as SOME _, d : t as _, ...} = e",
      "val {a = a, b = b : int, c = c as SOME _, d = (d as _) : t, ...} = e\n"
    );
    ("val {...} = e", "val {...} = e\n");
    ("val *! = ( *! )", "val *! = *!\n");
    ("val x = ( *!, 1)", "val x = ( *!, 1)\n");
    ( "fun f 0 = 1 | f n = n * f (n - 1)",
      "fun f 0 = 1 | f n = n * f (n - 1)\n" );
    ( "fun f x = (case x of A => 1) | f y = 2",
      "fun f x = (case x of A => 1) | f y = 2\n" );
    ("val x = foldl op + 0 xs", "val x = foldl op + 0 xs\n");
    ( "val x = case l of op :: (h, _) => h",
      "val x = case l of op :: (h, _) => h\n" );
    ("val op ++ = fn x => x", "val ++ = fn x => x\n");
    ("fun x ++ y = x", "fun x ++ y = x\n");
    ("val x = 1\nf x", "val x = 1 f x\n");
    ("fun 'a f (x : 'a) : 'a = x", "fun 'a f (x : 'a) : 'a = x\n");
    ("val ('a, 'b) rec f = fn x => x", "val ('a, 'b) rec f = fn x => x\n");
    ( "type ('a, 'b) t = 'a -> 'b -> 'a * 'b * int list list",
      "type ('a, 'b) t = 'a -> 'b -> 'a * 'b * int list list\n" );
    ( "type t = local int array * int -> local (int * int)",
      "type t = (local int array) * int -> local (int * int)\n" );
    ("type t = (local int) list", "type t = (local int) list\n");
    ( "type t = (int -> int) -> (int * int) list",
      "type t = (int -> int) -> (int * int) list\n" );
    ( "type t = (int, bool) either U32.t",
      "type t = (int, bool) either U32.t\n" );
    ("type r = {a : int, 1 : u8}", "type r = {a : int, 1 : u8}\n");
    ( "datatype t = A | B of int * t and u = C withtype v = t",
      "datatype t = A | B of int * t and u = C withtype v = t\n" );
    ( "local val x = 1 in val y = x end; val z = 2",
      "local val x = 1 in val y = x end\nval z = 2\n" );
    (* The module forms: transparent and opaque ascription, and each
       specification; [include S T] is two [include]s and
       [structure A : S and B : T] two structure specifications. *)
    ( "structure M : S = struct structure N :> T = A.B end",
      "structure M : S = struct structure N :> T = A.B end\n" );
    ( "signature S = sig datatype 'a t = A | B of 'a * u and u = C \
       structure A : T and B : sig type v end include T U \
       include sig val x : int end end",
      "signature S = sig datatype 'a t = A | B of 'a * u and u = C \
       structure A : T structure B : sig type v end include T include U \
       include sig val x : int end end\n" ) ]

let structure_test (source, expected) =
  Alcotest.test_case source `Quick (fun () ->
      Alcotest.(check string) source expected (printed source))

(* Spans *)

let span_text ({ start; stop; _ } : Span.t) =
  Printf.sprintf "%d:%d-%d:%d" start.line start.column stop.line stop.column

let only_val_binding (d : Ast.dec) =
  match d.desc with
  | Val { bindings = [ binding ]; tyvars = _; recursive = _ } -> binding
  | Val _ | Fun _ | Type _ | Datatype _ | Datatype_replication _ | Local _
  | Structure _ | Open _
  | Signature _ ->
      Alcotest.fail "not one val binding"

let check_span name expected (span : Span.t) =
  Alcotest.(check string) name expected (span_text span)

let spans_test () =
  let source = "val x =\n  f (y, 2)\nfun g z = z" in
  match parse_exn source with
  | [ first; second ] ->
      let binding = only_val_binding first in
      check_span "first dec" "1:1-2:11" first.span;
      check_span "pattern" "1:5-1:6" binding.pattern.span;
      check_span "definition" "2:3-2:11" binding.definition.span;
      check_span "second dec" "3:1-3:12" second.span
  | _ -> Alcotest.fail "not two declarations"

(* An annotated `fun` spans from its first annotation, an unannotated one
   from `fun`. *)
let annotation_spans_test () =
  let source = "val x = 1\n@noheap  @noalloc fun f x = x\nfun g y = y" in
  match parse_exn source with
  | [ _; annotated; plain ] ->
      check_span "annotated dec" "2:1-2:30" annotated.span;
      (match annotated.desc with
       | Fun { annotations = [ first; second ]; tyvars = _; functions = _ } ->
           check_span "first annotation" "2:1-2:8" first.span;
           check_span "second annotation" "2:10-2:18" second.span
       | Fun _ | Val _ | Type _ | Datatype _ | Datatype_replication _
       | Local _ | Structure _ | Open _
       | Signature _ ->
           Alcotest.fail "not a fun with two annotations");
      check_span "plain dec" "3:1-3:12" plain.span
  | _ -> Alcotest.fail "not three declarations"

(* `op` before an infix identifier gives the operator itself, in an
   expression and applied as a constructor in a pattern, and never a name
   spelled like it (Ast.long_name), which typing could look up or bind. *)

let bare desc : _ Ast.node =
  let origin = { Span.line = 0; column = 0 } in
  { desc; span = { file = Source_text.path ""; start = origin; stop = origin } }

let unqualified name = { Ast.qualifiers = []; name }

let name text = bare (Ast.Name (unqualified text))

let val_dec name definition : Ast.dec =
  let pattern = bare (Ast.Pat_name (unqualified name)) in
  let bindings = [ { Ast.pattern; definition } ] in
  bare (Ast.Val { tyvars = []; recursive = false; bindings })

let operator_nodes_test () =
  let source = "val x = foldl op + 0 xs\nval y = fn op :: p => p" in
  let apply func arg = bare (Ast.Apply { func; arg }) in
  let zero = bare (Ast.Literal (Int { negative = false; magnitude = 0L })) in
  let plus = bare (Ast.Operator Plus) in
  let fold = apply (apply (apply (name "foldl") plus) zero) (name "xs") in
  let p = bare (Ast.Pat_name (unqualified "p")) in
  let pat = bare (Ast.Pat_op_con { operator = Cons; arg = p }) in
  let fn = bare (Ast.Fn [ { pat; guard = None; body = name "p" } ]) in
  let expected = Strip.program [ val_dec "x" fold; val_dec "y" fn ] in
  let parsed = Strip.program (parse_exn source) in
  Alcotest.(check bool) "operator nodes" true (parsed = expected)

(* The arms of `parse` in each of their six orders give one tree, which
   prints them as Done, Need, Bad. *)
let parse_arm_orders () =
  let arms = [ "Done n => n"; "Need k => k + 1"; "Bad (r, i) => i" ] in
  let source order =
    "val v = parse s with <<x:u8>> of " ^ String.concat " | " order
  in
  let rec permutations = function
    | [] -> [ [] ]
    | items ->
        List.concat_map
          (fun item ->
            List.map
              (List.cons item)
              (permutations (List.filter (( <> ) item) items)))
          items
  in
  let canonical = parse_exn (source arms) in
  let orders = permutations arms in
  Alcotest.(check int) "six orders" 6 (List.length orders);
  List.iter
    (fun order ->
      let text = source order in
      Alcotest.(check bool) text true
        (Strip.program (parse_exn text) = Strip.program canonical);
      Alcotest.(check string) text (source arms ^ "\n") (printed text))
    orders

(* Round trips *)

let round_trips program =
  match Parse.program ~path:"test.sml" (Pretty.program program) with
  | Ok reparsed -> Strip.program reparsed = Strip.program program
  | Error _ -> false

let corpus_test text () =
  let program = parse_exn text in
  Alcotest.(check bool) "round trip" true (round_trips program);
  let once = Pretty.program program in
  Alcotest.(check string) "printing is stable" once (printed once)

let generated_round_trip =
  QCheck2.Test.make
    ~name:"a generated tree prints as text that parses back to it"
    ~count:3_000
    ~print:Pretty.program
    Ast_gen.program
    round_trips

(* Refusals and problems *)

let misplaced =
  "is an effect annotation, which stands only before `fun`; to append, \
   write a blank after `@`"

let multibyte =
  "a character literal holds one 8-bit character, and this one takes more \
   than one byte in UTF-8: write it in a string literal, or a byte as \
   `\\ddd`; Unicode code points as characters come after SMLMicro 0.1"

let qualified = "SMLMicro 0.1 has no qualified operator names: "

let parse_word =
  "`parse` is a reserved word, which opens the parse form, as in `parse e \
   with <<x:u8>> of Done n => ... | Need k => ... | Bad (r, i) => ...`; as \
   a name, choose another"

let parse_after_all =
  "this `parse` already has its three arms, so this is a rule of an \
   enclosing `case`, `fn` or `parse`: a `parse` that ends a rule or an arm \
   takes the rules after it, so parenthesize it"

let parse_arms =
  "`Done used => ...`, `Need k => ...`, `Bad (reason, offset) => ...`"

let val_star_outside_let =
  "`val*` stands only among the declarations of a `let`, which passes its \
   `Err` on; not at the top level, in a structure or in a `local`: match \
   the `result` with `case`"

let error_cases =
  [ ( "val x = raise Fail \"x\"",
      "test.sml:1:9: SMLMicro has no exceptions, so no `raise`: return \
       `Err` or `NONE` for an expected failure, and apply \
       `General.unreachable ()` in a branch that cannot happen" );
    ( "exception E",
      "test.sml:1:1: SMLMicro has no exceptions, so no `exception` \
       declaration: declare a datatype that lists the errors, and return \
       them in a `result`" );
    ( "val x = f y handle _ => 0",
      "test.sml:1:13: SMLMicro has no exceptions, so no `handle`: match \
       the `result` or `option` the operation returns with `case`" );
    ( "val* x = Ok 1",
      "test.sml:1:1: " ^ val_star_outside_let );
    ( "structure S = struct val* x = Ok 1 end",
      "test.sml:1:22: " ^ val_star_outside_let );
    ( "val y = let local val* x = Ok 1 in end in Ok 0 end",
      "test.sml:1:19: " ^ val_star_outside_let );
    ( "local val y = 1 in val* x = Ok y end",
      "test.sml:1:20: " ^ val_star_outside_let );
    ( "val y = let val* x = Ok 1 and z = Ok 2 in Ok x end",
      "test.sml:1:27: `and` does not join a `val*` to another binding: \
       write consecutive `val*` declarations" );
    ( "val y = let val* rec f = fn x => Ok x in f 1 end",
      "test.sml:1:18: `rec` does not follow `val*`: write consecutive \
       `val*` declarations, and a recursive function with `fun` before \
       them" );
    ( "abstype t = A with end",
      "test.sml:1:1: SMLMicro has no `abstype`: declare the type in a \
       structure with an opaque signature (`:>`)" );
    ( "infixr 5 ++",
      "test.sml:1:1: SMLMicro 0.1 has no fixity declarations: apply the \
       function in prefix form" );
    ( "functor F (X : S) = X",
      "test.sml:1:1: SMLMicro 0.1 has no functors or sharing \
       constraints: write a structure for each use" );
    ( "fun f (x : ''a) = x",
      "test.sml:1:12: SMLMicro has no equality type variables: use a \
       type variable such as `'a` and pass the comparison as a function" );
    ( "val v = #[1, 2]",
      "test.sml:1:9: `#[` is not SMLMicro 0.1 syntax: write `vector \
       [e1, ..., en]`" );
    ( "structure M :> S where type t = int = struct end",
      "test.sml:1:18: SMLMicro 0.1 has no `where type`: write the type out \
       in the signature as a manifest specification `type t = ty`, or \
       ascribe the signature transparently with `:` where the type is to \
       stay visible" );
    (* A signature is declared at the top level only, as in SML. *)
    ( "structure M = struct signature S = sig end end",
      "test.sml:1:22: syntax error: `signature` is not expected here" );
    (* `<<` opens a builder, so a shift written with it reads as one. *)
    ( "val y = x << 2",
      "test.sml:1:15: syntax error: the end of the text is not expected \
       here" );
    ( "val _ = <<x:f32>>",
      "test.sml:1:13: a float on the wire is an integer field of its width \
       and byte order, such as `u32le`, converted with `F32.fromBits` or \
       `Real.fromBits` and built from `toBits`" );
    ( "val _ = <<x:u8(2)>>",
      "test.sml:1:13: `u8` takes no size, its width is in its name: a run \
       of bytes or bits is `bytes(size)` or `bits(size)`" );
    ( "val _ = <<x:bytes(n / 2)>>",
      "test.sml:1:19: a size is computed with `+`, `-`, `*`, `div` and \
       `mod`, not `/`" );
    ( "val _ = <<_:pad>>",
      "test.sml:1:13: `pad` takes its length in bits, as in `pad(4)`" );
    ( "val _ = <<x:bytes(0w2)>>",
      "test.sml:1:19: a size is computed in `int` from integer literals and \
       names: write the literal without its word or float form, as in \
       `bytes(2)`" );
    (* The bound of a run is named `max`, echoed with the run written. *)
    ( "val _ = <<x:bits(n limit 4)>>",
      "test.sml:1:20: a size names its bound with `max`, not `limit`: write \
       `bits(n max 512)`" );
    ( "val x\xc3\xa9 = 1",
      "test.sml:1:6: a character that starts no token" );
    ("val x = a . b", "test.sml:1:11: a character that starts no token");
    ( "val x = 1 (* (* *) never",
      "test.sml:1:11: a comment that is not closed" );
    ( "val s = \"abc\nval t = 1",
      "test.sml:1:9: a string that does not end on its line" );
    ( "val s = \"a\\qb\"",
      "test.sml:1:11: an escape that SML does not define" );
    ( "val s = \"\\uD800\"",
      "test.sml:1:10: an escape that SML does not define" );
    ( "val s = \"\\256\"",
      "test.sml:1:10: an escape that SML does not define" );
    ( "val s = \"a\tb\"",
      "test.sml:1:11: a control character in a literal: write it as an \
       escape, such as `\\t`" );
    ( "val s = \"\\255\"",
      "test.sml:1:9: the escapes of this literal spell no UTF-8 text" );
    ("val c = #\"\\u00e9\"", "test.sml:1:9: " ^ multibyte);
    ("val c = #\"\xc3\xa9\"", "test.sml:1:9: " ^ multibyte);
    ("val c = #\"\\195\\169\"", "test.sml:1:9: " ^ multibyte);
    ( "val c = #\"\"",
      "test.sml:1:9: a character literal must hold exactly one character" );
    ( "val c = #\"ab\"",
      "test.sml:1:9: a character literal must hold exactly one character" );
    ( "val n = 18446744073709551616",
      "test.sml:1:9: an integer literal above 2^64 - 1, the largest of \
       any integer type" );
    ( "val n = 0wx10000000000000000",
      "test.sml:1:9: an integer literal above 2^64 - 1, the largest of \
       any integer type" );
    ( "val x =",
      "test.sml:1:8: syntax error: the end of the text is not expected \
       here" );
    ( "val x = if a then b\nval y = 1",
      "test.sml:2:1: syntax error: `val` is not expected here" );
    ("fun f = 1", "test.sml:1:7: syntax error: `=` is not expected here");
    ( "val (x, y = 1",
      "test.sml:1:11: syntax error: `=` is not expected here" );
    ( "fun f x = case x of A => 1 | f y = 2",
      "test.sml:1:34: syntax error: `=` is not expected here" );
    ("@noheap val x = 1", "test.sml:1:1: `@noheap` " ^ misplaced);
    ("val x = xs @noheap", "test.sml:1:12: `@noheap` " ^ misplaced);
    ("val x = (xs @noheap)", "test.sml:1:13: `@noheap` " ^ misplaced);
    ("val x = xs @noalloc ys", "test.sml:1:12: `@noalloc` " ^ misplaced);
    ( "@noalloc @nosuspend type t = int",
      "test.sml:1:10: `@nosuspend` " ^ misplaced );
    ("@noheap", "test.sml:1:1: `@noheap` " ^ misplaced);
    ( "val x = if a then b @noheap fun f x = x",
      "test.sml:1:21: syntax error: `@noheap` is not expected here" );
    ( "val x = (a, b @noheap @noalloc fun f x = x",
      "test.sml:1:15: syntax error: `@noheap` is not expected here" );
    ( "val x = xs@ys )",
      "test.sml:1:15: syntax error: `)` is not expected here" );
    ("val c = #\"\\u0080\"", "test.sml:1:9: " ^ multibyte);
( "val at = 1",
  "test.sml:1:5: `at` is a reserved word, which places what an \
   expression builds in a region, as in `e at r`; as a name, choose \
   another" );
( "fun region x = x",
  "test.sml:1:5: `region` is a reserved word, which opens a region, as \
   in `region r limit n in e end`, and names the type of a region; as \
   a name, choose another" );
( "fun parse b = b",
  "test.sml:1:5: " ^ parse_word );
( "val parse = 1",
  "test.sml:1:5: " ^ parse_word );
( "datatype t = parse",
  "test.sml:1:14: " ^ parse_word );
( "val r = {parse = 1}",
  "test.sml:1:10: " ^ parse_word );
( "val with = 1",
  "test.sml:1:5: `with` is a reserved word, which stands only in the \
   parse form, as in `parse e with <<x:u8>> of ...`; SMLMicro has no \
   `abstype`, and as a name, choose another" );
( "val v = parse s with <<x:u8>> of Done n => n | Need k => 0 | Fail (r, \
   i) => 0",
  "test.sml:1:62: an arm of `parse` opens with `Done`, `Need` or `Bad`, \
   not `Fail`: the arms are " ^ parse_arms ^ ", in any order" );
( "val v = parse s with <<x:u8>> of Bad r => 0 | Done n => n | Need k => 0",
  "test.sml:1:34: `Bad` binds a pair of names: write `Bad (reason, \
   offset) => ...`" );
( "val v = parse s with <<x:u8>> of Done (n, i) => n | Need k => 0 | Bad \
   (r, i) => 0",
  "test.sml:1:34: `Done` binds one name: write `Done used => ...`" );
( "val v = parse s with <<x:u8>> of Need k => 0 | Done n => n | Need j => \
   1 | Bad (r, i) => 0",
  "test.sml:1:62: the `Need` arm of this `parse` is written twice, first \
   at 1:34: each arm stands once" );
(* A `case` that ends an arm takes the arms after it as its rules. *)
( "val v = parse s with <<x:u8>> of Done n => case n of 0 => 1 | _ => 2 \
   | Need k => 0 | Bad (r, i) => 0",
  "test.sml:1:9: this `parse` has no `Need` arm, and the form needs all \
   three: " ^ parse_arms ^ ". A `case`, `fn` or `parse` that ends an \
   earlier arm takes the arms after it, so parenthesize it" );
(* A `parse` that ends a rule takes the rules after it, as a `case` does:
   a rule of an enclosing `case` or arm of an enclosing `parse`. *)
( "val v = case m of P b => parse b with <<>> of Done n => n | Need k => k \
   | Bad (r, i) => i | Q y => 0",
  "test.sml:1:93: " ^ parse_after_all );
( "val v = parse s with <<>> of Done n => parse t with <<>> of Done m => m \
   | Need k => k | Bad (r, i) => i | Need k => 0 | Bad (r, i) => 0",
  "test.sml:1:107: " ^ parse_after_all );
( "datatype t = at",
  "test.sml:1:14: `at` is a reserved word, which places what an \
   expression builds in a region, as in `e at r`; as a name, choose \
   another" );
    ( "val noheap = 1",
      "test.sml:1:5: `noheap` is reserved for the effect annotation \
       `@noheap`: choose another name" );
    ( "fun f nosuspend = 1",
      "test.sml:1:7: `nosuspend` is reserved for the effect annotation \
       `@nosuspend`: choose another name" );
    ( "val x = 1 + + 2",
      "test.sml:1:13: syntax error: `+` is not expected here" );
    ( "fun op + (a, b) = a",
      "test.sml:1:5: `+` is a fixed operator and cannot be rebound: bind a name \
       of your own instead" );
    ( "val op = = fn _ => true",
      "test.sml:1:5: `=` is a fixed operator and cannot be rebound: bind a name \
       of your own instead" );
    ( "val f = fn op :: => 1",
      "test.sml:1:12: `::` is a fixed operator and cannot be rebound: \
       bind a name of your own instead" );
    ( "val (op o as p) = q",
      "test.sml:1:6: `o` is a fixed operator and cannot be rebound: bind a name \
       of your own instead" );
    ( "val op div : int = 1",
      "test.sml:1:5: `div` is a fixed operator and cannot be rebound: \
       bind a name of your own instead" );
    ( "fun f op + = 1",
      "test.sml:1:7: `+` is a fixed operator and cannot be rebound: bind a name \
       of your own instead" );
    ( "fun x + y = x",
      "test.sml:1:7: `+` is a fixed operator, so no infix-form clause \
       defines it: name a function of your own, as in `fun f (x, y) = ...`" );
    ( "fun (f o g) x = f (g x)",
      "test.sml:1:8: `o` is a fixed operator, so no infix-form clause \
       defines it: name a function of your own, as in `fun f (x, y) = ...`" );
    ( "fun (x :: y) z = x",
      "test.sml:1:8: `::` is a fixed operator, so no infix-form clause \
       defines it: name a function of your own, as in `fun f (x, y) = ...`" );
    ( "fun f 0 = 1 | (a, b) * c = 2",
      "test.sml:1:22: `*` is a fixed operator, so no infix-form clause \
       defines it: name a function of your own, as in `fun f (x, y) = ...`" );
    ( "datatype 'a t = datatype u",
      "test.sml:1:10: a datatype replication writes no type parameters, since \
       they are those of the datatype it names: write `datatype t = datatype \
       u`" );
    ( "datatype t = datatype u and v = A",
      "test.sml:1:25: syntax error: `and` is not expected here" );
    ( "datatype t = A | op Op of int",
      "test.sml:1:18: SMLMicro has no `op` in a constructor binding: a \
       datatype declares no infix constructor, so write the name alone" );
    ( "datatype t = A | = of int",
      "test.sml:1:18: `=` is a fixed operator and cannot be rebound: \
       bind a name of your own instead" );
    ( "datatype 'a t = :: of 'a",
      "test.sml:1:17: `::` is a fixed operator and cannot be rebound: \
       bind a name of your own instead" );
    ( "val x = Int.+ (1, 2)",
      "test.sml:1:9: " ^ qualified ^ "write `op +`, annotated with its \
       type where nothing else fixes it" );
    ( "val x = a < Real.< b",
      "test.sml:1:13: " ^ qualified ^ "write `op <`, annotated with its \
       type where nothing else fixes it" );
    ( "val x = Int.div (7, 2)",
      "test.sml:1:9: " ^ qualified ^ "write `op div`, annotated with its \
       type where nothing else fixes it" );
    ( "val x = List.@ (a, b)",
      "test.sml:1:9: " ^ qualified ^ "write `List.append`, the function \
       `@` names" );
    ( "val x = String.^ (a, b)",
      "test.sml:1:9: " ^ qualified ^ "write `String.append`, the function \
       `^` names" );
    ( "val x = General.before (a, b)",
      "test.sml:1:9: " ^ qualified ^ "write `General.first`, the \
       function `before` names" );
    ( "fun f (A.B.:: (h, _)) = h",
      "test.sml:1:8: " ^ qualified ^ "write `op ::`" );
    ( "val x = 1 and rec f = fn y => y",
      "test.sml:1:15: SMLMicro has no `rec` after `and` in a `val`: write \
       the recursive group as `fun ... and ...`" );
    ( "print \"x\"",
      "test.sml:1:1: SMLMicro has no bare top-level expression: write \
       `val _ = e`" );
    ( "val x = 1;\nf x; val y = 2",
      "test.sml:2:1: SMLMicro has no bare top-level expression: write \
       `val _ = e`" );
    ( "val x = 1\n(* \xff *)",
      "test.sml:2:4: a byte that is not UTF-8 text" ) ]

let expect_error source expected () =
  match Parse.program ~path:"test.sml" source with
  | Ok _ -> Alcotest.fail "accepted"
  | Error error ->
      Alcotest.(check string) "diagnostic" expected (Parse.describe error)

let error_test (source, expected) =
  Alcotest.test_case
    (String.escaped source)
    `Quick
    (expect_error source expected)

(* The file a diagnostic names is the one the parse was given, as given. *)
let refusal_names_file () =
  match Parse.program ~path:"app/main.sml" "val x = 1;\nf x" with
  | Ok _ -> Alcotest.fail "accepted"
  | Error error ->
      Alcotest.(check string)
        "diagnostic"
        "app/main.sml:2:1: SMLMicro has no bare top-level expression: write \
         `val _ = e`"
        (Parse.describe error)

(* A path is untrusted text: an escape sequence, a newline, a bidi
   override (U+202E) and a byte that is not UTF-8 reach the diagnostic as
   decimal escapes, so it is printable ASCII on one line. *)
let path_escaped () =
  match Parse.program ~path:"a\027[2J\n\xe2\x80\xae\xff.sml" "val" with
  | Ok _ -> Alcotest.fail "accepted"
  | Error error ->
      Alcotest.(check string)
        "diagnostic"
        "a\\027[2J\\010\\226\\128\\174\\255.sml:1:4: syntax error: the end \
         of the text is not expected here"
        (Parse.describe error)

(* Every span of a file holds the file's one path value, not a copy: the
   cost of the file to a span is one shared reference. *)
let file_shared () =
  match parse_exn "val x = 1\nval y = (x, x)" with
  | [ first; second ] ->
      Alcotest.(check bool)
        "one value"
        true
        (first.span.file == second.span.file)
  | _ -> Alcotest.fail "not two declarations"

let too_large () =
  expect_error
    (String.make (Parse.max_source_bytes + 1) ' ')
    "test.sml:1:1: a source larger than 1048576 bytes"
    ()

(* A chain of 1100 additions nests 1100 deep on its left; the node at depth
   1001 starts at the first operand. *)
let too_deep_chain () =
  let operands = List.init 1100 (fun _ -> "1") in
  expect_error
    ("val x = " ^ String.concat " + " operands)
    "test.sml:1:9: nested more than 1000 deep"
    ()

(* Two hundred thousand nested lists: refused without exhausting the native
   stack, since parsing and the nesting check do not recurse on it. *)
let too_deep_lists () =
  let depth = 200_000 in
  let source =
    "val x = " ^ String.make depth '[' ^ String.make depth ']'
  in
  expect_error source "test.sml:1:1008: nested more than 1000 deep" ()

(* A type 1100 deep, `int list list ...`, in each place of the tree where
   one stands, and lets nested 600 deep, each two levels (the declaration
   and its expression): each is refused, so the walk enters every child
   and counts every level. *)
let deep_type = "int" ^ String.concat "" (List.init 1100 (fun _ -> " list"))

let deep_lets =
  String.concat "" (List.init 600 (fun _ -> "let val x = "))
  ^ "1"
  ^ String.concat "" (List.init 600 (fun _ -> " in x end"))

let too_deep_places =
  [ "datatype t = A of " ^ deep_type;
    "datatype t = A withtype u = " ^ deep_type;
    "type t = " ^ deep_type;
    "fun f x : " ^ deep_type ^ " = x";
    "fun f (x : " ^ deep_type ^ ") = x";
    "val x = fn y => (y : " ^ deep_type ^ ")";
    "local val x = " ^ deep_lets ^ " in end";
    "val x = " ^ deep_lets ]

let too_deep_place source =
  Alcotest.test_case (String.sub source 0 20) `Quick (fun () ->
      match Parse.program ~path:"test.sml" source with
      | Ok _ -> Alcotest.fail "accepted"
      | Error error ->
          Alcotest.(check bool)
            (Parse.describe error)
            true
            (String.ends_with
               ~suffix:"nested more than 1000 deep"
               (Parse.describe error)))

(* Parentheses make no node, so any number of them nests nothing. *)
let deep_parentheses () =
  let depth = 300_000 in
  let source =
    "val x = " ^ String.make depth '(' ^ "1" ^ String.make depth ')'
  in
  Alcotest.(check string) "printed" "val x = 1\n" (printed source)

let () =
  Alcotest.run
    "syntax"
    [ ("structure", List.map structure_test structure_cases);
      ( "spans",
        [ Alcotest.test_case "spans" `Quick spans_test;
          Alcotest.test_case "annotation spans" `Quick annotation_spans_test ]
      );
      ( "files",
        [ Alcotest.test_case "refusal names the file" `Quick
            refusal_names_file;
          Alcotest.test_case "path escaped" `Quick path_escaped;
          Alcotest.test_case "file shared" `Quick file_shared ] );
      ( "operators",
        [ Alcotest.test_case "op gives operators" `Quick operator_nodes_test ]
      );
      ( "round trip",
        List.mapi
          (fun index text ->
            Alcotest.test_case
              (Printf.sprintf "corpus %d" index)
              `Quick
              (corpus_test text))
          Corpus.programs
        @ [ QCheck_alcotest.to_alcotest
              ~rand:(Random.State.make [| 11 |])
              generated_round_trip ] );
      ( "errors",
        List.map error_test error_cases
        @ [ Alcotest.test_case "too large" `Quick too_large;
            Alcotest.test_case "at precedence" `Quick at_precedence;
            Alcotest.test_case "parse arm orders" `Quick parse_arm_orders;
            Alcotest.test_case "too deep chain" `Quick too_deep_chain;
            Alcotest.test_case "too deep lists" `Quick too_deep_lists;
            Alcotest.test_case "deep parentheses" `Quick deep_parentheses ]
        @ List.map too_deep_place too_deep_places ) ]
