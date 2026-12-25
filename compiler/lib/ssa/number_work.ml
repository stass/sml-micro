(* Number_work: what the instructions of the SSA form do with integers (see
   the interface). *)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Var_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

(* The integer type a leaf's values are numbers of: a [char] is a [u8]. *)
let integer_of (leaf : Core_type.leaf) : Types.integer option =
  match leaf with
  | Integer integer -> Some integer
  | Char -> Some U8
  | Float _ | Bool | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer
  | Function _ -> None

type operation = Checked of Infix.arithmetic | Bitwise of Core_ir.integer_operation

(* What an instruction does with numbers, as the steps here see it. *)
type work =
  | Calculation of {
      result : Core_name.var;
      operation : operation;
      at : Types.integer;
      left : Core_ir.operand;
      right : Core_ir.operand;
    }
  | Comparison of {
      result : Core_name.var;
      operation : Infix.operation;
      at : Types.integer;
      left : Core_ir.operand;
      right : Core_ir.operand;
    }
  | Conversion of {
      result : Core_name.var;
      from : Core_type.leaf * Types.integer;
      into : Core_type.leaf * Types.integer;  (* each type, and that of its numbers *)
      misfit : Core_ir.misfit;
      operand : Core_ir.operand;
    }
  | Bits of { result : Core_name.var; count : int }
      (* an unsigned number of so many bits, whatever its operands are *)
  | Field_check of { at : Types.integer; field : Types.integer_form; operand : Core_ir.operand }
  | Other

let work (instruction : Ssa_ir.instruction) =
  match (instruction.operation, instruction.defined) with
  | Compute (Operation { operation; at; left; right }), [ result ] -> (
      match (operation, integer_of at) with
      | Arithmetic arithmetic, Some at ->
          Calculation { result; operation = Checked arithmetic; at; left; right }
      | (Ordering _ | Equality _), Some at ->
          Comparison { result; operation; at; left; right }
      | (Arithmetic _ | Ordering _ | Equality _), None -> Other)
  | Compute (Integer_operation { operation; at; left; right }), [ result ] ->
      Calculation { result; operation = Bitwise operation; at; left; right }
  | Compute (Convert { misfit; _ }), [ _ ] when misfit = Keep_high_word -> Other
  | Compute (Convert { from; into; misfit; operand }), [ result ] -> (
      match (integer_of from, integer_of into) with
      | Some source, Some target ->
          Conversion { result; from = (from, source); into = (into, target); misfit; operand }
      | (Some _ | None), (Some _ | None) -> Other)
  | Compute (Load_window { width; _ }), [ result ] -> Bits { result; count = width }
  | Compute (Reverse_bytes { count; _ }), [ result ] -> Bits { result; count = 8 * count }
  | Compute (Length _), [ result ] -> Bits { result; count = 31 }
  | Compute (Check_field { at; field; operand }), [] -> Field_check { at; field; operand }
  | ( Compute
        ( Operation _ | Integer_operation _ | Convert _ | Load_window _ | Reverse_bytes _
        | Length _ | Check_field _ | Fault _ | Call _ | Call_with_environment _ | Fn _
        | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
        | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Build _
        | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ )
      | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ),
      _ ->
      Other

let calculation operation at left right : Core_ir.computation =
  match operation with
  | Checked arithmetic ->
      Operation { operation = Arithmetic arithmetic; at = Integer at; left; right }
  | Bitwise operation -> Integer_operation { operation; at; left; right }

(* Whether an operation's right operand counts bits, a [u32]. *)
let counts = function
  | Bitwise (Shift_left | Shift_right_logical | Shift_right_arithmetic) -> true
  | Bitwise (Quotient | Remainder | And | Or | Xor | Low_product)
  | Checked (Add | Subtract | Multiply | Floor_divide | Floor_modulo | Float_divide) ->
      false

let divides = function
  | Bitwise (Quotient | Remainder) | Checked (Floor_divide | Floor_modulo) -> true
  | Bitwise
      (Shift_left | Shift_right_logical | Shift_right_arithmetic | And | Or | Xor | Low_product)
  | Checked (Add | Subtract | Multiply | Float_divide) ->
      false

(* Whether a result outside the type is a fault. *)
let faults operation at =
  match operation with
  | Checked _ -> (Types.integer_form at).signed
  | Bitwise _ -> false

let integer_constant integer value : Core_ir.operand = Constant (Integer { integer; value })

let constant (operand : Core_ir.operand) =
  match operand with
  | Constant (Integer { value; integer = _ }) -> Some value
  | Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) | Var _ -> None

let variables operands =
  List.filter_map
    (fun (operand : Core_ir.operand) ->
      match operand with Var var -> Some var | Constant _ -> None)
    operands

let operands (operation : Ssa_ir.operation) =
  match operation with
  | Compute computation ->
      let read = ref [] in
      let note operand =
        read := operand :: !read;
        operand
      in
      ignore (Core_ir.map_operands note computation : Core_ir.computation);
      !read
  | Load_field { subject; constructor = _; field = _ }
  | Read_flat { subject; constructor = _; field = _ } ->
      [ Var subject ]
  | Write_flat { subject; constructor = _; field = _; value } -> [ Var subject; value ]
  | Enter_region { region = _; limit } -> Core_tree.limit_operands limit
  | Leave_region _ -> []
