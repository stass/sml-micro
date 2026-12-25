(* Core_tree: the nested blocks and the own operands of a computation,
   the walks over every block built on them, and the comparison of
   operands.  Every record is destructured with each field named and
   every variant matched with each constructor named, so a new place
   holding a block or an operand does not compile until it is listed
   here. *)

type role = Guard | Tree_block | Body | Region_body

let rec tree_guards (tree : Core_ir.tree) =
  match tree with
  | Jump { join = _; arguments = _ } -> []
  | Switch { subject = _; cases; default } ->
      List.concat_map (fun case -> tree_guards (case_tree case)) cases
      @ Option.fold ~none:[] ~some:tree_guards default
  | Guard { guard = { test; gives = _ }; pass; fail } ->
      (test :: tree_guards pass) @ tree_guards fail
  | Test { test; pass; fail } -> (test :: tree_guards pass) @ tree_guards fail
  | Step { step; gives = _; next } -> step :: tree_guards next

and case_tree (case : Core_ir.case) =
  match case with
  | Value_case { value = _; tree } | Constructor_case { constructor = _; fields = _; tree } ->
      tree

let rec tree_operands (tree : Core_ir.tree) =
  match tree with
  | Jump { join = _; arguments } -> arguments
  | Switch { subject; cases; default } ->
      (subject :: List.concat_map (fun case -> tree_operands (case_tree case)) cases)
      @ Option.fold ~none:[] ~some:tree_operands default
  | Guard { guard = _; pass; fail } | Test { test = _; pass; fail } ->
      tree_operands pass @ tree_operands fail
  | Step { step = _; gives = _; next } -> tree_operands next

let sub_blocks (c : Core_ir.computation) =
  match c with
  | Match { subjects = _; rules } ->
      List.concat_map
        (fun ({ patterns = _; guard; body } : Core_ir.rule) ->
          Option.fold ~none:[]
            ~some:(fun ({ test; gives = _ } : Core_ir.guard) -> [ (Guard, test) ])
            guard
          @ [ (Body, body) ])
        rules
  | Decide { joins; tree } ->
      List.map (fun block -> (Tree_block, block)) (tree_guards tree)
      @ List.map
          (fun ({ join_parameters = _; join_body } : Core_ir.join) -> (Body, join_body))
          joins
  | Region_block { region = _; limit = _; body } -> [ (Region_body, body) ]
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
  | Call_with_environment _ | Fn _ | Call_value _ | Scoped_call _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ ->
      []

let bit_patterns patterns =
  let rec gather found (pattern : Core_ir.pattern) =
    match pattern with
    | Pat_wildcard | Pat_constant _ | Pat_length _ -> found
    | Pat_constructor { constructor = _; payload } -> List.fold_left gather found payload
    | Pat_bind { var = _; pattern } -> gather found pattern
    | Pat_bits bits -> bits :: found
  in
  List.rev (List.fold_left gather [] patterns)

let limit_operands (limit : Core_ir.limit) =
  match limit with Stated _ -> [] | Computed count -> [ count ]

(* The operands [c] reads itself, each with whether it is the callee of a
   [Call_value]. *)
let own_uses (c : Core_ir.computation) =
  let plain operands = List.map (fun o -> (o, false)) operands in
  match c with
  | Operation { operation = _; at = _; left; right }
  | Integer_operation { operation = _; at = _; left; right } ->
      plain [ left; right ]
  | Check_field { at = _; field = _; operand }
  | Convert { from = _; into = _; misfit = _; operand }
  | Freeze operand
  | Length operand
  | Reverse_bytes { at = _; count = _; operand } ->
      plain [ operand ]
  | Load_window { owner; offset; counted = _; width = _; displacement = _ } ->
      plain [ owner; offset ]
  | Fault _ -> []
  | New_zeroed_array { length; element = _; placement = _ } -> plain [ length ]
  | Call { arguments; callee = _; region = _; contract = _ } -> plain arguments
  | Call_with_environment { environment; arguments; callee = _; region = _ } ->
      plain (environment :: arguments)
  | Fn { captures; code = _; placement = _ } -> plain captures
  | Call_value { callee; arguments; applied = _; region = _ } ->
      (callee, true) :: plain arguments
  | Scoped_call { device; arguments; callback; operation = _; need = _ } ->
      plain ((device :: arguments) @ [ callback ])
  | Construct { payload; constructor = _; placement = _ } -> plain payload
  | New_ref { contents; placement = _ } -> plain contents
  | Build build -> plain (Core_ir.build_operands build)
  | Build_step step -> plain (Core_ir.build_step_operands step)
  | Message_step step -> plain (Core_ir.message_step_operands step)
  | Read_ref { ref; leaf = _ } -> plain [ ref ]
  | Write_ref { ref; value; leaf = _ } -> plain [ ref; value ]
  | New_array { length; initial; placement = _ } -> plain (length :: initial)
  | Read_element { indexed; index; addend = _ } -> plain [ indexed; index ]
  | Write_element { array; index; addend = _; value } -> plain (array :: index :: value)
  | Match { subjects; rules } ->
      plain
        (subjects
        @ List.concat_map
            (fun ({ patterns; guard = _; body = _ } : Core_ir.rule) ->
              List.concat_map Core_ir.bit_operands (bit_patterns patterns))
            rules)
  | Decide { joins = _; tree } -> plain (tree_operands tree)
  | Region_block { limit; region = _; body = _ } -> plain (limit_operands limit)

let rec uses (block : Core_ir.block) =
  List.concat_map
    (fun (b : Core_ir.binding) ->
      own_uses b.computation
      @ List.concat_map (fun (_, nested) -> uses nested) (sub_blocks b.computation))
    block.bindings
  @ List.map (fun o -> (o, false)) block.result

let rec bindings (block : Core_ir.block) =
  List.concat_map
    (fun (b : Core_ir.binding) ->
      b :: List.concat_map (fun (_, nested) -> bindings nested) (sub_blocks b.computation))
    block.bindings

let opens_region block =
  List.exists
    (fun (b : Core_ir.binding) ->
      match b.computation with
      | Region_block _ -> true
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Fn _ | Call_value _ | Scoped_call _ | Construct _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ ->
          false)
    (bindings block)

let compare_constructor (a : Core_ir.constructor) (b : Core_ir.constructor) =
  match Core_type.compare_datatype a.datatype b.datatype with
  | 0 -> Int.compare a.index b.index
  | order -> order

(* A constant's place among the kinds of constant. *)
let kind_number (constant : Core_ir.constant) =
  match constant with
  | Integer _ -> 0
  | Float _ -> 1
  | Bool _ -> 2
  | Char _ -> 3
  | Constructed _ -> 4
  | Object _ -> 5

let rec compare_constant (a : Core_ir.constant) (b : Core_ir.constant) =
  match (a, b) with
  | Integer a, Integer b -> (
      match Core_type.compare (Integer a.integer) (Integer b.integer) with
      | 0 -> Exact.compare a.value b.value
      | order -> order)
  | Float a, Float b -> (
      match Core_type.compare (Float (Float_pattern.format a)) (Float (Float_pattern.format b)) with
      | 0 -> Int64.compare (Float_pattern.bits a) (Float_pattern.bits b)
      | order -> order)
  | Bool a, Bool b -> Bool.compare a b
  | Char a, Char b -> Source_text.compare_character a b
  | Constructed a, Constructed b -> (
      match compare_constructor a.constructor b.constructor with
      | 0 -> List.compare compare_constant a.payload b.payload
      | order -> order)
  | Object a, Object b -> Int.compare a.object_id b.object_id
  | (Integer _ | Float _ | Bool _ | Char _ | Constructed _ | Object _), _ ->
      Int.compare (kind_number a) (kind_number b)

let same_constant a b = compare_constant a b = 0

let same_operand (a : Core_ir.operand) (b : Core_ir.operand) =
  match (a, b) with
  | Var a, Var b -> Core_name.same_var a b
  | Constant a, Constant b -> same_constant a b
  | (Var _ | Constant _), _ -> false
