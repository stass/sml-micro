(* Core_tree: walks of a decision tree's guard blocks, and of the operands
   a block reads, and the comparison of operands. *)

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

let rec bindings (block : Core_ir.block) =
  List.concat_map
    (fun (b : Core_ir.binding) -> b :: computation_bindings b.computation)
    block.bindings

and computation_bindings (c : Core_ir.computation) =
  match c with
  | Match { rules; subjects = _ } ->
      List.concat_map bindings (List.concat_map rule_blocks rules)
  | Decide { joins; tree } ->
      List.concat_map bindings (guards tree)
      @ List.concat_map (fun (j : Core_ir.join) -> bindings j.join_body) joins
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
  | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _ ->
      []

let rec rewrite ~keep f (block : Core_ir.block) : Core_ir.block =
  {
    bindings =
      List.filter_map
        (fun (b : Core_ir.binding) ->
          if keep b then
            Some { b with computation = rewrite_computation ~keep f b.computation }
          else None)
        block.bindings;
    result = List.map f block.result;
  }

and rewrite_computation ~keep f (c : Core_ir.computation) : Core_ir.computation =
  let fs = List.map f in
  match c with
  | Operation o -> Operation { o with left = f o.left; right = f o.right }
  | Integer_operation o ->
      Integer_operation { o with left = f o.left; right = f o.right }
  | Convert o -> Convert { o with operand = f o.operand }
  | Fault _ -> c
  | Call o -> Call { o with arguments = fs o.arguments }
  | Call_with_environment o ->
      Call_with_environment
        { o with environment = f o.environment; arguments = fs o.arguments }
  | Fn o -> Fn { o with captures = fs o.captures }
  | Call_value o -> Call_value { callee = f o.callee; arguments = fs o.arguments }
  | Construct o -> Construct { o with payload = fs o.payload }
  | New_ref leaves -> New_ref (fs leaves)
  | Read_ref o -> Read_ref { o with ref = f o.ref }
  | Write_ref o -> Write_ref { o with ref = f o.ref; value = f o.value }
  | New_array o -> New_array { length = f o.length; initial = fs o.initial }
  | New_zeroed_array o -> New_zeroed_array { o with length = f o.length }
  | Freeze o -> Freeze (f o)
  | Read_element o -> Read_element { indexed = f o.indexed; index = f o.index }
  | Write_element o ->
      Write_element { array = f o.array; index = f o.index; value = fs o.value }
  | Length o -> Length (f o)
  | Match o ->
      Match
        {
          subjects = fs o.subjects;
          rules =
            List.map
              (fun (r : Core_ir.rule) ->
                {
                  r with
                  guard = Option.map (rewrite ~keep f) r.guard;
                  body = rewrite ~keep f r.body;
                })
              o.rules;
        }
  | Decide o ->
      Decide
        {
          joins =
            List.map
              (fun (j : Core_ir.join) ->
                { j with join_body = rewrite ~keep f j.join_body })
              o.joins;
          tree = rewrite_tree ~keep f o.tree;
        }

and rewrite_tree ~keep f (t : Core_ir.tree) : Core_ir.tree =
  match t with
  | Jump o -> Jump { o with arguments = List.map f o.arguments }
  | Switch { subject; cases; default } ->
      let case (case : Core_ir.case) : Core_ir.case =
        match case with
        | Value_case o -> Value_case { o with tree = rewrite_tree ~keep f o.tree }
        | Constructor_case o -> Constructor_case { o with tree = rewrite_tree ~keep f o.tree }
      in
      Switch
        {
          subject = f subject;
          cases = List.map case cases;
          default = Option.map (rewrite_tree ~keep f) default;
        }
  | Guard { guard; pass; fail } ->
      Guard
        {
          guard = rewrite ~keep f guard;
          pass = rewrite_tree ~keep f pass;
          fail = rewrite_tree ~keep f fail;
        }

let rec same_constant (a : Core_ir.constant) (b : Core_ir.constant) =
  match (a, b) with
  | Integer a, Integer b ->
      Core_type.equal (Core_type.Integer a.integer) (Core_type.Integer b.integer)
      && Exact.equal a.value b.value
  | Float a, Float b ->
      Float_pattern.format a = Float_pattern.format b
      && Int64.equal (Float_pattern.bits a) (Float_pattern.bits b)
  | Bool a, Bool b -> Bool.equal a b
  | Char a, Char b -> Source_text.compare_character a b = 0
  | Constructed a, Constructed b ->
      Core_type.same_datatype a.constructor.datatype b.constructor.datatype
      && Int.equal a.constructor.index b.constructor.index
      && List.equal same_constant a.payload b.payload
  | Object a, Object b -> Int.equal a.object_id b.object_id
  | (Integer _ | Float _ | Bool _ | Char _ | Constructed _ | Object _), _ -> false

let same_operand (a : Core_ir.operand) (b : Core_ir.operand) =
  match (a, b) with
  | Var a, Var b -> Core_name.same_var a b
  | Constant a, Constant b -> same_constant a b
  | (Var _ | Constant _), _ -> false
