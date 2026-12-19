(* Tests of Combinator_expansion through lowering, over programs that call
   the combinators of the Basis's Option and Result with a [fn] capturing
   a parameter of the calling function [f].  The counting test: the
   closures [f] builds, and the calls of a combinator it keeps, with the
   expansion on and under its off switch.  A [fn] the fully expanded body
   only applies builds no closure, [Option.bind] included, which forwards
   its function to [mapPartial]; [Option.withDefault]'s default, which
   the body returns, keeps its closure, as does a [fn] bound to a name and
   passed twice.  Each lowered program is one Core_check accepts. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

(* The core program of [text] after the Basis, entered at [main], with
   the expansion under [switch]. *)
let lowered switch text =
  let closed =
    match Basis_fixture.closed (parse_exn text) with
    | Ok closed -> closed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  let checked =
    match Match_check.closed closed with
    | Ok checked -> checked
    | Error errors ->
        Alcotest.fail (String.concat "\n" (List.map Match_check.describe errors))
  in
  let written =
    match Write_back.program checked with
    | Ok written -> written
    | Error stopped -> Alcotest.fail (Eval.describe_stop stopped)
  in
  let names = Core_name.supply () in
  match Mono.program names written [ { qualifiers = []; name = "main" } ] with
  | Error error -> Alcotest.fail (Mono.describe_error error)
  | Ok mono -> (
      let expansion =
        Combinator_expansion.of_checked switch checked
      in
      match Lower.program expansion mono with
      | Error error -> Alcotest.fail (Lower.describe_error error)
      | Ok program -> (
          match Core_check.check program with
          | Ok _ -> program
          | Error failure ->
              Alcotest.fail
                (Core_check.invariant_name failure.invariant ^ ": " ^ failure.what)))

(* Every computation of [block], those of its nested blocks included. *)
let rec computations (block : Core_ir.block) =
  List.concat_map
    (fun (binding : Core_ir.binding) ->
      binding.computation
      ::
      (match binding.computation with
      | Match { rules; subjects = _ } ->
          List.concat_map
            (fun (r : Core_ir.rule) ->
              List.concat_map computations (Option.to_list r.guard @ [ r.body ]))
            rules
      | Decide { joins; tree } ->
          List.concat_map (fun (j : Core_ir.join) -> computations j.join_body) joins
          @ List.concat_map computations (Core_tree.guards tree)
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _ ->
          []))
    block.bindings

let function_named (program : Core_ir.program) name =
  match
    List.find_opt
      (fun (func : Core_ir.func) -> Core_name.func_name func.name = name)
      program.functions
  with
  | Some func -> func
  | None -> Alcotest.fail ("no function " ^ name)

(* The closures [f] builds, and its calls of functions the Basis
   declares, each a combinator or a function one forwards to. *)
let counts program =
  let f = function_named program "f" in
  let is_basis callee =
    String.starts_with ~prefix:"basis/"
      (Source_text.escaped_path (Core_name.func_span callee).file)
  in
  List.fold_left
    (fun (closures, calls) (computation : Core_ir.computation) ->
      match computation with
      | Fn _ -> (closures + 1, calls)
      | Call { callee; arguments = _ } when is_basis callee -> (closures, calls + 1)
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Call_value _ | Construct _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _ | Match _ | Decide _ ->
          (closures, calls))
    (0, 0) (computations f.body)

(* [f k] makes [use] of its parameter [k], and [main] calls it. *)
let program use = "fun f (k : int) = " ^ use ^ "\nfun main () = f 3\n"

(* Each use, the closures [f] builds with the expansion on, and the
   closures and combinator calls under the off switch. *)
let cases =
  [
    ("Option.map", "Option.map (fn x => x + k) (SOME 4)", 0, (1, 1));
    ("Option.bind", "Option.bind (fn x => SOME (x + k)) (SOME 4)", 0, (1, 1));
    ("Option.app", "Option.app (fn x => ignore (x + k)) (SOME 4)", 0, (1, 1));
    ("Result.map", "Result.map (fn x => x + k) (Ok 4 : (int, int) result)", 0, (1, 1));
    ("Result.mapErr", "Result.mapErr (fn x => x + k) (Err 4 : (int, int) result)", 0, (1, 1));
    ("Result.bind", "Result.bind (fn x => Ok (x + k)) (Ok 4 : (int, int) result)", 0, (1, 1));
    ("Result.app", "Result.app (fn x => ignore (x + k)) (Ok 4 : (int, int) result)", 0, (1, 1));
    ( "a chain",
      "Option.withDefault 0 (Option.map (fn x => x * k) (Option.bind (fn x => SOME (x + k)) (SOME 4)))",
      0,
      (2, 3) );
    ("Option.withDefault of a fn", "(Option.withDefault (fn () => k) NONE) ()", 1, (1, 1));
    ( "a fn bound to a name and passed twice",
      "let val g = fn x => x + k in (Option.map g (SOME 1), Option.map g NONE) end",
      1,
      (1, 2) );
    (* A guard expands as a body does; a [fn] a guard also applies is used
       twice, so it keeps its closure. *)
    ( "a fn passed in a guard",
      "case SOME 4 of SOME y if Option.withDefault false (Option.map (fn x => x > k) \
       (SOME y)) => y | _ => 0",
      0,
      (1, 2) );
    ( "a fn passed in a body and applied in a guard",
      "let val g = fn x => x + k in case Option.map g (SOME 1) of SOME y if g y > 0 \
       => y | _ => 0 end",
      1,
      (1, 1) );
  ]

let closures_counted () =
  List.iter
    (fun (name, use, expanded, (kept_closures, kept_calls)) ->
      let closures, calls = counts (lowered Expand (program use)) in
      Alcotest.(check int) (name ^ ": closures, expanded") expanded closures;
      Alcotest.(check int) (name ^ ": combinator calls, expanded") 0 calls;
      let closures, calls = counts (lowered Keep_calls (program use)) in
      Alcotest.(check int) (name ^ ": closures, kept") kept_closures closures;
      Alcotest.(check int) (name ^ ": combinator calls, kept") kept_calls calls)
    cases

(* A program's own structure [Option] is not the Basis's: its [map] is
   called, and the [fn] given to it built. *)
let own_structure_kept () =
  let program =
    lowered Expand
      ("structure Option = struct fun map f (x : int) = f x end\n"
      ^ program "Option.map (fn x => x + k) 4")
  in
  let f = function_named program "f" in
  let closures, calls =
    List.fold_left
      (fun (closures, calls) (computation : Core_ir.computation) ->
        match computation with
        | Fn _ -> (closures + 1, calls)
        | Call _ -> (closures, calls + 1)
        | Operation _ | Integer_operation _ | Convert _ | Fault _
        | Call_with_environment _ | Call_value _ | Construct _ | New_ref _
        | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
        | Read_element _ | Write_element _ | Length _ | Match _ | Decide _ ->
            (closures, calls))
      (0, 0) (computations f.body)
  in
  Alcotest.(check (pair int int)) "closures and calls" (1, 1) (closures, calls)

let () =
  Alcotest.run "combinator_expansion"
    [
      ( "closures",
        [
          Alcotest.test_case "counted" `Quick closures_counted;
          Alcotest.test_case "own structure kept" `Quick own_structure_kept;
        ] );
    ]
