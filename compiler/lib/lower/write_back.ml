(* Write_back: the evaluator run over the typed tree, then one walk that
   replaces each use of a binder bound to a primitive by the primitive.  The
   result keeps the tree and the values it was evaluated to together.
   Binders are unique, so no scope is tracked: a local binder is never
   among the top-level bindings. *)

let primitives (bindings : Eval.binding list) =
  List.fold_left
    (fun found (binding : Eval.binding) ->
      match binding.value with
      | Function (Primitive_function { primitive; ty = _ }) ->
          Binder_map.add binding.var primitive found
      | Function (Closure _ | Recursive _ | Constructor_function _)
      | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _ ->
          found)
    Binder_map.empty bindings

let rec exp primitives (node : Typed_tree.exp) : Typed_tree.exp =
  let exp = exp primitives in
  let rule = rule primitives in
  let desc : Typed_tree.exp_desc =
    match node.desc with
    | Var var -> (
        match Binder_map.find_opt var primitives with
        | Some primitive -> Operation primitive
        | None -> node.desc)
    | (Literal _ | Con _ | Operation _) as desc -> desc
    | Tuple parts -> Tuple (List.map exp parts)
    | Select { label; record } -> Select { label; record = exp record }
    | Record fields ->
        Record
          (List.map
             (fun (field : _ Ast.field) ->
               { field with value = exp field.value })
             fields)
    | Sequence parts -> Sequence (List.map exp parts)
    | List elements -> List (List.map exp elements)
    | Let { decs; body } ->
        Let { decs = List.map (dec primitives) decs; body = exp body }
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
    | Case { subject; rules } ->
        Case { subject = exp subject; rules = List.map rule rules }
    | Fn rules -> Fn (List.map rule rules)
  in
  { node with desc }

and rule primitives (rule : Typed_tree.rule) : Typed_tree.rule =
  { rule with body = exp primitives rule.body }

and dec primitives (node : Typed_tree.dec) : Typed_tree.dec =
  let desc : Typed_tree.dec_desc =
    match node.desc with
    | Val bindings ->
        Val
          (List.map
             (fun (binding : Typed_tree.val_binding) ->
               { binding with definition = exp primitives binding.definition })
             bindings)
    | Fun group ->
        Fun
          {
            group with
            functions = List.map (function_binding primitives) group.functions;
          }
    | Local { hidden; visible } ->
        Local
          {
            hidden = List.map (dec primitives) hidden;
            visible = List.map (dec primitives) visible;
          }
    | (Datatype _ | Abbreviation | Open) as desc -> desc
  in
  { node with desc }

and function_binding primitives (binding : Typed_tree.function_binding) =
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
                clause_body = exp primitives clause.desc.clause_body;
              };
          })
        binding.clauses;
  }

type t = {
  typed : Typed_tree.program;
  environment : Env.t;
  bindings : Eval.binding list;
}

let program checked =
  let ({ typed; environment } : Infer.closed) =
    Match_check.closed_program checked
  in
  match Eval.program typed with
  | { stopped = Some stopped; bindings = _; steps = _ } -> Error stopped
  | { stopped = None; bindings; steps = _ } ->
      Ok
        {
          typed = List.map (dec (primitives bindings)) typed;
          environment;
          bindings;
        }

let typed t = t.typed
let environment t = t.environment
let bindings t = t.bindings
