(* Tests of the Basis (basis/): the exact type of every binder its top
   level declares, each the type SML's signature gives the function, and
   the value the reference evaluator computes for every function on small
   arguments, each worked out by hand from SML's meaning.  No function the
   Basis offers raises in SML, so none faults here; those that do are left
   out (tracker basis_primitive_binding). *)

let parse_exn text =
  match Parse.program text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let describe_one ty =
  match Types.describe [ ty ] with
  | [ described ] -> described
  | _ -> Alcotest.fail "describe answered the wrong count"

(* Each binder a declaration adds, as "name : type", the hidden part of a
   [local] included. *)
let rec typed_binders (dec : Typed_tree.dec) =
  let shown var ty = Value_var.name var ^ " : " ^ describe_one ty in
  match dec.desc with
  | Val bindings ->
      List.filter_map
        (fun ({ pattern; _ } : Typed_tree.val_binding) ->
          match pattern.desc with
          | Pat_bind var -> Some (shown var pattern.ty)
          | Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_tuple _
          | Pat_record _ | Pat_list _ | Pat_as _ ->
              None)
        bindings
  | Fun { functions; _ } ->
      List.map
        (fun (f : Typed_tree.function_binding) -> shown f.var f.function_ty)
        functions
  | Local { hidden; visible } ->
      List.concat_map typed_binders (hidden @ visible)
  | Datatype _ | Abbreviation | Open -> []

let signed name ty =
  [ "precision : int option";
    "minInt : " ^ ty ^ " option";
    "maxInt : " ^ ty ^ " option";
    "compare : " ^ ty ^ " * " ^ ty ^ " -> order";
    "min : " ^ ty ^ " * " ^ ty ^ " -> " ^ ty;
    "max : " ^ ty ^ " * " ^ ty ^ " -> " ^ ty;
    "sign : " ^ ty ^ " -> int";
    "sameSign : " ^ ty ^ " * " ^ ty ^ " -> bool" ]
  |> List.map (fun line -> name ^ "." ^ line)

let unsigned name ty =
  [ "wordSize : int";
    "compare : " ^ ty ^ " * " ^ ty ^ " -> order";
    "min : " ^ ty ^ " * " ^ ty ^ " -> " ^ ty;
    "max : " ^ ty ^ " * " ^ ty ^ " -> " ^ ty ]
  |> List.map (fun line -> name ^ "." ^ line)

(* The structure of each binder is written beside it here; the typed tree
   names binders only, so the check compares the part after the dot. *)
let expected_types =
  [ "General.compose : ('a -> 'b) * ('c -> 'a) -> 'c -> 'b";
    "General.first : 'a * unit -> 'a";
    "Option.getOpt : 'a option * 'a -> 'a";
    "Option.isSome : 'a option -> bool";
    "Option.filter : ('a -> bool) -> 'a -> 'a option";
    "Option.join : 'a option option -> 'a option";
    "Option.app : ('a -> unit) -> 'a option -> unit";
    "Option.map : ('a -> 'b) -> 'a option -> 'b option";
    "Option.mapPartial : ('a -> 'b option) -> 'a option -> 'b option";
    "Option.compose : ('a -> 'b) * ('c -> 'a option) -> 'c -> 'b option";
    "Option.composePartial : ('a -> 'b option) * ('c -> 'a option) -> 'c \
     -> 'b option";
    "Option.bind : ('a -> 'b option) -> 'a option -> 'b option";
    "Option.withDefault : 'a -> 'a option -> 'a";
    "top.getOpt : 'a option * 'a -> 'a";
    "top.isSome : 'a option -> bool";
    "Result.map : ('a -> 'b) -> ('a, 'c) result -> ('b, 'c) result";
    "Result.mapErr : ('a -> 'b) -> ('c, 'a) result -> ('c, 'b) result";
    "Result.bind : ('a -> ('b, 'c) result) -> ('a, 'c) result -> ('b, 'c) \
     result";
    "Result.withDefault : 'a -> ('a, 'b) result -> 'a";
    "List.null : 'a list -> bool";
    "List.count : int * 'a list -> int";
    "List.length : 'a list -> int";
    "List.revAppend : 'a list * 'a list -> 'a list";
    "List.rev : 'a list -> 'a list";
    "List.append : 'a list * 'a list -> 'a list";
    "List.getItem : 'a list -> ('a * 'a list) option";
    "List.concat : 'a list list -> 'a list";
    "List.app : ('a -> unit) -> 'a list -> unit";
    "List.map : ('a -> 'b) -> 'a list -> 'b list";
    "List.mapPartial : ('a -> 'b option) -> 'a list -> 'b list";
    "List.find : ('a -> bool) -> 'a list -> 'a option";
    "List.filter : ('a -> bool) -> 'a list -> 'a list";
    "List.partition : ('a -> bool) -> 'a list -> 'a list * 'a list";
    "List.foldl : ('a * 'b -> 'b) -> 'b -> 'a list -> 'b";
    "List.foldr : ('a * 'b -> 'b) -> 'b -> 'a list -> 'b";
    "List.exists : ('a -> bool) -> 'a list -> bool";
    "List.all : ('a -> bool) -> 'a list -> bool";
    "top.null : 'a list -> bool";
    "top.length : 'a list -> int";
    "top.rev : 'a list -> 'a list";
    "top.app : ('a -> unit) -> 'a list -> unit";
    "top.map : ('a -> 'b) -> 'a list -> 'b list";
    "top.foldl : ('a * 'b -> 'b) -> 'b -> 'a list -> 'b";
    "top.foldr : ('a * 'b -> 'b) -> 'b -> 'a list -> 'b" ]
  @ signed "Int" "int" @ signed "I8" "i8" @ signed "I16" "i16"
  @ signed "I64" "i64" @ unsigned "U8" "u8" @ unsigned "U16" "u16"
  @ unsigned "U32" "u32" @ unsigned "U64" "u64"

let after_dot line =
  match String.index_opt line '.' with
  | Some dot -> String.sub line (dot + 1) (String.length line - dot - 1)
  | None -> line

let basis_types () =
  match Basis_fixture.infer [] with
  | Error error -> Alcotest.fail (Type_error.describe error)
  | Ok typed ->
      Alcotest.(check (list string))
        "types"
        (List.map after_dot expected_types)
        (List.concat_map typed_binders typed)

(* Each binder of the program as "name = value", then the stop, if any. *)
let run text =
  let typed =
    match Basis_fixture.infer (parse_exn text) with
    | Ok typed -> typed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  (match Match_check.program typed with
  | Ok () -> ()
  | Error error -> Alcotest.fail (Match_check.describe error));
  let outcome = Eval.program typed in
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

let general =
  [ ("val a = 1 before ()", [ "a = 1" ]) ]

let option =
  [ ( "val a = Option.getOpt (SOME 1, 2) val b = Option.getOpt (NONE, 2)",
      [ "a = 1"; "b = 2" ] );
    ( "val a = Option.isSome (SOME 1) val b = Option.isSome (NONE : int \
       option)",
      [ "a = true"; "b = false" ] );
    ( "val a = Option.filter (fn x => x > 0) 1 val b = Option.filter (fn x \
       => x > 0) ~1",
      [ "a = SOME 1"; "b = NONE" ] );
    ( "val a = Option.join (SOME (SOME 1)) val b = Option.join (SOME (NONE \
       : int option))",
      [ "a = SOME 1"; "b = NONE" ] );
    ("val a = Option.app (fn x => ()) (SOME 1)", [ "a = ()" ]);
    ( "val a = Option.map (fn x => x + 1) (SOME 1) val b = Option.map (fn \
       x => x + 1) NONE",
      [ "a = SOME 2"; "b = NONE" ] );
    ( "fun pos x = if x > 0 then SOME x else NONE val a = \
       Option.mapPartial pos (SOME ~1) val b = Option.mapPartial pos (SOME \
       2)",
      [ "pos = fn"; "a = NONE"; "b = SOME 2" ] );
    ( "val a = Option.bind (fn x => SOME (x * 2)) (SOME 3)",
      [ "a = SOME 6" ] );
    ( "val a = Option.withDefault 0 NONE val b = Option.withDefault 0 (SOME \
       5)",
      [ "a = 0"; "b = 5" ] );
    ( "val a = getOpt (NONE, 1) val b = isSome (SOME ())",
      [ "a = 1"; "b = true" ] ) ]

let result =
  [ ( "val a = Result.map (fn x => x + 1) (Ok 1 : (int, bool) result) val \
       b = Result.map (fn x => x + 1) (Err true : (int, bool) result)",
      [ "a = Ok 2"; "b = Err true" ] );
    ( "val a = Result.mapErr (fn e => e + 1) (Err 1 : (bool, int) result) \
       val b = Result.mapErr (fn e => e + 1) (Ok true : (bool, int) result)",
      [ "a = Err 2"; "b = Ok true" ] );
    ( "fun pos x = if x > 0 then Ok x else Err x val a = Result.bind pos \
       (Ok ~1) val b = Result.bind pos (Ok 2) val c = Result.bind pos (Err \
       7)",
      [ "pos = fn"; "a = Err ~1"; "b = Ok 2"; "c = Err 7" ] );
    ( "val a = Result.withDefault 0 (Err true) val b = Result.withDefault 0 \
       (Ok 5 : (int, bool) result)",
      [ "a = 0"; "b = 5" ] ) ]

let list =
  [ ( "val a = List.null ([] : int list) val b = List.null [1]",
      [ "a = true"; "b = false" ] );
    ("val a = List.length [1, 2, 3]", [ "a = 3" ]);
    ("val a = List.rev [1, 2, 3]", [ "a = [3, 2, 1]" ]);
    ("val a = List.revAppend ([1, 2], [3])", [ "a = [2, 1, 3]" ]);
    ( "val a = List.append ([1], [2, 3]) val b = [1, 2] @ []",
      [ "a = [1, 2, 3]"; "b = [1, 2]" ] );
    ( "val a = List.getItem [1, 2] val b = List.getItem ([] : int list)",
      [ "a = SOME (1, [2])"; "b = NONE" ] );
    ("val a = List.concat [[1], [], [2, 3]]", [ "a = [1, 2, 3]" ]);
    ("val a = List.app (fn x => ()) [1, 2]", [ "a = ()" ]);
    ("val a = List.map (fn x => x * x) [1, 2, 3]", [ "a = [1, 4, 9]" ]);
    ( "val a = List.mapPartial (fn x => if x mod 2 = 0 then SOME x else \
       NONE) [1, 2, 3, 4]",
      [ "a = [2, 4]" ] );
    ( "val a = List.find (fn x => x > 1) [1, 2, 3] val b = List.find (fn x \
       => x > 5) [1, 2, 3]",
      [ "a = SOME 2"; "b = NONE" ] );
    ("val a = List.filter (fn x => x > 1) [1, 2, 3]", [ "a = [2, 3]" ]);
    ( "val a = List.partition (fn x => x > 1) [1, 2, 3]",
      [ "a = ([2, 3], [1])" ] );
    ( "val a = List.foldl (fn (x, acc) => x :: acc) [] [1, 2, 3] val b = \
       List.foldr (fn (x, acc) => x :: acc) [] [1, 2, 3] val c = List.foldl \
       op + 0 [1, 2, 3]",
      [ "a = [3, 2, 1]"; "b = [1, 2, 3]"; "c = 6" ] );
    ( "val a = List.exists (fn x => x = 2) [1, 2] val b = List.exists (fn x \
       => x = 2) [] val c = List.all (fn x => x > 0) [1, ~1] val d = \
       List.all (fn x => x > 0) []",
      [ "a = true"; "b = false"; "c = false"; "d = true" ] );
    (* `length` and `rev` loop by tail calls, so a list far longer than
       the evaluator's nesting bound is counted. *)
    ( "val n = let fun upto (0, acc) = acc | upto (k, acc) = upto (k - 1, k \
       :: acc) in length (rev (upto (100000, []))) end",
      [ "n = 100000" ] );
    ( "val a = map (fn x => x + 1) [1] val b = foldr op + 0 [1, 2] val c = \
       foldl op - 0 [1] val d = null [()] val e = app (fn _ => ()) [1]",
      [ "a = [2]"; "b = 3"; "c = 1"; "d = false"; "e = ()" ] ) ]

let integer =
  [ ( "val a = Int.compare (1, 2) val b = Int.compare (2, 2) val c = \
       Int.compare (3, 2)",
      [ "a = LESS"; "b = EQUAL"; "c = GREATER" ] );
    ( "val a = Int.min (1, ~2) val b = Int.max (1, ~2)",
      [ "a = ~2"; "b = 1" ] );
    ( "val a = Int.sign ~5 val b = Int.sign 0 val c = Int.sign 7",
      [ "a = ~1"; "b = 0"; "c = 1" ] );
    ( "val a = Int.sameSign (~1, ~5) val b = Int.sameSign (0, 1)",
      [ "a = true"; "b = false" ] );
    ( "val a = Int.precision val b = Int.minInt val c = Int.maxInt val d = \
       I32.maxInt",
      [ "a = SOME 32";
        "b = SOME ~2147483648";
        "c = SOME 2147483647";
        "d = SOME 2147483647" ] );
    ( "val a = I8.minInt val b = I8.maxInt val c = I8.compare (~128, 127) \
       val d = I8.sign ~128",
      [ "a = SOME ~128"; "b = SOME 127"; "c = LESS"; "d = ~1" ] );
    ( "val a = I16.minInt val b = I16.max (~32768, 32767)",
      [ "a = SOME ~32768"; "b = 32767" ] );
    ( "val a = I64.minInt val b = I64.maxInt val c = I64.precision",
      [ "a = SOME ~9223372036854775808";
        "b = SOME 9223372036854775807";
        "c = SOME 64" ] );
    ( "val a = U8.max (0w255, 0w1) val b = U8.wordSize val c = U16.min \
       (0w65535, 0w2) val d = U32.compare (0w4294967295, 0w0) val e = \
       U64.compare (0w0, 0w18446744073709551615)",
      [ "a = 255"; "b = 8"; "c = 2"; "d = GREATER"; "e = LESS" ] ) ]

let () =
  Alcotest.run
    "basis"
    [ ("types", [ Alcotest.test_case "every binder" `Quick basis_types ]);
      ("General", List.map case general);
      ("Option", List.map case option);
      ("Result", List.map case result);
      ("List", List.map case list);
      ("integers", List.map case integer) ]
