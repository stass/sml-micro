(* Branch_fusion: a comparison and the switch on its result made one
   terminator (see the interface). *)

(* The block a switch on a bool goes to when its subject is [value]. *)
let target_of value cases default =
  let names (case : Ssa_ir.case) =
    match case with
    | Value_case { value = Bool named; target } when Bool.equal named value -> Some target
    | Value_case { value = Bool _ | Integer _ | Char _ | Float _ | Constructed _ | Object _; _ }
    | Constructor_case _ ->
        None
  in
  match (List.find_map names cases, default) with
  | Some target, _ | None, Some target -> Some target
  | None, None -> None

(* The comparison of [instructions] that defines [subject], where one
   instruction can compare and branch on it. *)
let comparison layout instructions subject =
  let fused (instruction : Ssa_ir.instruction) =
    match Select.infix instruction.operation with
    | Some (operation, at, left, right) when Select.fuses layout operation at ->
        Some { Ssa_ir.operation; at; left; right; span = instruction.span }
    | Some _ | None -> None
  in
  let defines (instruction : Ssa_ir.instruction) =
    List.exists (Core_name.same_var subject) instruction.defined
  in
  Option.bind (List.find_opt defines instructions) fused

(* [block] ending in the comparison its switch on [subject] reads. *)
let fused layout (block : Ssa_ir.block) subject cases default =
  match
    ( comparison layout block.instructions subject,
      target_of true cases default,
      target_of false cases default )
  with
  | Some comparison, Some holds, Some fails ->
      let other (instruction : Ssa_ir.instruction) =
        not (List.exists (Core_name.same_var subject) instruction.defined)
      in
      {
        block with
        instructions = List.filter other block.instructions;
        terminator = Compare_branch { comparison; holds; fails };
      }
  | (Some _ | None), (Some _ | None), (Some _ | None) -> block

let block layout ~read_once (block : Ssa_ir.block) =
  match block.terminator with
  | Switch { subject; cases; default } -> (
      match subject with
      | Var subject when read_once subject -> fused layout block subject cases default
      | Var _ | Constant _ -> block)
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _
  | Tail_call_value _ | Fault _ ->
      block

let func layout (func : Ssa_ir.func) =
  let read_once = Switch_folding.read_once func in
  { func with blocks = List.map (block layout ~read_once) func.blocks }

let program (branches : Slots_ir.branches) layout ~apart checked =
  match branches with
  | Compare_then_branch -> Ok checked
  | Compare_and_branch ->
      let program = Ssa_check.program checked in
      let fused (each : Ssa_ir.func) =
        if List.exists (Core_name.same_func each.name) apart then each else func layout each
      in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions = List.map fused program.functions }
