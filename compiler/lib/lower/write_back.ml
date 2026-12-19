(* Write_back: the evaluator run over the typed tree, then one walk that
   replaces each use of a binder bound to a primitive, and each use
   written as a primitive, by that primitive, or by its body's binder
   where lowering compiles the primitive as Basis code (a binder bound to
   such a primitive goes straight to the body); and each use of a binder
   bound to a top-level [fun] by that function's binder, and of one bound
   to a constructor by that constructor.  Before the evaluator runs, each
   top-level [val f = fn rules] becomes the function [f].  The result
   keeps the tree and the values it was evaluated to together.  Binders are unique, so no scope is tracked: a local binder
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

(* A top-level [val] whose pattern is a variable and whose definition is
   directly a [fn], [val f = fn rules], as the function [f]: a group of
   its own whose clauses are the rules, one parameter each, as [val rec]
   gives.  [f] is then a known function, called directly where it is
   applied and used as a value as any top-level [fun] is. *)
let fn_function (binding : Typed_tree.val_binding) =
  let clause (rule : Typed_tree.rule) : Typed_tree.clause Ast.node =
    {
      desc =
        {
          params = [ rule.pat ];
          clause_guard = rule.guard;
          clause_body = rule.body;
        };
      span = { rule.pat.span with stop = rule.body.span.stop };
    }
  in
  match binding.pattern.desc with
  | Pat_bind var -> (
      match binding.definition.desc with
      | Fn rules ->
          Some
            ({
               var;
               function_ty = binding.pattern.ty;
               clauses = List.map clause rules;
             }
              : Typed_tree.function_binding)
      | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _
      | Record _ | Sequence _ | List _ | Let _ | Apply _ | Andalso _
      | Orelse _ | If _ | While _ | Case _ ->
          None)
  | Pat_wildcard | Pat_literal _ | Pat_as _ | Pat_con _ | Pat_tuple _
  | Pat_list _ | Pat_record _ ->
      None

(* A top-level declaration with each [val] that [fn_function] makes a
   function as a group of its own, after the rest of its [val]: a [fn]
   is a value with no effect, and the other bindings of a
   [val ... and ...] cannot name it, so the order does not matter.  Run
   before the evaluator, which then gives [f] and every alias of it the
   value of the function [f]. *)
let rec functions_of_fns (node : Typed_tree.dec) : Typed_tree.dec list =
  match node.desc with
  | Val bindings ->
      let made, kept =
        List.partition_map
          (fun (binding : Typed_tree.val_binding) ->
            match fn_function binding with
            | Some func -> Left (binding.generalized, func)
            | None -> Right binding)
          bindings
      in
      let group (generalized, func) : Typed_tree.dec =
        { node with desc = Fun { functions = [ func ]; generalized } }
      in
      let kept =
        match kept with
        | [] -> []
        | _ :: _ -> [ { node with desc = Typed_tree.Val kept } ]
      in
      kept @ List.map group made
  | Local { hidden; visible } ->
      [
        {
          node with
          desc =
            Local
              {
                hidden = List.concat_map functions_of_fns hidden;
                visible = List.concat_map functions_of_fns visible;
              };
        };
      ]
  | Fun _ | Datatype _ -> [ node ]

(* What a top-level binder's value makes each use of it: the primitive
   the value is, the top-level function it is, or the constructor it is. *)
type use =
  | Primitive_value of Primitive.t
  | Function_value of Value_var.t
  | Constructor_value of Constructor.t

(* What the walk reads: the Basis's bodies, and the use each top-level
   binder that is written back becomes. *)
type context = { bodies : Basis_bodies.t; uses : use Binder_map.t }

(* What a use of each top-level binder becomes: the primitive its value
   is, or the top-level function its value is (an alias such as
   [val not = Bool.not]; the evaluator gives every alias in a chain the
   function's value itself, and a function's own binder maps to itself).
   A constructor is that constructor: monomorphization knows every
   datatype of the program, one declared inside a [let] of a top-level
   definition included, so the constructor names its datatype wherever
   it is used.  A function with arguments supplied, of a nested [fun], or
   of a [fn] stays a value. *)
let uses_of typed (bindings : Eval.binding list) =
  let functions = List.fold_left top_level_functions Binder_map.empty typed in
  List.fold_left
    (fun found (binding : Eval.binding) ->
      match binding.value with
      | Function (Primitive_function primitive) ->
          Binder_map.add binding.var (Primitive_value primitive) found
      | Function (Recursive { name; supplied = []; _ })
        when Binder_map.mem name functions ->
          Binder_map.add binding.var (Function_value name) found
      | Function (Constructor_function con) ->
          Binder_map.add binding.var (Constructor_value con) found
      | Function (Closure _ | Recursive _)
      | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
      | Ref _ | Array _ | Vector _ ->
          found)
    Binder_map.empty bindings

(* What a use of [primitive] is in the tree monomorphization reads: a use
   of its body's binder, at the type of the use, if lowering compiles it as
   Basis code; the primitive otherwise.  Every use of a primitive, written
   as one or through an alias, passes here, so an application, a use as a
   value and an alias alike reach the body as an ordinary known function,
   and nothing after this walk meets a primitive with a body. *)
let primitive_use bodies primitive : Typed_tree.exp_desc =
  match Basis_bodies.body bodies primitive with
  | Some body -> Var body
  | None -> Operation primitive

let rec exp ({ bodies; uses } as cx) (node : Typed_tree.exp) : Typed_tree.exp =
  let exp = exp cx in
  let rule = rule cx in
  let desc : Typed_tree.exp_desc =
    match node.desc with
    | Var var -> (
        match Binder_map.find_opt var uses with
        | Some (Primitive_value primitive) -> primitive_use bodies primitive
        | Some (Function_value name) -> Var name
        | Some (Constructor_value con) -> Con con
        | None -> node.desc)
    | Operation primitive -> primitive_use bodies primitive
    | (Literal _ | Con _) as desc -> desc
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
        Let { decs = List.map (dec cx) decs; body = exp body }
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

and rule cx (rule : Typed_tree.rule) : Typed_tree.rule =
  { rule with guard = Option.map (exp cx) rule.guard; body = exp cx rule.body }

and dec cx (node : Typed_tree.dec) : Typed_tree.dec =
  let desc : Typed_tree.dec_desc =
    match node.desc with
    | Val bindings ->
        Val
          (List.map
             (fun (binding : Typed_tree.val_binding) ->
               { binding with definition = exp cx binding.definition })
             bindings)
    | Fun group ->
        Fun
          {
            group with
            functions = List.map (function_binding cx) group.functions;
          }
    | Local { hidden; visible } ->
        Local
          {
            hidden = List.map (dec cx) hidden;
            visible = List.map (dec cx) visible;
          }
    | Datatype _ as desc -> desc
  in
  { node with desc }

and function_binding cx (binding : Typed_tree.function_binding) =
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
                clause_guard = Option.map (exp cx) clause.desc.clause_guard;
                clause_body = exp cx clause.desc.clause_body;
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
  let ({ typed; basis; environment } : Infer.closed) =
    Match_check.closed_program checked
  in
  let typed = List.concat_map functions_of_fns typed in
  match Eval.program typed with
  | { stopped = Some stopped; bindings = _; steps = _; entry = _ } ->
      Error stopped
  | { stopped = None; bindings; steps = _; entry = _ } ->
      let cx =
        {
          bodies = Basis_bodies.resolve basis;
          uses = uses_of typed bindings;
        }
      in
      Ok
        {
          typed = List.map (dec cx) typed;
          environment;
          bindings;
        }

let typed t = t.typed
let environment t = t.environment
let bindings t = t.bindings
