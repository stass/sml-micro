(* Tests of Combinator_expansion through lowering, over programs that call
   the combinators of the Basis's Option and Result with a [fn] capturing
   a parameter of the calling function [f].  The counting test: the
   closures [f] builds, and the combinator calls it keeps: none.  A
   [fn] the fully expanded body
   only applies builds no closure, [Option.bind] included, another name of
   [mapPartial]; [Option.withDefault]'s default, which [getOpt], expanded in
   its body, returns, keeps its closure, as does a [fn] bound to a name and
   passed twice.  Each lowered program is one Core_check accepts. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

(* The core program of [text] after the Basis, entered at [main]. *)
let lowered text =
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
  let names, authority = Core_name.program_names () in
  match Mono.program names written [ { qualifiers = []; name = "main" } ] with
  | Error error -> Alcotest.fail (Mono.describe_error error)
  | Ok mono -> (
      match Lower.program authority (Combinator_expansion.of_checked checked) mono with
      | Error error -> Alcotest.fail (Lower.describe_error error)
      | Ok program -> (
          match Core_check.check program with
          | Ok _ -> program
          | Error failure ->
              Alcotest.fail
                (Core_check.invariant_name failure.invariant ^ ": " ^ failure.what)))

(* Every computation of [block], those of its nested blocks included. *)
let computations (block : Core_ir.block) =
  List.map (fun (binding : Core_ir.binding) -> binding.computation) (Core_tree.bindings block)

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
      | Call { callee; region = _; arguments = _; contract = _ } when is_basis callee -> (closures, calls + 1)
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Call_value _ | Construct _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
          (closures, calls))
    (0, 0) (computations f.body)

(* [f k] makes [use] of its parameter [k], and [main] calls it. *)
let program use = "fun f (k : int) = " ^ use ^ "\nfun main () = f 3\n"

(* Each use, and the closures [f] builds. *)
let cases =
  [
    ("Option.map", "Option.map (fn x => x + k) (SOME 4)", 0);
    ("Option.bind", "Option.bind (fn x => SOME (x + k)) (SOME 4)", 0);
    ("Option.app", "Option.app (fn x => ignore (x + k)) (SOME 4)", 0);
    ("Result.map", "Result.map (fn x => x + k) (Ok 4 : (int, int) result)", 0);
    ("Result.mapErr", "Result.mapErr (fn x => x + k) (Err 4 : (int, int) result)", 0);
    ("Result.bind", "Result.bind (fn x => Ok (x + k)) (Ok 4 : (int, int) result)", 0);
    ("Result.app", "Result.app (fn x => ignore (x + k)) (Ok 4 : (int, int) result)", 0);
    ( "a chain",
      "Option.withDefault 0 (Option.map (fn x => x * k) (Option.bind (fn x => SOME (x + k)) (SOME 4)))",
      0 );
    ("Option.withDefault of a fn", "(Option.withDefault (fn () => k) NONE) ()", 1);
    ( "a fn bound to a name and passed twice",
      "let val g = fn x => x + k in (Option.map g (SOME 1), Option.map g NONE) end",
      1 );
    (* A guard expands as a body does; a [fn] a guard also applies is used
       twice, so it keeps its closure. *)
    ( "a fn passed in a guard",
      "case SOME 4 of SOME y if Option.withDefault false (Option.map (fn x => x > k) \
       (SOME y)) => y | _ => 0",
      0 );
    ( "a fn passed in a body and applied in a guard",
      "let val g = fn x => x + k in case Option.map g (SOME 1) of SOME y if g y > 0 \
       => y | _ => 0 end",
      1 );
  ]

let closures_counted () =
  List.iter
    (fun (name, use, expanded) ->
      let closures, calls = counts (lowered (program use)) in
      Alcotest.(check int) (name ^ ": closures") expanded closures;
      Alcotest.(check int) (name ^ ": combinator calls") 0 calls)
    cases

(* A program's own structure [Option] is not the Basis's: its [map] is
   called, and the [fn] given to it built. *)
let own_structure_kept () =
  let program =
    lowered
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
        | Read_element _ | Write_element _ | Length _
        | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
            (closures, calls))
      (0, 0) (computations f.body)
  in
  Alcotest.(check (pair int int)) "closures and calls" (1, 1) (closures, calls)

(* A Basis combinator expands by what it is, not by the name it is reached
   through: a structure [Option] or [Result] the program declares after the
   call, or the Basis's [Option] reached through an alias after the
   program's own [Option] hides it, leaves the call expanded and the [fn]
   given to it unbuilt. *)
let shadowing_cases =
  [
    ( "Option declared after the call",
      program "Option.map (fn x => x + k) (SOME 4)"
      ^ "structure Option = struct end\n" );
    ( "Result declared after the call",
      program "Result.map (fn x => x + k) (Ok 4 : (int, int) result)"
      ^ "structure Result = struct end\n" );
    ( "Option reached through an alias after it is hidden",
      "structure O = Option\nstructure Option = struct end\n"
      ^ program "O.map (fn x => x + k) (SOME 4)" );
  ]

let shadowing_expanded () =
  List.iter
    (fun (name, text) ->
      Alcotest.(check (pair int int))
        (name ^ ": closures and combinator calls")
        (0, 0)
        (counts (lowered text)))
    shadowing_cases

let () =
  Alcotest.run "combinator_expansion"
    [
      ( "closures",
        [
          Alcotest.test_case "counted" `Quick closures_counted;
          Alcotest.test_case "own structure kept" `Quick own_structure_kept;
          Alcotest.test_case "shadowing expanded" `Quick shadowing_expanded;
        ] );
    ]
