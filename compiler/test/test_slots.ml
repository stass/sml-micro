(* Tests of slot assignment (design 8, "SSA and slots"): listings of small
   programs worked out by hand (a loop, a call whose arguments are
   computed in place, a recursive datatype's root maps); counting tests of
   moves and frame sizes against least figures derived by hand (no move
   for arguments already in place, one temporary for a swap, a while and a
   nested while keeping their caller's slots, the frame
   bound at 256 and its refusal at 257); Slots_check on assignments
   changed to break each invariant once, refused with that invariant; and
   every program of the generator of M3.8, both ways a self tail call is
   built, assigned, accepted by Slots_check and the same each time. *)

let parse_exn text =
  match Parse.program text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let typed text =
  match Infer.program ~basis:[] text with
  | Error error -> Error (Type_error.describe error)
  | Ok closed -> (
      match Match_check.program closed.typed with
      | Ok () -> Ok closed
      | Error error -> Error (Match_check.describe error))

(* The layout of a closed program and its validated SSA form, or the
   stage before slot assignment that refused it. *)
let compiled self (closed : Infer.closed) =
  let names = Core_name.supply () in
  let ( let* ) = Result.bind in
  let* written =
    Result.map_error Eval.describe_stop (Write_back.program closed.typed)
  in
  let* entry =
    Result.map_error Mono.describe_entry_error
      (Mono.entry closed { qualifiers = []; name = "main" })
  in
  let* mono =
    Result.map_error Mono.describe_error (Mono.program names written [ entry ])
  in
  let* lowered =
    Result.map_error Lower.describe_error (Lower.program mono)
  in
  let core_refused (failure : Core_check.failure) =
    "Core_check: " ^ Core_check.invariant_name failure.invariant ^ ": " ^ failure.what
  in
  let* checked = Result.map_error core_refused (Core_check.check lowered) in
  let* decided =
    Result.map_error Match_compile.describe_error
      (Match_compile.program names Heuristic ~limit:Match_compile.max_work checked)
  in
  let* decided = Result.map_error core_refused (Core_check.check decided) in
  let ssa = Ssa_build.program self decided in
  match Ssa_check.check ssa with
  | Ok checked -> Ok (Mono.layout mono, checked)
  | Error failure ->
      Error ("Ssa_check: " ^ Ssa_check.invariant_name failure.invariant)

let compiled_exn text =
  match typed (parse_exn text) with
  | Error message -> Alcotest.fail message
  | Ok closed -> (
      match compiled Ssa_build.Jump_to_entry closed with
      | Ok pair -> pair
      | Error message -> Alcotest.fail message)

let describe_failure (failure : Slots_check.failure) =
  Printf.sprintf "%s: %s: %s"
    (Slots_check.invariant_name failure.invariant)
    (Core_name.func_text failure.func)
    failure.what

(* The slots of [text], checked. *)
let assigned_exn text =
  let layout, checked = compiled_exn text in
  match Slots.program layout checked with
  | Error refusal -> Alcotest.fail (Slots.describe refusal)
  | Ok slots -> (
      match Slots_check.check layout checked slots with
      | Ok _ -> (layout, checked, slots)
      | Error failure ->
          Alcotest.fail
            (describe_failure failure ^ "\n"
            ^ Slots_print.program (Ssa_check.program checked) slots))

let function_named (slots : Slots_ir.program) name =
  match
    List.find_opt
      (fun (func : Slots_ir.func) ->
        String.starts_with ~prefix:(name ^ ".") (Core_name.func_text func.name))
      slots.functions
  with
  | Some func -> func
  | None -> Alcotest.fail ("no function " ^ name)

let moves_of_block (block : Slots_ir.block) =
  let instruction_moves =
    List.concat_map
      (fun (instruction : Slots_ir.instruction) ->
        match instruction with
        | Call { moves; _ } -> moves
        | Compute _ | Collect _ -> [])
      block.instructions
  in
  let terminator_moves =
    match block.terminator with
    | Jump { moves } | Return { moves; _ } | Tail_call { moves; _ } -> moves
    | Switch _ | Fault -> []
  in
  instruction_moves @ terminator_moves

let move_count (func : Slots_ir.func) =
  List.length (List.concat_map moves_of_block func.blocks)

(* What the computations of [func] place: the loads of constants, the
   copies of slots, and the scratch words of every computation and
   switch. *)
let compute_moves (func : Slots_ir.func) =
  List.concat_map
    (fun (block : Slots_ir.block) ->
      List.concat_map
        (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Compute { moves; _ } -> moves
          | Collect _ | Call _ -> [])
        block.instructions)
    func.blocks

let loads func =
  List.length
    (List.filter
       (fun (move : Slots_ir.move) ->
         match move.source with Constant_word _ -> true | Slot _ -> false)
       (compute_moves func))

let copies func = List.length (compute_moves func) - loads func

let scratch_words (func : Slots_ir.func) =
  let words (scratch : Slots_ir.scratch option) =
    match scratch with Some { words; _ } -> words | None -> 0
  in
  List.fold_left
    (fun total (block : Slots_ir.block) ->
      let total =
        List.fold_left
          (fun total (instruction : Slots_ir.instruction) ->
            match instruction with
            | Compute { scratch; _ } -> total + words scratch
            | Collect _ | Call _ -> total)
          total block.instructions
      in
      match block.terminator with
      | Switch { scratch } -> total + words scratch
      | Jump _ | Return _ | Tail_call _ | Fault -> total)
    0 func.blocks

(* Loads, copies and scratch words of [f] in [text]. *)
let constant_figures text =
  let _, _, slots = assigned_exn text in
  let f = function_named slots "f" in
  (loads f, copies f, scratch_words f)

let figures = Alcotest.(triple int int int)

let check_listing name expected text =
  let _, checked, slots = assigned_exn text in
  Alcotest.(check string)
    name
    (String.concat "\n" expected ^ "\n")
    (Slots_print.program (Ssa_check.program checked) slots)

(* Listings *)

let loop_text =
  "fun sum (n : int, acc : int) = if n = 0 then acc else sum (n - 1, acc + n)\n\
   fun main () = sum (3, 0)\n"

let loop_listing_expected =
  [
    "fun main.0 : frame 2";
    "  block 0 ():";
    "    move 0 <- 3:int.0";
    "    move 1 <- 0:int.0";
    "    tailcall sum.1 0 x2";
    "fun sum.1 : frame 4";
    "  block 0 (n.3@0, acc.4@1):";
    "    move 2 <- 0:int.0";
    "    let t.5@2 = eq@int n.3 0:int";
    "    switch t.5";
    "  block 1 ():";
    "    return 1 x1";
    "  block 2 ():";
    "    move 2 <- 0";
    "    move 3 <- 1:int.0";
    "    let t.6@2 = sub@int n.3 1:int scratch 3 x1";
    "    let t.7@1 = add@int acc.4 n.3";
    "    move 0 <- 2";
    "    jump 0";
  ]

(* n and acc are in their slots.  n = 0 loads 0 into its result's place,
   EQ being commutative.  n - 1 cannot take n's slot, which acc + n still
   reads, so n is copied to its place and 1, SUB's second operand, is
   loaded into a scratch word above every live value: the frame is 4.
   acc + n takes acc's slot (two-address); the jump moves n - 1. *)
let loop_listing () =
  check_listing "listing" loop_listing_expected loop_text

(* x is live across the call, so the record is slot 1; a and b are
   computed in the window, so the call moves nothing; the result takes the
   window and the sum its slot. *)
let in_place_text =
  "fun g (a : int, b : int) = a * b\n\
   fun f (x : int) = let val a = x + 1 val b = x + 2 in g (a, b) + x end\n\
   fun main () = f 3\n"

let in_place () =
  let _, _, slots = assigned_exn in_place_text in
  let f = function_named slots "f" in
  Alcotest.(check (pair int int)) "moves and frame of f" (0, 4) (move_count f, f.frame)

(* Counting tests *)

(* The tail call swaps its arguments: the span from slot 1 already holds
   b, so one move puts a after it. *)
let tail_swap () =
  let _, _, slots =
    assigned_exn
      "fun g (a : int, b : int) = a - b\n\
       fun f (a : int, b : int) = g (b, a)\n\
       fun main () = f (1, 2)\n"
  in
  let f = function_named slots "f" in
  Alcotest.(check (pair int int)) "moves and frame of f" (1, 3) (move_count f, f.frame)

(* The tail call swaps two of three arguments and leaves the third in
   place: a span from slot 1 takes two moves and no temporary, where one
   from slot 0 would take three through a temporary that must not be the
   third word's slot. *)
let tail_swap_two_of_three () =
  let _, _, slots =
    assigned_exn
      "fun g (a : int, b : int, c : int) = a - b - c\n\
       fun f (a : int, b : int, c : int) = g (b, a, c)\n\
       fun main () = f (1, 2, 3)\n"
  in
  let f = function_named slots "f" in
  Alcotest.(check (pair int int)) "moves and frame of f" (2, 4) (move_count f, f.frame)

(* The jump of the loop swaps a and b: three moves through one temporary
   slot, above the three values. *)
let jump_swap () =
  let _, _, slots =
    assigned_exn
      "fun loop (a : int, b : int, n : int) =\n\
      \  if n = 0 then a else loop (b, a, n - 1)\n\
       fun main () = loop (1, 2, 3)\n"
  in
  let loop = function_named slots "loop" in
  Alcotest.(check (pair int int))
    "moves and frame of loop" (3, 4) (move_count loop, loop.frame)

(* A loop that computes its new variables in their slots moves nothing. *)
let loop_in_place () =
  let _, _, slots =
    assigned_exn
      "fun sum (acc : int, n : int) = if n = 0 then acc else sum (acc + n, n - 1)\n\
       fun main () = sum (0, 3)\n"
  in
  let sum = function_named slots "sum" in
  Alcotest.(check (pair int int)) "moves and frame of sum" (0, 3) (move_count sum, sum.frame)

(* A [while] that reads x, which is live after it: the loop's entry takes
   no parameter, so x and b keep their slots, one each, and nothing moves
   on entry, per iteration or on the return from slot 0.  The comparison
   and the [andalso]'s join share the third slot, and its [false] is the
   one move, on the way out of the loop.  The 0 of x < 0, LT's second
   operand, is loaded into a scratch word above those three: frame 4. *)
let while_keeps_slots () =
  let _, _, slots =
    assigned_exn
      "fun f (x : int, b : bool) = (while b andalso x < 0 do (); x)\n\
       fun main () = f (1, false)\n"
  in
  let f = function_named slots "f" in
  Alcotest.(check (pair int int)) "moves and frame of f" (1, 4) (move_count f, f.frame)

(* A [while] inside a [while]: the inner loop is entered once per outer
   iteration; both read b, and x is live across them: each takes one slot
   and never moves. *)
let nested_while_keeps_slots () =
  let _, _, slots =
    assigned_exn
      "fun f (x : int, b : bool) = (while b do (while b do (); ()); x)\n\
       fun main () = f (1, false)\n"
  in
  let f = function_named slots "f" in
  Alcotest.(check (pair int int)) "moves and frame of f" (0, 2) (move_count f, f.frame)

(* [count] values live at once and the scratch word each subtraction
   loads its constant into: a function of [count] + 1 slots, the last value
   taking x's slot as x dies, its constant a word above every live one. *)
let wide_text count =
  let names = List.init count (Printf.sprintf "a%d") in
  let values =
    String.concat "\n"
      (List.mapi (fun index name -> Printf.sprintf "  val %s = x - %d" name index) names)
  in
  Printf.sprintf "fun f (x : int) =\n let\n%s\n in\n  %s\n end\nfun main () = f 1\n"
    values (String.concat " + " names)

let frame_at_bound () =
  let _, _, slots = assigned_exn (wide_text 255) in
  Alcotest.(check int) "frame of f" 256 (function_named slots "f").frame

let frame_over_bound () =
  let layout, checked = compiled_exn (wide_text 256) in
  match Slots.program layout checked with
  | Ok _ -> Alcotest.fail "a frame of 257 slots is assigned"
  | Error refusal ->
      Alcotest.(check string)
        "diagnostic" "f.1 needs more than the 256 slots a frame holds"
        (Slots.describe refusal)

(* Constant operands.  x stays live after each operation, so a variable
   first operand is copied to the result's place. *)

let subtract_text = "fun f (x : int) = (x - 1) * x\nfun main () = f 3\n"

(* x - 1: x is copied to the result, and 1, SUB's second operand, is
   loaded into one scratch word. *)
let non_commutative_constant () =
  Alcotest.check figures "loads, copies, scratch words" (1, 1, 1)
    (constant_figures subtract_text)

(* x + 1 and 1 + x: ADD is commutative, so 1 is loaded into the result's
   place where x + y copies x: one move either way, no scratch word. *)
let commutative_constant () =
  Alcotest.check figures "x + y" (0, 1, 0)
    (constant_figures "fun f (x : int, y : int) = (x + y) * x\nfun main () = f (3, 4)\n");
  Alcotest.check figures "x + 1" (1, 0, 0)
    (constant_figures "fun f (x : int) = (x + 1) * x\nfun main () = f 3\n");
  Alcotest.check figures "1 + x" (1, 0, 0)
    (constant_figures "fun f (x : int) = (1 + x) * x\nfun main () = f 3\n")

(* x < 5: LT is not commutative, so 5 takes a scratch word; the switch on
   the bool it gives branches on its slot. *)
let comparison_constant () =
  Alcotest.check figures "loads, copies, scratch words" (1, 1, 1)
    (constant_figures "fun f (x : int) = if x < 5 then x else 2\nfun main () = f 3\n")

(* A switch over several constants loads each into one scratch word. *)
let value_switch () =
  Alcotest.check figures "loads, copies, scratch words" (0, 0, 1)
    (constant_figures
       "fun f (x : int) = case x of 1 => 10 | 2 => 20 | 3 => 30 | _ => 0\n\
        fun main () = f 3\n")

(* Root maps *)

let list_text =
  "datatype l = N | C of int * l\n\
   fun len (x : l) = case x of N => 0 | C (_, t) => 1 + len t\n\
   fun f (n : int) = let val y = C (n, N) val z = C (n, y) in len z + len y end\n\
   fun main () = f 2\n"

(* y is live across the first call (slot 1, a reference) and is the
   second call's argument; the second construction reads y. *)
let root_maps () =
  let _, _, slots = assigned_exn list_text in
  let f = function_named slots "f" in
  let maps =
    List.concat_map
      (fun (block : Slots_ir.block) ->
        List.filter_map
          (fun (instruction : Slots_ir.instruction) ->
            match instruction with
            | Compute _ -> None
            | Collect { roots } -> Some ("collect", roots)
            | Call { roots; _ } -> Some ("call", roots))
          block.instructions)
      f.blocks
  in
  Alcotest.(check (list (pair string (list int))))
    "root maps of f"
    [ ("collect", []); ("collect", [ 1 ]); ("call", [ 1 ]); ("call", []) ]
    maps

(* Forbidden samples *)

let map_function name change (slots : Slots_ir.program) =
  {
    Slots_ir.functions =
      List.map
        (fun (func : Slots_ir.func) ->
          if String.starts_with ~prefix:(name ^ ".") (Core_name.func_text func.name)
          then change func
          else func)
        slots.functions;
  }

let map_blocks change (func : Slots_ir.func) =
  { func with blocks = List.mapi change func.blocks }

let map_instructions change =
  map_blocks (fun _ (block : Slots_ir.block) ->
      { block with instructions = List.map change block.instructions })

let move_value var_name first (func : Slots_ir.func) =
  {
    func with
    values =
      List.map
        (fun (value : Slots_ir.value) ->
          if String.starts_with ~prefix:(var_name ^ ".") (Core_name.var_text value.var)
          then { value with first }
          else value)
        func.values;
  }

let refused_by invariant text name change () =
  let layout, checked, slots = assigned_exn text in
  match Slots_check.check layout checked (map_function name change slots) with
  | Ok _ -> Alcotest.fail "the changed assignment is accepted"
  | Error failure ->
      Alcotest.(check string)
        "invariant"
        (Slots_check.invariant_name invariant)
        (Slots_check.invariant_name failure.invariant)

(* A comparison of two i64 values copies its first operand's pair to the
   result's slot before it compares, so the word above the result is
   written too: k, live after it, must not be there. *)
let compare64_text =
  "fun f (a : i64, x : int, k : int, b : i64) =\n\
  \  let val c = a < b in if c then k else (if a = b then k + 1 else 2) end\n\
   fun main () = f (1, 2, 3, 4)\n"

(* Puts [var_name] in the slot below [below_name]'s. *)
let move_below var_name below_name (func : Slots_ir.func) =
  let first_of name =
    List.find_map
      (fun (value : Slots_ir.value) ->
        if String.starts_with ~prefix:(name ^ ".") (Core_name.var_text value.var)
        then Some value.first
        else None)
      func.values
  in
  match first_of below_name with
  | Some first -> move_value var_name (first - 1) func
  | None -> Alcotest.fail ("no value " ^ below_name)

let jump_swap_text =
  "fun loop (a : int, b : int, n : int) = if n = 0 then a else loop (b, a, n - 1)\n\
   fun main () = loop (1, 2, 3)\n"

(* Changes the moves and scratch words of the computation of [f] in
   subtract_text that has scratch words, x - 1. *)
let change_subtraction change =
  map_instructions (fun (instruction : Slots_ir.instruction) ->
      match instruction with
      | Compute { moves; scratch = Some scratch } ->
          let moves, scratch = change moves scratch in
          Compute { moves; scratch = Some scratch }
      | Compute { scratch = None; _ } | Collect _ | Call _ -> instruction)

let is_load (move : Slots_ir.move) =
  match move.source with Constant_word _ -> true | Slot _ -> false

(* Puts the scratch words, and the load into them, at [first]. *)
let scratch_at first =
  change_subtraction (fun moves (scratch : Slots_ir.scratch) ->
      ( List.map
          (fun (move : Slots_ir.move) -> if is_load move then { move with destination = first } else move)
          moves,
        { scratch with first } ))

let forbidden_constants =
  [
    ( "a constant operand not loaded",
      Slots_check.Simultaneous,
      subtract_text,
      "f",
      change_subtraction (fun moves scratch ->
          (List.filter (fun move -> not (is_load move)) moves, scratch)) );
    ("a load over a live value", No_clobber, subtract_text, "f", scratch_at 0);
    ("a load outside the frame", Frame_bound, subtract_text, "f", scratch_at 3);
    ( "a two-address copy over the scratch word",
      Simultaneous,
      subtract_text,
      "f",
      change_subtraction (fun moves (scratch : Slots_ir.scratch) ->
          ( List.map
              (fun (move : Slots_ir.move) ->
                if is_load move then move else { move with destination = scratch.first })
              moves,
            scratch )) );
  ]

let forbidden =
  forbidden_constants
  @ [
    ( "overlapping live values",
      Slots_check.No_clobber,
      loop_text,
      "sum",
      move_value "t" 0 );
    ( "an entry parameter moved",
      Entry_parameters,
      loop_text,
      "sum",
      fun func -> move_value "acc" 3 { func with frame = 4 } );
    ("a frame over the bound", Frame_bound, loop_text, "sum", fun func -> { func with frame = 257 });
    ( "a value without a slot",
      Value_slots,
      loop_text,
      "sum",
      fun func ->
        match func.values with
        | [] -> func
        | _ :: values -> { func with values } );
    ( "a result on its second operand",
      Operand_overlap,
      in_place_text,
      "g",
      fun func -> move_value "t" 1 func );
    ( "moves run in order, not simultaneously",
      Simultaneous,
      jump_swap_text,
      "loop",
      map_blocks (fun _ (block : Slots_ir.block) ->
          match block.terminator with
          | Jump _ ->
              {
                block with
                terminator =
                  Jump
                    {
                      moves =
                        [
                          { destination = 0; source = Slot 1 };
                          { destination = 1; source = Slot 0 };
                        ];
                    };
              }
          | Switch _ | Return _ | Tail_call _ | Fault -> block) );
    ( "a call's move clobbers a value live across it",
      Simultaneous,
      in_place_text,
      "f",
      map_instructions (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Call call ->
              Call
                { call with moves = { destination = 0; source = Slot 2 } :: call.moves }
          | Compute _ | Collect _ -> instruction) );
    ( "a value live across a call at its record slot",
      Call_window,
      in_place_text,
      "f",
      map_instructions (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Call call -> Call { call with record = 0 }
          | Compute _ | Collect _ -> instruction) );
    ( "a root map missing a live reference",
      Root_maps,
      list_text,
      "f",
      map_instructions (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Call call -> Call { call with roots = [] }
          | Compute _ | Collect _ -> instruction) );
    ( "a 64-bit comparison writing over a live value",
      No_clobber,
      compare64_text,
      "f",
      move_below "c" "k" );
    ( "a collection point as a computation",
      Shape,
      list_text,
      "f",
      map_instructions (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Collect _ -> Compute { moves = []; scratch = None }
          | Call _ | Compute _ -> instruction) );
  ]

(* The generator *)

let functions_assigned = ref 0

let assigns_and_checks self (generated : Program_gen.t) =
  match typed generated.program with
  | Error message -> QCheck2.Test.fail_report message
  | Ok closed when Option.is_some (Eval.program closed.typed).stopped -> true
  | Ok closed -> (
      match compiled self closed with
      | Error message when String.starts_with ~prefix:"Ssa_check" message ->
          QCheck2.Test.fail_report message
      | Error _ -> true
      | Ok (layout, checked) -> (
          let ssa = Ssa_check.program checked in
          match (Slots.program layout checked, Slots.program layout checked) with
          | Error refusal, _ | _, Error refusal ->
              QCheck2.Test.fail_report (Slots.describe refusal)
          | Ok slots, Ok again -> (
              if Slots_print.program ssa slots <> Slots_print.program ssa again then
                QCheck2.Test.fail_report "two assignments differ"
              else
                match Slots_check.check layout checked slots with
                | Ok _ ->
                    functions_assigned :=
                      !functions_assigned + List.length slots.functions;
                    true
                | Error failure ->
                    QCheck2.Test.fail_reportf "%s\n%s" (describe_failure failure)
                      (Slots_print.program ssa slots))))

let generated name self =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 46 |])
    (QCheck2.Test.make ~name ~count:2_000
       ~print:(fun (generated : Program_gen.t) -> Pretty.program generated.program)
       Program_gen.program (assigns_and_checks self))

let generator_reaches () =
  Alcotest.(check bool)
    "functions assigned from the generator's programs" true
    (!functions_assigned > 1_000)

let () =
  Alcotest.run "slots"
    [
      ( "assign",
        [
          Alcotest.test_case "listing of a loop" `Quick loop_listing;
          Alcotest.test_case "a call's arguments computed in place" `Quick in_place;
          Alcotest.test_case "root maps" `Quick root_maps;
        ] );
      ( "count",
        [
          Alcotest.test_case "a tail call that swaps" `Quick tail_swap;
          Alcotest.test_case "a tail call that swaps two of three" `Quick
            tail_swap_two_of_three;
          Alcotest.test_case "a jump that swaps" `Quick jump_swap;
          Alcotest.test_case "a loop in place" `Quick loop_in_place;
          Alcotest.test_case "a while keeps its caller's slots" `Quick
            while_keeps_slots;
          Alcotest.test_case "a nested while keeps its caller's slots" `Quick
            nested_while_keeps_slots;
          Alcotest.test_case "a constant second operand of a subtraction" `Quick
            non_commutative_constant;
          Alcotest.test_case "a constant operand of an addition" `Quick commutative_constant;
          Alcotest.test_case "a constant second operand of a comparison" `Quick
            comparison_constant;
          Alcotest.test_case "a switch over several constants" `Quick value_switch;
          Alcotest.test_case "a frame of 256 slots" `Quick frame_at_bound;
          Alcotest.test_case "a frame of 257 slots is refused" `Quick frame_over_bound;
        ] );
      ( "check",
        List.map
          (fun (name, invariant, text, func, change) ->
            Alcotest.test_case name `Quick (refused_by invariant text func change))
          forbidden );
      ( "generator",
        [
          generated "jump to entry" Ssa_build.Jump_to_entry;
          generated "tail call" Ssa_build.Tail_call;
          Alcotest.test_case "the generator reaches slot assignment" `Quick
            generator_reaches;
        ] );
    ]
