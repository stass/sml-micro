(* Loop_constants: constants that a loop loads each pass, loaded before it
   (see the interface).

   One walk over a function's loops, the outer ones first.  For each: the
   constants whose loads a hold saves in blocks that its passes run, those
   that save most first (candidates); then each held in turn (hold) and
   kept where the function's own slots, given again, show fewer steps
   (hold_in).  Entry point: program. *)

type switch = Load_before_loops | Load_at_uses

type slots =
  Layout.t ->
  constructor_of:(int -> Core_ir.constructor) ->
  Ssa_ir.func ->
  Slots_ir.func option

(* The most steps that load what one loop holds, so that a loop entered for
   no pass runs that many more at the most. *)
let most_loads = 4

(* The most holds tried in a function: each is an assignment of the whole
   function's slots. *)
let most_tries = 32

type cx = {
  layout : Layout.t;
  additions : Slots.additions;
  names : Core_name.supply;
  comes_back : Ssa_ir.instruction -> bool;
      (* it calls what may call the function again *)
  live : Liveness.t;
  tries : int ref;  (* the holds that may still be tried in the function *)
  steps_of : Ssa_ir.block array -> int option;
      (* those of the function in its slots; [None] where its frame is full *)
}

(* A constant that a slot can hold for an operation: one that no selection
   makes a part of its instruction by its kind, as it does a [bool]'s. *)
let holdable (operand : Core_ir.operand) =
  match operand with
  | Constant ((Integer _ | Float _ | Char _ | Object _) as constant) -> Some constant
  | Constant (Bool _ | Constructed _) | Var _ -> None

(* Whether an operation takes a value wherever it takes a constant: the
   fields of a build and of a message are laid out by the constants among
   them. *)
let takes_values (operation : Ssa_ir.operation) =
  match operation with
  | Compute (Build _ | Build_step _ | Message_step _) -> false
  | Compute
      ( Operation _ | Integer_operation _ | Convert _ | Construct _ | New_ref _ | Read_ref _
      | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Fn _
      | Call _ | Call_value _ | Call_with_environment _ | Fault _ | Match _ | Decide _
      | Region_block _ | Scoped_call _ )
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
      true

let replace constant by (operand : Core_ir.operand) =
  match operand with
  | Constant other when Core_tree.same_constant constant other -> by
  | Constant _ | Var _ -> operand

let held_name cx constant span =
  Core_name.var cx.names "held" (Select.operand_leaf (Constant constant)) span

(* The steps [instruction] saves where [held], which lives over the whole
   loop, holds [constant]. *)
let instruction_saving cx ~live_after constant held (instruction : Ssa_ir.instruction) =
  let live_after = Liveness.Var_set.add held live_after in
  let steps (instruction : Ssa_ir.instruction) =
    Static_steps.operation cx.layout cx.additions ~live_after instruction.operation
  in
  let by = Core_ir.Var held in
  if not (takes_values instruction.operation) then 0
  else
    match (steps instruction, steps (Ssa_operands.instruction (replace constant by) instruction)) with
    | Some before, Some after -> before - after
    | (Some _ | None), _ -> 0

let terminator_saving cx constant held terminator =
  Static_steps.terminator_loads cx.layout terminator
  - Static_steps.terminator_loads cx.layout
      (Ssa_operands.terminator (replace constant (Core_ir.Var held)) terminator)

(* [block] with [held] in place of [constant] where that saves steps. *)
let held_in_block cx label constant held (block : Ssa_ir.block) =
  let by = replace constant (Core_ir.Var held) in
  let instruction index instruction =
    let live_after = cx.live.after.(label).(index) in
    if instruction_saving cx ~live_after constant held instruction > 0 then
      Ssa_operands.instruction by instruction
    else instruction
  in
  {
    block with
    instructions = List.mapi instruction block.instructions;
    terminator =
      (if terminator_saving cx constant held block.terminator > 0 then
         Ssa_operands.terminator by block.terminator
       else block.terminator);
  }

(* [totals] with [saved] steps more for [constant]. *)
let rec add_saving totals (constant, saved) =
  match totals with
  | [] -> [ (constant, saved) ]
  | (other, sum) :: rest when Core_tree.same_constant constant other -> (other, sum + saved) :: rest
  | total :: rest -> total :: add_saving rest (constant, saved)

(* The constants that a hold would save steps for in [block], each with the
   steps of one place that reads it. *)
let savings cx label (block : Ssa_ir.block) =
  let saved_by saving operands =
    List.fold_left
      (fun found constant ->
        if List.exists (Core_tree.same_constant constant) found then found else constant :: found)
      []
      (List.filter_map holdable operands)
    |> List.rev_map (fun constant ->
           (constant, saving constant (held_name cx constant (Place.span block.place))))
    |> List.filter (fun (_, saved) -> saved > 0)
  in
  let of_instruction index (instruction : Ssa_ir.instruction) =
    saved_by
      (fun constant held ->
        instruction_saving cx ~live_after:cx.live.after.(label).(index) constant held instruction)
      (Liveness.operands (Place.span instruction.place) ~parameters:block.parameters
         instruction.operation)
  in
  List.concat (List.mapi of_instruction block.instructions)
  @ saved_by
      (fun constant held -> terminator_saving cx constant held block.terminator)
      (Ssa_operands.of_terminator block.terminator)

let size (loop : Loops.loop) =
  Array.fold_left (fun sum held -> if held then sum + 1 else sum) 0 loop.holds

(* The loops of [blocks], the outer ones first, each with the blocks its
   passes run, which are found for the inner ones first, as an outer loop's
   take in theirs: those that every pass runs, and those that each pass of a
   loop inside runs where every pass comes to that loop. *)
let with_passes blocks =
  let inner_first =
    List.stable_sort (fun a b -> Int.compare (size a) (size b)) (Loops.of_blocks blocks)
  in
  (* [waiting] are the loops done whose loop around them is not. *)
  let around (outer_first, waiting) (loop : Loops.loop) =
    let runs = Array.copy loop.each_pass in
    let inside, apart =
      List.partition (fun ((inner : Loops.loop), _) -> loop.holds.(inner.header)) waiting
    in
    List.iter
      (fun ((inner : Loops.loop), inner_runs) ->
        if loop.each_pass.(inner.header) then
          Array.iteri (fun label run -> if run then runs.(label) <- true) inner_runs)
      inside;
    ((loop, runs) :: outer_first, (loop, runs) :: apart)
  in
  fst (List.fold_left around ([], []) inner_first)

(* The constants that a loop whose passes run [runs] could hold, those that
   save the most steps in those blocks first. *)
let candidates cx (blocks : Ssa_ir.block array) runs =
  List.concat (List.mapi (fun label block -> if runs.(label) then savings cx label block else [])
       (Array.to_list blocks))
  |> List.fold_left add_saving []
  |> List.stable_sort (fun (_, a) (_, b) -> Int.compare b a)
  |> List.map fst

let hold cx (blocks : Ssa_ir.block array) (loop : Loops.loop) constant =
  let held = held_name cx constant (Place.span blocks.(loop.header).place) in
  Array.mapi
    (fun label block ->
      if loop.holds.(label) then held_in_block cx label constant held block else block)
    blocks
  |> Loop_entry.pass loop ~held (Constant constant)

(* [blocks], which take [steps], with the constants of [loop] held, where
   only jumps enter it, which can pass them, and no call in it comes back to
   the function, whose every activation would then keep them. *)
let hold_in cx (blocks, steps) ((loop : Loops.loop), runs) =
  let rec each room (blocks, steps) constants =
    match constants with
    | [] -> (blocks, steps)
    | _ :: _ when !(cx.tries) = 0 -> (blocks, steps)
    | constant :: rest when Static_steps.loads cx.layout constant > room ->
        each room (blocks, steps) rest
    | constant :: rest -> (
        decr cx.tries;
        let held = hold cx blocks loop constant in
        match cx.steps_of held with
        | Some fewer when fewer < steps ->
            each (room - Static_steps.loads cx.layout constant) (held, fewer) rest
        | Some _ | None -> each room (blocks, steps) rest)
  in
  let recurs label (block : Ssa_ir.block) =
    loop.holds.(label) && List.exists cx.comes_back block.instructions
  in
  if
    !(cx.tries) > 0
    && Loop_entry.only_jumps_enter blocks loop.header
    && not (Seq.exists (fun (label, block) -> recurs label block) (Array.to_seqi blocks))
  then
    each most_loads (blocks, steps) (candidates cx blocks runs)
  else (blocks, steps)

(* The blocks of [func] with constants held in its loops.  An entry block
   that is a loop's header would be passed the constant by each caller, so
   it takes none; the function behind a new entry is the other choice. *)
let func ~slots additions layout names ~constructor_of ~comes_back (func : Ssa_ir.func) =
  let tries = ref most_tries in
  let held blocks =
    let loops = with_passes blocks in
    let steps_of blocks =
      slots { func with blocks = Array.to_list blocks }
      |> Option.map (Static_steps.func layout (List.map fst loops) blocks)
    in
    Option.map
      (fun steps ->
        let live = Liveness.of_blocks layout ~constructor_of blocks in
        let cx = { layout; additions; names; comes_back; live; tries; steps_of } in
        List.fold_left (hold_in cx) (blocks, steps)
          (List.filter (fun ((loop : Loops.loop), _) -> loop.header <> 0) loops))
      (steps_of blocks)
  in
  let blocks = Array.of_list func.blocks in
  let loops = Loops.of_blocks blocks in
  let chosen =
    if loops = [] then blocks
    else
      match held blocks with
      | None -> blocks
      | Some (once, _) when List.for_all (fun (loop : Loops.loop) -> loop.header <> 0) loops -> once
      | Some (once, steps) -> (
          match held (Loop_entry.behind_an_entry names blocks) with
          | Some (behind, fewer) when fewer < steps -> behind
          | Some _ | None -> once)
  in
  { func with blocks = Array.to_list chosen }

let program switch slots additions layout names checked =
  match switch with
  | Load_at_uses -> Ok checked
  | Load_before_loops ->
      let program = Ssa_check.program checked in
      let constructor_of = Select.object_constructor program.objects in
      let recursion = Recursion.of_functions program.functions in
      let held (one : Ssa_ir.func) =
        func ~slots:(slots layout ~constructor_of) additions layout names ~constructor_of
          ~comes_back:(Recursion.comes_back recursion one.name)
          one
      in
      Ssa_check.check (Ssa_check.captures_held checked)
        {
          program with
          functions = List.map held program.functions;
        }
