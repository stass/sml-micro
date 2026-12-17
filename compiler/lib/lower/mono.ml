(* Mono: monomorphization (design 8, "Monomorphization").  [program]
   first registers every function and datatype declaration of the typed
   tree (the functions with the group's quantified variables and the
   function they are nested in), and the roots.  Then a work list
   settles the instances: it takes a pending datatype instance, whose
   constructors' payloads it spreads, before the next function instance,
   whose clauses it walks; a type a walk spreads names datatype
   instances, and a use of a known function names a function instance,
   each made the first time and queued.  Every type is counted against
   design 5's bounds before it is spread ([counted]), and every instance
   made is counted against the cap ([check_cap]).

   One spreading funnel ([spread]) serves both stages: while collecting
   ([Make]) it makes instances and refuses with [Refused]; for lowering
   ([Find]) it only looks the settled instances up, and anything it would
   refuse or make is an internal error.  [Refused] is raised in two
   places: [refuse] (bounds, unsupported types) and [check_cap] (the
   cap, only while collecting); [program] catches it.

   Entry: [program]; lowering then asks [leaves] and [callee]. *)

type unsupported =
  | Function_type
  | Float_type
  | Object_type
  | Polymorphic_value
  | Basis_function

type step = { instance : string; reached_at : Span.t option }

type reason =
  | Too_many_leaves
  | Too_many_nodes
  | Too_many_instances of step list
  | Unsupported of unsupported

type error = { reason : reason; span : Span.t }

exception Refused of error

let max_leaves = 256

let max_nodes = 4_096

let max_instances = 4_096

(* Leaves, and keys made of them *)

type leaves = Core_type.leaf list

let compare_arguments = List.compare (List.compare Core_type.compare)

let leaves_text leaves =
  "[" ^ String.concat ", " (List.map Core_type.text leaves) ^ "]"

(* A declaration's name with its arguments' leaves, as listings show it. *)
let instance_text name arguments =
  String.concat " " (name :: List.map leaves_text arguments)

module Var_map = Map.Make (Value_var)

module Tycon_map = Map.Make (struct
  type t = Types.tycon

  let compare = Types.compare_tycon
end)

module Datatype_key = struct
  type t = { tycon : Types.tycon; arguments : leaves list }

  let compare a b =
    match Types.compare_tycon a.tycon b.tycon with
    | 0 -> compare_arguments a.arguments b.arguments
    | order -> order
end

module Datatype_map = Map.Make (Datatype_key)

(* A function instance's key: its function, the number of the instance it
   is nested in, and the leaves of its group's variables. *)
module Function_key = struct
  type t = { var : Value_var.t; inside : int option; arguments : leaves list }

  let compare a b =
    match Value_var.compare a.var b.var with
    | 0 -> (
        match Option.compare Int.compare a.inside b.inside with
        | 0 -> compare_arguments a.arguments b.arguments
        | order -> order)
    | order -> order
end

module Function_map = Map.Make (Function_key)

(* Declarations and instances *)

(* A function of a [fun] group: its binding, the variables its group
   quantifies, and the function its group is nested in. *)
type function_info = {
  binding : Typed_tree.function_binding;
  group : Types.variable list;
  nested_in : Value_var.t option;
}

(* A declared datatype: where, and its constructors with their schemes. *)
type declared = {
  declared_at : Span.t;
  constructors : (Constructor.t * Types.scheme) list;
}

(* What each type variable in scope stands for. *)
type assignment = (Types.variable * leaves) list

type datatype_instance = {
  declared : Core_type.datatype;
  tycon : Types.tycon;
  type_arguments : leaves list;
  made_by : node;  (* a datatype instance is always made by a use *)
  made_at : Span.t;
}

and instance = {
  func : Core_name.func;
  number : int;  (* from 0, in the order instances are made *)
  info : function_info;
  enclosing : instance option;
  arguments : leaves list;  (* one for each variable of [info.group] *)
  assignment : assignment;  (* the enclosing instance's, then the group's *)
  reached_from : origin;
}

(* Where an instance was first used: none for a root. *)
and origin = Root | Use of { from : node; at : Span.t }

and node = Function_node of instance | Datatype_node of datatype_instance

type binder = Known_function | Value

(* Every declaration of the program, from [register]. *)
type registry = {
  functions : function_info Var_map.t;
  datatypes : declared Tycon_map.t;
  roots : Value_var.t list;  (* in declaration order *)
}

(* The state of one collection; only [program] and the walks it starts
   change it. *)
type state = {
  names : Core_name.supply;
  datatype_names : Core_type.supply;
  registry : registry;
  mutable datatype_table : datatype_instance Datatype_map.t;
  mutable function_table : instance Function_map.t;
  mutable made : int;  (* instances of both kinds *)
  mutable made_datatypes :
    (datatype_instance * Core_ir.datatype_declaration) list;
      (* newest first *)
  mutable made_functions : instance list;  (* newest first *)
  pending_datatypes : datatype_instance Queue.t;
  pending_functions : instance Queue.t;
}

type t = {
  settled_registry : registry;
  settled_datatypes : datatype_instance Datatype_map.t;
  settled_functions : instance Function_map.t;
  in_order : (datatype_instance * Core_ir.datatype_declaration) list;
      (* in dependency order *)
  instances : instance list;  (* in work-list order *)
}

(* Who answers a question about an instance: the collection, which makes
   it, or the settled instances, which only find it. *)
type maker = Make of { state : state; from : node } | Find of t

let datatypes t = List.map snd t.in_order

let functions t = t.instances

let func instance = instance.func

let binding instance = instance.info.binding

let enclosing instance = instance.enclosing

let classify_in registry var =
  if Var_map.mem var registry.functions then Known_function else Value

let classify t var = classify_in t.settled_registry var

(* Diagnostics *)

let unsupported_text = function
  | Function_type -> "a function value is not compiled yet"
  | Float_type -> "a float value is not compiled yet"
  | Object_type -> "a string or ref value is not compiled yet"
  | Polymorphic_value ->
      "a polymorphic value bound by a val inside a function is not \
       compiled yet"
  | Basis_function -> "a call of a Basis function is not compiled yet"

let step_text step =
  match step.reached_at with
  | None -> step.instance
  | Some span ->
      Printf.sprintf "%s (used at %s)" step.instance (Span.describe span)

(* A path longer than [shown] steps keeps its first and last steps. *)
let path_text steps =
  let shown = 8 in
  let count = List.length steps in
  let texts = List.map step_text steps in
  if count <= shown then String.concat " -> " texts
  else
    let first = List.filteri (fun index _ -> index < shown / 2) texts in
    let last =
      List.filteri (fun index _ -> index >= count - (shown / 2)) texts
    in
    String.concat " -> "
      (first @ [ Printf.sprintf "... %d more ..." (count - shown) ] @ last)

let describe_error error =
  match error.reason with
  | Too_many_leaves ->
      Printf.sprintf "this type has more than %d leaves, the slots of a frame"
        max_leaves
  | Too_many_nodes ->
      Printf.sprintf "this type has more than %d nodes" max_nodes
  | Too_many_instances path ->
      Printf.sprintf
        "the program needs more than %d instances of its datatypes and \
         functions; instantiation path: %s"
        max_instances (path_text path)
  | Unsupported unsupported -> unsupported_text unsupported

(* The one place a refusal is raised.  The settled instances refuse
   nothing: what they would refuse, monomorphization did not walk. *)
let refuse maker reason span =
  match maker with
  | Make _ -> raise (Refused { reason; span })
  | Find _ ->
      Internal_error.at span
        ("monomorphization did not settle this: "
        ^ describe_error { reason; span })

(* Registering the declarations *)

let register_function nested_in group registry
    (binding : Typed_tree.function_binding) =
  let info = { binding; group; nested_in } in
  { registry with functions = Var_map.add binding.var info registry.functions }

let register_datatype declared_at registry
    (declaration : Typed_tree.datatype_declaration) =
  let declared = { declared_at; constructors = declaration.constructors } in
  {
    registry with
    datatypes =
      Tycon_map.add (Datatype declaration.datatype) declared
        registry.datatypes;
  }

let rec register_dec nested_in registry (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.fold_left
        (fun registry (binding : Typed_tree.val_binding) ->
          register_exp nested_in registry binding.definition)
        registry bindings
  | Fun { functions; generalized; _ } ->
      let registry =
        List.fold_left
          (register_function nested_in generalized)
          registry functions
      in
      List.fold_left register_clauses registry functions
  | Datatype declarations ->
      List.fold_left (register_datatype dec.span) registry declarations
  | Abbreviation | Open -> registry
  | Local { hidden; visible } ->
      List.fold_left (register_dec nested_in) registry (hidden @ visible)

and register_clauses registry (binding : Typed_tree.function_binding) =
  List.fold_left
    (fun registry (clause : Typed_tree.clause Ast.node) ->
      register_exp (Some binding.var) registry clause.desc.clause_body)
    registry binding.clauses

and register_exp nested_in registry (exp : Typed_tree.exp) =
  let exps = register_exps nested_in in
  match exp.desc with
  | Literal _ | Var _ | Con _ | Operation _ | Basis_function _ -> registry
  | Tuple parts | Sequence parts | List parts -> exps registry parts
  | Select { record; _ } -> exps registry [ record ]
  | Record fields ->
      exps registry (List.map (fun (field : _ Ast.field) -> field.value) fields)
  | Let { decs; body } ->
      exps (List.fold_left (register_dec nested_in) registry decs) [ body ]
  | Apply { func; arg } -> exps registry [ func; arg ]
  | Andalso { left; right } | Orelse { left; right } ->
      exps registry [ left; right ]
  | If { condition; consequent; alternative } ->
      exps registry [ condition; consequent; alternative ]
  | While { condition; body } -> exps registry [ condition; body ]
  | Case { subject; rules } -> exps registry (subject :: rule_bodies rules)
  | Fn rules -> exps registry (rule_bodies rules)

and register_exps nested_in registry exps =
  List.fold_left (register_exp nested_in) registry exps

and rule_bodies rules =
  List.map (fun (rule : Typed_tree.rule) -> rule.body) rules

(* The roots: the functions of the top-level [fun] groups that quantify
   no variable, in declaration order. *)
let rec roots_of_dec (dec : Typed_tree.dec) =
  match dec.desc with
  | Fun { functions; generalized = []; _ } ->
      List.map
        (fun (binding : Typed_tree.function_binding) -> binding.var)
        functions
  | Fun { generalized = _ :: _; _ }
  | Val _ | Datatype _ | Abbreviation | Open ->
      []
  | Local { hidden; visible } -> List.concat_map roots_of_dec (hidden @ visible)

let register (program : Typed_tree.program) =
  let empty =
    { functions = Var_map.empty; datatypes = Tycon_map.empty; roots = [] }
  in
  let registry = List.fold_left (register_dec None) empty program in
  { registry with roots = List.concat_map roots_of_dec program }

(* Instantiation paths and the cap *)

let node_text = function
  | Function_node instance -> Core_name.func_text instance.func
  | Datatype_node instance -> Core_type.datatype_text instance.declared

let origin_of = function
  | Function_node instance -> instance.reached_from
  | Datatype_node instance ->
      Use { from = instance.made_by; at = instance.made_at }

(* The path from a root to the instance [instance] names, reached from
   [origin], root first: [later] holds the steps after [instance]. *)
let rec path ~instance origin later =
  match origin with
  | Root -> { instance; reached_at = None } :: later
  | Use { from; at } ->
      path ~instance:(node_text from) (origin_of from)
        ({ instance; reached_at = Some at } :: later)

(* A guard: one more instance stays within the cap.  [instance] names the
   instance about to be made, for the path. *)
let check_cap state ~instance origin span =
  if state.made >= max_instances then
    raise
      (Refused
         { reason = Too_many_instances (path ~instance origin []); span })

(* Counting a type (design 5): nodes over the whole type, leaves of the
   type and of each type it holds as an argument, cut short as soon as a
   count passes its bound. *)

type tally = { mutable nodes : int; mutable over : reason option }

let stands_for (assignment : assignment) span variable =
  let same (other, _) = Types.same_variable variable other in
  match List.find_opt same assignment with
  | Some (_, leaves) -> leaves
  | None -> Internal_error.at span "a type variable with no instance"

let sum = List.fold_left ( + ) 0

let field_types fields =
  List.map (fun (field : Types.field) -> field.field_ty) fields

(* Design 8's count: each node of [ty]'s structure is a node, a type
   variable one per leaf it stands for.  [count_leaves] answers the
   leaves of [ty] as a value; a function type and a datatype are one
   leaf, and their parts types of their own ([count_type]), whose leaves
   are bounded separately.  Once a count is over, every call answers 0
   and the walk unwinds. *)
let rec count_leaves assignment span tally ty =
  match tally.over with
  | Some _ -> 0
  | None ->
      tally.nodes <- tally.nodes + 1;
      if tally.nodes > max_nodes then (
        tally.over <- Some Too_many_nodes;
        0)
      else count_view assignment span tally ty

and count_view assignment span tally ty =
  let parts = List.map (count_leaves assignment span tally) in
  match Types.view ty with
  | Variable variable -> count_variable assignment span tally variable
  | Tuple components -> sum (parts components)
  | Record fields -> sum (parts (field_types fields))
  | Function { domain; range } ->
      List.iter (count_type assignment span tally) [ domain; range ];
      1
  | Constructed { args; _ } ->
      List.iter (count_type assignment span tally) args;
      1

(* A variable is a node for each leaf it stands for, and at least one,
   so nothing spread or compared is longer than [max_nodes]. *)
and count_variable assignment span tally variable =
  let leaves = List.length (stands_for assignment span variable) in
  tally.nodes <- tally.nodes + Int.max 0 (leaves - 1);
  if tally.nodes > max_nodes then tally.over <- Some Too_many_nodes;
  leaves

(* [ty] as a type of its own, whose leaves the bound applies to. *)
and count_type assignment span tally ty =
  let leaves = count_leaves assignment span tally ty in
  if leaves > max_leaves && Option.is_none tally.over then
    tally.over <- Some Too_many_leaves

(* A guard: [ty] at [assignment] is within both bounds. *)
let counted maker assignment span ty =
  let tally = { nodes = 0; over = None } in
  count_type assignment span tally ty;
  match tally.over with
  | None -> ()
  | Some reason -> refuse maker reason span

(* Datatype instances *)

let declared_span registry span tycon =
  match Tycon_map.find_opt tycon registry.datatypes with
  | Some declared -> declared.declared_at
  | None -> span

let make_datatype state ~from span key =
  let { Datatype_key.tycon; arguments } = key in
  let name = Types.tycon_name tycon in
  check_cap state
    ~instance:(instance_text name arguments)
    (Use { from; at = span })
    span;
  let declared =
    Core_type.datatype state.datatype_names name
      (declared_span state.registry span tycon)
  in
  let instance =
    {
      declared;
      tycon;
      type_arguments = arguments;
      made_by = from;
      made_at = span;
    }
  in
  state.made <- state.made + 1;
  state.datatype_table <- Datatype_map.add key instance state.datatype_table;
  Queue.add instance state.pending_datatypes;
  instance

let settled_datatype t span key =
  match Datatype_map.find_opt key t.settled_datatypes with
  | Some instance -> instance
  | None -> Internal_error.at span "a datatype instance not settled"

let found_or_made_datatype state ~from span key =
  match Datatype_map.find_opt key state.datatype_table with
  | Some instance -> instance
  | None -> make_datatype state ~from span key

let datatype_instance maker span tycon arguments =
  let key = { Datatype_key.tycon; arguments } in
  match maker with
  | Find t -> (settled_datatype t span key).declared
  | Make { state; from } ->
      (found_or_made_datatype state ~from span key).declared

(* Spreading a type into leaves *)

(* [ty], already counted, spread into leaves. *)
let rec spread_counted maker assignment span ty : leaves =
  let parts = List.concat_map (spread_counted maker assignment span) in
  match Types.view ty with
  | Variable variable -> stands_for assignment span variable
  | Tuple components -> parts components
  | Record fields -> parts (field_types fields)
  | Function _ -> refuse maker (Unsupported Function_type) span
  | Constructed { tycon; args } ->
      spread_constructed maker assignment span tycon args

and spread_constructed maker assignment span tycon args : leaves =
  match (tycon : Types.tycon) with
  | Builtin (Integer integer) -> [ Integer integer ]
  | Builtin Bool -> [ Bool ]
  | Builtin Char -> [ Char ]
  | Builtin (Float _) -> refuse maker (Unsupported Float_type) span
  | Builtin (String | Ref) -> refuse maker (Unsupported Object_type) span
  | Builtin (List | Option | Result) | Datatype _ ->
      let arguments = List.map (spread_counted maker assignment span) args in
      [ Datatype (datatype_instance maker span tycon arguments) ]

(* The one funnel: count [ty], then spread it. *)
let spread maker assignment span ty =
  counted maker assignment span ty;
  spread_counted maker assignment span ty

(* The constructors of a datatype instance, each with its payload. *)

let constructors_of registry span (tycon : Types.tycon) =
  match tycon with
  | Builtin ((List | Option | Result) as builtin) ->
      List.map
        (fun con -> (con, Initial.constructor_scheme con))
        (Constructor.of_builtin builtin)
  | Builtin (Integer _ | Float _ | Bool | Char | String | Ref) ->
      Internal_error.at span "a datatype instance of a scalar or object type"
  | Datatype _ -> (
      match Tycon_map.find_opt tycon registry.datatypes with
      | Some declared -> declared.constructors
      | None ->
          Internal_error.at span "a datatype the program does not declare")

let rec zip_assignment span variables arguments : assignment =
  match (variables, arguments) with
  | [], [] -> []
  | variable :: variables, leaves :: arguments ->
      (variable, leaves) :: zip_assignment span variables arguments
  | [], _ :: _ | _ :: _, [] ->
      Internal_error.at span "type arguments of another arity"

let payload maker instance span
    ((con : Constructor.t), (scheme : Types.scheme)) =
  let assignment =
    zip_assignment span scheme.quantified instance.type_arguments
  in
  let payload_types =
    match (con.has_argument, Types.view scheme.body) with
    | false, _ -> []
    | true, Function { domain; _ } -> spread maker assignment span domain
    | true, (Variable _ | Constructed _ | Tuple _ | Record _) ->
        Internal_error.at span
          "a constructor with an argument and no function type"
  in
  { Core_ir.constructor_name = con.name; payload_types }

(* The payloads of [instance], spread at its declaration: the span a
   payload's refusal, and an instance it makes, are given. *)
let declare_datatype state instance =
  let span = Core_type.datatype_span instance.declared in
  let maker = Make { state; from = Datatype_node instance } in
  let constructors =
    List.map (payload maker instance span)
      (constructors_of state.registry span instance.tycon)
  in
  let declaration = { Core_ir.declared = instance.declared; constructors } in
  state.made_datatypes <- (instance, declaration) :: state.made_datatypes

(* Function instances *)

let function_info registry span var =
  match Var_map.find_opt var registry.functions with
  | Some info -> info
  | None -> Internal_error.at span "a use of a function no fun group declares"

(* [bound]: each variable of [group] that [generic] has where [at] has a
   type, first occurrence first. *)
let rec match_type span group bound ~generic ~at =
  match (Types.view generic, Types.view at) with
  | Variable variable, _ ->
      let in_group = List.exists (Types.same_variable variable) group in
      let known =
        List.exists (fun (other, _) -> Types.same_variable variable other) bound
      in
      if in_group && not known then bound @ [ (variable, at) ] else bound
  | Constructed { args = generic; _ }, Constructed { args = at; _ }
  | Tuple generic, Tuple at ->
      match_types span group bound generic at
  | Function { domain; range },
    Function { domain = at_domain; range = at_range } ->
      match_types span group bound [ domain; range ] [ at_domain; at_range ]
  | Record generic, Record at ->
      let types = List.map (fun (field : Types.field) -> field.field_ty) in
      match_types span group bound (types generic) (types at)
  | (Constructed _ | Tuple _ | Function _ | Record _), _ ->
      Internal_error.at span "a use whose type is no instance of its binder's"

and match_types span group bound generic at =
  match (generic, at) with
  | [], [] -> bound
  | generic_head :: generic_rest, at_head :: at_rest ->
      let bound =
        match_type span group bound ~generic:generic_head ~at:at_head
      in
      match_types span group bound generic_rest at_rest
  | [], _ :: _ | _ :: _, [] ->
      Internal_error.at span "types of different shapes"

(* The instance of the function [name] is nested in, found among [from]
   and the instances it is nested in. *)
let rec enclosing_instance span name (from : instance) =
  if Value_var.equal from.info.binding.var name then from
  else
    match from.enclosing with
    | Some outer -> enclosing_instance span name outer
    | None -> Internal_error.at span "a nested function used outside its scope"

(* The key of the instance a use of [var] at [ty] in [from] calls.  A
   variable of the group the use's type does not fix stands for unit. *)
type call = {
  key : Function_key.t;
  callee_info : function_info;
  callee_enclosing : instance option;
}

let registry_of = function
  | Make { state; from = _ } -> state.registry
  | Find t -> t.settled_registry

let call_of maker (from : instance) span var ty =
  let info = function_info (registry_of maker) span var in
  counted maker from.assignment span ty;
  let bound =
    match_type span info.group [] ~generic:info.binding.function_ty ~at:ty
  in
  let argument variable =
    let same (other, _) = Types.same_variable variable other in
    match List.find_opt same bound with
    | Some (_, at) -> spread maker from.assignment span at
    | None -> []
  in
  let arguments = List.map argument info.group in
  let enclosing =
    Option.map (fun name -> enclosing_instance span name from) info.nested_in
  in
  let key =
    {
      Function_key.var;
      inside = Option.map (fun outer -> outer.number) enclosing;
      arguments;
    }
  in
  { key; callee_info = info; callee_enclosing = enclosing }

let make_function state reached_from span call =
  let { key; callee_info = info; callee_enclosing = enclosing } = call in
  let name = Value_var.name key.var in
  check_cap state
    ~instance:(instance_text name key.arguments)
    reached_from span;
  let inherited =
    match enclosing with Some outer -> outer.assignment | None -> []
  in
  let instance =
    {
      func = Core_name.func state.names name (Value_var.span key.var);
      number = state.made;
      info;
      enclosing;
      arguments = key.arguments;
      assignment = inherited @ zip_assignment span info.group key.arguments;
      reached_from;
    }
  in
  state.made <- state.made + 1;
  state.made_functions <- instance :: state.made_functions;
  state.function_table <- Function_map.add key instance state.function_table;
  Queue.add instance state.pending_functions;
  instance

let settled_function t span call =
  match Function_map.find_opt call.key t.settled_functions with
  | Some instance -> instance
  | None -> Internal_error.at span "a function instance not settled"

let found_or_made_function state from span call =
  match Function_map.find_opt call.key state.function_table with
  | Some instance -> instance
  | None ->
      make_function state (Use { from = Function_node from; at = span }) span
        call

let callee_in maker from span var ty =
  let call = call_of maker from span var ty in
  match maker with
  | Find t -> settled_function t span call
  | Make { state; from = _ } -> found_or_made_function state from span call

(* The walk of a function instance's body: every expression's and
   pattern's type spread at the instance, and every use of a known
   function in call position made an instance.  The function position of
   an application spreads nothing: lowering calls it or applies the
   constructor or operation there. *)

type cx = { state : state; instance : instance }

let maker cx = Make { state = cx.state; from = Function_node cx.instance }

let spread_node cx span ty =
  ignore (spread (maker cx) cx.instance.assignment span ty)

let rec walk_exp cx (exp : Typed_tree.exp) =
  let walk = List.iter (walk_exp cx) in
  (match exp.desc with
  | Literal _ | Var _ | Con _ | Operation _ | Basis_function _ | Fn _ -> ()
  | Tuple parts | Sequence parts | List parts -> walk parts
  | Select { record; _ } -> walk [ record ]
  | Record fields ->
      walk (List.map (fun (field : _ Ast.field) -> field.value) fields)
  | Let { decs; body } ->
      List.iter (walk_dec cx) decs;
      walk [ body ]
  | Apply { func; arg } ->
      walk_head cx func;
      walk [ arg ]
  | Andalso { left; right } | Orelse { left; right } -> walk [ left; right ]
  | If { condition; consequent; alternative } ->
      walk [ condition; consequent; alternative ]
  | While { condition; body } -> walk [ condition; body ]
  | Case { subject; rules } ->
      walk [ subject ];
      List.iter (walk_rule cx) rules);
  spread_node cx exp.span exp.ty

(* The function position of an application. *)
and walk_head cx (head : Typed_tree.exp) =
  match head.desc with
  | Var var -> walk_head_var cx head var
  | Apply { func; arg } ->
      walk_head cx func;
      walk_exp cx arg
  | Con _ | Operation _ -> ()
  | Basis_function _ ->
      refuse (maker cx) (Unsupported Basis_function) head.span
  | Literal _ | Tuple _ | Select _ | Record _ | Sequence _ | List _ | Let _
  | Andalso _ | Orelse _ | If _ | While _ | Case _ | Fn _ ->
      walk_exp cx head

(* A name in function position: a call of a known function, or a value
   applied, whose function type is spread (and refused). *)
and walk_head_var cx (head : Typed_tree.exp) var =
  match classify_in cx.state.registry var with
  | Known_function ->
      ignore (callee_in (maker cx) cx.instance head.span var head.ty)
  | Value -> walk_exp cx head

and walk_rule cx (rule : Typed_tree.rule) =
  walk_pat cx rule.pat;
  walk_exp cx rule.body

and walk_dec cx (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings -> List.iter (walk_val cx dec.span) bindings
  | Fun _ | Datatype _ | Abbreviation | Open -> ()
  | Local { hidden; visible } -> List.iter (walk_dec cx) (hidden @ visible)

and walk_val cx span (binding : Typed_tree.val_binding) =
  (match binding.generalized with
  | [] -> ()
  | _ :: _ -> refuse (maker cx) (Unsupported Polymorphic_value) span);
  walk_exp cx binding.definition;
  walk_pat cx binding.pattern

and walk_pat cx (pat : Typed_tree.pat) =
  spread_node cx pat.span pat.ty;
  match pat.desc with
  | Pat_wildcard | Pat_literal _ | Pat_bind _ | Pat_con { arg = None; _ } -> ()
  | Pat_con { arg = Some arg; _ } | Pat_as { pat = arg; _ } -> walk_pat cx arg
  | Pat_tuple parts | Pat_list parts -> List.iter (walk_pat cx) parts
  | Pat_record fields ->
      List.iter
        (fun (field : _ Ast.field) -> walk_pat cx field.value)
        fields

let walk_instance state instance =
  let cx = { state; instance } in
  List.iter
    (fun (clause : Typed_tree.clause Ast.node) ->
      List.iter (walk_pat cx) clause.desc.params;
      walk_exp cx clause.desc.clause_body)
    instance.info.binding.clauses

(* Dependency order: a depth-first walk of the payload references from
   each instance in the order made, each instance placed after the ones it
   reaches; an explicit stack, as a chain of instances can be as long as
   the cap. *)

let referenced (declaration : Core_ir.datatype_declaration) =
  List.concat_map
    (fun (constructor : Core_ir.constructor_declaration) ->
      List.filter_map
        (fun (leaf : Core_type.leaf) ->
          match leaf with
          | Datatype datatype -> Some datatype
          | Integer _ | Bool | Char -> None)
        constructor.payload_types)
    declaration.constructors

module Core_datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

let dependency_order made =
  let by_datatype =
    List.fold_left
      (fun map ((instance : datatype_instance), declaration) ->
        Core_datatype_map.add instance.declared (instance, declaration) map)
      Core_datatype_map.empty made
  in
  let entry datatype =
    match Core_datatype_map.find_opt datatype by_datatype with
    | Some entry -> entry
    | None -> Internal_error.unlocated "a payload names an undeclared instance"
  in
  let visited = ref Core_datatype_map.empty in
  let placed = ref [] in
  let enter ((instance : datatype_instance), declaration) =
    visited := Core_datatype_map.add instance.declared () !visited;
    ((instance, declaration), referenced declaration)
  in
  (* Each stack entry: an instance and the references it has left. *)
  let rec run = function
    | [] -> ()
    | (top, []) :: rest ->
        placed := top :: !placed;
        run rest
    | (top, next :: later) :: rest ->
        if Core_datatype_map.mem next !visited then run ((top, later) :: rest)
        else run (enter (entry next) :: (top, later) :: rest)
  in
  let visit entry = run [ enter entry ] in
  List.iter
    (fun ((instance : datatype_instance), declaration) ->
      if not (Core_datatype_map.mem instance.declared !visited) then
        visit (instance, declaration))
    made;
  List.rev !placed

(* The work list: pending datatype instances first, then the next
   function instance. *)
let rec settle state =
  match Queue.take_opt state.pending_datatypes with
  | Some instance ->
      declare_datatype state instance;
      settle state
  | None -> (
      match Queue.take_opt state.pending_functions with
      | Some instance ->
          walk_instance state instance;
          settle state
      | None -> ())

let make_root state var =
  let span = Value_var.span var in
  let info = function_info state.registry span var in
  let key = { Function_key.var; inside = None; arguments = [] } in
  let call = { key; callee_info = info; callee_enclosing = None } in
  ignore (make_function state Root span call)

let collect names program =
  let state =
    {
      names;
      datatype_names = Core_type.supply ();
      registry = register program;
      datatype_table = Datatype_map.empty;
      function_table = Function_map.empty;
      made = 0;
      made_datatypes = [];
      made_functions = [];
      pending_datatypes = Queue.create ();
      pending_functions = Queue.create ();
    }
  in
  List.iter (make_root state) state.registry.roots;
  settle state;
  {
    settled_registry = state.registry;
    settled_datatypes = state.datatype_table;
    settled_functions = state.function_table;
    in_order = dependency_order (List.rev state.made_datatypes);
    instances = List.rev state.made_functions;
  }

let program names typed =
  match collect names typed with
  | t -> Ok t
  | exception Refused error -> Error error

(* Lowering's questions *)

let leaves t instance span ty = spread (Find t) instance.assignment span ty

let callee t instance span var ty = callee_in (Find t) instance span var ty

(* The listing *)

let constructor_text (constructor : Core_ir.constructor_declaration) =
  match constructor.payload_types with
  | [] -> constructor.constructor_name
  | payload ->
      Printf.sprintf "%s of %s" constructor.constructor_name
        (String.concat ", " (List.map Core_type.text payload))

let datatype_line
    ((instance : datatype_instance),
     (declaration : Core_ir.datatype_declaration)) =
  Printf.sprintf "datatype %s = %s: %s"
    (Core_type.datatype_text instance.declared)
    (instance_text (Types.tycon_name instance.tycon) instance.type_arguments)
    (String.concat " | " (List.map constructor_text declaration.constructors))

let function_line instance =
  let inside =
    match instance.enclosing with
    | Some outer -> " in " ^ Core_name.func_text outer.func
    | None -> ""
  in
  Printf.sprintf "function %s = %s%s"
    (Core_name.func_text instance.func)
    (instance_text
       (Value_var.name instance.info.binding.var)
       instance.arguments)
    inside

let describe t =
  String.concat ""
    (List.map (fun line -> line ^ "\n")
       (List.map datatype_line t.in_order @ List.map function_line t.instances))
