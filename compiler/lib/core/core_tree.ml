(* Core_tree: the nested blocks and the own operands of a computation,
   the walks over every block built on them, and the comparison of
   operands.  Every record is destructured with each field named and
   every variant matched with each constructor named, so a new place
   holding a block or an operand does not compile until it is listed
   here. *)

type role = Guard | Body | Region_body

let rec tree_guards (tree : Core_ir.tree) =
  match tree with
  | Jump { join = _; arguments = _ } -> []
  | Switch { subject = _; cases; default } ->
      List.concat_map (fun case -> tree_guards (case_tree case)) cases
      @ Option.fold ~none:[] ~some:tree_guards default
  | Guard { guard; pass; fail } -> (guard :: tree_guards pass) @ tree_guards fail

and case_tree (case : Core_ir.case) =
  match case with
  | Value_case { value = _; tree } | Constructor_case { constructor = _; fields = _; tree } ->
      tree

let map_case_tree f (case : Core_ir.case) : Core_ir.case =
  match case with
  | Value_case { value; tree } -> Value_case { value; tree = f tree }
  | Constructor_case { constructor; fields; tree } ->
      Constructor_case { constructor; fields; tree = f tree }

(* Each step is let-bound so [f] runs on the guards in tree order. *)
let rec map_tree_guards f (tree : Core_ir.tree) : Core_ir.tree =
  match tree with
  | Jump { join = _; arguments = _ } -> tree
  | Switch { subject; cases; default } ->
      let cases = List.map (map_case_tree (map_tree_guards f)) cases in
      let default = Option.map (map_tree_guards f) default in
      Switch { subject; cases; default }
  | Guard { guard; pass; fail } ->
      let guard = f guard in
      let pass = map_tree_guards f pass in
      let fail = map_tree_guards f fail in
      Guard { guard; pass; fail }

let rec tree_operands (tree : Core_ir.tree) =
  match tree with
  | Jump { join = _; arguments } -> arguments
  | Switch { subject; cases; default } ->
      (subject :: List.concat_map (fun case -> tree_operands (case_tree case)) cases)
      @ Option.fold ~none:[] ~some:tree_operands default
  | Guard { guard = _; pass; fail } -> tree_operands pass @ tree_operands fail

let rec map_tree_operands f (tree : Core_ir.tree) : Core_ir.tree =
  match tree with
  | Jump { join; arguments } -> Jump { join; arguments = List.map f arguments }
  | Switch { subject; cases; default } ->
      let subject = f subject in
      let cases = List.map (map_case_tree (map_tree_operands f)) cases in
      let default = Option.map (map_tree_operands f) default in
      Switch { subject; cases; default }
  | Guard { guard; pass; fail } ->
      let pass = map_tree_operands f pass in
      let fail = map_tree_operands f fail in
      Guard { guard; pass; fail }

let sub_blocks (c : Core_ir.computation) =
  match c with
  | Match { subjects = _; rules } ->
      List.concat_map
        (fun ({ patterns = _; guard; body } : Core_ir.rule) ->
          Option.fold ~none:[] ~some:(fun guard -> [ (Guard, guard) ]) guard
          @ [ (Body, body) ])
        rules
  | Decide { joins; tree } ->
      List.map (fun guard -> (Guard, guard)) (tree_guards tree)
      @ List.map
          (fun ({ join_parameters = _; join_body } : Core_ir.join) -> (Body, join_body))
          joins
  | Region_block { region = _; limit = _; body } -> [ (Region_body, body) ]
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
  | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _ ->
      []

let map_sub_blocks f (c : Core_ir.computation) : Core_ir.computation =
  match c with
  | Match { subjects; rules } ->
      let rule ({ patterns; guard; body } : Core_ir.rule) : Core_ir.rule =
        let body = f body in
        let guard = Option.map f guard in
        { patterns; guard; body }
      in
      Match { subjects; rules = List.map rule rules }
  | Decide { joins; tree } ->
      let tree = map_tree_guards f tree in
      let join ({ join_parameters; join_body } : Core_ir.join) : Core_ir.join =
        { join_parameters; join_body = f join_body }
      in
      Decide { joins = List.map join joins; tree }
  | Region_block { region; limit; body } -> Region_block { region; limit; body = f body }
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
  | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _ ->
      c

let limit_operands (limit : Core_ir.limit) =
  match limit with Stated _ -> [] | Computed count -> [ count ]

let map_limit f (limit : Core_ir.limit) : Core_ir.limit =
  match limit with Stated _ -> limit | Computed count -> Computed (f count)

(* The operands [c] reads itself, each with whether it is the callee of a
   [Call_value]. *)
let own_uses (c : Core_ir.computation) =
  let plain operands = List.map (fun o -> (o, false)) operands in
  match c with
  | Operation { operation = _; at = _; left; right }
  | Integer_operation { operation = _; at = _; left; right } ->
      plain [ left; right ]
  | Convert { from = _; into = _; misfit = _; operand } | Freeze operand | Length operand ->
      plain [ operand ]
  | Fault _ -> []
  | New_zeroed_array { length; element = _; placement = _ } -> plain [ length ]
  | Call { arguments; callee = _; region = _; contract = _ } -> plain arguments
  | Call_with_environment { environment; arguments; callee = _; region = _ } ->
      plain (environment :: arguments)
  | Fn { captures; code = _; placement = _ } -> plain captures
  | Call_value { callee; arguments; applied = _; region = _ } ->
      (callee, true) :: plain arguments
  | Construct { payload; constructor = _; placement = _ } -> plain payload
  | New_ref { contents; placement = _ } -> plain contents
  | Read_ref { ref; leaf = _ } -> plain [ ref ]
  | Write_ref { ref; value; leaf = _ } -> plain [ ref; value ]
  | New_array { length; initial; placement = _ } -> plain (length :: initial)
  | Read_element { indexed; index } -> plain [ indexed; index ]
  | Write_element { array; index; value } -> plain (array :: index :: value)
  | Match { subjects; rules = _ } -> plain subjects
  | Decide { joins = _; tree } -> plain (tree_operands tree)
  | Region_block { limit; region = _; body = _ } -> plain (limit_operands limit)

let map_operands f (c : Core_ir.computation) : Core_ir.computation =
  let fs = List.map f in
  match c with
  | Operation { operation; at; left; right } ->
      Operation { operation; at; left = f left; right = f right }
  | Integer_operation { operation; at; left; right } ->
      Integer_operation { operation; at; left = f left; right = f right }
  | Convert { from; into; misfit; operand } -> Convert { from; into; misfit; operand = f operand }
  | Fault _ -> c
  | Call { callee; region; arguments; contract } ->
      Call { callee; region; arguments = fs arguments; contract }
  | Call_with_environment { callee; region; environment; arguments } ->
      Call_with_environment
        { callee; region; environment = f environment; arguments = fs arguments }
  | Fn { code; placement; captures } -> Fn { code; placement; captures = fs captures }
  | Call_value { callee; applied; region; arguments } ->
      Call_value
        { callee = f callee; applied; region; arguments = fs arguments }
  | Construct { constructor; placement; payload } ->
      Construct { constructor; placement; payload = fs payload }
  | New_ref { placement; contents } -> New_ref { placement; contents = fs contents }
  | Read_ref { ref; leaf } -> Read_ref { ref = f ref; leaf }
  | Write_ref { ref; leaf; value } -> Write_ref { ref = f ref; leaf; value = f value }
  | New_array { placement; length; initial } ->
      New_array { placement; length = f length; initial = fs initial }
  | New_zeroed_array { placement; length; element } ->
      New_zeroed_array { placement; length = f length; element }
  | Freeze o -> Freeze (f o)
  | Read_element { indexed; index } -> Read_element { indexed = f indexed; index = f index }
  | Write_element { array; index; value } ->
      Write_element { array = f array; index = f index; value = fs value }
  | Length o -> Length (f o)
  | Match { subjects; rules } -> Match { subjects = fs subjects; rules }
  | Decide { joins; tree } -> Decide { joins; tree = map_tree_operands f tree }
  | Region_block { region; limit; body } ->
      Region_block { region; limit = map_limit f limit; body }

let map_regions f (c : Core_ir.computation) : Core_ir.computation =
  let placement : Core_ir.placement -> Core_ir.placement = function
    | Heap -> Heap
    | In region -> In (f region)
  in
  let passed = Option.map f in
  match c with
  | Fn r -> Fn { r with placement = placement r.placement }
  | Construct r -> Construct { r with placement = placement r.placement }
  | New_ref r -> New_ref { r with placement = placement r.placement }
  | New_array ({ placement = Placed placed; _ } as r) ->
      New_array { r with placement = Placed (placement placed) }
  | New_array ({ placement = Checked region; _ } as r) ->
      New_array { r with placement = Checked (f region) }
  | New_zeroed_array r -> New_zeroed_array { r with placement = placement r.placement }
  | Call r -> Call { r with region = passed r.region }
  | Call_with_environment r ->
      Call_with_environment { r with region = passed r.region }
  | Call_value r -> Call_value { r with region = passed r.region }
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Read_ref _
  | Write_ref _ | Freeze _ | Read_element _
  | Write_element _ | Length _ | Match _ | Decide _ | Region_block _ ->
      c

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
      | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _ | Match _ | Decide _ ->
          false)
    (bindings block)

let rec rewrite ~keep f (block : Core_ir.block) : Core_ir.block =
  {
    bindings =
      List.filter_map
        (fun (b : Core_ir.binding) ->
          if keep b then
            Some
              {
                b with
                computation =
                  map_sub_blocks (rewrite ~keep f) (map_operands f b.computation);
              }
          else None)
        block.bindings;
    result = List.map f block.result;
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
