(* Typed_tree_walk: the expressions of a rule or a clause, guard first,
   as a guard runs before its body, and the parts of a build, its place
   first, as a build evaluates its destination before its operands. *)

let rule_exps (rule : _ Typed_tree.rule_of) =
  Option.to_list rule.guard @ [ rule.body ]

let clause_exps (clause : _ Typed_tree.clause_of) =
  Option.to_list clause.clause_guard @ [ clause.clause_body ]

let bit_binders (fields : Bit_pattern.field list) =
  List.filter_map
    (fun (field : Bit_pattern.field) ->
      match field.term with
      | Bit_bind { var; ty } -> Some (var, ty)
      | Bit_skip | Bit_literal _ | Bit_pin _ -> None)
    fields

(* The variables a pattern binds, each with its type, in pattern order. *)
let rec pattern_binders (pat : Typed_tree.pat) =
  match pat.desc with
  | Pat_wildcard | Pat_literal _ | Pat_con { arg = None; _ } -> []
  | Pat_bind var -> [ (var, pat.ty) ]
  | Pat_as { var; pat = inner } -> (var, pat.ty) :: pattern_binders inner
  | Pat_con { arg = Some arg; _ } -> pattern_binders arg
  | Pat_tuple parts | Pat_list parts -> List.concat_map pattern_binders parts
  | Pat_record fields ->
      List.concat_map
        (fun (field : (_, _) Typed_tree.field) -> pattern_binders field.value)
        fields
  | Pat_bits { fields; _ } -> bit_binders fields

let bit_pins (fields : Bit_pattern.field list) =
  List.filter_map
    (fun (field : Bit_pattern.field) ->
      match (field.term, field.format) with
      | Bit_pin var, Bit_integer { signed; width; _ } ->
          Some (var, Types.constructed (Builtin (Integer (Bit_layout_check.field_integer ~signed ~width))) [])
      | Bit_pin _, Bit_run _ | (Bit_bind _ | Bit_skip | Bit_literal _), _ -> None)
    fields

let build_operands (segments : _ Typed_tree.build_segment list) =
  List.filter_map
    (fun (segment : _ Typed_tree.build_segment) ->
      match segment.operand with
      | Build_operand e -> Some e
      | Build_literal _ | Build_zeros -> None)
    segments

let build_exps (destination : _ Build_form.destination) segments =
  match destination with
  | Bytes_in place | Bits_in place | Writer place ->
      place :: build_operands segments
  | Bytes_heap -> build_operands segments

let build_size_vars (segments : _ Typed_tree.build_segment list) =
  List.concat_map
    (fun (segment : _ Typed_tree.build_segment) ->
      match segment.field_format with
      | Bit_run { size = Some size; _ } -> Bit_size.names size
      | Bit_run { size = None; _ } | Bit_integer _ -> [])
    segments

let map_build f (destination : _ Build_form.destination)
    (segments : _ Typed_tree.build_segment list) =
  (* [f] runs on the place first, then on the operands in order. *)
  let destination : _ Build_form.destination =
    match destination with
    | Bytes_in place -> Bytes_in (f place)
    | Bits_in place -> Bits_in (f place)
    | Bytes_heap -> Bytes_heap
    | Writer place -> Writer (f place)
  in
  let segment (segment : _ Typed_tree.build_segment) :
      _ Typed_tree.build_segment =
    let operand : _ Typed_tree.build_term =
      match segment.operand with
      | Build_operand e -> Build_operand (f e)
      | Build_literal literal -> Build_literal literal
      | Build_zeros -> Build_zeros
    in
    { segment with operand }
  in
  (destination, List.map segment segments)
