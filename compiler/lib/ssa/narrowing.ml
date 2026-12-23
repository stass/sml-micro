(* Narrowing: the i64 values that an int serves for (see the interface).

   [ints] starts from every value the ranges allow and drops those whose
   readers or operands need 64 bits; what one drops can make its neighbors
   drop.  [blocks] then writes each instruction of the values left at
   [int]. *)

open Number_work

type able = { widened : Var_set.t; narrow : Var_set.t }

type narrowed = {
  blocks : Ssa_ir.block array;
  same : Core_ir.operand Var_map.t;
  made : (Core_name.var * Core_name.var) list;
}

let is_i64 var = Core_type.equal (Core_name.var_type var) (Integer I64)

(* The [i64] operands of [instruction] that could be [int]s, where it could
   be computed at [int] with all of them [int]s.  [passed_on] are the
   values an exit passes, which keep their definitions. *)
let int_operands able ~passed_on instruction =
  let can result = Var_set.mem result able.narrow in
  match work instruction with
  | Calculation { result; operation; left; right; at = _ } when can result ->
      Some (if counts operation then [ left ] else [ left; right ])
  | Comparison { result; left; right; operation = _; at = _ } when can result ->
      Some [ left; right ]
  | Conversion { result; operand; from = _; into = _; misfit = _ }
    when can result && not (Var_set.mem result passed_on) ->
      Some [ operand ]
  | Calculation _ | Comparison _ | Conversion _ | Bits _ | Field_check _ | Other
    ->
      None

let terminator_reads (block : Ssa_ir.block) =
  variables (Ssa_operands.of_terminator block.terminator)

(* The [i64] values of [able] that are [int]s.  The values of one
   instruction are all [int]s or, those of [able.widened] aside, none: a
   widened value has both forms.  So a value that some reader needs wide
   takes with it every value it shares an instruction with. *)
let ints able ~passed_on (blocks : Ssa_ir.block list) =
  let possible =
    Var_set.union able.widened (Var_set.filter is_i64 able.narrow)
  in
  let shared = ref Var_map.empty and wide = ref [] in
  let instruction (instruction : Ssa_ir.instruction) =
    match int_operands able ~passed_on instruction with
    | None ->
        wide := variables (operands instruction.operation) :: !wide
    | Some operands ->
        let read = variables operands in
        let together = List.filter is_i64 instruction.defined @ read in
        if List.for_all (fun var -> Var_set.mem var possible) read then
          List.iter
            (fun var -> shared := Var_map.add_to_list var together !shared)
            together
        else wide := together :: !wide
  in
  List.iter
    (fun (block : Ssa_ir.block) ->
      List.iter instruction block.instructions;
      wide := terminator_reads block :: !wide)
    blocks;
  let rec without ints dropped =
    match dropped with
    | [] -> ints
    | [] :: later -> without ints later
    | (var :: rest) :: later ->
        if Var_set.mem var ints && not (Var_set.mem var able.widened) then
          let neighbors =
            Option.value (Var_map.find_opt var !shared) ~default:[]
          in
          without (Var_set.remove var ints)
            (List.rev_append neighbors (rest :: later))
        else without ints (rest :: later)
  in
  without possible !wide

(* Whether [instruction] is computed at [int]. *)
let at_int able ~passed_on ints (instruction : Ssa_ir.instruction) =
  let is_int var = Var_set.mem var ints in
  match int_operands able ~passed_on instruction with
  | Some operands ->
      List.for_all is_int (variables operands)
      && List.for_all is_int (List.filter is_i64 instruction.defined)
  | None -> false

(* The [int] form of each value made one so far, and what is read in place
   of each value no longer defined. *)
type forms = {
  names : Core_name.supply;
  mutable int_forms : Core_ir.operand Var_map.t;
  mutable replaced : Core_ir.operand Var_map.t;
  mutable new_ints : (Core_name.var * Core_name.var) list;
}

let int_of forms (operand : Core_ir.operand) : Core_ir.operand =
  match operand with
  | Constant (Integer { value; integer = _ }) -> integer_constant I32 value
  | Constant (Float _ | Bool _ | Char _ | Constructed _ | Object _) ->
      Internal_error.unlocated
        "an integer operation on a constant of another type"
  | Var var -> (
      match Var_map.find_opt var forms.int_forms with
      | Some operand -> operand
      | None -> Internal_error.unlocated "a value read as an int before it is one")

let new_int forms var =
  let made =
    Core_name.var forms.names (Core_name.var_name var) (Integer I32)
      (Core_name.var_span var)
  in
  forms.int_forms <- Var_map.add var (Core_ir.Var made) forms.int_forms;
  forms.new_ints <- (made, var) :: forms.new_ints;
  made

let computing (instruction : Ssa_ir.instruction) var computation :
    Ssa_ir.instruction =
  { instruction with defined = [ var ]; operation = Compute computation }

(* [instruction], which widens a number in [int]'s range: its [int] form
   too, which is the operand itself where that is an [int]. *)
let at_both forms instruction result (from, source) operand =
  if source = Types.I32 then (
    forms.int_forms <- Var_map.add result operand forms.int_forms;
    [ instruction ])
  else
    let form : Core_ir.computation =
      Convert { from; into = Integer I32; misfit = Always_fits; operand }
    in
    [ computing instruction (new_int forms result) form; instruction ]

(* What stands for [instruction], one that is computed at [int]. *)
let narrow forms instruction =
  let int_of = int_of forms in
  match work instruction with
  | Conversion { result; operand; into = into, target; misfit; from = _ } ->
      if target = I32 then (
        forms.replaced <- Var_map.add result (int_of operand) forms.replaced;
        [])
      else
        [
          computing instruction result
            (Convert { from = Integer I32; into; misfit; operand = int_of operand });
        ]
  | Calculation { result; operation; left; right; at = _ } ->
      let left = int_of left in
      let right = if counts operation then right else int_of right in
      [
        computing instruction (new_int forms result)
          (calculation operation I32 left right);
      ]
  | Comparison { result; operation; left; right; at = _ } ->
      [
        computing instruction result
          (Operation
             { operation; at = Integer I32; left = int_of left; right = int_of right });
      ]
  | Bits _ | Field_check _ | Other ->
      Internal_error.unlocated "an instruction at int that reads no i64"

let blocks names able (blocks : Ssa_ir.block array) =
  let passed_on =
    Array.fold_left
      (fun passed (block : Ssa_ir.block) ->
        match block.terminator with
        | Exit _ -> Var_set.add_seq (List.to_seq (terminator_reads block)) passed
        | Jump _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
        | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
            passed)
      Var_set.empty blocks
  in
  let at_int =
    at_int able ~passed_on (ints able ~passed_on (Array.to_list blocks))
  in
  let forms =
    { names; int_forms = Var_map.empty; replaced = Var_map.empty; new_ints = [] }
  in
  let instruction instruction =
    match work instruction with
    | Conversion { result; from; operand; into = _; misfit = _ }
      when Var_set.mem result able.widened ->
        at_both forms instruction result from operand
    | Calculation _ | Comparison _ | Conversion _ | Bits _ | Field_check _ | Other
      ->
        if at_int instruction then narrow forms instruction else [ instruction ]
  in
  let successors (block : Ssa_ir.block) = Switch_folding.successors block.terminator in
  let { Dominators.order; idom = _ } =
    Dominators.of_successors (Array.map successors blocks)
  in
  (* In this order a definition comes before what reads it. *)
  let written = Array.copy blocks in
  List.iter
    (fun label ->
      let block = blocks.(label) in
      let instructions = List.concat_map instruction block.instructions in
      written.(label) <- { block with instructions })
    order;
  { blocks = written; same = forms.replaced; made = forms.new_ints }
