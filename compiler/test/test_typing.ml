(* Tests of the typing library: the types inferred for the binders of
   small programs, each derived by hand from the rules of design 4 (SML's
   Hindley-Milner with the value restriction, monomorphic recursion inside
   a group, fixed operator meanings, the scalar rule for `=`); the exact
   diagnostic of every type error and refusal; the bounds on type depth
   and work; the shape of the typed tree for operators; and a property
   that typing answers every generated tree, twice the same. *)

let parse_exn text =
  match Parse.program text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let typed_exn text =
  match Infer.program (parse_exn text) with
  | Ok typed -> typed
  | Error error -> Alcotest.fail (Type_error.describe error)

let describe_one ty =
  match Types.describe [ ty ] with
  | [ described ] -> described
  | _ -> Alcotest.fail "describe answered the wrong count"

(* The type of every binder a top-level declaration adds, in source order:
   a [val]'s whole pattern, each function of a [fun] group, and both parts
   of a [local]. *)
let rec binder_types (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.map
        (fun ({ pattern; _ } : Typed_tree.val_binding) ->
          describe_one pattern.ty)
        bindings
  | Fun { functions; _ } ->
      List.map
        (fun (f : Typed_tree.function_binding) -> describe_one f.function_ty)
        functions
  | Local { hidden; visible } ->
      List.concat_map binder_types hidden @ List.concat_map binder_types visible

let types_of text = List.concat_map binder_types (typed_exn text)

(* Each source and the types of its top-level binders. *)
let type_cases =
  [ ("val x = 1", [ "int" ]);
    ("val x = ~2147483648", [ "int" ]);
    ("val p = (1, #\"c\", \"s\")", [ "int * char * string" ]);
    ("val u = ()", [ "unit" ]);
    ("val id = fn x => x", [ "'a -> 'a" ]);
    ("fun id x = x", [ "'a -> 'a" ]);
    ("fun k x y = x", [ "'a -> 'b -> 'a" ]);
    ("val l = [1, 2]", [ "int list" ]);
    ("val e = []", [ "'a list" ]);
    ("val c = 1 :: nil", [ "int list" ]);
    ("val c = op :: (true, [])", [ "bool list" ]);
    ( "fun map f [] = [] | map f (x :: xs) = f x :: map f xs",
      [ "('a -> 'b) -> 'a list -> 'b list" ] );
    ( "fun length [] = 0 | length (_ :: xs) = 1 + length xs",
      [ "'a list -> int" ] );
    ("val compose = op o", [ "('a -> 'b) * ('c -> 'a) -> 'c -> 'b" ]);
    ("val first = op before", [ "'a * unit -> 'a" ]);
    ("val assign = op :=", [ "'a ref * 'a -> unit" ]);
    ("val add = op +", [ "int * int -> int" ]);
    ("val less = op <", [ "int * int -> bool" ]);
    ("val a = [1] @ [2]", [ "int list" ]);
    ("val s = \"a\" ^ \"b\"", [ "string" ]);
    (* Let polymorphism: [id] is generalized inside the [let]. *)
    ("val pair = let fun id x = x in (id 1, id true) end", [ "int * bool" ]);
    ("fun f x = let val y = x in y end", [ "'a -> 'a" ]);
    (* The value restriction keeps [f] monomorphic; one use fixes it. *)
    ("val v = let val f = (fn x => x) (fn y => y) in f 1 end", [ "int" ]);
    ( "local fun square x = x * x in val four = square 2 end",
      [ "int -> int"; "int" ] );
    ("fun isNil l = case l of [] => true | _ => false", [ "'a list -> bool" ]);
    ( "fun f (a, b) = if a andalso b orelse a then 1 else 2",
      [ "bool * bool -> int" ] );
    ("fun loop r = while false do ()", [ "'a -> unit" ]);
    ("fun s x = (x; 1)", [ "'a -> int" ]);
    ( "fun dup (l as x :: _) = (l, x) | dup [] = ([], 0)",
      [ "int list -> int list * int" ] );
    ("fun not true = false | not false = true", [ "bool -> bool" ]);
    ("val rec f = fn 0 => 1 | n => n * f (n - 1)", [ "int -> int" ]);
    ( "fun even 0 = true | even n = odd (n - 1) and odd 0 = false | odd n = \
       even (n - 1)",
      [ "int -> bool"; "int -> bool" ] );
    ("val x = 1 val x = true", [ "int"; "bool" ]);
    ("val (a, b) = (1, [true])", [ "int * bool list" ]);
    (* No binder keeps the open type, so the check for one passes. *)
    ("val _ = (fn x => x) []", [ "'a list" ]);
    (* `=` on a nullary enum and on non-float scalars. *)
    ("val b = #\"a\" = #\"b\" andalso true <> false", [ "bool" ]);
    ("fun eq (x, y) = x = y + 0", [ "int * int -> bool" ]);
    (* A later part of the declaration fixes the operand type. *)
    ("fun f (x, y) = (x = y) andalso (x + 1 = 2)", [ "int * int -> bool" ]) ]

let type_test (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.(check (list string)) text expected (types_of text))

(* Errors *)

let error_of text =
  match Infer.program (parse_exn text) with
  | Ok _ -> Alcotest.fail "typed, expected an error"
  | Error error -> Type_error.describe error

let not_fixed_equality =
  "the operand type of this `=` or `<>` is not fixed by its declaration; an \
   annotation is needed"

(* Each source and the exact diagnostic of its first type error. *)
let error_cases =
  [ ( "fun f x = x x",
      "line 1, column 13: cyclic type in the argument of an application: 'a \
       would have to equal 'a -> 'b, which contains it" );
    ( "val v = let val f = (fn x => x) (fn y => y) in (f 1, f true) end",
      "line 1, column 56: type mismatch in the argument of an application: \
       expected int, found bool" );
    ( "val f = (fn x => x) (fn y => y)",
      "line 1, column 5: the type 'a -> 'a of this top-level binding is not \
       fixed by its declaration; an annotation is needed" );
    ( "fun f x = (f 1; f true; x)",
      "line 1, column 19: type mismatch in the argument of an application: \
       expected int, found bool" );
    ("fun eq (x, y) = x = y", "line 1, column 17: " ^ not_fixed_equality);
    ( "val b = let fun eq (x, y) = x = y in eq (1, 2) end",
      "line 1, column 29: " ^ not_fixed_equality );
    ( "val b = [1] = [2]",
      "line 1, column 9: `=` does not apply to lists; compare them with a \
       function that walks both" );
    ( "val b = \"a\" <> \"b\"",
      "line 1, column 9: `=` does not apply to strings; compare them with \
       `String.compare`" );
    ( "val b = (fn x => x) = (fn y => y)",
      "line 1, column 9: `=` does not apply to functions, which have no \
       comparison" );
    ( "val b = (1, 2) = (1, 2)",
      "line 1, column 9: `=` does not apply to tuples; compare their \
       components" );
    ( "val b = () = ()",
      "line 1, column 9: `=` does not apply to unit, which has one value" );
    ("val x = y", "line 1, column 9: this name is not bound");
    ( "val x = if true then 1 else false",
      "line 1, column 29: type mismatch in the branches of `if`: expected \
       int, found bool" );
    ( "val x = if 1 then 2 else 3",
      "line 1, column 12: type mismatch in the condition of `if`: expected \
       bool, found int" );
    ( "val x = 1 2",
      "line 1, column 9: type mismatch in the applied expression, which must \
       be a function: expected 'a -> 'b, found int" );
    ( "val x = 1 andalso true",
      "line 1, column 9: type mismatch in an operand of `andalso`: expected \
       bool, found int" );
    ( "val x = [1, true]",
      "line 1, column 13: type mismatch in the elements of a list: expected \
       int, found bool" );
    ( "val x = case 1 of true => 1 | _ => 2",
      "line 1, column 19: type mismatch in the patterns of a match: expected \
       int, found bool" );
    ( "val x = fn 0 => 1 | _ => true",
      "line 1, column 26: type mismatch in the bodies of a match: expected \
       int, found bool" );
    ( "val (a, b) = 1",
      "line 1, column 5: type mismatch in a `val` pattern and its definition: \
       expected 'a * 'b, found int" );
    ( "fun f 0 = 1 | f true = 2",
      "line 1, column 17: type mismatch in a parameter of a function's \
       clauses: expected int, found bool" );
    ( "fun f 0 = 1 | f _ = true",
      "line 1, column 21: type mismatch in the results of a function's \
       clauses: expected int, found bool" );
    ( "val x = 1 + true",
      "line 1, column 9: type mismatch in the argument of an application: \
       expected int * int, found int * bool" );
    ( "fun f (x, x) = x",
      "line 1, column 11: this name is bound twice in one binding" );
    ( "val a = 1 and a = 2",
      "line 1, column 1: this name is bound twice in one binding" );
    ( "fun f x = 1 and f y = 2",
      "line 1, column 17: this name is bound twice in one binding" );
    ( "fun f 0 = 1 | g n = n",
      "line 1, column 15: this clause names another function than the first \
       clause of its function" );
    ( "fun f 0 = 1 | f a b = 2",
      "line 1, column 15: this clause takes another number of parameters than \
       the first clause of its function" );
    ("val rec f = 1", "line 1, column 13: `val rec` binds a `fn` expression");
    ( "val rec (f, g) = fn x => x",
      "line 1, column 9: `val rec` binds a name, not a pattern" );
    ( "val x = 2147483648",
      "line 1, column 9: this literal is outside the range of int, \
       -2147483648 to 2147483647" );
    ( "fun f 1.0 = 1",
      "line 1, column 7: a float literal cannot be a pattern; compare with \
       `Real.==` in the clause body" );
    ( "fun f (op @ (a, b)) = a",
      "line 1, column 8: `op @` is not a constructor: only `::` is one" );
    ( "fun f (g x) = x",
      "line 1, column 8: this pattern applies a name that is not a \
       constructor" );
    ( "fun f (nil x) = x",
      "line 1, column 8: this constructor takes no argument" );
    ( "fun f (nil as x) = x",
      "line 1, column 8: this name is a constructor, which a binding cannot \
       rebind" );
    ( "fun nil x = x",
      "line 1, column 5: this name is a constructor, which a binding cannot \
       rebind" );
    ( "fun true x = x val y = 1",
      "line 1, column 5: this name is a constructor, which a binding cannot \
       rebind" );
    ( "val rec nil = fn x => x",
      "line 1, column 9: this name is a constructor, which a binding cannot \
       rebind" );
    (* The value restriction keeps [r] at the level of [v]'s definition, so
       generalizing [s] there must not quantify it. *)
    ( "val v = let val r = (fn x => x) (fn y => y) val s = r in (s 1, s true) \
       end",
      "line 1, column 66: type mismatch in the argument of an application: \
       expected int, found bool" );
    (* [x] escapes into [g]'s type through unification, so [g] does not
       quantify the type of its elements, and its two uses clash. *)
    ( "fun f x = let val g = fn y => if true then x else [y] in (g 1; g true; \
       x) end",
      "line 1, column 66: type mismatch in the argument of an application: \
       expected int, found bool" );
    ("val x = 0w1", "line 1, column 9: typing does not support word literals");
    ("val x = 1.0", "line 1, column 9: typing does not support float literals");
    ( "val x = 1 / 2",
      "line 1, column 9: typing does not support `/`, which divides floats" );
    ("val x = {a = 1}", "line 1, column 9: typing does not support records");
    ( "val x = #a",
      "line 1, column 9: typing does not support record field selectors" );
    ( "val x = (1 : int)",
      "line 1, column 10: typing does not support type annotations" );
    ( "datatype t = A",
      "line 1, column 1: typing does not support `datatype` declarations" );
    ( "type t = int",
      "line 1, column 1: typing does not support `type` declarations" );
    ( "val x = List.map",
      "line 1, column 9: typing does not support qualified names, which need \
       structures" );
    ( "fun 'a f x = x",
      "line 1, column 1: typing does not support explicit type variables \
       after `val` or `fun`" ) ]

let error_test (text, expected) =
  Alcotest.test_case text `Quick (fun () ->
      Alcotest.(check string) text expected (error_of text))

(* Bounds *)

(* [count] declarations, each a list of the one before: the last type is
   nested [count] deep. *)
let deep_chain count =
  let buffer = Buffer.create (count * 24) in
  Buffer.add_string buffer "val x0 = 1\n";
  for index = 1 to count do
    Printf.bprintf buffer "val x%d = [x%d]\n" index (index - 1)
  done;
  Buffer.contents buffer

let too_deep () =
  let diagnostic = error_of (deep_chain (Types.max_depth + 10)) in
  let expected =
    Printf.sprintf "a type here is nested more than %d deep" Types.max_depth
  in
  Alcotest.(check bool)
    diagnostic
    true
    (String.ends_with ~suffix:expected diagnostic)

let deep_but_within () =
  Alcotest.(check int)
    "binders"
    1001
    (List.length (types_of (deep_chain 1000)))

(* Each application of [d] doubles the tree its type spells while the
   program grows by a constant: checking the argument walks all of it. *)
let too_much_work () =
  let applications = 100 in
  let text =
    "fun d z = (z, z)\nval x = "
    ^ String.concat "" (List.init applications (fun _ -> "d ("))
    ^ "1"
    ^ String.make applications ')'
  in
  let diagnostic = error_of text in
  Alcotest.(check bool)
    diagnostic
    true
    (String.ends_with ~suffix:"a type grows too large" diagnostic)

(* The typed tree *)

let definition_of (dec : Typed_tree.dec) =
  match dec.desc with
  | Val [ { definition; _ } ] -> definition
  | Val _ | Fun _ | Local _ -> Alcotest.fail "expected one val binding"

let only_definition text =
  match typed_exn text with
  | [ dec ] -> definition_of dec
  | _ -> Alcotest.fail "expected one declaration"

(* What an applied expression is, in words, for the checks below. *)
let head (exp : Typed_tree.exp) =
  match exp.desc with
  | Basis_function { structure; name } -> structure ^ "." ^ name
  | Con con -> "constructor " ^ con.name
  | Operation operation ->
      if operation = Infix.Ordering Less_than then "less than"
      else "another operation"
  | Literal _ | Var _ | Tuple _ | Sequence _ | List _ | Let _ | Apply _
  | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _ ->
      "another expression"

let application (exp : Typed_tree.exp) =
  match exp.desc with
  | Apply { func; arg } -> (func, arg)
  | Literal _ | Var _ | Con _ | Operation _ | Basis_function _ | Tuple _
  | Sequence _ | List _ | Let _ | Andalso _ | Orelse _ | If _ | While _
  | Case _ | Fn _ ->
      Alcotest.fail "not an application"

(* An infix application is the operator's fixed meaning, at its type,
   applied to the pair of operands. *)
let meaning_cases =
  [ ("val x = [1] @ [2]", "List.append", "int list * int list -> int list");
    ("val x = 1 :: [2]", "constructor ::", "int * int list -> int list");
    ("val x = 1 < 2", "less than", "int * int -> bool") ]

let meaning_test (text, expected_head, expected_type) =
  Alcotest.test_case text `Quick (fun () ->
      let func, arg = application (only_definition text) in
      Alcotest.(check string) "meaning" expected_head (head func);
      Alcotest.(check string) "type" expected_type (describe_one func.ty);
      match Types.view func.ty with
      | Function { domain; _ } ->
          Alcotest.(check string)
            "operand pair"
            (describe_one domain)
            (describe_one arg.ty)
      | Variable _ | Constructed _ | Tuple _ -> Alcotest.fail "not a function")

(* Typing answers every generated tree, with no exception, and twice the
   same; generated names are mostly unbound, so most answers are errors,
   reached through every construct the generator writes. *)
let answer program =
  match Infer.program program with
  | Ok typed -> String.concat "; " (List.concat_map binder_types typed)
  | Error error -> Type_error.describe error

let generated_answers =
  QCheck2.Test.make
    ~name:"typing answers a generated tree, the same each time"
    ~count:2_000
    ~print:Pretty.program
    Ast_gen.program
    (fun program ->
      String.equal (answer program) (answer program))

let () =
  Alcotest.run
    "typing"
    [ ("types", List.map type_test type_cases);
      ("errors", List.map error_test error_cases);
      ( "bounds",
        [ Alcotest.test_case "too deep" `Quick too_deep;
          Alcotest.test_case "deep but within" `Quick deep_but_within;
          Alcotest.test_case "too much work" `Quick too_much_work ] );
      ( "typed tree",
        List.map meaning_test meaning_cases );
      ( "generated",
        [ QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 17 |])
            generated_answers ] ) ]
