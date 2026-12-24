(* The printer of the SSA form: one line for each function, block,
   instruction, terminator and switch case, indented by nesting. *)

let commas texts = String.concat ", " texts
let parenthesized texts = "(" ^ commas texts ^ ")"

let line out depth text =
  Buffer.add_string out (String.make (2 * depth) ' ');
  Buffer.add_string out text;
  Buffer.add_char out '\n'

let operands names operands =
  parenthesized (List.map (Core_print.operand names) operands)

let operation names (operation : Ssa_ir.operation) =
  match operation with
  | Compute computation -> Core_print.computation names computation
  | Load_field { subject; constructor; field } ->
      Printf.sprintf "load field %d of %s as %s" field (Core_name.var_text subject)
        (Core_print.constructor names constructor)
  | Read_flat { subject; constructor; field } ->
      Printf.sprintf "read flat ref %d of %s as %s" field (Core_name.var_text subject)
        (Core_print.constructor names constructor)
  | Write_flat { subject; constructor; field; value } ->
      Printf.sprintf "write %s to flat ref %d of %s as %s" (Core_print.operand names value) field
        (Core_name.var_text subject)
        (Core_print.constructor names constructor)
  | Enter_region { region; limit } ->
      Printf.sprintf "enter region %s limit %s"
        (Core_name.region_text region)
        (Core_print.limit names limit)
  | Leave_region { region } -> "leave region " ^ Core_name.region_text region

let instruction names out (instruction : Ssa_ir.instruction) =
  let defined =
    match instruction.defined with
    | [] -> "()"
    | defined -> commas (List.map Core_print.typed_var defined)
  in
  line out 2
    (Printf.sprintf "let %s = %s" defined
       (operation names instruction.operation))

let case names out (case : Ssa_ir.case) =
  match case with
  | Value_case { value; target } ->
      line out 3
        (Printf.sprintf "| %s => block %d"
           (Core_print.constant names value)
           target)
  | Constructor_case { constructor; fields = []; target } ->
      line out 3
        (Printf.sprintf "| %s => block %d"
           (Core_print.constructor names constructor)
           target)
  | Constructor_case { constructor; fields; target } ->
      line out 3
        (Printf.sprintf "| %s {%s} => block %d"
           (Core_print.constructor names constructor)
           (commas (List.map Int.to_string fields))
           target)

let terminator names out (terminator : Ssa_ir.terminator) =
  match terminator with
  | Jump { target; arguments } ->
      line out 2 (Printf.sprintf "jump %d %s" target (operands names arguments))
  | Exit { target; arguments } ->
      line out 2 (Printf.sprintf "exit %d %s" target (operands names arguments))
  | Switch { subject; cases; default } ->
      line out 2 ("switch " ^ Core_print.operand names subject);
      List.iter (case names out) cases;
      Option.iter
        (fun target -> line out 3 (Printf.sprintf "| _ => block %d" target))
        default
  | Compare_branch { comparison = { operation; at; left; right; place = _ }; holds; fails } ->
      line out 2
        (Printf.sprintf "branch %s => block %d | block %d"
           (Core_print.computation names (Operation { operation; at; left; right }))
           holds fails)
  | Return results -> line out 2 ("return " ^ operands names results)
  | Tail_call { callee; arguments } ->
      line out 2
        (Printf.sprintf "tailcall %s %s"
           (Core_name.func_text callee)
           (operands names arguments))
  | Tail_call_with_environment { callee; environment; arguments } ->
      line out 2
        (Printf.sprintf "tailcall %s with %s %s"
           (Core_name.func_text callee)
           (Core_print.operand names environment)
           (operands names arguments))
  | Tail_call_value { callee; arguments } ->
      line out 2
        (Printf.sprintf "tailcall value %s %s"
           (Core_print.operand names callee)
           (operands names arguments))
  | Fault fault -> line out 2 ("fault " ^ Core_print.fault_name fault)

let block names out label (block : Ssa_ir.block) =
  line out 1
    (Printf.sprintf "block %d %s:" label
       (parenthesized (List.map Core_print.typed_var block.parameters)));
  List.iter (instruction names out) block.instructions;
  terminator names out block.terminator

let func names out (func : Ssa_ir.func) =
  line out 0
    (Printf.sprintf "fun %s : %s"
       (Core_name.func_text func.name)
       (parenthesized (List.map Core_type.text func.results)));
  (match func.role with
  | Direct -> ()
  | Closure { captures } ->
      line out 1
        ("closure " ^ parenthesized (List.map Core_print.typed_var captures)));
  List.iteri (block names out) func.blocks

let program (program : Ssa_ir.program) =
  let names = Core_print.names program.datatypes in
  let out = Buffer.create 1024 in
  List.iter (func names out) program.functions;
  Buffer.contents out
