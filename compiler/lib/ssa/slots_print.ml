(* Slots_print: an SSA program and its slots as one listing (the form is
   in slots_print.mli).  Walks the SSA program and its slots side by side;
   the SSA parts are spelled as Core_print spells them. *)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

let value firsts var =
  match Var_map.find_opt var firsts with
  | Some first -> Printf.sprintf "%s@%d" (Core_name.var_text var) first
  | None -> Core_name.var_text var

let slot_set slots =
  "{" ^ String.concat ", " (List.map string_of_int slots) ^ "}"

let move names buffer (move : Slots_ir.move) =
  let source =
    match move.source with
    | Slot slot -> string_of_int slot
    | Constant_word { constant; word } ->
        Printf.sprintf "%s.%d" (Core_print.constant names constant) word
  in
  Printf.bprintf buffer "    move %d <- %s\n" move.destination source

let scratch_text (scratch : Slots_ir.scratch option) =
  match scratch with
  | Some { first; words } -> Printf.sprintf " scratch %d x%d" first words
  | None -> ""

let instruction names firsts buffer
    ((instruction : Ssa_ir.instruction), (slots : Slots_ir.instruction)) =
  let defined = String.concat ", " (List.map (value firsts) instruction.defined) in
  let computation = Ssa_print.operation names instruction.operation in
  match slots with
  | Compute { form; reservation; moves; scratch; step_roots } ->
      Option.iter
        (fun ({ words; roots } : Slots_ir.reservation) ->
          Printf.bprintf buffer "    reserve %d roots %s\n" words (slot_set roots))
        reservation;
      List.iter (move names buffer) moves;
      let collects =
        match step_roots with
        | Some roots -> " roots " ^ slot_set roots
        | None -> ""
      in
      Printf.bprintf buffer "    let %s = %s%s%s%s\n" defined computation
        (match form with
        | Chosen -> ""
        | Exchanged -> " exchanged"
        | Element_copied -> " element_copied"
        | Constant_added -> " constant added")
        (scratch_text scratch) collects
  | Call { record; moves; roots } ->
      List.iter (move names buffer) moves;
      Printf.bprintf buffer "    let %s = %s record %d roots %s\n" defined
        computation record (slot_set roots)

let terminator names buffer (ssa : Ssa_ir.terminator) (slots : Slots_ir.terminator) =
  match slots with
  | Jump { moves } ->
      List.iter (move names buffer) moves;
      let target =
        match ssa with
        | Jump { target; _ } | Exit { target; _ } -> string_of_int target
        | Switch _ | Compare_branch _ | Return _ | Tail_call _
        | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> "?"
      in
      Printf.bprintf buffer "    jump %s\n" target
  | Switch { branches = _; scratch } ->
      let subject =
        match ssa with
        | Switch { subject; _ } -> Core_print.operand names subject
        | Jump _ | Exit _ | Compare_branch _ | Return _ | Tail_call _
        | Tail_call_with_environment _ | Tail_call_value _
        | Fault _ ->
            "?"
      in
      Printf.bprintf buffer "    switch %s%s\n" subject (scratch_text scratch)
  | Compare_branch { scratch } ->
      let test =
        match ssa with
        | Compare_branch { comparison = { operation; at; left; right; place = _ }; _ } ->
            Core_print.computation names (Operation { operation; at; left; right })
        | Jump _ | Exit _ | Switch _ | Return _ | Tail_call _ | Tail_call_with_environment _
        | Tail_call_value _ | Fault _ ->
            "?"
      in
      Printf.bprintf buffer "    branch %s%s\n" test (scratch_text scratch)
  | Return { first; words; moves } ->
      List.iter (move names buffer) moves;
      Printf.bprintf buffer "    return %d x%d\n" first words
  | Tail_call { first; words; moves } ->
      List.iter (move names buffer) moves;
      let callee =
        match ssa with
        | Tail_call { callee; _ } | Tail_call_with_environment { callee; _ } ->
            Core_name.func_text callee
        | Tail_call_value _ -> "a function value"
        | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Fault _ -> "?"
      in
      Printf.bprintf buffer "    tailcall %s %d x%d\n" callee first words
  | Fault -> Buffer.add_string buffer "    fault\n"

(* The pairs of two lists, as far as both go. *)
let rec pairs left right =
  match (left, right) with
  | a :: left, b :: right -> (a, b) :: pairs left right
  | [], _ | _, [] -> []

let block names firsts buffer label ((ssa : Ssa_ir.block), (slots : Slots_ir.block)) =
  Printf.bprintf buffer "  block %d (%s):\n" label
    (String.concat ", " (List.map (value firsts) ssa.parameters));
  List.iter (instruction names firsts buffer) (pairs ssa.instructions slots.instructions);
  terminator names buffer ssa.terminator slots.terminator

let func names buffer ((ssa : Ssa_ir.func), (slots : Slots_ir.func)) =
  let firsts =
    List.fold_left
      (fun firsts ({ var; first } : Slots_ir.value) -> Var_map.add var first firsts)
      Var_map.empty slots.values
  in
  Printf.bprintf buffer "fun %s : frame %d\n" (Core_name.func_text ssa.name) slots.frame;
  List.iteri (block names firsts buffer) (pairs ssa.blocks slots.blocks)

let program (ssa : Ssa_ir.program) (slots : Slots_ir.program) =
  let names = Core_print.names ssa.datatypes in
  let buffer = Buffer.create 1024 in
  List.iter (func names buffer) (pairs ssa.functions slots.functions);
  Buffer.contents buffer
