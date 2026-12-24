(* Held_bounds: loops that go on while a value is above a constant held in
   their header (see the interface). *)

type switch = Hold_bounds | Keep_tests

let mirrored : Infix.ordering -> Infix.ordering = function
  | Less_than -> Greater_than
  | Greater_than -> Less_than
  | Less_or_equal -> Greater_or_equal
  | Greater_or_equal -> Less_or_equal

let negated : Infix.ordering -> Infix.ordering = function
  | Less_than -> Greater_or_equal
  | Greater_or_equal -> Less_than
  | Greater_than -> Less_or_equal
  | Less_or_equal -> Greater_than

(* The values that one instruction loads.  None is negative, so the
   constant below one of a type is of that type where it is one of them. *)
let loaded_in_one_step = Interval.of_bits 16

(* The variable and the constant with [constant < variable] exactly where
   [comparison] gives [goes_on]; [None] where no constant that one
   instruction loads says so. *)
let bound (comparison : Ssa_ir.comparison) ~goes_on =
  let above ordering var integer value =
    let held (value : Exact.t) =
      if Interval.within (Interval.point value) loaded_in_one_step then
        Some (var, integer, value)
      else None
    in
    match if goes_on then ordering else negated ordering with
    | Infix.Greater_than -> held value
    | Greater_or_equal -> held (Exact.subtract value (Exact.of_int 1))
    | Less_than | Less_or_equal -> None
  in
  let variable = function Core_ir.Var var -> Some var | Constant _ -> None in
  let number = function
    | Core_ir.Constant (Integer { integer; value }) -> Some (integer, value)
    | Var _ | Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) -> None
  in
  let { Ssa_ir.operation; left; right; _ } = comparison in
  match (operation, (variable left, number right), (number left, variable right)) with
  | Ordering ordering, (Some var, Some (integer, value)), _ -> above ordering var integer value
  | Ordering ordering, _, (Some (integer, value), Some var) ->
      above (mirrored ordering) var integer value
  | Ordering _, _, _ | (Equality _ | Arithmetic _), _, _ -> None

(* A loop to turn: it is to go on while [value], of type [integer], is
   below [variable]. *)
type turn = { loop : Loops.loop; variable : Core_name.var; integer : Types.integer; value : Exact.t }

let calls layout (block : Ssa_ir.block) =
  List.exists
    (fun (instruction : Ssa_ir.instruction) ->
      match Select.computation layout instruction.operation with
      | By_convention -> true
      | Selected _ -> false)
    block.instructions

let turned layout (blocks : Ssa_ir.block array)
    ({ header; holds; each_pass = _ } as loop : Loops.loop) =
  match blocks.(header).terminator with
  | Compare_branch { comparison; holds = held; fails }
    when holds.(held) <> holds.(fails)
         && Select.fuses layout (Ordering Less_than) comparison.at
         && Loop_entry.only_jumps_enter blocks header
         && not
              (Seq.exists
                 (fun (label, block) ->
                   holds.(label) && calls layout block)
                 (Array.to_seqi blocks)) ->
      Option.map
        (fun (variable, integer, value) -> { loop; variable; integer; value })
        (bound comparison ~goes_on:holds.(held))
  | Compare_branch _ | Jump _ | Exit _ | Switch _ | Return _ | Tail_call _
  | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      None

(* [blocks] with the loop of [turn] turned: its header's test goes on while
   the held constant is below the variable. *)
let turn names (blocks : Ssa_ir.block array)
    { loop = { header; holds; each_pass = _ } as loop; variable; integer; value } =
  let held =
    Core_name.var names "bound" (Integer integer) (Place.span blocks.(header).place)
  in
  let tested (block : Ssa_ir.block) : Ssa_ir.block =
    match block.terminator with
    | Compare_branch { comparison; holds = arm; fails } ->
        let goes_on, leaves = if holds.(arm) then (arm, fails) else (fails, arm) in
        let comparison =
          { comparison with operation = Ordering Less_than; left = Var held; right = Var variable }
        in
        { block with terminator = Compare_branch { comparison; holds = goes_on; fails = leaves } }
    | Jump _ | Exit _ | Switch _ | Return _ | Tail_call _ | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        Internal_error.at (Place.span block.place) "a loop with no test is turned"
  in
  Loop_entry.pass loop ~held (Constant (Integer { integer; value }))
    (Array.mapi (fun label block -> if label = header then tested block else block) blocks)

let func layout names (func : Ssa_ir.func) =
  let blocks = Array.of_list func.blocks in
  let turns blocks = List.filter_map (turned layout blocks) (Loops.of_blocks blocks) in
  let headed_by_entry = List.exists (fun turn -> turn.loop.header = 0) in
  let blocks = if headed_by_entry (turns blocks) then Loop_entry.behind_an_entry names blocks else blocks in
  { func with blocks = Array.to_list (List.fold_left (turn names) blocks (turns blocks)) }

let program switch layout names checked =
  match switch with
  | Keep_tests -> Ok checked
  | Hold_bounds ->
      let program = Ssa_check.program checked in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions = List.map (func layout names) program.functions }
