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

let calls layout (instruction : Ssa_ir.instruction) =
  match Select.computation layout instruction.operation with
  | By_convention -> true
  | Selected _ -> false

let only_jumps_enter (blocks : Ssa_ir.block array) header =
  Array.for_all
    (fun (block : Ssa_ir.block) ->
      match block.terminator with
      | Jump _ -> true
      | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
          not (List.mem header (Liveness.successors block.terminator)))
    blocks

let turned layout (blocks : Ssa_ir.block array) ({ header; holds } as loop : Loops.loop) =
  match blocks.(header).terminator with
  | Compare_branch { comparison; holds = held; fails }
    when holds.(held) <> holds.(fails)
         && Select.fuses layout (Ordering Less_than) comparison.at
         && only_jumps_enter blocks header
         && not
              (Seq.exists
                 (fun (label, (block : Ssa_ir.block)) ->
                   holds.(label) && List.exists (calls layout) block.instructions)
                 (Array.to_seqi blocks)) ->
      Option.map
        (fun (variable, integer, value) -> { loop; variable; integer; value })
        (bound comparison ~goes_on:holds.(held))
  | Compare_branch _ | Jump _ | Exit _ | Switch _ | Return _ | Tail_call _
  | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      None

(* [blocks] with the loop of [turn] turned: its header takes the held
   constant last, each jump into the loop passes the constant and each
   jump back the parameter. *)
let turn names (blocks : Ssa_ir.block array) { loop = { header; holds }; variable; integer; value } =
  let held =
    Core_name.var names "bound" (Integer integer) (Place.span blocks.(header).place)
  in
  let constant : Core_ir.operand = Constant (Integer { integer; value }) in
  let tested (block : Ssa_ir.block) : Ssa_ir.block =
    match block.terminator with
    | Compare_branch { comparison; holds = arm; fails } ->
        let goes_on, leaves = if holds.(arm) then (arm, fails) else (fails, arm) in
        let comparison =
          { comparison with operation = Ordering Less_than; left = Var held; right = Var variable }
        in
        {
          block with
          parameters = block.parameters @ [ held ];
          terminator = Compare_branch { comparison; holds = goes_on; fails = leaves };
        }
    | Jump _ | Exit _ | Switch _ | Return _ | Tail_call _ | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        Internal_error.at (Place.span block.place) "a loop with no test is turned"
  in
  Array.mapi
    (fun label (block : Ssa_ir.block) ->
      let block = if label = header then tested block else block in
      match block.terminator with
      | Jump { target; arguments } when target = header ->
          let passed = if holds.(label) then Core_ir.Var held else constant in
          { block with terminator = Jump { target; arguments = arguments @ [ passed ] } }
      | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
          block)
    blocks

(* [blocks] behind a new entry, which takes what the function is given and
   jumps to the old one, each old label one greater. *)
let behind_an_entry names (blocks : Ssa_ir.block array) =
  let entry = blocks.(0) in
  let given =
    List.map
      (fun var ->
        Core_name.var names (Core_name.var_name var) (Core_name.var_type var)
          (Core_name.var_span var))
      entry.parameters
  in
  let jump : Ssa_ir.terminator =
    Jump { target = 1; arguments = List.map (fun var -> Core_ir.Var var) given }
  in
  Array.append
    [| { entry with parameters = given; instructions = []; terminator = jump } |]
    (Array.map
       (fun (block : Ssa_ir.block) ->
         { block with terminator = Switch_folding.relabeled succ block.terminator })
       blocks)

let func layout names (func : Ssa_ir.func) =
  let blocks = Array.of_list func.blocks in
  let turns blocks = List.filter_map (turned layout blocks) (Loops.of_blocks blocks) in
  let headed_by_entry = List.exists (fun turn -> turn.loop.header = 0) in
  let blocks = if headed_by_entry (turns blocks) then behind_an_entry names blocks else blocks in
  { func with blocks = Array.to_list (List.fold_left (turn names) blocks (turns blocks)) }

let program switch layout names checked =
  match switch with
  | Keep_tests -> Ok checked
  | Hold_bounds ->
      let program = Ssa_check.program checked in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions = List.map (func layout names) program.functions }
