(* Tests of the sinking of work (Sinking): where the loads and other work of
   fixed programs stand, one test for each rule of the interface, read off
   the SSA form as the blocks each load is in and what runs before it;
   Ssa_check's refusal of a load whose object's constructor is not known;
   and every program of the generator (Program_gen), which the checkers of
   the SSA form and of the slots accept with its loads moved, with no more
   loads in the code of a case than its uses have. *)

module Var_set = Liveness.Var_set

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let with_layout_exn sinking text =
  let result =
    Result.bind
      (Ssa_pipeline.typed ~basis:true (parse_exn text))
      (Ssa_pipeline.compiled ~sinking Ssa_build.Jump_to_entry)
  in
  match result with
  | Ok (layout, _, checked) -> (layout, checked)
  | Error message -> Alcotest.fail message

let compiled_exn sinking text = snd (with_layout_exn sinking text)

let function_named (program : Ssa_ir.program) name =
  List.find
    (fun (func : Ssa_ir.func) -> Core_name.func_name func.name = name)
    program.functions

(* What one instruction does, for the tests: a load by its field, anything
   else that matters to a load's place by its kind. *)
let step (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Load_field { field; _ } -> Some ("load " ^ Int.to_string field)
  | Compute (Call _) -> Some "call"
  | Compute (Read_ref _) -> Some "read"
  | Compute (Write_ref _) | Read_flat _ | Write_flat _ -> Some "write"
  | Compute (New_ref _) -> Some "allocate"
  | Enter_region _ -> Some "enter"
  | Leave_region _ -> Some "leave"
  | Compute
      ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call_with_environment _ | Fn _
      | Call_value _ | Construct _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
      | Decide _ | Region_block _ | Scoped_call _ ) ->
      None

let edge_fields (block : Ssa_ir.block) =
  match block.terminator with
  | Switch { cases; _ } ->
      List.concat_map
        (fun (case : Ssa_ir.case) ->
          match case with
          | Constructor_case { fields; _ } -> List.map (Printf.sprintf "edge %d") fields
          | Value_case _ -> [])
        cases
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _
  | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      []

(* The blocks of [text]'s function [f] that hold a step or pass a field, in
   order: each block's steps, then the fields its edges pass. *)
let shape ?(sinking = Sinking.Sink) text =
  let func = function_named (Ssa_check.program (compiled_exn sinking text)) "f" in
  List.filter_map
    (fun (block : Ssa_ir.block) ->
      match List.filter_map step block.instructions @ edge_fields block with
      | [] -> None
      | steps -> Some (String.concat ", " steps))
    func.blocks

let places name expected text =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check (list string)) "each block's steps" expected (shape text))

let tree = "datatype t = E | T of int * int * int * t\n"

(* [f] called twice with results used apart, so it stays a function. *)
let called arguments =
  Printf.sprintf "\nfun main () = f (%s) + f (%s)" arguments arguments

let t = "T (1, 2, 3, E)"

let paths =
  tree
  ^ "fun f (t, n : int) =\n\
    \  case t of E => 0 | T (a, b, c, _) => if n = 0 then a else if n = 1 then b + c else 7"
  ^ called (t ^ ", 1")

let on_the_edge () =
  Alcotest.(check (list string))
    "the off switch leaves the edge as it is"
    [ "edge 0, edge 1, edge 2" ]
    (shape ~sinking:Keep_places paths)

let fixed =
  [
    places "each path loads what it reads" [ "load 0"; "load 1, load 2" ] paths;
    places "a load stays beside a neighbor that stays" [ "load 0, load 1, load 2" ]
      (tree
      ^ "fun f (t, n : int) =\n\
        \  case t of E => 0\n\
        \  | T (a, b, c, _) => if a = n then b else if a = 7 then c else 7"
      ^ called (t ^ ", 1"));
    places "one with a field between them does not" [ "load 0"; "load 2" ]
      (tree
      ^ "fun f (t, n : int) =\n\
        \  case t of E => 0 | T (a, _, c, _) => if a = n then c else 7"
      ^ called (t ^ ", 1"));
    places "nor does one of more words than a step loads" [ "load 0"; "load 1" ]
      ("datatype w = E | T of u64 * u64 * w\n\
        fun f (t, n : u64) =\n\
       \  case t of E => 0w0 | T (a, b, _) => if a = n then b else 0w7\n\
        fun main () = U64.toInt (f (T (0w1, 0w2, E), 0w1) + f (T (0w1, 0w2, E), 0w3))");
    places "a load on each of two ways that meet" [ "load 0"; "load 0" ]
      (tree
      ^ "fun f (t, n : int) =\n\
        \  case t of E => 0\n\
        \  | T (a, _, _, _) => let val x = if n = 0 then a else n in x * a end"
      ^ called (t ^ ", 1"));
    places "a load stays out of a loop" [ "load 0"; "read"; "read, write" ]
      (tree
      ^ "fun f (t, n : int, r : int ref) =\n\
        \  case t of E => 0\n\
        \  | T (a, _, _, _) =>\n\
        \      let fun go (i : int) = if i = 0 then !r else (r := !r + a; go (i - 1))\n\
        \      in go n end"
      ^ called (t ^ ", 1, ref 0"));
    places "a field a loop only passes on is not loaded" []
      (tree
      ^ "fun f (t, n : int) =\n\
        \  case t of E => 0\n\
        \  | T (a, b, _, _) =>\n\
        \      let fun go (i : int, u : int, v : int) = if i = 0 then n else go (i - 1, v, u)\n\
        \      in go (n, a, b) end"
      ^ called (t ^ ", 1"));
    places "a load passes a call that cannot collect" [ "call, load 0" ]
      (tree
      ^ "fun g (n : int) = if n = 0 then 0 else 1 + g (n - 1)\n\
         fun f (t, n : int) =\n\
        \  case t of E => 0 | T (a, _, _, _) => let val x = g n in x + a end"
      ^ called (t ^ ", 1"));
    places "a load passes no call that may collect where its object is dead" [ "load 0, call" ]
      (tree
      ^ "fun list (n : int) = if n = 0 then nil else n :: list (n - 1)\n\
         fun f (t, n : int) =\n\
        \  case t of E => 0\n\
        \  | T (a, _, _, _) => let val x = case list n of nil => 1 | _ => 2 in x + a end"
      ^ called (t ^ ", 1"));
    places "a load passes a call its object lives across" [ "call"; "load 0"; "call" ]
      (tree
      ^ "fun g (n : int) = if n = 0 then 0 else 1 + g (n - 1)\n\
         fun h t = case t of E => 0 | T (_, _, _, u) => 1 + h u\n\
         fun f (t, n : int) =\n\
        \  case t of E => 0\n\
        \  | T (a, _, _, _) => let val x = g n in if x = 0 then a else x + h t end"
      ^ called (t ^ ", 1"));
    places "a load passes a store, a ref's read does not" [ "load 0, read, write, load 1" ]
      ("datatype t = E | T of int ref * int * t\n\
        fun f (t, n : int) =\n\
       \  case t of E => 0 | T (r, k, _) => let val x = !r in (r := n; x + k) end"
      ^ called "T (ref 1, 2, E), 1");
    places "a load passes no region's entry and leave" [ "load 0, enter, allocate, read"; "leave" ]
      (tree
      ^ "fun f (t, n : int) =\n\
        \  case t of E => 0\n\
        \  | T (a, _, _, _) =>\n\
        \      (region r limit 64 in let val c = ref n at r in !c end end) + a"
      ^ called (t ^ ", 1"));
    places "an object matched inside another's field" [ "load 0"; "load 3"; "load 1" ]
      (tree
      ^ "fun f (t, n : int) =\n\
        \  case t of\n\
        \    T (_, _, _, T (a, _, _, _)) => a\n\
        \  | T (_, b, _, E) => b\n\
        \  | E => n"
      ^ called (t ^ ", 1"));
    places "a known case's dead arms and a region" [ "load 0, enter, allocate"; "read"; "leave" ]
      ("datatype t = E | T of int * int * t\n\
        fun f (t, n : int) =\n\
       \  case t of E => 0\n\
       \  | T (a, _, _) =>\n\
       \      let val x = region r limit 64 in\n\
       \        let val c = ref n at r in case 1 of 1 => !c | _ => a + 1 end end\n\
       \      in case 1 of 1 => x | _ => x + a end"
      ^ called "T (1, 2, E), 1");
    places "a known case's dead arms and a call" [ "load 0, call" ]
      (tree
      ^ "fun list (n : int) = if n = 0 then nil else n :: list (n - 1)\n\
         fun f (t, n : int) =\n\
        \  case t of E => 0\n\
        \  | T (a, _, _, _) =>\n\
        \      let val x = case list n of nil => 1 | _ => 2 val y = case 1 of 1 => x | _ => x + a\n\
        \      in case 1 of 1 => y | _ => y + a end"
      ^ called (t ^ ", 1"));
    places "a match with nothing used, after a call that may collect, loads nothing" [ "call" ]
      ("datatype p = P of int * int * p option\n\
        datatype t = E | T of p * t\n\
        fun list (n : int) = if n = 0 then nil else n :: list (n - 1)\n\
        fun f (t, n : int) =\n\
       \  case t of E => 0\n\
       \  | T (p, _) => let val x = case list n of nil => 1 | _ => 2 val P (a, b, _) = p in x end"
      ^ called "T (P (1, 2, NONE), E), 1");
    places "an object only taken apart is not loaded" [ "call" ]
      ("datatype p = P of int * int * int * int * p option\n\
        datatype t = E | T of p * t\n\
        fun g (n : int) = if n = 0 then 0 else 1 + g (n - 1)\n\
        fun f (t, n : int) =\n\
       \  case t of E => 0 | T (p, _) => let val x = g n val P (a, b, _, _, _) = p in x end"
      ^ called "T (P (1, 2, 3, 4, NONE), E), 1");
    places "a region's result has one load" [ "enter"; "load 0, load 1"; "leave" ]
      (tree
      ^ "fun f (t, n : int) =\n\
        \  1 + region r limit 64 in\n\
        \    case t of E => 0 | T (a, b, _, _) => if n = a then b else b end"
      ^ called (t ^ ", 1"));
    places "a load in an arm its object never takes" [ "load 1"; "load 0"; "load 0, load 1" ]
      ("datatype t = E | L of int | T of t * int\n\
        fun f (t, n : int) =\n\
       \  case t of\n\
       \    E => 0\n\
       \  | T (_, b) => b\n\
       \  | L a => (case t of E => n | L c => c | T (_, b) => a + b)"
      ^ called "L 3, 1");
    Alcotest.test_case "the edge with the off switch" `Quick on_the_edge;
  ]

(* Work that is no load *)

(* The blocks of [text]'s function [f] that compute, in order: what each
   computes at reals or words, and the reads of its ref. *)
let computes name expected text =
  let computed (instruction : Ssa_ir.instruction) =
    match instruction.operation with
    | Compute (Operation { operation; _ }) ->
        List.assoc_opt operation [ (Infix.Arithmetic Add, "add"); (Arithmetic Multiply, "multiply") ]
    | Compute (Read_ref _) -> Some "read"
    | Compute
        ( Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _ | Fn _
        | Call_value _ | Construct _ | New_ref _ | Write_ref _ | New_array _
        | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
        | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
        | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ )
    | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
        None
  in
  Alcotest.test_case name `Quick (fun () ->
      let func = function_named (Ssa_check.program (compiled_exn Sinking.Sink text)) "f" in
      let blocks =
        List.filter_map
          (fun (block : Ssa_ir.block) ->
            match List.filter_map computed block.instructions with
            | [] -> None
            | found -> Some (String.concat ", " found))
          func.blocks
      in
      Alcotest.(check (list string)) "each block's work" expected blocks)

let other_work =
  [
    computes "a word's product on the side that reads it" [ "read"; "multiply" ]
      "fun f (x : u32, y : u32, r : int ref) =\n\
      \  let val p = x * y in if !r = 0 then 0w1 else p end\n\
       fun main () = U32.toInt (f (0w3, 0w4, ref 0) + f (0w5, 0w6, ref 1))";
    computes "a product and the sum it is in, together" [ "read"; "multiply, add" ]
      "fun f (x : u32, y : u32, r : int ref) =\n\
      \  let val p = x * y val s = p + x in if !r = 0 then 0w1 else s end\n\
       fun main () = U32.toInt (f (0w3, 0w4, ref 0) + f (0w5, 0w6, ref 1))";
    computes "a sum that may overflow stays" [ "add, read" ]
      "fun f (x : int, y : int, r : int ref) =\n\
      \  let val s = x + y in if !r = 0 then 1 else s end\n\
       fun main () = f (3, 4, ref 0) + f (5, 6, ref 1)";
    computes "a product stays out of a loop" [ "multiply"; "read"; "add" ]
      "fun f (x : u32, y : u32, r : int ref) =\n\
      \  let\n\
      \    val p = x * y\n\
      \    fun go (t : u32) = if !r = 0 then t else (r := 0; go (t + p))\n\
      \  in go 0w0 end\n\
       fun main () = U32.toInt (f (0w3, 0w4, ref 0) + f (0w5, 0w6, ref 1))";
  ]

(* The checker *)

(* [refused change] is the invariant Ssa_check finds broken in [paths], its
   loads moved, once [change] is made to each load and to the blocks of
   [f]. *)
let refused change =
  let checked = compiled_exn Sink paths in
  let program = Ssa_check.program checked in
  let functions =
    List.map
      (fun (func : Ssa_ir.func) ->
        if Core_name.func_name func.name = "f" then { func with blocks = change func.blocks }
        else func)
      program.functions
  in
  match Ssa_check.check (Ssa_check.captures_held checked) { program with functions } with
  | Ok _ -> "accepted"
  | Error failure -> Ssa_check.invariant_name failure.invariant

let is_load (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Load_field _ -> true
  | Compute _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> false

let loads_of (blocks : Ssa_ir.block list) =
  List.concat_map (fun (block : Ssa_ir.block) -> List.filter is_load block.instructions) blocks

let above_its_case () =
  let raised (blocks : Ssa_ir.block list) =
    let loads = loads_of blocks in
    List.mapi
      (fun label (block : Ssa_ir.block) ->
        if label = 0 then { block with instructions = block.instructions @ loads }
        else
          {
            block with
            instructions =
              List.filter (fun instruction -> not (is_load instruction)) block.instructions;
          })
      blocks
  in
  Alcotest.(check string) "a load above the case" "built" (refused raised)

let of_another_constructor () =
  let changed (instruction : Ssa_ir.instruction) =
    match instruction.operation with
    | Load_field { subject; constructor; field } ->
        let constructor = { constructor with index = 0 } in
        { instruction with operation = Load_field { subject; constructor; field } }
    | Compute _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> instruction
  in
  Alcotest.(check string)
    "a load as the constructor the case did not test" "built"
    (refused
       (List.map (fun (block : Ssa_ir.block) ->
            { block with instructions = List.map changed block.instructions })))

(* The result of a load may take the slot of the object it reads last where
   it is one word, since the load reads the reference first; the second word
   of a wider one would be read through what the first wrote. *)
let slot_of_the_object () =
  let text =
    "datatype t = E | T of i64 * t * int\n\
     fun f t = case t of E => 0 | T (a, _, b) => if b = 0 then 1 else if a = 0 then 2 else 3"
    ^ called "T (0, E, 0)"
  in
  let layout, checked = with_layout_exn Sinking.Sink text in
  let func = function_named (Ssa_check.program checked) "f" in
  let shares (load : Ssa_ir.instruction) =
    match Select.computation layout load.operation with
    | Selected selection -> (List.length selection.fields, Option.is_some (Select.first selection))
    | By_convention -> Alcotest.fail "a load is no call"
  in
  Alcotest.(check (list (pair int bool)))
    "words of each load, and whether its object's slot is free to it"
    [ (1, true); (2, false) ]
    (List.sort compare (List.map shares (loads_of func.blocks)));
  let wide =
    List.find
      (fun (load : Ssa_ir.instruction) -> not (snd (shares load)))
      (loads_of func.blocks)
  in
  let object_ =
    Var_set.choose (Liveness.var_set (Liveness.operands (Place.span wide.place) ~parameters:[] wide.operation))
  in
  let slots =
    match Slots.program Coalesce Compare_then_branch Load_constant Access_in_place layout checked with
    | Ok slots -> slots
    | Error refusal -> Alcotest.fail (Slots.describe refusal)
  in
  let overlapped (func : Slots_ir.func) =
    let place var =
      List.find_opt (fun (value : Slots_ir.value) -> Core_name.same_var value.var var) func.values
    in
    match place object_ with
    | None -> func
    | Some { first; _ } ->
        let moved (value : Slots_ir.value) =
          if List.exists (Core_name.same_var value.var) wide.defined then { value with first }
          else value
        in
        { func with values = List.map moved func.values }
  in
  match
    Slots_check.check layout checked { functions = List.map overlapped slots.functions }
  with
  | Ok _ -> Alcotest.fail "a two-word load over its object was accepted"
  | Error failure ->
      Alcotest.(check string)
        "a two-word load over its object" "operand overlap"
        (Slots_check.invariant_name failure.invariant)

(* The load that a sum above the test reads stands between the comparison and
   the switch on it, and the two are one terminator all the same. *)
let between_a_test_and_its_branch () =
  let layout, checked =
    with_layout_exn Sink
      (tree
      ^ "fun f (t, n : int) =\n\
        \  case t of E => 0\n\
        \  | T (a, _, _, _) =>\n\
        \      let val zero = n = 0 val x = a + 1 in if zero then x else x * n end"
      ^ called (t ^ ", 1"))
  in
  let one_step (block : Ssa_ir.block) =
    match block.terminator with
    | Compare_branch _ -> true
    | Switch _ | Jump _ | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        false
  in
  let loading (block : Ssa_ir.block) = loads_of [ block ] <> [] in
  let one_steps checked =
    List.map one_step
      (List.filter loading (function_named (Ssa_check.program checked) "f").blocks)
  in
  Alcotest.(check (list bool)) "before" [ false ] (one_steps checked);
  match Branch_fusion.program Compare_and_branch layout checked with
  | Error failure -> Alcotest.fail (Ssa_check.invariant_name failure.invariant)
  | Ok fused -> Alcotest.(check (list bool)) "after" [ true ] (one_steps fused)

(* A block takes no parameter for a name that a loop only passes back to
   itself, though the name comes to the loop through a block that several
   meet in. *)
let no_trivial_parameter () =
  let text =
    "fun f (x : u32, y : u32, n : int, r : int ref) =\n\
       \  let val s = x * y in\n\
       \  if n = 100 then 0w5 else\n\
       \  case (n, s) of\n\
       \    (1, 0w12) => 0w1\n\
       \  | (2, 0w30) => 0w2\n\
       \  | _ =>\n\
       \    let fun go (i : int, a : u32) = if i = 0 then a else (r := i; go (i - 1, a + s))\n\
       \    in go (n, 0w3) end end\n\
       fun h (a : int, r : int ref) = if a = 0 then 0w0 else f (U32.fromInt a, 0w3, a, r) + h (a - 1, r) + f (0w3, U32.fromInt a, a + 1, r)\n\
       fun main () = let val r = ref 1 in U32.toInt (h (4, r)) + !r end"
  in
  let blocks = (function_named (Ssa_check.program (compiled_exn Sink text)) "f").blocks in
  Alcotest.(check bool) "none removed" true (Trivial_parameters.removed blocks = blocks)

(* Work that every arm of a switch but one reads is copied to no more than
   four of them: with more it stays above the switch. *)
let few_copies () =
  let copies arms =
    let arm n = Printf.sprintf "%d => p + 0w%d | " n (n + 7) in
    let text =
      "fun f (x : u32, y : u32, n : int) =\n\
      \  let val p = x * y in case n of "
      ^ String.concat "" (List.init arms arm)
      ^ "_ => 0w1 end\n\
         fun main () = U32.toInt (f (0w3, 0w4, 1) + f (0w5, 0w6, 2))"
    in
    let func = function_named (Ssa_check.program (compiled_exn Sink text)) "f" in
    let is_product (instruction : Ssa_ir.instruction) =
      match Number_work.work instruction with
      | Calculation { operation; _ } -> operation = Checked Multiply
      | Comparison _ | Conversion _ | Bits _ | Field_check _ | Other -> false
    in
    List.length
      (List.concat_map
         (fun (block : Ssa_ir.block) -> List.filter is_product block.instructions)
         func.blocks)
  in
  Alcotest.(check (list int)) "products in the code" [ 3; 4; 1 ] (List.map copies [ 3; 4; 5 ])

(* Two cases of one switch that pass their fields to one block keep them on
   their edges: neither constructor alone built the object there. *)
let cases_that_share_a_block () =
  let layout, checked =
    with_layout_exn Keep_places
      ("datatype t = E | A of int * int * t | B of int * int * t\n\
        fun f t = case t of E => 0 | A (x, _, _) => x | B (x, _, _) => x"
      ^ "\nfun main () = f (A (1, 2, E)) + f (B (1, 2, E))")
  in
  (* the second case goes to the first's block, and its own is taken out *)
  let sharing (func : Ssa_ir.func) =
    let targets =
      List.concat_map
        (fun (block : Ssa_ir.block) ->
          match block.terminator with
          | Switch { cases; _ } ->
              List.filter_map
                (fun (case : Ssa_ir.case) ->
                  match case with
                  | Constructor_case { fields = _ :: _; target; _ } -> Some target
                  | Constructor_case { fields = []; _ } | Value_case _ -> None)
                cases
          | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _
          | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
              [])
        func.blocks
    in
    let first, second =
      match targets with
      | [ first; second ] -> (first, second)
      | [] | [ _ ] | _ :: _ :: _ -> Alcotest.fail "f has other than two cases with fields"
    in
    let label target =
      let target = if target = second then first else target in
      if target > second then target - 1 else target
    in
    let case (case : Ssa_ir.case) : Ssa_ir.case =
      match case with
      | Constructor_case { constructor; fields; target } ->
          Constructor_case { constructor; fields; target = label target }
      | Value_case { value; target } -> Value_case { value; target = label target }
    in
    let block (block : Ssa_ir.block) =
      match block.terminator with
      | Switch { subject; cases; default } ->
          let cases = List.map case cases and default = Option.map label default in
          { block with terminator = Switch { subject; cases; default } }
      | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
          block
    in
    { func with blocks = List.map block (List.filteri (fun at _ -> at <> second) func.blocks) }
  in
  let program = Ssa_check.program checked in
  let functions =
    List.map
      (fun (func : Ssa_ir.func) ->
        if Core_name.func_name func.name = "f" then sharing func else func)
      program.functions
  in
  let accepted what = function
    | Ok checked -> checked
    | Error (failure : Ssa_check.failure) ->
        Alcotest.failf "%s: %s" what (Ssa_check.invariant_name failure.invariant)
  in
  let input =
    accepted "the shared block"
      (Ssa_check.check (Ssa_check.captures_held checked) { program with functions })
  in
  let names, _ = Core_name.program_names () in
  let sunk = accepted "sunk" (Sinking.program Sink layout names input) in
  let func = function_named (Ssa_check.program sunk) "f" in
  Alcotest.(check int) "loads" 0 (List.length (loads_of func.blocks))

(* The generator *)

(* The objects of its datatype that [f] builds, with every load at its match
   and with each at its use. *)
let objects_built name built text =
  Alcotest.test_case name `Quick (fun () ->
      let count sinking =
        let made (instruction : Ssa_ir.instruction) =
          match instruction.operation with
          | Compute (Construct _) -> true
          | Compute
              ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
              | Call_with_environment _ | Fn _ | Call_value _ | New_ref _ | Read_ref _ | Write_ref _
              | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
              | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
              | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ )
          | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
              false
        in
        let func = function_named (Ssa_check.program (compiled_exn sinking text)) "f" in
        List.concat_map
          (fun (block : Ssa_ir.block) -> List.filter made block.instructions)
          func.blocks
        |> List.length
      in
      Alcotest.(check (pair int int)) "off and on" built (count Keep_places, count Sink))

let objects =
  let lists = "datatype t = E | T of int * int * t\n" and main = "\nfun main () = f 3 + f 4" in
  [
    objects_built "an object that only one like it holds" (2, 0)
      (lists
      ^ "fun f (n : int) = let val t = T (n, 2, E) val u = T (n, 3, t) in n * 2 end" ^ main);
    objects_built "an object that a call takes, and one it holds" (2, 2)
      (lists
      ^ "fun g (t : t, n : int) = case t of E => n | T (a, _, u) => g (u, n + a)\n\
         fun f (n : int) = let val t = T (n, 2, E) val u = T (n, 3, t) in g (u, 1) + g (u, 2) end"
      ^ main);
    objects_built "an object that takes a region's memory" (1, 1)
      (lists
      ^ "fun f (n : int) = region a limit 64 in let val t = T (n, 2, E) at a in n * 2 end end"
      ^ main);
  ]

let loads_moved = ref 0

(* Both families of instructions, whose tests take the operands the moved
   loads give and whose results share the places of their objects. *)
let families = [ (Slots_ir.Compare_then_branch, Slots.Load_constant); (Compare_and_branch, Add_constant) ]

let moves_and_checks (generated : Program_gen.t) =
  match Ssa_pipeline.typed ~basis:true generated.program with
  | Error _ -> true
  | Ok closed -> (
      match Ssa_pipeline.compiled ~sinking:Sink Ssa_build.Jump_to_entry closed with
      | Error message when String.starts_with ~prefix:"Ssa_check" message ->
          QCheck2.Test.fail_report message
      | Error _ -> true
      | Ok (layout, _, checked) ->
          let ssa = Ssa_check.program checked in
          List.iter
            (fun (func : Ssa_ir.func) ->
              loads_moved := !loads_moved + List.length (loads_of func.blocks);
              if Trivial_parameters.removed func.blocks <> func.blocks then
                QCheck2.Test.fail_reportf "a trivial parameter is left\n%s"
                  (Ssa_print.program ssa))
            ssa.functions;
          let assigned (branches, additions) coalescing =
            match Branch_fusion.program branches layout checked with
            | Error failure ->
                QCheck2.Test.fail_reportf "Ssa_check after branch fusion: %s"
                  (Ssa_check.invariant_name failure.invariant)
            | Ok fused -> (
                match Slots.program coalescing branches additions Access_in_place layout fused with
                | Error refusal -> QCheck2.Test.fail_report (Slots.describe refusal)
                | Ok slots -> (
                    match Slots_check.check layout fused slots with
                    | Ok _ -> true
                    | Error failure ->
                        QCheck2.Test.fail_reportf "Slots_check: %s\n%s"
                          (Slots_check.invariant_name failure.invariant)
                          (Slots_print.program (Ssa_check.program fused) slots)))
          in
          List.for_all
            (fun family -> List.for_all (assigned family) [ Slots.Coalesce; Keep_moves ])
            families)

let generated =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 47 |])
    (QCheck2.Test.make ~name:"moved and checked" ~count:600
       ~print:(fun (generated : Program_gen.t) -> Pretty.program generated.program)
       (Program_gen.generate ~floats:true ~objects:true) moves_and_checks)

let generator_reaches () =
  Alcotest.(check bool) "loads moved in the generator's programs" true (!loads_moved > 200)

let () =
  Alcotest.run "sinking"
    [
      ("objects", objects);
      ("places", fixed);
      ("other work", other_work);
      ( "check",
        [
          Alcotest.test_case "a load above its case" `Quick above_its_case;
          Alcotest.test_case "a load of another constructor" `Quick of_another_constructor;
          Alcotest.test_case "a load over its object" `Quick slot_of_the_object;
          Alcotest.test_case "no trivial parameter" `Quick no_trivial_parameter;
          Alcotest.test_case "few copies" `Quick few_copies;
          Alcotest.test_case "cases that share a block" `Quick cases_that_share_a_block;
          Alcotest.test_case "a load between a test and its branch" `Quick
            between_a_test_and_its_branch;
        ] );
      ( "generator",
        [ generated; Alcotest.test_case "the generator reaches loads" `Quick generator_reaches ]
      );
    ]
