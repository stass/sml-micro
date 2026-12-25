(* Counters: the parameters that count a loop's passes, and the tests for
   equality that end it (see the interface). *)

open Number_work

(* A test for equality of [left] and [right], and the block that only its
   failing enters. *)
type test = { left : Core_ir.operand; right : Core_ir.operand; unequal : Ssa_ir.label }

type t = {
  numbers : Core_ir.operand Var_map.t;  (* each sum of constants, and its number *)
  idom : int array;
  moves : (Core_name.var * Exact.t) Var_map.t;
      (* each checked sum of a variable and a constant *)
  tests : test list;
  defined : Ssa_ir.label Var_map.t;  (* the block that defines each variable *)
}

let settled numbers (operand : Core_ir.operand) =
  match operand with
  | Constant _ -> operand
  | Var var -> Option.value (Var_map.find_opt var numbers) ~default:operand

(* The number that a checked calculation of two numbers always gives. *)
let number operation at left right =
  match (operation, constant left, constant right) with
  | Checked arithmetic, Some left, Some right ->
      Option.bind (Interval.arithmetic arithmetic (Interval.point left) (Interval.point right))
        (fun { Interval.least; greatest = _ } ->
          if Integer_arithmetic.fits at least then Some (integer_constant at least) else None)
  | (Checked _ | Bitwise _), (Some _ | None), (Some _ | None) -> None

let moved operation at left right =
  match (operation, constant left, constant right, left, right) with
  | Checked Add, None, Some by, Core_ir.Var var, _ when faults operation at -> Some (var, by)
  | Checked Add, Some by, None, _, Core_ir.Var var when faults operation at -> Some (var, by)
  | Checked Subtract, None, Some by, Core_ir.Var var, _ when faults operation at ->
      Some (var, Exact.subtract (Exact.of_int 0) by)
  | ( ( Checked (Add | Subtract | Multiply | Floor_divide | Floor_modulo | Float_divide)
      | Bitwise _ ),
      (Some _ | None),
      (Some _ | None),
      (Var _ | Constant _),
      (Var _ | Constant _) ) ->
      None

let of_blocks (blocks : Ssa_ir.block array) { Dominators.idom; order = _ } entering =
  let noted result found map =
    Option.fold ~none:map ~some:(fun found -> Var_map.add result found map) found
  in
  let note (numbers, moves, equalities) instruction =
    match work instruction with
    | Calculation { result; operation; at; left; right } ->
        let left = settled numbers left and right = settled numbers right in
        ( noted result (number operation at left right) numbers,
          noted result (moved operation at left right) moves,
          equalities )
    | Comparison { result; operation = Equality equality; left; right; at = _ } ->
        ( numbers,
          moves,
          Var_map.add result (equality, settled numbers left, settled numbers right) equalities )
    | Comparison { operation = Ordering _ | Arithmetic _; _ }
    | Conversion _ | Bits _ | Field_check _ | Other ->
        (numbers, moves, equalities)
  in
  let numbers, moves, equalities =
    Array.fold_left
      (fun noted (block : Ssa_ir.block) -> List.fold_left note noted block.instructions)
      (Var_map.empty, Var_map.empty, Var_map.empty)
      blocks
  in
  let test (block : Ssa_ir.block) =
    match block.terminator with
    | Switch { subject = Var subject; cases; default } ->
        Option.bind (Var_map.find_opt subject equalities)
          (fun ((equality : Infix.equality), left, right) ->
            let unequal = Branch_fusion.target_of (equality = Not_equal_to) cases default in
            match unequal with
            (* The callers enter the first block too. *)
            | Some unequal
              when unequal <> 0 && List.compare_length_with entering.(unequal) 1 = 0 ->
                Some { left; right; unequal }
            | Some _ | None -> None)
    | Switch { subject = Constant _; _ }
    | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        None
  in
  let define defined label (block : Ssa_ir.block) =
    let add defined var = Var_map.add var label defined in
    List.fold_left
      (fun defined (instruction : Ssa_ir.instruction) ->
        List.fold_left add defined instruction.defined)
      (List.fold_left add defined block.parameters)
      block.instructions
  in
  let defined, _ =
    Array.fold_left
      (fun (defined, label) block -> (define defined label block, label + 1))
      (Var_map.empty, 0) blocks
  in
  { numbers; idom; moves; tests = List.filter_map test (Array.to_list blocks); defined }

type passed = Held | Moved of Exact.t | Set of Exact.t | Unknown

let known t operand = settled t.numbers operand

let passed t parameter operand =
  match known t operand with
  | Constant _ -> Option.fold ~none:Unknown ~some:(fun number -> Set number) (constant (known t operand))
  | Var var when Core_name.compare_var var parameter = 0 -> Held
  | Var var -> (
      match Var_map.find_opt var t.moves with
      | Some (moved, by) when Core_name.compare_var moved parameter = 0 -> Moved by
      | Some _ | None -> Unknown)

let zero = Exact.of_int 0

let range ~(whole : Interval.t) ~entry passed =
  let joined =
    List.fold_left
      (fun joined passed ->
        match passed with
        | Set number -> Interval.join joined (Interval.point number)
        | Held | Moved _ | Unknown -> joined)
      entry passed
  in
  let every on_side =
    List.for_all
      (function Unknown -> false | Moved by -> on_side by | Held | Set _ -> true)
      passed
  in
  let rises = every (fun by -> Exact.compare by zero >= 0)
  and falls = every (fun by -> Exact.compare by zero <= 0) in
  Interval.join
    (Interval.point (if rises then joined.least else whole.least))
    (Interval.point (if falls then joined.greatest else whole.greatest))

type side = Up_to | Down_to
type edge = Walked of (side -> Core_ir.operand -> bool) | Back of passed

let same_operand (a : Core_ir.operand) (b : Core_ir.operand) =
  match (a, b) with
  | Var a, Var b -> Core_name.compare_var a b = 0
  | Constant _, Constant _ -> Option.equal Exact.equal (constant a) (constant b)
  | Var _, Constant _ | Constant _, Var _ -> false

let rec dominates t above label =
  above = label || (label <> 0 && t.idom.(label) <> label && dominates t above t.idom.(label))

let bounds t parameter ~block ~within edges =
  (* A bound made anew in the loop could be less than the one the parameter
     was compared with. *)
  let from_above (bound : Core_ir.operand) =
    match bound with
    | Constant _ -> true
    | Var var -> (
        match Var_map.find_opt var t.defined with
        | Some label -> label <> block && dominates t label block
        | None -> false)
  in
  let is_parameter (operand : Core_ir.operand) =
    match operand with Var var -> Core_name.compare_var var parameter = 0 | Constant _ -> false
  in
  let compared { left; right; unequal } =
    if is_parameter left && not (is_parameter right) then Some (right, unequal)
    else if is_parameter right && not (is_parameter left) then Some (left, unequal)
    else None
  in
  let tests =
    List.filter (fun (bound, _) -> from_above bound) (List.filter_map compared t.tests)
  in
  let step side = Exact.of_int (match side with Up_to -> 1 | Down_to -> -1) in
  let never_passed side bound =
    List.for_all
      (fun (from, edge) ->
        match edge with
        | Walked holds -> holds side bound
        | Back Held -> true
        | Back (Set number) -> within side number bound
        | Back (Moved by) ->
            Exact.equal by (step side)
            && List.exists
                 (fun (tested, unequal) -> same_operand tested bound && dominates t unequal from)
                 tests
        | Back Unknown -> false)
      edges
  in
  let sides (bound, _) =
    List.filter_map
      (fun side -> if never_passed side bound then Some (bound, side) else None)
      [ Up_to; Down_to ]
  in
  List.concat_map sides tests
