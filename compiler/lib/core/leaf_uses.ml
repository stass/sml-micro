(* Leaf_uses: one walk over every place a core program names a leaf
   type.  Every variant is matched with each constructor named and every
   record destructured with each field named, so a new place, a
   constructor or a field, does not compile until this walk names it.
   It lists the nested blocks of a match and a decision itself, beside
   the variables their patterns, joins and cases bind, rather than through
   Core_tree.sub_blocks: Layout numbers the object types in the order
   this walk first names them, and Call_limits reports the first leaf it
   refuses, so the order (binders and blocks interleaved, a decision's
   joins before its tree) is part of the output. *)

let var visit v = visit (Core_name.var_type v) (Core_name.var_span v)

let rec pattern visit (p : Core_ir.pattern) =
  match p with
  | Pat_wildcard | Pat_constant _ | Pat_length _ -> ()
  | Pat_constructor { constructor = _; payload } ->
      List.iter (pattern visit) payload
  | Pat_bind { var = bound; pattern = inner } ->
      var visit bound;
      pattern visit inner
  | Pat_bits bits -> List.iter (var visit) (Core_ir.bound_by_bits bits)

let rec block visit ({ bindings; result = _ } : Core_ir.block) =
  List.iter (binding visit) bindings

and binding visit ({ defined; computation = c; span } : Core_ir.binding) =
  List.iter (var visit) defined;
  computation visit span c

and computation visit span (c : Core_ir.computation) =
  match c with
  | Operation { operation = _; at; left = _; right = _ } -> visit at span
  | Integer_operation { operation = _; at; left = _; right = _ } ->
      visit (Integer at) span
  | Convert { from; into; misfit = _; operand = _ } ->
      visit from span;
      visit into span
  | Reverse_bytes { at; count = _; operand = _ } | Check_field { at; field = _; operand = _ } ->
      visit (Integer at) span
  | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Build _ | Build_step _ | Message_step _
  | Call_with_environment _ | Fn _ | Call_value _ | Scoped_call _ -> ()
  | Match { subjects = _; rules } -> List.iter (rule visit) rules
  | Decide { joins; tree = decision } ->
      List.iter (join visit) joins;
      tree visit decision
  | Region_block { region = _; limit = _; body } -> block visit body

and rule visit ({ patterns; guard; body } : Core_ir.rule) =
  List.iter (pattern visit) patterns;
  Option.iter (given visit) guard;
  block visit body

and given visit ({ test; gives } : Core_ir.guard) =
  block visit test;
  List.iter (var visit) gives

and join visit ({ join_parameters; join_body } : Core_ir.join) =
  List.iter (var visit) join_parameters;
  block visit join_body

and tree visit (t : Core_ir.tree) =
  match t with
  | Jump _ -> ()
  | Switch { subject = _; cases; default } ->
      List.iter (case visit) cases;
      Option.iter (tree visit) default
  | Guard { guard; pass; fail } ->
      given visit guard;
      tree visit pass;
      tree visit fail
  | Test { test; pass; fail } ->
      block visit test;
      tree visit pass;
      tree visit fail
  | Step { step; gives; next } ->
      block visit step;
      List.iter (var visit) gives;
      tree visit next

and case visit (c : Core_ir.case) =
  match c with
  | Value_case { value = _; tree = next } -> tree visit next
  | Constructor_case { constructor = _; fields; tree = next } ->
      List.iter (Option.iter (var visit)) fields;
      tree visit next

let datatype visit
    ({ declared; exemption = _; constructors } : Core_ir.datatype_declaration) =
  let span = Core_type.datatype_span declared in
  List.iter
    (fun ({ constructor_name = _; payload_types } :
           Core_ir.constructor_declaration) ->
      List.iter (fun leaf -> visit leaf span) payload_types)
    constructors

let func visit
    ({ name; region = _; parameters; captured = _; results; marks = _; annotations = _; body } : Core_ir.func) =
  let span = Core_name.func_span name in
  List.iter (fun leaf -> visit leaf span) results;
  List.iter (var visit) parameters;
  block visit body

(* A constant object names its type, and through its contents the
   types of the objects it references. *)
let constant_object visit
    ({ object_id = _; object_type; contents = _; span } :
      Core_ir.constant_object) =
  visit object_type span

let iter ({ datatypes; functions; entries = _; objects } : Core_ir.program)
    visit =
  List.iter (datatype visit) datatypes;
  List.iter (func visit) functions;
  List.iter (constant_object visit) objects
