(** Typed_tree_walk: the expressions a rule or a clause holds, in the order
    they run, for the passes that visit each expression of a typed tree
    without caring which part of a rule it is. *)

(** The guard, if any, then the body. *)
val rule_exps :
  ('operation, 'literal, 'label) Typed_tree.rule_of ->
  ('operation, 'literal, 'label) Typed_tree.exp_of list

(** The binders of a bit pattern's fields, each with its type, in field
    order. *)
val bit_binders : Typed_tree.bit_field list -> (Value_var.t * Types.t) list

(** The guard, if any, then the body. *)
val clause_exps :
  ('operation, 'literal, 'label) Typed_tree.clause_of ->
  ('operation, 'literal, 'label) Typed_tree.exp_of list
