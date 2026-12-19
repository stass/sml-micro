(* Write_back: the evaluator run over the typed tree, then one walk that
   replaces each use of a binder bound to a primitive by the primitive,
   and each use of a binder bound to a top-level [fun] by that function's
   binder.  The result keeps the tree and the values it was evaluated to
   together.  Binders are unique, so no scope is tracked: a local binder
   is never among the top-level bindings.  A use written as a top-level
   [fun] may stand where the source cannot name that fun (its group in a
   [local]'s hidden part): monomorphization knows every top-level [fun],
   hidden ones included, and none needs an enclosing instance. *)

(* The binders of the program's top-level [fun] groups, the hidden part of
   a [local] included: the functions monomorphization knows. *)
let rec top_level_functions found (dec : Typed_tree.dec) =
  match dec.desc with
  | Fun { functions; _ } ->
      List.fold_left
        (fun found (binding : Typed_tree.function_binding) ->
          Binder_map.add binding.var () found)
        found functions
  | Local { hidden; visible } ->
      List.fold_left top_level_functions found (hidden @ visible)
  | Val _ | Datatype _ -> found

(* What a use of each top-level binder becomes: the primitive its value
   is, or the top-level function its value is (an alias such as
   [val not = Bool.not]; the evaluator gives every alias in a chain the
   function's value itself, and a function's own binder maps to itself).
   A function with arguments supplied, or of a nested [fun], stays a
   value. *)
let uses_of typed (bindings : Eval.binding list) =
  let functions = List.fold_left top_level_functions Binder_map.empty typed in
  List.fold_left
    (fun found (binding : Eval.binding) ->
      match binding.value with
      | Function (Primitive_function primitive) ->
          Binder_map.add binding.var (Typed_tree.Operation primitive) found
      | Function (Recursive { name; supplied = []; _ })
        when Binder_map.mem name functions ->
          Binder_map.add binding.var (Typed_tree.Var name) found
      | Function (Closure _ | Recursive _ | Constructor_function _)
      | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
      | Ref _ | Array _ | Vector _ ->
          found)
    Binder_map.empty bindings

let rec exp uses (node : Typed_tree.exp) : Typed_tree.exp =
  let exp = exp uses in
  let rule = rule uses in
  let desc : Typed_tree.exp_desc =
    match node.desc with
    | Var var -> (
        match Binder_map.find_opt var uses with
        | Some desc -> desc
        | None -> node.desc)
    | (Literal _ | Con _ | Operation _) as desc -> desc
    | Tuple parts -> Tuple (List.map exp parts)
    | Select { label; record } -> Select { label; record = exp record }
    | Record fields ->
        Record
          (List.map
             (fun (field : (_, _) Typed_tree.field) ->
               { field with value = exp field.value })
             fields)
    | Sequence parts -> Sequence (List.map exp parts)
    | List elements -> List (List.map exp elements)
    | Let { decs; body } ->
        Let { decs = List.map (dec uses) decs; body = exp body }
    | Apply { func; arg } -> Apply { func = exp func; arg = exp arg }
    | Andalso { left; right } -> Andalso { left = exp left; right = exp right }
    | Orelse { left; right } -> Orelse { left = exp left; right = exp right }
    | If { condition; consequent; alternative } ->
        If
          {
            condition = exp condition;
            consequent = exp consequent;
            alternative = exp alternative;
          }
    | While { condition; body } ->
        While { condition = exp condition; body = exp body }
    | Case { subject; rules; written } ->
        Case { subject = exp subject; rules = List.map rule rules; written }
    | Fn rules -> Fn (List.map rule rules)
  in
  { node with desc }

and rule uses (rule : Typed_tree.rule) : Typed_tree.rule =
  { rule with body = exp uses rule.body }

and dec uses (node : Typed_tree.dec) : Typed_tree.dec =
  let desc : Typed_tree.dec_desc =
    match node.desc with
    | Val bindings ->
        Val
          (List.map
             (fun (binding : Typed_tree.val_binding) ->
               { binding with definition = exp uses binding.definition })
             bindings)
    | Fun group ->
        Fun
          {
            group with
            functions = List.map (function_binding uses) group.functions;
          }
    | Local { hidden; visible } ->
        Local
          {
            hidden = List.map (dec uses) hidden;
            visible = List.map (dec uses) visible;
          }
    | Datatype _ as desc -> desc
  in
  { node with desc }

and function_binding uses (binding : Typed_tree.function_binding) =
  {
    binding with
    clauses =
      List.map
        (fun (clause : Typed_tree.clause Ast.node) ->
          {
            clause with
            desc =
              {
                clause.desc with
                clause_body = exp uses clause.desc.clause_body;
              };
          })
        binding.clauses;
  }

type t = {
  typed : Typed_tree.program;
  basis : Typed_tree.program;
  environment : Env.t;
  bindings : Eval.binding list;
}

let program checked =
  let ({ typed; basis; environment } : Infer.closed) =
    Match_check.closed_program checked
  in
  match Eval.program typed with
  | { stopped = Some stopped; bindings = _; steps = _; entry = _ } ->
      Error stopped
  | { stopped = None; bindings; steps = _; entry = _ } ->
      Ok
        {
          typed = List.map (dec (uses_of typed bindings)) typed;
          basis;
          environment;
          bindings;
        }

let typed t = t.typed
let basis t = t.basis
let environment t = t.environment
let bindings t = t.bindings
