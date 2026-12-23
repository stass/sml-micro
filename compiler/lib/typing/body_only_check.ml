module Var_map = Map.Make (Value_var)
module Var_set = Set.Make (Value_var)

(* What a top-level binder of the Basis stands for: the expression a use
   of it runs, or the clauses of its function. *)
type definition =
  | Defined_by of Typed_tree.exp
  | Function of Typed_tree.function_binding

let rec pattern_vars (pat : Typed_tree.pat) =
  match pat.desc with
  | Pat_wildcard | Pat_literal _ | Pat_con { arg = None; _ } -> []
  | Pat_bits { fields; _ } -> List.map fst (Typed_tree_walk.bit_binders fields)
  | Pat_bind var -> [ var ]
  | Pat_as { var; pat } -> var :: pattern_vars pat
  | Pat_con { arg = Some arg; _ } -> pattern_vars arg
  | Pat_tuple parts | Pat_list parts -> List.concat_map pattern_vars parts
  | Pat_record fields ->
      List.concat_map
        (fun (field : (_, _) Typed_tree.field) -> pattern_vars field.value)
        fields

(* The definition of every binder the Basis declares at its top level,
   in a structure or in either part of a [local] alike. *)
let rec add_definitions definitions (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.fold_left
        (fun definitions (binding : Typed_tree.val_binding) ->
          List.fold_left
            (fun definitions var ->
              Var_map.add var (Defined_by binding.definition) definitions)
            definitions
            (pattern_vars binding.pattern))
        definitions bindings
  | Fun { functions; _ } ->
      List.fold_left
        (fun definitions (binding : Typed_tree.function_binding) ->
          Var_map.add binding.var (Function binding) definitions)
        definitions functions
  | Datatype _ -> definitions
  | Local { hidden; visible } ->
      List.fold_left add_definitions definitions (hidden @ visible)

(* Stops with the internal error that names [path], newest step first:
   the visible name, then each binder the walk went through to the
   body-only primitive [named]. *)
let failure path named =
  Internal_error.unlocated
    (Printf.sprintf
       "the Basis reaches the body-only primitive %s other than through a \
        primitive with a body: %s -> %s"
       (Primitive.name named)
       (String.concat " -> " (List.rev path))
       (Primitive.name named))

(* The walk keeps the binders already visited, so each definition is
   walked once whatever reaches it, and a recursive group ends. *)
type walk = { definitions : definition Var_map.t; mutable visited : Var_set.t }

let rec visit walk path var =
  if not (Var_set.mem var walk.visited) then (
    walk.visited <- Var_set.add var walk.visited;
    match Var_map.find_opt var walk.definitions with
    | None -> ()
    | Some (Defined_by exp) -> walk_exp walk path exp
    | Some (Function binding) ->
        List.iter
          (fun (clause : Typed_tree.clause Ast.node) ->
            Option.iter (walk_exp walk path) clause.desc.clause_guard;
            walk_exp walk path clause.desc.clause_body)
          binding.clauses)

and walk_exp walk path (exp : Typed_tree.exp) =
  let each = List.iter (walk_exp walk path) in
  match exp.desc with
  | Var var -> visit walk (Value_var.name var :: path) var
  | Operation (Named named) when Primitive.body_only named -> failure path named
  | Operation (Named _ | Overloaded _ | Service _) | Literal _ | Con _ -> ()
  | Tuple parts | Sequence parts | List parts -> each parts
  | Select { record; _ } -> each [ record ]
  | Record fields ->
      each (List.map (fun (field : (_, _) Typed_tree.field) -> field.value) fields)
  | Let { decs; body } ->
      List.iter (walk_dec walk path) decs;
      each [ body ]
  | Apply { func; arg } -> each [ func; arg ]
  | Andalso { left; right } | Orelse { left; right } -> each [ left; right ]
  | If { condition; consequent; alternative } ->
      each [ condition; consequent; alternative ]
  | While { condition; body } -> each [ condition; body ]
  | Case { subject; rules; written = _ } ->
      each (subject :: List.concat_map Typed_tree_walk.rule_exps rules)
  | Fn rules -> each (List.concat_map Typed_tree_walk.rule_exps rules)
  | Region_block { limit; body; region = _ } -> each [ limit; body ]
  | At { exp; _ } -> each [ exp ]
  | Build { destination; segments } ->
      each (Typed_tree_walk.build_exps destination segments)
  | Parse { subject; on_done; on_need; on_bad; _ } ->
      each [ subject; on_done; on_need; on_bad ]

(* A declaration nested in an expression is part of it. *)
and walk_dec walk path (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.iter
        (fun (binding : Typed_tree.val_binding) ->
          walk_exp walk path binding.definition)
        bindings
  | Fun { functions; _ } ->
      List.iter
        (fun (binding : Typed_tree.function_binding) ->
          List.iter
            (fun (clause : Typed_tree.clause Ast.node) ->
              Option.iter (walk_exp walk path) clause.desc.clause_guard;
              walk_exp walk path clause.desc.clause_body)
            binding.clauses)
        functions
  | Datatype _ -> ()
  | Local { hidden; visible } -> List.iter (walk_dec walk path) (hidden @ visible)

(* Every value a binding of the environment holds, with its name
   qualified by the structures it is in. *)
let rec visible_values qualifier (binding : Env.binding) =
  match binding with
  | Value_name { name; entry = Value { var; _ } } -> [ (qualifier ^ name, var) ]
  | Value_name
      { entry = Constructor _ | Constructor_value _ | Primitive _ | Build _; _ }
  | Type_name _ ->
      []
  | Structure_name { name; structure } ->
      List.concat_map (visible_values (qualifier ^ name ^ ".")) (Env.bindings structure)
  | Opened structure -> List.concat_map (visible_values qualifier) (Env.bindings structure)

let check basis leaves =
  let walk =
    {
      definitions = List.fold_left add_definitions Var_map.empty basis;
      visited = Var_set.empty;
    }
  in
  List.iter
    (fun (name, var) -> visit walk [ name ] var)
    (List.concat_map (visible_values "") leaves)
