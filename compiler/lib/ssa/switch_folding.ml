(* Switch_folding: a switch on a constant that a jump already knows,
   or on a negated comparison, folded away (see the interface).

   Per function: count each variable's reads; put each comparison that only
   a switch reads in its plain form and exchange that switch's cases; index
   the cases of each block that only switches on its parameter; send each
   jump of a constant into such a block to the case's block; drop the
   blocks no edge reaches and renumber the rest; remove the trivial
   parameters a join left with one incoming edge has; and give each block
   that jumps to one that runs nothing, which no other edge enters, that
   block's terminator. *)

type switch = Fold | Keep_switches

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

(* How many times each variable of [func] is read, by its instructions
   and its terminators.  An instruction computes a leaf computation, whose
   operands Core_ir.map_operands visits, enters a region, reading its
   limit's operand where the program computes it, or leaves one, reading
   the results it gives. *)
let reads (func : Ssa_ir.func) =
  let counts = ref Var_map.empty in
  let read (operand : Core_ir.operand) =
    match operand with
    | Var var ->
        counts :=
          Var_map.update var (fun n -> Some (1 + Option.value n ~default:0)) !counts
    | Constant _ -> ()
  in
  List.iter
    (fun (block : Ssa_ir.block) ->
      List.iter
        (fun (instruction : Ssa_ir.instruction) ->
          match instruction.operation with
          | Compute computation ->
              ignore
                (Core_ir.map_operands
                   (fun operand ->
                     read operand;
                     operand)
                   computation
                  : Core_ir.computation)
          | Load_field { subject; constructor = _; field = _ }
          | Read_flat { subject; constructor = _; field = _ } ->
              read (Var subject)
          | Write_flat { subject; constructor = _; field = _; value } ->
              read (Var subject);
              read value
          | Leave_region { region = _ } ->
              List.iter (fun parameter -> read (Var parameter)) block.parameters
          | Enter_region { region = _; limit } ->
              List.iter read (Core_tree.limit_operands limit))
        block.instructions;
      List.iter read (Ssa_operands.of_terminator block.terminator))
    func.blocks;
  !counts

let counted_once counts var = Var_map.find_opt var counts = Some 1

let read_once func = counted_once (reads func)

(* The plain form of a negated comparison: [>] for [<=], [<] for [>=] and
   [=] for [<>], at any type but a float, where a NaN operand makes a
   comparison and the negation of its complement differ. *)
let plain (computation : Core_ir.computation) : Core_ir.computation option =
  match computation with
  | Operation { operation; at; left; right } -> (
      let complement : Infix.operation option =
        match at with
        | Float _ -> None
        | Integer _ | Char | Bool | Datatype _ | Ref _ | Array _ | Vector _ | Owner
        | Writer | Function _
          -> (
            match operation with
            | Ordering Less_or_equal -> Some (Ordering Greater_than)
            | Ordering Greater_or_equal -> Some (Ordering Less_than)
            | Equality Not_equal_to -> Some (Equality Equal_to)
            | Ordering (Less_than | Greater_than) | Equality Equal_to | Arithmetic _ -> None)
      in
      Option.map (fun operation -> Core_ir.Operation { operation; at; left; right }) complement)
  | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _ | Fn _
  | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
  | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
  | Decide _ | Region_block _ | Scoped_call _ ->
      None

(* The cases of a switch on a bool, each naming the other value. *)
let exchanged cases =
  List.map
    (fun (case : Ssa_ir.case) : Ssa_ir.case ->
      match case with
      | Value_case { value = Bool value; target } ->
          Value_case { value = Bool (not value); target }
      | Value_case { value = Integer _ | Float _ | Char _ | Constructed _ | Object _; target = _ }
      | Constructor_case _ ->
          Internal_error.unlocated "switch folding met a comparison switched on by a case of no bool")
    cases

(* The variable [terminator] switches on, with the switch's cases and
   default, where it is a switch on a variable. *)
let switch_on (terminator : Ssa_ir.terminator) =
  match terminator with
  | Switch { subject = Var var; cases; default } -> Some (var, cases, default)
  | Switch { subject = Constant _; cases = _; default = _ }
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _
  | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      None

(* [func] with each comparison that only a switch reads in its plain form
   and that switch's cases exchanged. *)
let plain_comparisons counts (func : Ssa_ir.func) =
  let plain_forms =
    List.fold_left
      (fun forms (block : Ssa_ir.block) ->
        List.fold_left
          (fun forms (instruction : Ssa_ir.instruction) ->
            match (instruction.defined, instruction.operation) with
            | [ var ], Compute computation -> (
                match plain computation with
                | Some computation -> Var_map.add var computation forms
                | None -> forms)
            | _, (Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _) -> forms)
          forms block.instructions)
      Var_map.empty func.blocks
  in
  let switched =
    List.fold_left
      (fun switched (block : Ssa_ir.block) ->
        match switch_on block.terminator with
        | Some (var, _, _) when counted_once counts var && Var_map.mem var plain_forms ->
            Var_map.add var (Var_map.find var plain_forms) switched
        | Some _ | None -> switched)
      Var_map.empty func.blocks
  in
  let instruction (instruction : Ssa_ir.instruction) =
    match instruction.defined with
    | [ var ] when Var_map.mem var switched ->
        { instruction with operation = Compute (Var_map.find var switched) }
    | _ -> instruction
  in
  let block (block : Ssa_ir.block) =
    let terminator : Ssa_ir.terminator =
      match switch_on block.terminator with
      | Some (var, cases, default) when Var_map.mem var switched ->
          Switch { subject = Var var; cases = exchanged cases; default }
      | Some _ | None -> block.terminator
    in
    { block with instructions = List.map instruction block.instructions; terminator }
  in
  { func with blocks = List.map block func.blocks }

(* The integer, [bool] and character constants of one switch's value
   cases, in order.  The checked program puts every case of a switch, and
   every constant passed to its subject, at the subject's type. *)
module Scalar_map = Map.Make (struct
  type t = Core_ir.constant

  let compare (a : t) (b : t) =
    match (a, b) with
    | Integer a, Integer b -> Exact.compare a.value b.value
    | Bool a, Bool b -> Bool.compare a b
    | Char a, Char b -> Source_text.compare_character a b
    | (Integer _ | Float _ | Bool _ | Char _ | Constructed _ | Object _), _ ->
        Internal_error.unlocated "switch folding compared constants of two kinds"
end)

module Index_map = Map.Make (Int)

(* Where a switch sends a constant: the case naming it, or else the default.
   A constructor's case also says which payload leaves it passes. *)
type known =
  | Scalars of { named : int Scalar_map.t; default : int option }
  | Constructors of { named : (int list * int) Index_map.t; default : int option }
      (* by the index of the constructor *)

(* The index of a switch with [cases] and [default], where every case is a
   value case naming an integer, a [bool] or a character, or every case is a
   constructor's.  A value case naming any other constant is one the checker
   refuses. *)
let known_of cases default =
  let add known (case : Ssa_ir.case) =
    match (case, known) with
    | ( Value_case { value = (Integer _ | Bool _ | Char _) as value; target },
        Some (Scalars { named; default }) ) ->
        Some (Scalars { named = Scalar_map.add value target named; default })
    | Constructor_case { constructor; fields; target }, Some (Constructors { named; default }) ->
        Some (Constructors { named = Index_map.add constructor.index (fields, target) named; default })
    | ( ( Value_case { value = Integer _ | Bool _ | Char _ | Float _ | Constructed _ | Object _; _ }
        | Constructor_case _ ),
        (Some (Scalars _ | Constructors _) | None) ) ->
        None
  in
  let none =
    match (cases : Ssa_ir.case list) with
    | Constructor_case _ :: _ -> Constructors { named = Index_map.empty; default }
    | Value_case _ :: _ | [] -> Scalars { named = Scalar_map.empty; default }
  in
  List.fold_left add (Some none) cases

(* [skippable counts func]: for each block of [func], the index of its
   switch where the block runs nothing and only switches on its one
   parameter, read nowhere else, so a jump passing it a constant can go
   straight to that switch's case.  Entering or leaving a region is an
   instruction, so a block that does either runs something and is never
   skipped. *)
let skippable counts (func : Ssa_ir.func) =
  Array.of_list
    (List.map
       (fun (block : Ssa_ir.block) ->
         match (block.parameters, block.instructions, switch_on block.terminator) with
         | [ parameter ], [], Some (subject, cases, default)
           when Core_name.compare_var parameter subject = 0 && counted_once counts parameter ->
             known_of cases default
         | _ -> None)
       func.blocks)

let named_or_default named default constant =
  match Scalar_map.find_opt constant named with Some target -> Some target | None -> default

let scalar_target constant cases default =
  match known_of cases default with
  | Some (Scalars { named; default }) -> named_or_default named default constant
  | Some (Constructors _) | None -> None

(* The block [known] sends [constant] to, where [constant] is one that [known]
   tells apart and the case passes nothing. *)
let known_target ~constructor_of known (constant : Core_ir.constant) =
  let of_constructor named default (constructor : Core_ir.constructor) =
    match Index_map.find_opt constructor.index named with
    | Some ([], target) -> Some target
    | Some (_ :: _, _) -> None
    | None -> default
  in
  match (known, constant) with
  | Scalars { named; default }, (Integer _ | Bool _ | Char _) ->
      named_or_default named default constant
  | Constructors { named; default }, Constructed { constructor; payload = _ } ->
      of_constructor named default constructor
  | Constructors { named; default }, Object { object_id; object_type = _ } ->
      of_constructor named default (constructor_of object_id)
  | Scalars _, (Float _ | Constructed _ | Object _)
  | Constructors _, (Integer _ | Float _ | Bool _ | Char _) ->
      None

(* [func] with each jump of a constant into a skippable block sent to the
   case that block's switch takes for it. *)
let known_cases ~constructor_of counts (func : Ssa_ir.func) =
  let skippable = skippable counts func in
  let block (block : Ssa_ir.block) =
    let sent target (arguments : Core_ir.operand list) =
      match (skippable.(target), arguments) with
      | Some known, [ Constant constant ] -> known_target ~constructor_of known constant
      | Some _, ([ Var _ ] | [] | _ :: _ :: _) | None, _ -> None
    in
    match block.terminator with
    | Jump { target; arguments } -> (
        match sent target arguments with
        | Some target -> { block with terminator = Jump { target; arguments = [] } }
        | None -> block)
    | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
    | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
        block
  in
  { func with blocks = List.map block func.blocks }

let successors (terminator : Ssa_ir.terminator) =
  match terminator with
  | Jump { target; arguments = _ } | Exit { target; arguments = _ } -> [ target ]
  | Switch { subject = _; cases; default } ->
      List.map
        (fun (case : Ssa_ir.case) ->
          match case with
          | Value_case { value = _; target } | Constructor_case { constructor = _; fields = _; target } ->
              target)
        cases
      @ Option.to_list default
  | Compare_branch { comparison = _; holds; fails } -> [ holds; fails ]
  | Return _ | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> []

let relabeled label_of (terminator : Ssa_ir.terminator) : Ssa_ir.terminator =
  match terminator with
  | Jump { target; arguments } -> Jump { target = label_of target; arguments }
  | Exit exit -> Exit (Ssa_region.relabel label_of exit)
  | Switch { subject; cases; default } ->
      let case (case : Ssa_ir.case) : Ssa_ir.case =
        match case with
        | Value_case { value; target } -> Value_case { value; target = label_of target }
        | Constructor_case { constructor; fields; target } ->
            Constructor_case { constructor; fields; target = label_of target }
      in
      Switch { subject; cases = List.map case cases; default = Option.map label_of default }
  | Compare_branch { comparison; holds; fails } ->
      Compare_branch { comparison; holds = label_of holds; fails = label_of fails }
  | (Return _ | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ | Fault _) as
    terminator ->
      terminator

(* [func] without the blocks the entry does not reach, the others
   renumbered in their order. *)
let reachable_only (func : Ssa_ir.func) =
  let blocks = Array.of_list func.blocks in
  let reached = Array.make (Array.length blocks) false in
  let rec visit = function
    | [] -> ()
    | label :: rest when reached.(label) -> visit rest
    | label :: rest ->
        reached.(label) <- true;
        visit (successors blocks.(label).terminator @ rest)
  in
  visit [ 0 ];
  let labels = Array.make (Array.length blocks) (-1) in
  let next = ref 0 in
  Array.iteri
    (fun label is_reached ->
      if is_reached then (
        labels.(label) <- !next;
        incr next))
    reached;
  let kept = List.filteri (fun label _ -> reached.(label)) func.blocks in
  let block (block : Ssa_ir.block) =
    { block with terminator = relabeled (fun label -> labels.(label)) block.terminator }
  in
  { func with blocks = List.map block kept }

(* [func], every block of which the entry reaches, with each jump to a
   block that runs nothing, takes nothing and is entered by that jump alone
   replaced by that block's terminator, whose place the block then has.  A
   chain of such jumps cannot come back to a block in it, which would be
   entered twice; the entry counts one entry more for its callers. *)
let ended (func : Ssa_ir.func) =
  let blocks = Array.of_list func.blocks in
  let entered = Array.make (Array.length blocks) 0 in
  let enter target = entered.(target) <- entered.(target) + 1 in
  enter 0;
  Array.iter (fun (block : Ssa_ir.block) -> List.iter enter (successors block.terminator)) blocks;
  let rec last (block : Ssa_ir.block) =
    match block.terminator with
    | Jump { target; arguments = [] }
      when entered.(target) = 1 && List.is_empty blocks.(target).instructions ->
        last blocks.(target)
    | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
    | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
        block
  in
  let block (block : Ssa_ir.block) =
    let { Ssa_ir.terminator; place; _ } = last block in
    { block with terminator; place }
  in
  reachable_only { func with blocks = List.map block func.blocks }

let tidied func =
  let reached = reachable_only func in
  ended { reached with blocks = Trivial_parameters.removed reached.blocks }

let func ~constructor_of (func : Ssa_ir.func) =
  let counts = reads func in
  tidied (known_cases ~constructor_of counts (plain_comparisons counts func))

let program switch checked =
  match switch with
  | Keep_switches -> Ok checked
  | Fold ->
      let program = Ssa_check.program checked in
      let constructor_of = Select.object_constructor program.objects in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions = List.map (func ~constructor_of) program.functions }
