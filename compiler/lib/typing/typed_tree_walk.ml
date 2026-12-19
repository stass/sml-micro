(* Typed_tree_walk: the expressions of a rule or a clause, guard first,
   as a guard runs before its body. *)

let rule_exps (rule : _ Typed_tree.rule_of) =
  Option.to_list rule.guard @ [ rule.body ]

let clause_exps (clause : _ Typed_tree.clause_of) =
  Option.to_list clause.clause_guard @ [ clause.clause_body ]
