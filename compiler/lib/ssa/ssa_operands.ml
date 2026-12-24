(* Ssa_operands: the operands of a terminator, and their substitution (see
   the interface). *)

let of_terminator (terminator : Ssa_ir.terminator) =
  match terminator with
  | Jump { target = _; arguments } | Exit { target = _; arguments } -> arguments
  | Switch { subject; cases = _; default = _ } -> [ subject ]
  | Compare_branch { comparison = { left; right; _ }; holds = _; fails = _ } -> [ left; right ]
  | Return operands -> operands
  | Tail_call { callee = _; arguments } -> arguments
  | Tail_call_with_environment { callee = _; environment; arguments } ->
      environment :: arguments
  | Tail_call_value { callee; arguments } -> callee :: arguments
  | Fault _ -> []

let instruction operand (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Compute computation ->
      { instruction with operation = Compute (Core_ir.map_operands operand computation) }
  | Load_field { subject; constructor; field } -> (
      match operand (Var subject) with
      | Var subject ->
          { instruction with operation = Load_field { subject; constructor; field } }
      | Constant _ ->
          Internal_error.at (Place.span instruction.place) "a constant replaced the object of a field load")
  | Read_flat { subject; constructor; field } -> (
      match operand (Var subject) with
      | Var subject ->
          { instruction with operation = Read_flat { subject; constructor; field } }
      | Constant _ ->
          Internal_error.at (Place.span instruction.place) "a constant replaced the object of a read of a flat ref")
  | Write_flat { subject; constructor; field; value } -> (
      match operand (Var subject) with
      | Var subject ->
          { instruction with
            operation = Write_flat { subject; constructor; field; value = operand value } }
      | Constant _ ->
          Internal_error.at (Place.span instruction.place) "a constant replaced the object of a write to a flat ref")
  | Leave_region _ -> instruction
  | Enter_region enter ->
      { instruction with operation = Enter_region (Ssa_region.map_enter operand enter) }

let terminator operand (terminator : Ssa_ir.terminator) : Ssa_ir.terminator =
  match terminator with
  | Jump { target; arguments } -> Jump { target; arguments = List.map operand arguments }
  | Switch switch -> Switch { switch with subject = operand switch.subject }
  | Compare_branch { comparison; holds; fails } ->
      Compare_branch
        {
          comparison =
            {
              comparison with
              left = operand comparison.left;
              right = operand comparison.right;
            };
          holds;
          fails;
        }
  | Return results -> Return (List.map operand results)
  | Tail_call call -> Tail_call { call with arguments = List.map operand call.arguments }
  | Tail_call_with_environment call ->
      Tail_call_with_environment
        {
          call with
          environment = operand call.environment;
          arguments = List.map operand call.arguments;
        }
  | Tail_call_value { callee; arguments } ->
      Tail_call_value { callee = operand callee; arguments = List.map operand arguments }
  | Exit _ | Fault _ -> terminator
