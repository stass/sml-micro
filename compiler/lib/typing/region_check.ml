(* Region_check: the rules on region names and on the types that hold
   [region] (see the interface).  The walk carries the region names of the
   current function body that are open at each point, innermost first; a
   [fn] rule or a [fun] clause starts its own list from its region
   parameter.  Entry points: [known], [dec], [instance],
   [unwritten_limit], [first_use].  Callers: Infer, Driver.

   Bounds.  A type can be exponentially larger than the program that
   spells it, held in shared parts: [int p p ... p], with
   [type 'a p = 'a * 'a], is a tree of 2^n nodes made of n + 1 parts.
   Whether a part is a value type, or mentions no [region], depends only
   on that part, so one check of one type remembers the parts with parts
   of their own that it has found to have the property, by physical
   identity, and does not read them again.  [Hashtbl.hash] reads only the
   top of a part, so parts alike in shape share a key, and a copied tree
   holds many of them apart in memory; the table keeps only the [recent]
   parts last found under each key, so a search costs at most [recent]
   comparisons.  A part met again soon after it was found, as each part
   of a doubled type is, is still there, so such a check takes time in
   proportion to the parts it meets, not to the type as a tree; a type
   made to push its shared parts out is read again and refused by the
   budget.  Each check spends a typing budget, a step for each part it
   meets, and goes no deeper than [Types.max_depth] (the walk recurses on
   the native stack).  Past either, the declaration is refused with that
   bound's diagnostic at the span the check was made for.  [dec] and
   [instance] spend the inference's budget; [first_use] runs after typing
   on a budget of its own for the whole program. *)

open Typed_tree
module Var_map = Map.Make (Value_var)

(* The known functions whose region parameter comes before their last
   parameter, each with the number of parameters it declares. *)
type known = { mutable region_first : int Var_map.t }

let known () = { region_first = Var_map.empty }

exception Refused of Type_error.t

let refuse span problem =
  raise (Refused { Type_error.span; problem = Region problem })

(* The parts found under one key that the table keeps. *)
let recent = 16

(* One check of one type, made for the construct at [span], on the budget
   of [cx]: past a bound, it refuses the declaration there.  [found] holds,
   under each key, the [recent] parts it found last to have its property,
   newest first. *)
type walk = {
  cx : Types.cx;
  span : Span.t;
  found : (int, Types.t list) Hashtbl.t;
}

let walk cx span = { cx; span; found = Hashtbl.create 16 }

let beyond (walk : walk) bound =
  raise (Refused { Type_error.span = walk.span; problem = Beyond_bound bound })

(* One part of a type, [depth] deep, read: a step. *)
let step walk depth =
  if depth > Types.max_depth then beyond walk Too_deep;
  match Types.charge walk.cx 1 with
  | Within () -> ()
  | Beyond bound -> beyond walk bound

(* Whether [t], a part with parts of its own, has the property: found so
   before, or answered by [check ()] and remembered when it holds. *)
let recalled walk t check =
  let key = Hashtbl.hash t in
  let found = Option.value (Hashtbl.find_opt walk.found key) ~default:[] in
  List.memq t found
  ||
  let answer = check () in
  if answer then
    Hashtbl.replace walk.found key (t :: List.take (recent - 1) found);
  answer

let field_types fields = List.map (fun (f : Types.field) -> f.field_ty) fields

(* A type a value may have: no part of it is [region], except the
   argument of a function type ([argument_type]). *)
let rec value_type walk depth t =
  step walk depth;
  (not (Types.is_region t))
  &&
  let value_parts parts =
    recalled walk t (fun () -> List.for_all (value_type walk (depth + 1)) parts)
  in
  match Types.view t with
  | Variable _ | Constructed { args = []; _ } | Tuple [] -> true
  | Constructed { args; _ } -> value_parts args
  | Tuple components -> value_parts components
  | Record fields -> value_parts (field_types fields)
  | Function { domain; range } ->
      recalled walk t (fun () ->
          argument_type walk (depth + 1) domain
          && value_type walk (depth + 1) range)

(* The argument of a function type: a value type, [region], or a tuple
   with at most one [region] component and value types for the rest. *)
and argument_type walk depth t =
  Types.is_region t
  ||
  match Types.view t with
  | Tuple components ->
      step walk depth;
      let regions = List.filter Types.is_region components in
      List.compare_length_with regions 1 <= 0
      && List.for_all
           (fun c -> Types.is_region c || value_type walk (depth + 1) c)
           components
  | Variable _ | Constructed _ | Record _ | Function _ ->
      value_type walk depth t

let check_type cx span ty =
  if not (value_type (walk cx span) 0 ty) then
    refuse span (Type_holds_region ty)

let is_one var = List.exists (Value_var.equal var)

(* [var], a region name, used other than after [at] or as an argument. *)
let misused regions span var =
  let name = Value_var.name var in
  if is_one var regions then refuse span (Region_as_value name)
  else refuse span (Region_out_of_scope name)

(* [var], a region name, after [at] or as an argument of a call: it must
   be the innermost region open in this function body. *)
let named regions span var =
  match regions with
  | innermost :: _ when Value_var.equal innermost var -> ()
  | innermost :: _ when is_one var regions ->
      refuse span
        (Not_innermost
           { named = Value_var.name var; innermost = Value_var.name innermost })
  | _ -> refuse span (Region_out_of_scope (Value_var.name var))

(* What the walk looks for in an expression's shape. *)
type shape =
  | Applied of { func : exp; arg : exp }
  | Variable of Value_var.t
  | Components of exp list  (** a tuple *)
  | Other

let shape (e : exp) =
  match e.desc with
  | Apply { func; arg } -> Applied { func; arg }
  | Var var -> Variable var
  | Tuple components -> Components components
  | Literal _ | Con _ | Operation _ | Select _ | Record _ | Sequence _
  | List _ | Let _ | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _
  | Region_block _ | At _ ->
      Other

let region_var (e : exp) =
  match shape e with
  | Variable var -> if Types.is_region e.ty then Some var else None
  | Applied _ | Components _ | Other -> None

(* The binders of a parameter pattern that are its region parameter: the
   pattern itself, or a component of its tuple. *)
let parameter_regions (p : pat) =
  let whole (p : pat) =
    match p.desc with
    | Pat_bind var -> if Types.is_region p.ty then [ var ] else []
    | Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_tuple _ | Pat_record _
    | Pat_list _ | Pat_as _ ->
        []
  in
  match p.desc with
  | Pat_tuple components -> List.concat_map whole components
  | Pat_wildcard | Pat_literal _ | Pat_bind _ | Pat_con _ | Pat_record _
  | Pat_list _ | Pat_as _ ->
      whole p

let rec pattern cx ~parameters (p : pat) =
  match p.desc with
  | Pat_bind var -> binder cx ~parameters p var
  | Pat_as { var; pat } ->
      binder cx ~parameters p var;
      pattern cx ~parameters pat
  | Pat_wildcard | Pat_literal _ -> ()
  | Pat_con { arg; _ } -> Option.iter (pattern cx ~parameters) arg
  | Pat_tuple ps | Pat_list ps -> List.iter (pattern cx ~parameters) ps
  | Pat_record fields ->
      List.iter (fun (f : _ field) -> pattern cx ~parameters f.value) fields

and binder cx ~parameters (p : pat) var =
  if not (Types.is_region p.ty && is_one var parameters) then
    check_type cx p.span p.ty

(* A function body: [params] are its parameter patterns, of which at most
   one binder is a region, which is then the only region open at its
   start. *)
let function_body cx span params =
  match List.concat_map parameter_regions params with
  | ([] | [ _ ]) as regions ->
      List.iter (pattern cx ~parameters:regions) params;
      regions
  | _ :: _ :: _ -> refuse span Region_parameters

let rec exp cx known regions (e : exp) =
  match region_var e with
  | Some var -> misused regions e.span var
  | None -> (
      check_type cx e.span e.ty;
      let each = List.iter (exp cx known regions) in
      match e.desc with
      | Var var -> unapplied known e.span var 0
      | Literal _ | Con _ | Operation _ -> ()
      | Tuple es | Sequence es | List es -> each es
      | Select { record; _ } -> exp cx known regions record
      | Record fields -> each (List.map (fun (f : _ field) -> f.value) fields)
      | Let { decs; body } ->
          List.iter (dec_in cx known regions) decs;
          exp cx known regions body
      | Andalso { left; right } | Orelse { left; right } -> each [ left; right ]
      | If { condition; consequent; alternative } ->
          each [ condition; consequent; alternative ]
      | While { condition; body } -> each [ condition; body ]
      | Case { subject; rules; written = _ } ->
          exp cx known regions subject;
          List.iter
            (fun (r : rule) ->
              pattern cx ~parameters:[] r.pat;
              each (Typed_tree_walk.rule_exps r))
            rules
      | Fn rules ->
          List.iter
            (fun (r : rule) ->
              let regions = function_body cx r.pat.span [ r.pat ] in
              List.iter (exp cx known regions) (Typed_tree_walk.rule_exps r))
            rules
      | Region_block { region; body; limit = _ } ->
          exp cx known (region :: regions) body
      | At { exp = placed; region } ->
          named regions e.span region;
          exp cx known regions placed
      | Apply _ -> application cx known regions e)

(* [f a1 ... ak], one spine: a region may stand as an argument or a
   component of one. *)
and application cx known regions (e : exp) =
  let rec spine (e : exp) args =
    match shape e with
    | Applied { func; arg } ->
        (match args with
        | [] -> () (* [exp] checked the outermost node's type *)
        | _ :: _ -> check_type cx e.span e.ty);
        spine func (arg :: args)
    | Variable _ | Components _ | Other -> (e, args)
  in
  let head, args = spine e [] in
  (match shape head with
  | Variable func ->
      check_type cx head.span head.ty;
      unapplied known e.span func (List.length args)
  | Applied _ | Components _ | Other -> exp cx known regions head);
  List.iter (argument cx known regions) args

(* [func] given [count] arguments.  A known function given fewer than it
   declares stands for a [fn] over those it was given; when its region
   parameter is not its last, that [fn] could be given the region and
   return a closure that holds it, whatever the head of that later call
   is.  So such a use is refused, and every function value that takes a
   region gives a result that holds none. *)
and unapplied known span func count =
  match Var_map.find_opt func known.region_first with
  | Some declared when count < declared ->
      refuse span (Partial_application (Value_var.name func))
  | Some _ | None -> ()

and argument cx known regions (arg : exp) =
  match region_var arg with
  | Some var -> named regions arg.span var
  | None -> (
      match shape arg with
      | Components components ->
          argument_components cx known regions arg components
      | Applied _ | Variable _ | Other -> exp cx known regions arg)

(* [arg], an argument made of [components]: when its type is not a value
   type, a component may be a region name. *)
and argument_components cx known regions (arg : exp) components =
  let walk = walk cx arg.span in
  if value_type walk 0 arg.ty then exp cx known regions arg
  else if argument_type walk 0 arg.ty then
    List.iter
      (fun (c : exp) ->
        match region_var c with
        | Some var -> named regions c.span var
        | None -> exp cx known regions c)
      components
  else refuse arg.span (Type_holds_region arg.ty)

and dec_in cx known regions (d : dec) =
  match d.desc with
  | Val bindings ->
      List.iter
        (fun (b : val_binding) ->
          exp cx known regions b.definition;
          pattern cx ~parameters:[] b.pattern)
        bindings
  | Fun { functions; generalized = _ } ->
      List.iter
        (fun (f : function_binding) ->
          match f.clauses with
          | first :: _ ->
              let params = first.desc.params in
              let rec region_first = function
                | [] | [ _ ] -> false
                | p :: rest -> parameter_regions p <> [] || region_first rest
              in
              if region_first params then
                known.region_first <-
                  Var_map.add f.var (List.length params) known.region_first
          | [] -> ())
        functions;
      List.iter
        (fun (f : function_binding) ->
          List.iter
            (fun (c : clause Ast.node) ->
              let regions = function_body cx c.span c.desc.params in
              List.iter (exp cx known regions)
                (Typed_tree_walk.clause_exps c.desc))
            f.clauses;
          check_type cx (Value_var.span f.var) f.function_ty)
        functions
  | Datatype declarations ->
      List.iter
        (fun (declaration : datatype_declaration) ->
          List.iter
            (fun (_, (scheme : Types.scheme)) ->
              match Types.view scheme.body with
              | Function { domain; range = _ } -> check_type cx d.span domain
              | Variable _ | Constructed _ | Tuple _ | Record _ -> ())
            declaration.constructors)
        declarations
  | Local { hidden; visible } ->
      List.iter (dec_in cx known regions) (hidden @ visible)

let dec cx known d =
  match dec_in cx known [] d with
  | () -> Ok ()
  | exception Refused error -> Error error

let instance cx span args =
  let walk = walk cx span in
  match List.find_opt (fun a -> not (value_type walk 0 a)) args with
  | None -> Ok ()
  | Some ty ->
      Error { Type_error.span; problem = Region (Instance_holds_region ty) }
  | exception Refused error -> Error error

(* Whether no part of [t] is [region]. *)
let rec region_free walk depth t =
  step walk depth;
  (not (Types.is_region t))
  &&
  let free_parts parts =
    recalled walk t (fun () -> List.for_all (region_free walk (depth + 1)) parts)
  in
  match Types.view t with
  | Variable _ | Constructed { args = []; _ } | Tuple [] -> true
  | Constructed { args = parts; _ } | Tuple parts -> free_parts parts
  | Record fields -> free_parts (field_types fields)
  | Function { domain; range } -> free_parts [ domain; range ]

exception Found of Span.t

(* The first span in [program], in source order, of an expression for
   which [stop] answers one or of a node or declared type whose type
   [check_type] answers true for. *)
let first ~check_type ~(stop : exp -> Span.t option) program =
  let found span = raise (Found span) in
  let check_type span ty = if check_type span ty then found span in
  let rec pat (p : pat) =
    check_type p.span p.ty;
    match p.desc with
    | Pat_wildcard | Pat_literal _ | Pat_bind _ -> ()
    | Pat_as { pat = p; _ } -> pat p
    | Pat_con { arg; _ } -> Option.iter pat arg
    | Pat_tuple ps | Pat_list ps -> List.iter pat ps
    | Pat_record fields -> List.iter (fun (f : _ field) -> pat f.value) fields
  in
  let rec exp (e : exp) =
    check_type e.span e.ty;
    Option.iter found (stop e);
    match e.desc with
    | Literal _ | Var _ | Con _ | Operation _ -> ()
    | Tuple es | Sequence es | List es -> List.iter exp es
    | Select { record; _ } -> exp record
    | Record fields -> List.iter (fun (f : _ field) -> exp f.value) fields
    | Let { decs; body } ->
        List.iter dec decs;
        exp body
    | Apply { func = left; arg = right }
    | Andalso { left; right }
    | Orelse { left; right }
    | While { condition = left; body = right } ->
        exp left;
        exp right
    | If { condition; consequent; alternative } ->
        List.iter exp [ condition; consequent; alternative ]
    | Case { subject; rules; written = _ } ->
        exp subject;
        List.iter rule rules
    | Fn rules -> List.iter rule rules
    | Region_block { body = inner; _ } | At { exp = inner; _ } -> exp inner
  and rule (r : rule) =
    pat r.pat;
    List.iter exp (Typed_tree_walk.rule_exps r)
  and dec (d : dec) =
    match d.desc with
    | Val bindings ->
        List.iter
          (fun (b : val_binding) ->
            pat b.pattern;
            exp b.definition)
          bindings
    | Fun { functions; generalized = _ } ->
        List.iter
          (fun (f : function_binding) ->
            check_type (Value_var.span f.var) f.function_ty;
            List.iter
              (fun (c : clause Ast.node) ->
                List.iter pat c.desc.params;
                List.iter exp (Typed_tree_walk.clause_exps c.desc))
              f.clauses)
          functions
    | Datatype declarations ->
        List.iter
          (fun (declaration : datatype_declaration) ->
            List.iter
              (fun (_, (scheme : Types.scheme)) ->
                check_type d.span scheme.body)
              declaration.constructors)
          declarations
    | Local { hidden; visible } -> List.iter dec (hidden @ visible)
  in
  match List.iter dec program with
  | () -> None
  | exception Found span -> Some span

let first_use program =
  let cx = Types.start () in
  let mentions_region span ty = not (region_free (walk cx span) 0 ty) in
  match
    first ~check_type:mentions_region program ~stop:(fun e ->
        match e.desc with
        | Region_block _ | At _ -> Some e.span
        | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _
        | Record _ | Sequence _ | List _ | Let _ | Apply _ | Andalso _
        | Orelse _ | If _ | While _ | Case _ | Fn _ ->
            None)
  with
  | found -> Ok found
  | exception Refused error -> Error error

let unwritten_limit =
  first ~check_type:(fun _ _ -> false) ~stop:(fun e ->
      match e.desc with
      | Region_block { limit = Named { span; _ }; _ } -> Some span
      | Region_block { limit = Bytes _; _ }
      | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _
      | Record _ | Sequence _ | List _ | Let _ | Apply _ | Andalso _
      | Orelse _ | If _ | While _ | Case _ | Fn _ | At _ ->
          None)
