(* Typed_tree_walk: the expressions of a rule or a clause, guard first,
   as a guard runs before its body. *)

let rule_exps (rule : _ Typed_tree.rule_of) =
  Option.to_list rule.guard @ [ rule.body ]

let clause_exps (clause : _ Typed_tree.clause_of) =
  Option.to_list clause.clause_guard @ [ clause.clause_body ]

let bit_binders (fields : Typed_tree.bit_field list) =
  List.filter_map
    (fun (field : Typed_tree.bit_field) ->
      match field.term with
      | Bit_bind { var; ty } -> Some (var, ty)
      | Bit_skip | Bit_literal _ | Bit_pin _ -> None)
    fields
