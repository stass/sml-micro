(* Core_tree: walks of a decision tree's guard blocks, and of the operands
   a block reads. *)

let case_tree (case : Core_ir.case) =
  match case with Value_case { tree; _ } | Constructor_case { tree; _ } -> tree

let rec guards (tree : Core_ir.tree) =
  match tree with
  | Jump _ -> []
  | Switch { subject = _; cases; default } ->
      List.concat_map (fun case -> guards (case_tree case)) cases
      @ Option.fold ~none:[] ~some:guards default
  | Guard { guard; pass; fail } -> (guard :: guards pass) @ guards fail

let rec map_guards f (tree : Core_ir.tree) : Core_ir.tree =
  match tree with
  | Jump _ -> tree
  | Switch { subject; cases; default } ->
      let case (case : Core_ir.case) : Core_ir.case =
        match case with
        | Value_case { value; tree } ->
            Value_case { value; tree = map_guards f tree }
        | Constructor_case { constructor; fields; tree } ->
            Constructor_case { constructor; fields; tree = map_guards f tree }
      in
      Switch
        {
          subject;
          cases = List.map case cases;
          default = Option.map (map_guards f) default;
        }
  | Guard { guard; pass; fail } ->
      Guard
        { guard = f guard; pass = map_guards f pass; fail = map_guards f fail }

let rule_blocks (r : Core_ir.rule) = Option.to_list r.guard @ [ r.body ]

let rec uses (block : Core_ir.block) =
  List.concat_map
    (fun (b : Core_ir.binding) -> computation_uses b.computation)
    block.bindings
  @ plain block.result

and plain operands = List.map (fun o -> (o, false)) operands

and computation_uses (c : Core_ir.computation) =
  match c with
  | Operation { left; right; _ } | Integer_operation { left; right; _ } ->
      plain [ left; right ]
  | Convert { operand; _ } | Freeze operand | Length operand -> plain [ operand ]
  | Fault _ -> []
  | New_zeroed_array { length; element = _ } -> plain [ length ]
  | Call { arguments; callee = _ } -> plain arguments
  | Call_with_environment { environment; arguments; callee = _ } ->
      plain (environment :: arguments)
  | Fn { captures; code = _ } -> plain captures
  | Call_value { callee; arguments } -> (callee, true) :: plain arguments
  | Construct { payload; constructor = _ } -> plain payload
  | New_ref leaves -> plain leaves
  | Read_ref { ref; leaf = _ } -> plain [ ref ]
  | Write_ref { ref; value; leaf = _ } -> plain [ ref; value ]
  | New_array { length; initial } -> plain (length :: initial)
  | Read_element { indexed; index } -> plain [ indexed; index ]
  | Write_element { array; index; value } -> plain (array :: index :: value)
  | Match { subjects; rules } ->
      plain subjects @ List.concat_map uses (List.concat_map rule_blocks rules)
  | Decide { joins; tree } ->
      List.concat_map (fun (j : Core_ir.join) -> uses j.join_body) joins
      @ tree_uses tree

and tree_uses (t : Core_ir.tree) =
  match t with
  | Jump { arguments; join = _ } -> plain arguments
  | Switch { subject; cases; default } ->
      ((subject, false) :: List.concat_map (fun c -> tree_uses (case_tree c)) cases)
      @ Option.fold ~none:[] ~some:tree_uses default
  | Guard { guard; pass; fail } -> uses guard @ tree_uses pass @ tree_uses fail
