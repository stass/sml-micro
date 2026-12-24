(* Static_steps: the steps that a function's slots give it, counted from
   the text (see the interface). *)

module Var_set = Liveness.Var_set

let word_loads : Select.constant_word -> int = function
  | Number number -> if number < 1 lsl 16 then 1 else 2
  | Object_reference _ -> 2

(* The steps that load the first [words] words of [constant]. *)
let first_loads layout words constant =
  List.filteri (fun at _ -> at < words) (Select.constant_words layout constant)
  |> List.fold_left (fun sum word -> sum + word_loads word) 0

let loads layout constant = first_loads layout max_int constant

(* The steps that put [operand] where a selection reads it. *)
let placing layout (operand : Core_ir.operand) =
  match operand with
  | Constant constant -> loads layout constant
  | Var _ -> Layout.count layout [ Select.operand_leaf operand ]

let sum_of count = List.fold_left (fun sum item -> sum + count item) 0

let own_steps (selection : Select.t) = List.length selection.steps + List.length selection.fields

let selection_steps layout ~live_after (selection : Select.t) =
  let part position (part : Select.part) =
    match part.operand with
    | Var var when position = 0 && not (Var_set.mem var live_after) -> 0
    | Var _ -> min part.words (placing layout part.operand)
    | Constant constant -> first_loads layout part.words constant
  in
  sum_of Fun.id (List.mapi part selection.parts)
  + sum_of (placing layout) selection.scratch
  + own_steps selection

let operation layout additions ~live_after operation =
  let in_form form =
    match Select.computation ~form layout operation with
    | Selected selection -> Some (selection_steps layout ~live_after selection)
    | By_convention -> None
  in
  match (Select.computation layout operation, additions, Select.added_constant operation) with
  | By_convention, (Slots.Add_constant | Load_constant), _ -> None
  | Selected _, Add_constant, Some _ -> in_form Constant_added
  | Selected { exchange = Some _; _ }, (Add_constant | Load_constant), _ ->
      Option.bind (in_form Chosen) (fun chosen -> Option.map (min chosen) (in_form Exchanged))
  | Selected { exchange = None; _ }, (Add_constant | Load_constant), _ -> in_form Chosen

let terminator_loads layout (terminator : Ssa_ir.terminator) =
  match terminator with
  | Compare_branch { comparison; holds = _; fails = _ } ->
      sum_of (placing layout) (Select.branch layout comparison).scratch
  | Jump _ | Exit _ | Switch _ | Return _ | Tail_call _ | Tail_call_with_environment _
  | Tail_call_value _ | Fault _ ->
      0

let moves layout =
  sum_of (fun (move : Slots_ir.move) ->
      match move.source with
      | Slot _ -> 1
      | Constant_word { constant; word } ->
          word_loads (List.nth (Select.constant_words layout constant) word))

let assigned layout (instruction : Ssa_ir.instruction) (slots : Slots_ir.instruction) =
  let own =
    match Select.assigned layout instruction.operation slots with
    | Selected selection -> own_steps selection
    | By_convention -> 1
  in
  match slots with
  | Compute { moves = before; _ } | Call { moves = before; _ } -> own + moves layout before

let block layout (block : Ssa_ir.block) (slots : Slots_ir.block) =
  let leaving =
    match slots.terminator with
    | Jump { moves = last } | Return { moves = last; _ } | Tail_call { moves = last; _ } ->
        moves layout last
    | Switch _ | Compare_branch _ | Fault -> 0
  in
  terminator_loads layout block.terminator
  + leaving
  + List.fold_left2
      (fun sum instruction slots -> sum + assigned layout instruction slots)
      0 block.instructions slots.instructions

(* What a pass of a loop counts for against one run of what is around it,
   and the deepest loop that is told from one a level further out. *)
let passes = 8
let deepest = 6

let func layout loops (blocks : Ssa_ir.block array) (slots : Slots_ir.func) =
  let weight label =
    let depth = sum_of (fun (loop : Loops.loop) -> if loop.holds.(label) then 1 else 0) loops in
    List.fold_left ( * ) 1 (List.init (min depth deepest) (fun _ -> passes))
  in
  sum_of Fun.id
    (List.mapi (fun label slots -> weight label * block layout blocks.(label) slots) slots.blocks)
