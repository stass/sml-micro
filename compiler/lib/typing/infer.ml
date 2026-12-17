(* Infer: the inference walk over the syntax tree, giving the typed tree.

   The walk is algorithm W over mutable variables (Types): each rule gives
   its construct fresh variables where the rule leaves a type open, and
   unifies where the rule says two types are one.  The first unification
   that fails stops the walk with a diagnostic naming the construct and
   the role the two types played ([unify]).

   Let polymorphism.  A [val] binding's definition and pattern, and a
   recursive group's functions, are typed one let-level deeper
   (Types.with_inner_level), then closed: generalized if the definition is
   non-expansive (the value restriction of SML '97, [nonexpansive]), kept
   monomorphic otherwise.  Inside a recursive group, each function is
   bound to its own monomorphic type, so recursion is monomorphic; the
   group is generalized only once all its functions are typed
   ([infer_group]).

   A top-level declaration is closed by two checks after its walk
   ([infer_top_dec]): each [=] or [<>] in it must have an operand type the
   rule of Equality admits, which a later part of the declaration may
   still fix, so the check waits until the declaration is complete; and
   no binder of the declaration may keep a variable the value restriction
   left open.

   Operators take their fixed meanings (Infix.meaning).  Arithmetic and
   ordering are typed at int only ([operation_type]): overloading over
   the numeric types and char replaces that one function.

   Bounds: the walk recurses on the syntax tree, whose depth Parse bounds;
   every walk of a type is bounded by Types, whose bounds become
   diagnostics here ([within]).

   Failure: the one exception [Failed], raised by [fail] at the first
   problem and caught in [program].  Entry point: [program]. *)

exception Failed of Type_error.t

type pending_equality = { equality_span : Span.t; operand : Types.t }

type cx = {
  types : Types.cx;
  vars : Value_var.supply;
  mutable equalities : pending_equality list;
      (* of the current top-level declaration, newest first *)
}

module Name_set = Set.Make (String)

(* The variables one pattern, or the parameters of one clause, bind. *)
type pattern_scope = {
  mutable bound : bound_variable list; (* newest first *)
  mutable bound_names : Name_set.t;
}

and bound_variable = { name : string; var : Value_var.t; var_ty : Types.t }

(* A function of a recursive group, from a [fun] or a [val rec]. *)
type source_function = {
  function_name : string;
  function_span : Span.t;
  arity : int;
  source_clauses : source_clause Ast.node list;
}

and source_clause = { source_params : Ast.pat list; source_body : Ast.exp }

(* A function of a group while its bodies are typed. *)
type group_member = {
  source : source_function;
  member_var : Value_var.t;
  param_tys : Types.t list;
  result_ty : Types.t;
  member_ty : Types.t;
}

let fail span problem = raise (Failed { Type_error.span; problem })

let unsupported span what = fail span (Unsupported what)

let exp_node desc ty span : Typed_tree.exp = { desc; ty; span }

let pat_node desc ty span : Typed_tree.pat = { desc; ty; span }

let within span = function
  | Types.Within value -> value
  | Types.Beyond bound -> fail span (Beyond_bound bound)

let unify cx span role ~expected ~found =
  match within span (Types.unify cx.types ~expected ~found) with
  | Types.Unified -> ()
  | Mismatch -> fail span (Mismatch { role; expected; found })
  | Cyclic -> fail span (Cyclic { role; expected; found })

let instantiate cx span scheme = within span (Types.instantiate cx.types scheme)

let fresh cx = Types.fresh cx.types

let rec curried params result =
  match params with
  | [] -> result
  | param :: rest -> Types.arrow ~domain:param ~range:(curried rest result)

let function_parts span t =
  match Types.view t with
  | Function { domain; range } -> (domain, range)
  | Variable _ | Constructed _ | Tuple _ ->
      Internal_error.at span "a constructor's type is no function type"

let last_type span (exps : Typed_tree.exp list) =
  match List.rev exps with
  | last :: _ -> last.ty
  | [] -> Internal_error.at span "an empty sequence"

let new_scope () = { bound = []; bound_names = Name_set.empty }

let value_binding name var scheme = { Env.name; entry = Value { var; scheme } }

let monomorphic_bindings scope =
  List.rev_map
    (fun { name; var; var_ty } ->
      value_binding name var (Types.monomorphic var_ty))
    scope.bound

let generalized_bindings generalization scope =
  List.rev_map
    (fun { name; var; var_ty } ->
      value_binding name var (Types.scheme generalization var_ty))
    scope.bound

(* Literals *)

(* A decimal literal is an int, whose range it must fit.  Overloaded
   literals, typed by the expected type, replace this. *)
let int_literal_fits ~negative magnitude =
  let largest_magnitude = if negative then 0x8000_0000L else 0x7FFF_FFFFL in
  Int64.unsigned_compare magnitude largest_magnitude <= 0

let literal_type span (literal : Ast.literal) =
  match literal with
  | Int { negative; magnitude } ->
      if not (int_literal_fits ~negative magnitude) then
        fail span Int_literal_out_of_range;
      Initial.int
  | Char _ -> Initial.char
  | String _ -> Initial.string
  | Word _ -> unsupported span Word_literals
  | Real _ -> unsupported span Real_literals

let pattern_literal_type span (literal : Ast.literal) =
  match literal with
  | Real _ -> fail span Float_literal_pattern
  | Int _ | Char _ | String _ | Word _ -> literal_type span literal

(* Names and operators *)

let lookup span env (long_name : Ast.long_name) =
  match long_name.qualifiers with
  | _ :: _ -> unsupported span Qualified_names
  | [] -> Env.find env long_name.name

(* The type of [=] and [<>]: a pair of one operand type, whose verdict
   waits for the end of the top-level declaration. *)
let equality_type cx span =
  let operand = fresh cx in
  cx.equalities <- { equality_span = span; operand } :: cx.equalities;
  Types.arrow ~domain:(Types.tuple [ operand; operand ]) ~range:Initial.bool

(* Arithmetic and ordering at int.  Overloading resolves these at one
   numeric type (or char, for ordering) per use; it replaces this
   function. *)
let int_pair_to result =
  Types.arrow ~domain:(Types.tuple [ Initial.int; Initial.int ]) ~range:result

let operation_type cx span : Infix.operation -> Types.t = function
  | Equality (Equal_to | Not_equal_to) -> equality_type cx span
  | Arithmetic Float_divide -> unsupported span Float_division
  | Arithmetic (Add | Subtract | Multiply | Floor_divide | Floor_modulo) ->
      int_pair_to Initial.int
  | Ordering (Less_than | Greater_than | Less_or_equal | Greater_or_equal) ->
      int_pair_to Initial.bool

let basis_function_type cx span ~structure ~name =
  match Initial.basis_function_scheme ~structure ~name with
  | Some scheme -> instantiate cx span scheme
  | None -> Internal_error.at span "an operator names an unknown Basis function"

(* The operator as a value, with its fixed meaning. *)
let infer_operator cx span operator : Typed_tree.exp =
  match Infix.meaning operator with
  | Constructor ->
      let scheme = Initial.constructor_scheme Constructor.cons in
      exp_node (Con Constructor.cons) (instantiate cx span scheme) span
  | Operation operation ->
      exp_node (Operation operation) (operation_type cx span operation) span
  | Basis_function { structure; name } ->
      exp_node
        (Basis_function { structure; name })
        (basis_function_type cx span ~structure ~name)
        span

(* Patterns *)

(* The one way a value name gets a binder: a pattern variable, an [as]
   alias, a function of a recursive group.  A constructor's name is never
   rebound, so a later pattern that names it still matches the
   constructor, as in SML. *)
let new_binder cx env span name =
  (match Env.find env name with
  | Some (Constructor _) -> fail span Constructor_rebound
  | Some (Value _) | None -> ());
  Value_var.fresh cx.vars name

let bind_variable cx env scope span name ty =
  if Name_set.mem name scope.bound_names then fail span Duplicate_binder;
  let var = new_binder cx env span name in
  scope.bound <- { name; var; var_ty = ty } :: scope.bound;
  scope.bound_names <- Name_set.add name scope.bound_names;
  var

(* The constructor a constructor pattern with an argument applies. *)
let applied_constructor span env long_name =
  match lookup span env long_name with
  | Some (Constructor { con; scheme }) ->
      if not con.has_argument then fail span Constructor_takes_no_argument;
      (con, scheme)
  | Some (Value _) | None -> fail span Not_a_constructor

let rec infer_pat cx env scope (pat : Ast.pat) : Typed_tree.pat =
  let span = pat.span in
  match pat.desc with
  | Pat_wildcard -> pat_node Pat_wildcard (fresh cx) span
  | Pat_literal literal ->
      pat_node (Pat_literal literal) (pattern_literal_type span literal) span
  | Pat_name long_name -> infer_pat_name cx env scope span long_name
  | Pat_con { con; arg } ->
      let con, scheme = applied_constructor span env con in
      infer_pat_con cx env scope span con scheme arg
  | Pat_op_con { operator; arg } ->
      infer_pat_op_con cx env scope span operator arg
  | Pat_cons { head; tail } ->
      let pair = { Ast.desc = Ast.Pat_tuple [ head; tail ]; span } in
      infer_cons_pattern cx env scope span pair
  | Pat_tuple pats ->
      let pats = List.map (infer_pat cx env scope) pats in
      pat_node
        (Pat_tuple pats)
        (Types.tuple (List.map (fun (p : Typed_tree.pat) -> p.ty) pats))
        span
  | Pat_list pats -> infer_pat_list cx env scope span pats
  | Pat_record _ -> unsupported span Records
  | Pat_constraint _ -> unsupported span Type_annotations
  | Pat_as { alias; pat } -> infer_pat_as cx env scope span alias pat

(* A name in a pattern is a constant constructor if one is in scope, and
   otherwise binds a variable, as in SML. *)
and infer_pat_name cx env scope span long_name =
  match lookup span env long_name with
  | Some (Constructor { con; scheme }) ->
      if con.has_argument then fail span Constructor_needs_argument;
      pat_node (Pat_con { con; arg = None }) (instantiate cx span scheme) span
  | Some (Value _) | None ->
      let ty = fresh cx in
      let var = bind_variable cx env scope span long_name.name ty in
      pat_node (Pat_bind var) ty span

and infer_pat_con cx env scope span con scheme arg =
  let domain, range = function_parts span (instantiate cx span scheme) in
  let arg = infer_pat cx env scope arg in
  unify cx arg.span Constructor_argument ~expected:domain ~found:arg.ty;
  pat_node (Pat_con { con; arg = Some arg }) range span

and infer_pat_op_con cx env scope span operator arg =
  match Infix.meaning operator with
  | Constructor -> infer_cons_pattern cx env scope span arg
  | Operation _ | Basis_function _ ->
      fail span (Operator_not_constructor operator)

and infer_cons_pattern cx env scope span arg =
  let scheme = Initial.constructor_scheme Constructor.cons in
  infer_pat_con cx env scope span Constructor.cons scheme arg

and infer_pat_list cx env scope span pats =
  let element = fresh cx in
  let pats = List.map (infer_pat cx env scope) pats in
  List.iter
    (fun (p : Typed_tree.pat) ->
      unify cx p.span List_elements ~expected:element ~found:p.ty)
    pats;
  pat_node (Pat_list pats) (Initial.list element) span

and infer_pat_as cx env scope span alias pat =
  let pat = infer_pat cx env scope pat in
  let var = bind_variable cx env scope span alias pat.ty in
  pat_node (Pat_as { var; pat }) pat.ty span

(* Value restriction *)

(* Whether applying the constructor only builds a value: true of every
   datatype constructor, and false of [ref], which allocates a cell. *)
let builds_value (con : Constructor.t) =
  match con.tycon with
  | Builtin (Bool | List) -> true
  | Builtin Ref -> false
  | Builtin (Int | Char | String) ->
      Internal_error.unlocated "a constructor of a type that has none"

let is_value_constructor (exp : Typed_tree.exp) =
  match exp.desc with
  | Con con -> builds_value con
  | Literal _ | Var _ | Operation _ | Basis_function _ | Tuple _ | Sequence _
  | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _ | While _ | Case _
  | Fn _ ->
      false

(* SML '97's non-expansive expressions (Definition, section 4.7), those
   whose evaluation allocates no cell and runs no code: a binding is
   generalized only if its definition is one. *)
let rec nonexpansive (exp : Typed_tree.exp) =
  match exp.desc with
  | Literal _ | Var _ | Con _ | Operation _ | Basis_function _ | Fn _ -> true
  | Tuple exps | List exps -> List.for_all nonexpansive exps
  | Apply { func; arg } -> is_value_constructor func && nonexpansive arg
  | Sequence _ | Let _ | Andalso _ | Orelse _ | If _ | While _ | Case _ -> false

let close cx span ~generalizable types =
  within span (Types.close cx.types ~generalizable types)

(* Recursive groups and [and]: the syntactic checks *)

let check_distinct_names span (bindings : Env.binding list) =
  ignore
    (List.fold_left
       (fun seen (binding : Env.binding) ->
         if Name_set.mem binding.name seen then fail span Duplicate_binder;
         Name_set.add binding.name seen)
       Name_set.empty
       bindings)

let check_distinct_functions functions =
  ignore
    (List.fold_left
       (fun seen f ->
         if Name_set.mem f.function_name seen then
           fail f.function_span Duplicate_binder;
         Name_set.add f.function_name seen)
       Name_set.empty
       functions)

(* One function of a [fun]: every clause names it and takes as many
   parameters as the first. *)
let fun_function span (clauses : Ast.clause Ast.node list) =
  match clauses with
  | [] -> Internal_error.at span "a function with no clause"
  | first :: _ ->
      let function_name = first.desc.fun_name in
      let arity = List.length first.desc.params in
      let source_clause (clause : Ast.clause Ast.node) =
        if not (String.equal clause.desc.fun_name function_name) then
          fail clause.span Clause_name_differs;
        if List.compare_length_with clause.desc.params arity <> 0 then
          fail clause.span Clause_arity_differs;
        if Option.is_some clause.desc.result_ty then
          unsupported clause.span Type_annotations;
        {
          Ast.desc =
            {
              source_params = clause.desc.params;
              source_body = clause.desc.clause_body;
            };
          span = clause.span;
        }
      in
      {
        function_name;
        function_span = first.span;
        arity;
        source_clauses = List.map source_clause clauses;
      }

(* One function of a [val rec]: a name bound to [fn] rules, each a clause
   of one parameter. *)
let val_rec_function ({ pattern; definition } : Ast.val_binding) =
  let function_name =
    match pattern.desc with
    | Pat_name { qualifiers = []; name } -> name
    | Pat_name { qualifiers = _ :: _; _ }
    | Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_op_con _ | Pat_cons _
    | Pat_tuple _ | Pat_list _ | Pat_record _ | Pat_constraint _ | Pat_as _ ->
        fail pattern.span Val_rec_not_variable
  in
  let rules =
    match definition.desc with
    | Fn rules -> rules
    | Literal _ | Name _ | Operator _ | Selector _ | Tuple _ | Sequence _
    | List _ | Record _ | Let _ | Apply _ | Infix _ | Constraint _
    | Andalso _ | Orelse _ | If _ | While _ | Case _ ->
        fail definition.span Val_rec_not_fn
  in
  let source_clause ({ pat; body } : Ast.rule) =
    {
      Ast.desc = { source_params = [ pat ]; source_body = body };
      span = { Span.start = pat.span.start; stop = body.span.stop };
    }
  in
  {
    function_name;
    function_span = pattern.span;
    arity = 1;
    source_clauses = List.map source_clause rules;
  }

(* Expressions and declarations *)

let rec infer_exp cx env (exp : Ast.exp) : Typed_tree.exp =
  let span = exp.span in
  match exp.desc with
  | Literal literal ->
      exp_node (Literal literal) (literal_type span literal) span
  | Name long_name -> infer_name cx env span long_name
  | Operator operator -> infer_operator cx span operator
  | Selector _ -> unsupported span Record_selectors
  | Record _ -> unsupported span Records
  | Constraint _ -> unsupported span Type_annotations
  | Tuple exps ->
      let exps = List.map (infer_exp cx env) exps in
      exp_node
        (Tuple exps)
        (Types.tuple (List.map (fun (e : Typed_tree.exp) -> e.ty) exps))
        span
  | Sequence exps ->
      let exps = List.map (infer_exp cx env) exps in
      exp_node (Sequence exps) (last_type span exps) span
  | List exps -> infer_list cx env span exps
  | Let { decs; body } -> infer_let cx env span decs body
  | Apply { func; arg } ->
      let func = infer_exp cx env func in
      let arg = infer_exp cx env arg in
      infer_apply cx span func arg
  | Infix { operator; left; right } ->
      infer_infix cx env span operator left right
  | Andalso { left; right } ->
      let left, right =
        infer_boolean_operands cx env Andalso_operand left right
      in
      exp_node (Andalso { left; right }) Initial.bool span
  | Orelse { left; right } ->
      let left, right =
        infer_boolean_operands cx env Orelse_operand left right
      in
      exp_node (Orelse { left; right }) Initial.bool span
  | If { condition; consequent; alternative } ->
      infer_if cx env span condition consequent alternative
  | While { condition; body } -> infer_while cx env span condition body
  | Case { subject; rules } -> infer_case cx env span subject rules
  | Fn rules -> infer_fn cx env span rules

and infer_name cx env span long_name =
  match lookup span env long_name with
  | Some (Value { var; scheme }) ->
      exp_node (Var var) (instantiate cx span scheme) span
  | Some (Constructor { con; scheme }) ->
      exp_node (Con con) (instantiate cx span scheme) span
  | None -> fail span Unbound_name

and infer_list cx env span exps =
  let element = fresh cx in
  let exps = List.map (infer_exp cx env) exps in
  List.iter
    (fun (e : Typed_tree.exp) ->
      unify cx e.span List_elements ~expected:element ~found:e.ty)
    exps;
  exp_node (List exps) (Initial.list element) span

and infer_let cx env span decs body =
  let decs, bindings = infer_decs cx env decs in
  let body = infer_exp cx (Env.extend env bindings) body in
  exp_node (Let { decs; body }) body.ty span

(* Application: the function's type is [domain -> range], and the
   argument's type is [domain]. *)
and infer_apply cx span (func : Typed_tree.exp) (arg : Typed_tree.exp) =
  let domain = fresh cx in
  let range = fresh cx in
  unify cx func.span Applied_function
    ~expected:(Types.arrow ~domain ~range)
    ~found:func.ty;
  unify cx arg.span Application_argument ~expected:domain ~found:arg.ty;
  exp_node (Apply { func; arg }) range span

(* [a op b] applies the operator to the pair [(a, b)]. *)
and infer_infix cx env span operator left right =
  let func = infer_operator cx span operator in
  let left = infer_exp cx env left in
  let right = infer_exp cx env right in
  let pair_ty = Types.tuple [ left.ty; right.ty ] in
  let pair = exp_node (Tuple [ left; right ]) pair_ty span in
  infer_apply cx span func pair

and infer_boolean_operands cx env (role : Type_error.role) left right =
  let left = infer_exp cx env left in
  unify cx left.span role ~expected:Initial.bool ~found:left.ty;
  let right = infer_exp cx env right in
  unify cx right.span role ~expected:Initial.bool ~found:right.ty;
  (left, right)

and infer_if cx env span condition consequent alternative =
  let condition = infer_exp cx env condition in
  unify cx condition.span If_condition
    ~expected:Initial.bool
    ~found:condition.ty;
  let consequent = infer_exp cx env consequent in
  let alternative = infer_exp cx env alternative in
  unify cx alternative.span If_branches
    ~expected:consequent.ty
    ~found:alternative.ty;
  exp_node (If { condition; consequent; alternative }) consequent.ty span

and infer_while cx env span condition body =
  let condition = infer_exp cx env condition in
  unify cx condition.span While_condition
    ~expected:Initial.bool
    ~found:condition.ty;
  let body = infer_exp cx env body in
  exp_node (While { condition; body }) Initial.unit span

and infer_case cx env span subject rules =
  let subject = infer_exp cx env subject in
  let result = fresh cx in
  let rules = infer_rules cx env ~param:subject.ty ~result rules in
  exp_node (Case { subject; rules }) result span

and infer_fn cx env span rules =
  let param = fresh cx in
  let result = fresh cx in
  let rules = infer_rules cx env ~param ~result rules in
  exp_node (Fn rules) (Types.arrow ~domain:param ~range:result) span

(* A match: every pattern has the type [param] and every body [result]. *)
and infer_rules cx env ~param ~result rules =
  List.map
    (fun ({ pat; body } : Ast.rule) ->
      let scope = new_scope () in
      let pat = infer_pat cx env scope pat in
      unify cx pat.span Match_patterns ~expected:param ~found:pat.ty;
      let body_env = Env.extend env (monomorphic_bindings scope) in
      let body = infer_exp cx body_env body in
      unify cx body.span Match_bodies ~expected:result ~found:body.ty;
      { Typed_tree.pat; body })
    rules

(* Declarations in order, each seeing those before it; the answer's
   bindings are all they add, in order. *)
and infer_decs cx env decs =
  let env = ref env in
  let added = ref [] in
  let typed =
    List.map
      (fun dec ->
        let typed, bindings = infer_dec cx !env dec in
        env := Env.extend !env bindings;
        added := List.rev_append bindings !added;
        typed)
      decs
  in
  (typed, List.rev !added)

and infer_dec cx env (dec : Ast.dec) : Typed_tree.dec * Env.binding list =
  let span = dec.span in
  match dec.desc with
  | Val { tyvars = _ :: _; _ } | Fun { tyvars = _ :: _; _ } ->
      unsupported span Explicit_type_variables
  | Val { tyvars = []; recursive = false; bindings } ->
      infer_val cx env span bindings
  | Val { tyvars = []; recursive = true; bindings } ->
      let functions = List.map val_rec_function bindings in
      infer_group cx env span ~annotations:[] functions
  | Fun { annotations; tyvars = []; functions } ->
      let functions =
        List.map
          (fun clauses -> fun_function span clauses)
          functions
      in
      infer_group cx env span ~annotations functions
  | Type _ -> unsupported span Type_declarations
  | Datatype _ -> unsupported span Datatype_declarations
  | Local { hidden; visible } ->
      let hidden, hidden_bindings = infer_decs cx env hidden in
      let visible, visible_bindings =
        infer_decs cx (Env.extend env hidden_bindings) visible
      in
      ({ desc = Local { hidden; visible }; span }, visible_bindings)

(* [val p1 = e1 and p2 = e2]: each definition sees the environment before
   the declaration, and no name is bound twice across the bindings. *)
and infer_val cx env span bindings =
  let results = List.map (infer_val_binding cx env) bindings in
  let added = List.concat_map snd results in
  check_distinct_names span added;
  ({ desc = Val (List.map fst results); span }, added)

(* One binding of a [val]: SML's rule for [valbind], with the value
   restriction deciding whether the pattern's variables generalize. *)
and infer_val_binding cx env ({ pattern; definition } : Ast.val_binding) =
  let scope = new_scope () in
  (* Both at the inner level: the pattern's variables are the binding's
     own, generalizable with the definition's. *)
  let pattern, definition =
    Types.with_inner_level cx.types (fun () ->
        let definition = infer_exp cx env definition in
        let pattern = infer_pat cx env scope pattern in
        unify cx pattern.span Val_pattern
          ~expected:pattern.ty
          ~found:definition.ty;
        (pattern, definition))
  in
  let generalization =
    close cx definition.span
      ~generalizable:(nonexpansive definition)
      [ pattern.ty ]
  in
  let typed : Typed_tree.val_binding =
    { pattern; definition; generalized = Types.generalized generalization }
  in
  (typed, generalized_bindings generalization scope)

(* A recursive group: every function is bound, at its one monomorphic
   type, in the bodies of all of them; the group generalizes once all are
   typed. *)
and infer_group cx env span ~annotations functions =
  check_distinct_functions functions;
  let members, typed =
    Types.with_inner_level cx.types (fun () ->
        let members = List.map (group_member cx env) functions in
        let group_env =
          Env.extend env
            (List.map
               (fun member ->
                 member_binding member (Types.monomorphic member.member_ty))
               members)
        in
        (members, List.map (infer_function cx group_env) members))
  in
  let generalization =
    close cx span ~generalizable:true
      (List.map (fun member -> member.member_ty) members)
  in
  let bindings =
    List.map
      (fun member ->
        member_binding member (Types.scheme generalization member.member_ty))
      members
  in
  ( {
      Ast.desc =
        Typed_tree.Fun
          {
            annotations;
            functions = typed;
            generalized = Types.generalized generalization;
          };
      span;
    },
    bindings )

and member_binding member scheme =
  value_binding member.source.function_name member.member_var scheme

and group_member cx env source =
  let param_tys = List.init source.arity (fun _ -> fresh cx) in
  let result_ty = fresh cx in
  {
    source;
    member_var =
      new_binder cx env source.function_span source.function_name;
    param_tys;
    result_ty;
    member_ty = curried param_tys result_ty;
  }

and infer_function cx env member : Typed_tree.function_binding =
  {
    var = member.member_var;
    function_ty = member.member_ty;
    clauses =
      List.map (infer_clause cx env member) member.source.source_clauses;
  }

(* A clause: its parameters bind distinct variables, each parameter has
   the function's type for its position, and the body its result type. *)
and infer_clause cx env member (clause : source_clause Ast.node) =
  let scope = new_scope () in
  if List.compare_lengths clause.desc.source_params member.param_tys <> 0 then
    Internal_error.at clause.span "a clause of the wrong arity";
  let params =
    List.map2
      (fun param param_ty ->
        let param = infer_pat cx env scope param in
        unify cx param.span Clause_parameter ~expected:param_ty ~found:param.ty;
        param)
      clause.desc.source_params
      member.param_tys
  in
  let body_env = Env.extend env (monomorphic_bindings scope) in
  let body = infer_exp cx body_env clause.desc.source_body in
  unify cx body.span Clause_result ~expected:member.result_ty ~found:body.ty;
  { Ast.desc = { Typed_tree.params; clause_body = body }; span = clause.span }

(* Top-level declarations *)

let check_equality ({ equality_span; operand } : pending_equality) =
  match Equality.classify operand with
  | Admitted -> ()
  | Open -> fail equality_span Equality_open
  | Refused refused -> fail equality_span (Equality_refused refused)

let check_determined cx span ty =
  if within span (Types.undetermined cx.types ty) then
    fail span (Undetermined_binding ty)

(* The binders of a pattern, each with its span and type. *)
let rec pattern_binders (pat : Typed_tree.pat) =
  match pat.desc with
  | Pat_wildcard | Pat_literal _ | Pat_con { arg = None; _ } -> []
  | Pat_bind _ -> [ (pat.span, pat.ty) ]
  | Pat_con { arg = Some arg; _ } -> pattern_binders arg
  | Pat_tuple pats | Pat_list pats -> List.concat_map pattern_binders pats
  | Pat_as { pat = inner; _ } -> (pat.span, pat.ty) :: pattern_binders inner

let function_span (dec : Typed_tree.dec) (f : Typed_tree.function_binding) =
  match f.clauses with
  | first :: _ -> first.span
  | [] -> dec.span

(* Every binder a top-level declaration adds, hidden ones included: each
   is a value of the program, evaluated at build time. *)
let rec check_binders cx (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.iter
        (fun ({ pattern; _ } : Typed_tree.val_binding) ->
          List.iter
            (fun (span, ty) -> check_determined cx span ty)
            (pattern_binders pattern))
        bindings
  | Fun { functions; _ } ->
      List.iter
        (fun (f : Typed_tree.function_binding) ->
          check_determined cx (function_span dec f) f.function_ty)
        functions
  | Local { hidden; visible } ->
      List.iter (check_binders cx) hidden;
      List.iter (check_binders cx) visible

(* A declaration at the top level: its walk, then the checks that wait for
   its end. *)
let infer_top_dec cx env dec =
  cx.equalities <- [];
  let typed, bindings = infer_dec cx env dec in
  List.iter check_equality (List.rev cx.equalities);
  check_binders cx typed;
  (typed, bindings)

let infer_program program =
  let types = Types.start () in
  let cx = { types; vars = Value_var.supply (); equalities = [] } in
  let env = ref Initial.environment in
  List.map
    (fun dec ->
      let typed, bindings = infer_top_dec cx !env dec in
      env := Env.extend !env bindings;
      typed)
    program

let program program =
  match infer_program program with
  | typed -> Ok typed
  | exception Failed error -> Error error
