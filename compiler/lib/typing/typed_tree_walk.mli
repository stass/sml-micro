(** Typed_tree_walk: the expressions a rule, a clause or a build holds, in
    the order they run, for the passes that visit each expression of a
    typed tree without caring which part of a rule or a build it is. *)

(** The guard, if any, then the body. *)
val rule_exps :
  ('operation, 'literal, 'label) Typed_tree.rule_of ->
  ('operation, 'literal, 'label) Typed_tree.exp_of list

(** The binders of a bit pattern's fields, each with its type, in field
    order. *)
val bit_binders : Bit_pattern.field list -> (Value_var.t * Types.t) list

(** The variables a pattern binds, each with its type, in pattern order. *)
val pattern_binders : Typed_tree.pat -> (Value_var.t * Types.t) list

(** The variables a bit pattern's fields pin, each with the type its field
    binds, in field order. *)
val bit_pins : Bit_pattern.field list -> (Value_var.t * Types.t) list

(** The guard, if any, then the body. *)
val clause_exps :
  ('operation, 'literal, 'label) Typed_tree.clause_of ->
  ('operation, 'literal, 'label) Typed_tree.exp_of list

(** The operands of a build's segments, in the order they run. *)
val build_operands : 'exp Typed_tree.build_segment list -> 'exp list

(** The expressions a build holds, in the order they run: the region or
    writer, if its destination takes one, then each segment's operand. *)
val build_exps :
  'exp Build_form.destination -> 'exp Typed_tree.build_segment list -> 'exp list

(** The variables the sizes of a build's segments read, in source order,
    each as often as it is read. *)
val build_size_vars : _ Typed_tree.build_segment list -> Value_var.t list

(** [map_build f destination segments]: the build with [f] applied to each
    expression it holds, in the order they run. *)
val map_build :
  ('a -> 'b) ->
  'a Build_form.destination ->
  'a Typed_tree.build_segment list ->
  'b Build_form.destination * 'b Typed_tree.build_segment list
