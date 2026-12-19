(* Region_check: the rules on region names and on the types that hold
   [region] (see the interface).  The walk carries the region names of the
   current function body that are open at each point, innermost first; a
   [fn] rule or a [fun] clause starts its own list from its region
   parameter.  Entry points: [known], [dec], [instance],
   [unwritten_limit], [first_use].  Callers: Infer, Driver. *)

open Typed_tree
module Var_map = Map.Make (Value_var)

(* The known functions whose region parameter comes before their last
   parameter, each with the number of parameters it declares. *)
type known = { mutable region_first : int Var_map.t }

let known () = { region_first = Var_map.empty }

exception Refused of Type_error.t

let refuse span problem =
  raise (Refused { Type_error.span; problem = Region problem })

let field_types fields = List.map (fun (f : Types.field) -> f.field_ty) fields

(* A type a value may have: no part of it is [region], except the
   argument of a function type ([argument_type]). *)
let rec value_type t =
  (not (Types.is_region t))
  &&
  match Types.view t with
  | Variable _ -> true
  | Constructed { args; _ } -> List.for_all value_type args
  | Tuple components -> List.for_all value_type components
  | Record fields -> List.for_all value_type (field_types fields)
  | Function { domain; range } -> argument_type domain && value_type range

(* The argument of a function type: a value type, [region], or a tuple
   with at most one [region] component and value types for the rest. *)
and argument_type t =
  Types.is_region t
  ||
  match Types.view t with
  | Tuple components ->
      let regions = List.filter Types.is_region components in
      List.compare_length_with regions 1 <= 0
      && List.for_all
           (fun c -> Types.is_region c || value_type c)
           components
  | Variable _ | Constructed _ | Record _ | Function _ -> value_type t

let check_type span ty =
  if not (value_type ty) then refuse span (Type_holds_region ty)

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

let rec pattern ~parameters (p : pat) =
  match p.desc with
  | Pat_bind var -> binder ~parameters p var
  | Pat_as { var; pat } ->
      binder ~parameters p var;
      pattern ~parameters pat
  | Pat_wildcard | Pat_literal _ -> ()
  | Pat_con { arg; _ } -> Option.iter (pattern ~parameters) arg
  | Pat_tuple ps | Pat_list ps -> List.iter (pattern ~parameters) ps
  | Pat_record fields ->
      List.iter (fun (f : _ field) -> pattern ~parameters f.value) fields

and binder ~parameters (p : pat) var =
  if not (Types.is_region p.ty && is_one var parameters) then
    check_type p.span p.ty

(* A function body: [params] are its parameter patterns, of which at most
   one binder is a region, which is then the only region open at its
   start. *)
let function_body span params =
  match List.concat_map parameter_regions params with
  | ([] | [ _ ]) as regions ->
      List.iter (pattern ~parameters:regions) params;
      regions
  | _ :: _ :: _ -> refuse span Region_parameters

let rec exp known regions (e : exp) =
  match region_var e with
  | Some var -> misused regions e.span var
  | None -> (
      check_type e.span e.ty;
      let each = List.iter (exp known regions) in
      match e.desc with
      | Var var -> unapplied known e.span var 0
      | Literal _ | Con _ | Operation _ -> ()
      | Tuple es | Sequence es | List es -> each es
      | Select { record; _ } -> exp known regions record
      | Record fields -> each (List.map (fun (f : _ field) -> f.value) fields)
      | Let { decs; body } ->
          List.iter (dec_in known regions) decs;
          exp known regions body
      | Andalso { left; right } | Orelse { left; right } -> each [ left; right ]
      | If { condition; consequent; alternative } ->
          each [ condition; consequent; alternative ]
      | While { condition; body } -> each [ condition; body ]
      | Case { subject; rules; written = _ } ->
          exp known regions subject;
          List.iter
            (fun (r : rule) ->
              pattern ~parameters:[] r.pat;
              each (Typed_tree_walk.rule_exps r))
            rules
      | Fn rules ->
          List.iter
            (fun (r : rule) ->
              let regions = function_body r.pat.span [ r.pat ] in
              List.iter (exp known regions) (Typed_tree_walk.rule_exps r))
            rules
      | Region_block { region; body; limit = _ } ->
          exp known (region :: regions) body
      | At { exp = placed; region } ->
          named regions e.span region;
          exp known regions placed
      | Apply _ -> application known regions e)

(* [f a1 ... ak], one spine: a region may stand as an argument or a
   component of one. *)
and application known regions (e : exp) =
  let rec spine (e : exp) args =
    match shape e with
    | Applied { func; arg } ->
        check_type e.span e.ty;
        spine func (arg :: args)
    | Variable _ | Components _ | Other -> (e, args)
  in
  let head, args = spine e [] in
  (match shape head with
  | Variable func ->
      check_type head.span head.ty;
      unapplied known e.span func (List.length args)
  | Applied _ | Components _ | Other -> exp known regions head);
  List.iter (argument known regions) args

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

and argument known regions (arg : exp) =
  match region_var arg with
  | Some var -> named regions arg.span var
  | None -> (
  match shape arg with
  | Components components when not (value_type arg.ty) ->
      if not (argument_type arg.ty) then
        refuse arg.span (Type_holds_region arg.ty);
      List.iter
        (fun (c : exp) ->
          match region_var c with
          | Some var -> named regions c.span var
          | None -> exp known regions c)
        components
  | Applied _ | Variable _ | Components _ | Other -> exp known regions arg)

and dec_in known regions (d : dec) =
  match d.desc with
  | Val bindings ->
      List.iter
        (fun (b : val_binding) ->
          exp known regions b.definition;
          pattern ~parameters:[] b.pattern)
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
              let regions = function_body c.span c.desc.params in
              List.iter (exp known regions) (Typed_tree_walk.clause_exps c.desc))
            f.clauses;
          check_type (Value_var.span f.var) f.function_ty)
        functions
  | Datatype declarations ->
      List.iter
        (fun (declaration : datatype_declaration) ->
          List.iter
            (fun (_, (scheme : Types.scheme)) ->
              match Types.view scheme.body with
              | Function { domain; range = _ } ->
                  if not (value_type domain) then
                    refuse d.span (Type_holds_region domain)
              | Variable _ | Constructed _ | Tuple _ | Record _ -> ())
            declaration.constructors)
        declarations
  | Local { hidden; visible } -> List.iter (dec_in known regions) (hidden @ visible)

let dec known d =
  match dec_in known [] d with
  | () -> Ok ()
  | exception Refused error -> Error error

let instance span args =
  match List.find_opt (fun a -> not (value_type a)) args with
  | None -> Ok ()
  | Some ty ->
      Error { Type_error.span; problem = Region (Instance_holds_region ty) }

let rec mentions_region t =
  Types.is_region t
  ||
  match Types.view t with
  | Variable _ -> false
  | Constructed { args = ts; _ } | Tuple ts -> List.exists mentions_region ts
  | Record fields -> List.exists mentions_region (field_types fields)
  | Function { domain; range } -> mentions_region domain || mentions_region range

exception Found of Span.t

(* The span of the first expression in [program] for which [stop] answers
   one, in source order; with [~types], also the first node or declared
   type that mentions [region]. *)
let first ~types ~(stop : exp -> Span.t option) program =
  let found span = raise (Found span) in
  let check_type span ty = if types && mentions_region ty then found span in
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

let first_use =
  first ~types:true ~stop:(fun e ->
      match e.desc with
      | Region_block _ | At _ -> Some e.span
      | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _
      | Record _ | Sequence _ | List _ | Let _ | Apply _ | Andalso _
      | Orelse _ | If _ | While _ | Case _ | Fn _ ->
          None)

let unwritten_limit =
  first ~types:false ~stop:(fun e ->
      match e.desc with
      | Region_block { limit = Named { span; _ }; _ } -> Some span
      | Region_block { limit = Bytes _; _ }
      | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _
      | Record _ | Sequence _ | List _ | Let _ | Apply _ | Andalso _
      | Orelse _ | If _ | While _ | Case _ | Fn _ | At _ ->
          None)
