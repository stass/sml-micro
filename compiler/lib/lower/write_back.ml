(* Write_back: the evaluator run over the typed tree, then one walk that
   replaces each use of a binder bound to a primitive, and each use
   written as a primitive, by that primitive, or by its body's binder
   where lowering compiles the primitive as Basis code (a binder bound to
   such a primitive goes straight to the body), but a text compared for
   equality with a short literal by a match on it; and each use of a binder
   bound to a top-level [fun] by that function's binder, and of one bound
   to a constructor by that constructor.  Before the evaluator runs, each top-level [val f = fn rules] becomes
   the function [f].  The result keeps the tree and the values it was
   evaluated to together.  Binders are unique, so no scope is tracked: a
   local binder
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

(* [fn rules] as the clauses of a function: one parameter each, as
   [val rec] gives. *)
let clauses_of_rules rules =
  List.map
    (fun (rule : Typed_tree.rule) : Typed_tree.clause Ast.node ->
      {
        desc =
          {
            params = [ rule.pat ];
            clause_guard = rule.guard;
            clause_body = rule.body;
          };
        span = { rule.pat.span with stop = rule.body.span.stop };
      })
    rules

(* A top-level [val] whose pattern is a variable and whose definition is
   directly a [fn], [val f = fn rules], as the function [f]: a group of
   its own whose clauses are the rules.  [f] is then a known function,
   called directly where it is applied and used as a value as any
   top-level [fun] is. *)
let fn_function (binding : Typed_tree.val_binding) =
  match binding.pattern.desc with
  | Pat_bind var -> (
      match binding.definition.desc with
      | Fn rules ->
          Some
            ({
               var;
               function_ty = binding.pattern.ty;
               clauses = clauses_of_rules rules;
               annotations = [];
             }
              : Typed_tree.function_binding)
      | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _
      | Record _ | Sequence _ | List _ | Let _ | Apply _ | Andalso _
      | Orelse _ | If _ | While _ | Case _ | Region_block _ | At _ | Build _ | Parse _ ->
          None)
  | Pat_wildcard | Pat_literal _ | Pat_as _ | Pat_con _ | Pat_tuple _
  | Pat_list _ | Pat_record _ | Pat_bits _ ->
      None

let rec pattern_binders found (pat : Typed_tree.pat) =
  match pat.desc with
  | Pat_wildcard | Pat_literal _ | Pat_con { arg = None; _ } -> found
  | Pat_bind var -> Binder_map.add var () found
  | Pat_as { var; pat } -> pattern_binders (Binder_map.add var () found) pat
  | Pat_con { arg = Some arg; _ } -> pattern_binders found arg
  | Pat_tuple parts | Pat_list parts ->
      List.fold_left pattern_binders found parts
  | Pat_record fields ->
      List.fold_left
        (fun found (field : (_, _) Typed_tree.field) ->
          pattern_binders found field.value)
        found fields
  | Pat_bits { fields; _ } ->
      List.fold_left
        (fun found (var, _) -> Binder_map.add var () found)
        found
        (Typed_tree_walk.bit_binders fields)

(* Every binder the top-level declarations bind, a [local]'s hidden part
   included. *)
let rec top_level_binders found (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.fold_left
        (fun found (binding : Typed_tree.val_binding) ->
          pattern_binders found binding.pattern)
        found bindings
  | Fun _ -> top_level_functions found dec
  | Local { hidden; visible } ->
      List.fold_left top_level_binders found (hidden @ visible)
  | Datatype _ -> found

(* The binders a piece of the tree reads, and those it binds itself. *)
type scan = {
  mutable used : unit Binder_map.t;
  mutable bound : unit Binder_map.t;
}

(* The variables the pins of [pat] name, at any depth. *)
let rec pattern_pins (pat : Typed_tree.pat) =
  match pat.desc with
  | Pat_bits { fields; _ } -> List.map fst (Typed_tree_walk.bit_pins fields)
  | Pat_wildcard | Pat_literal _ | Pat_bind _ | Pat_con { arg = None; _ } -> []
  | Pat_con { arg = Some inner; _ } | Pat_as { pat = inner; _ } -> pattern_pins inner
  | Pat_tuple parts | Pat_list parts -> List.concat_map pattern_pins parts
  | Pat_record fields ->
      List.concat_map
        (fun (field : (_, _) Typed_tree.field) -> pattern_pins field.value)
        fields

(* A pattern binds its variables and reads those its pins name. *)
let scan_pat scan pat =
  scan.bound <- pattern_binders scan.bound pat;
  List.iter
    (fun var -> scan.used <- Binder_map.add var () scan.used)
    (pattern_pins pat)

let rec scan_exp scan (exp : Typed_tree.exp) =
  let walk = List.iter (scan_exp scan) in
  match exp.desc with
  | Var var -> scan.used <- Binder_map.add var () scan.used
  | Literal _ | Con _ | Operation _ -> ()
  | Tuple parts | Sequence parts | List parts -> walk parts
  | Select { record; _ } -> walk [ record ]
  | Record fields ->
      walk
        (List.map
           (fun (field : (_, _) Typed_tree.field) -> field.value)
           fields)
  | Let { decs; body } ->
      List.iter (scan_dec scan) decs;
      walk [ body ]
  | Apply { func = left; arg = right }
  | Andalso { left; right }
  | Orelse { left; right }
  | While { condition = left; body = right } ->
      walk [ left; right ]
  | If { condition; consequent; alternative } ->
      walk [ condition; consequent; alternative ]
  | Case { subject; rules; written = _ } ->
      walk [ subject ];
      List.iter (scan_rule scan) rules
  | Fn rules -> List.iter (scan_rule scan) rules
  | Region_block { region; limit; body } ->
      walk [ limit ];
      scan.bound <- Binder_map.add region () scan.bound;
      walk [ body ]
  | At { exp = placed; region } ->
      scan.used <- Binder_map.add region () scan.used;
      walk [ placed ]
  | Build { destination; segments } ->
      List.iter
        (fun var -> scan.used <- Binder_map.add var () scan.used)
        (Typed_tree_walk.build_size_vars segments);
      walk (Typed_tree_walk.build_exps destination segments)
  | Parse
      { subject; layout; used; on_done; need; on_need; reason; offset; on_bad }
    ->
      walk [ subject ];
      scan_pat scan layout;
      List.iter
        (fun var -> scan.bound <- Binder_map.add var () scan.bound)
        (List.filter_map Fun.id [ used; need; reason; offset ]);
      walk [ on_done; on_need; on_bad ]

and scan_rule scan (rule : Typed_tree.rule) =
  scan_pat scan rule.pat;
  List.iter (scan_exp scan) (Typed_tree_walk.rule_exps rule)

and scan_dec scan (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.iter
        (fun (binding : Typed_tree.val_binding) ->
          scan_pat scan binding.pattern;
          scan_exp scan binding.definition)
        bindings
  | Fun { functions; _ } ->
      List.iter
        (fun (binding : Typed_tree.function_binding) ->
          scan.bound <- Binder_map.add binding.var () scan.bound;
          List.iter
            (fun (clause : Typed_tree.clause Ast.node) ->
              List.iter (scan_pat scan) clause.desc.params;
              List.iter (scan_exp scan)
                (Typed_tree_walk.clause_exps clause.desc))
            binding.clauses)
        functions
  | Local { hidden; visible } -> List.iter (scan_dec scan) (hidden @ visible)
  | Datatype _ -> ()

(* Whether [fn rules] reads no binder but top-level ones and its own: its
   environment is then empty. *)
let reads_only_top_level top_level rules =
  let scan = { used = Binder_map.empty; bound = Binder_map.empty } in
  List.iter (scan_rule scan) rules;
  Binder_map.for_all
    (fun var () ->
      Binder_map.mem var top_level || Binder_map.mem var scan.bound)
    scan.used

(* Lifting the [fn]s out of a top-level [val]'s definition.  The
   definition runs in the evaluator alone, never in the image, so a [fn]
   in it that reads no binder but top-level ones and its own becomes a
   use of a function of its own, declared before the [val]: the evaluator
   then gives the function value it makes as that top-level function,
   which a top-level value can hold as a constant (Mono, Lower).  The new
   group quantifies the type variables of the declarations around the
   [fn], [generalized], the only ones its types can name besides its own
   declarations'; one its uses do not fix stands for unit, as in any
   group.  A [fn] that reads a binder of the definition stays: the
   function value it makes keeps that value, and a top-level value
   holding it is refused.  [lifted]: the groups made for the [val] being
   lifted, last first. *)
type lifting = {
  binders : Value_var.supply;
  top_level : unit Binder_map.t;
  mutable lifted : Typed_tree.dec list;
}

let rec lift_exp lifting generalized (exp : Typed_tree.exp) : Typed_tree.exp =
  let lift = lift_exp lifting generalized in
  let desc : Typed_tree.exp_desc =
    match exp.desc with
    | Fn rules when reads_only_top_level lifting.top_level rules ->
        let var = Value_var.fresh lifting.binders "fn" exp.span in
        let func : Typed_tree.function_binding =
          { var; function_ty = exp.ty; clauses = clauses_of_rules rules; annotations = [] }
        in
        lifting.lifted <-
          { desc = Fun { functions = [ func ]; generalized }; span = exp.span }
          :: lifting.lifted;
        Var var
    | Fn rules -> Fn (List.map (lift_rule lifting generalized) rules)
    | (Var _ | Literal _ | Con _ | Operation _) as desc -> desc
    | Tuple parts -> Tuple (List.map lift parts)
    | Select { label; record } -> Select { label; record = lift record }
    | Record fields ->
        Record
          (List.map
             (fun (field : (_, _) Typed_tree.field) ->
               { field with value = lift field.value })
             fields)
    | Sequence parts -> Sequence (List.map lift parts)
    | List elements -> List (List.map lift elements)
    | Let { decs; body } ->
        Let
          {
            decs = List.map (lift_dec lifting generalized) decs;
            body = lift body;
          }
    | Apply { func; arg } -> Apply { func = lift func; arg = lift arg }
    | Andalso { left; right } ->
        Andalso { left = lift left; right = lift right }
    | Orelse { left; right } -> Orelse { left = lift left; right = lift right }
    | If { condition; consequent; alternative } ->
        If
          {
            condition = lift condition;
            consequent = lift consequent;
            alternative = lift alternative;
          }
    | While { condition; body } ->
        While { condition = lift condition; body = lift body }
    | Case { subject; rules; written } ->
        Case
          {
            subject = lift subject;
            rules = List.map (lift_rule lifting generalized) rules;
            written;
          }
    | Region_block { region; limit; body } ->
        Region_block { region; limit = lift limit; body = lift body }
    | At { exp = placed; region } -> At { exp = lift placed; region }
    | Build { destination; segments } ->
        let destination, segments =
          Typed_tree_walk.map_build lift destination segments
        in
        Build { destination; segments }
    | Parse form ->
        let subject = lift form.subject in
        let on_done = lift form.on_done in
        let on_need = lift form.on_need in
        Parse { form with subject; on_done; on_need; on_bad = lift form.on_bad }
  in
  { exp with desc }

and lift_rule lifting generalized (rule : Typed_tree.rule) : Typed_tree.rule =
  let lift = lift_exp lifting generalized in
  { rule with guard = Option.map lift rule.guard; body = lift rule.body }

and lift_dec lifting generalized (node : Typed_tree.dec) : Typed_tree.dec =
  let desc : Typed_tree.dec_desc =
    match node.desc with
    | Val bindings -> Val (List.map (lift_binding lifting generalized) bindings)
    | Fun group ->
        let lift = lift_exp lifting (generalized @ group.generalized) in
        let clause (clause : Typed_tree.clause Ast.node) =
          {
            clause with
            desc =
              {
                clause.desc with
                clause_guard = Option.map lift clause.desc.clause_guard;
                clause_body = lift clause.desc.clause_body;
              };
          }
        in
        Fun
          {
            group with
            functions =
              List.map
                (fun (binding : Typed_tree.function_binding) ->
                  { binding with clauses = List.map clause binding.clauses })
                group.functions;
          }
    | Local { hidden; visible } ->
        Local
          {
            hidden = List.map (lift_dec lifting generalized) hidden;
            visible = List.map (lift_dec lifting generalized) visible;
          }
    | Datatype _ as desc -> desc
  in
  { node with desc }

and lift_binding lifting generalized (binding : Typed_tree.val_binding) =
  {
    binding with
    definition =
      lift_exp lifting (generalized @ binding.generalized) binding.definition;
  }

(* A top-level declaration with each [val] that [fn_function] makes a
   function as a group of its own, after the rest of its [val]: a [fn]
   is a value with no effect, and the other bindings of a
   [val ... and ...] cannot name it, so the order does not matter.  The
   groups lifted out of the rest's definitions ([lifting]) come first,
   so each is declared before the definition that uses it.  Run before
   the evaluator, which then gives [f] and every alias of it the value of
   the function [f]. *)
let rec functions_of_fns lifting (node : Typed_tree.dec) : Typed_tree.dec list
    =
  match node.desc with
  | Val bindings ->
      let made, kept =
        List.partition_map
          (fun (binding : Typed_tree.val_binding) ->
            match fn_function binding with
            | Some func -> Left (binding.generalized, func)
            | None -> Right (lift_binding lifting [] binding))
          bindings
      in
      let lifted = List.rev lifting.lifted in
      lifting.lifted <- [];
      let group (generalized, func) : Typed_tree.dec =
        { node with desc = Fun { functions = [ func ]; generalized } }
      in
      let kept =
        match kept with
        | [] -> []
        | _ :: _ -> [ { node with desc = Typed_tree.Val kept } ]
      in
      lifted @ kept @ List.map group made
  | Local { hidden; visible } ->
      [
        {
          node with
          desc =
            Local
              {
                hidden = List.concat_map (functions_of_fns lifting) hidden;
                visible = List.concat_map (functions_of_fns lifting) visible;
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
type context = {
  bodies : Basis_bodies.t;
  uses : use Binder_map.t;
}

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
      | Function { func = Primitive_function primitive; _ } ->
          Binder_map.add binding.var (Primitive_value primitive) found
      | Process (Class { class_name }) ->
          Binder_map.add binding.var (Primitive_value (Service { class_name })) found
      | Function { func = Recursive { name; supplied = []; _ }; _ }
        when Binder_map.mem name functions ->
          Binder_map.add binding.var (Function_value name) found
      | Function { func = Constructor_function con; _ } ->
          Binder_map.add binding.var (Constructor_value con) found
      | Function { func = Closure _ | Recursive _; _ }
      | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
      | Ref _ | Array _ | Vector _ | Region _ | Writer _ | Bit_string _
      | Process (Address _ | Mailbox _ | Device _ | Reply_target _) ->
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

(* The longest literal, in bytes, that a comparison becomes a match on.  A
   match has code for every four bytes of its literal, so past about this
   length it takes more of the image than a call, which is of one size, and
   a very long one more than a function may have.  No literal but a text is
   compared with a text. *)
let longest_matched_literal = 32

let is_short (literal : Typed_tree.literal) =
  match literal with
  | String_value text -> Source_text.length text <= longest_matched_literal
  | Integer_value _ | Float_value _ | Char_value _ -> true

(* The comparison [node] of [subject] with a text written as [literal], as
   the match that it is: [equal] on the literal, its negation on any other.
   It reads the text against constants and calls nothing. *)
let match_on_literal (node : Typed_tree.exp) ~equal (subject : Typed_tree.exp) span
    literal : Typed_tree.exp_desc =
  let rule desc value : Typed_tree.rule =
    let con = if value then Constructor.bool_true else Constructor.bool_false in
    { pat = { desc; span; ty = subject.ty };
      guard = None;
      body = { node with desc = Con con } }
  in
  Case
    { subject;
      rules = [ rule (Pat_literal literal) equal; rule Pat_wildcard (not equal) ];
      written = Case_expression }

let rec exp ({ bodies; uses } as cx) (node : Typed_tree.exp) :
    Typed_tree.exp =
  let exp = exp cx in
  let rule = rule cx in
  let desc : Typed_tree.exp_desc =
    match node.desc with
    | Var var -> (
        match Binder_map.find_opt var uses with
        | Some (Primitive_value primitive) -> primitive_use bodies primitive
        (* A name an opaque signature exports is a [fun]'s own binder,
           whose value is itself: it stays, with the contract it names. *)
        | Some (Function_value _) when Value_var.specified var -> node.desc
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
    | Apply
        { func = { desc = Operation primitive; _ } as func;
          arg =
            { desc =
                Tuple
                  ( [ subject; { desc = Literal literal; span; _ } ]
                  | [ { desc = Literal literal; span; _ }; subject ] );
              _ } as arg }
      when primitive = Primitive.text_equality Equal_to
           || primitive = Primitive.text_equality Not_equal_to ->
        if is_short literal then
          match_on_literal node
            ~equal:(primitive = Primitive.text_equality Equal_to)
            (exp subject) span literal
        else Apply { func = exp func; arg = exp arg }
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
    | Region_block { region; limit; body } ->
        let limit = exp limit in
        Region_block { region; limit; body = exp body }
    | At { exp = placed; region } -> At { exp = exp placed; region }
    | Build { destination; segments } ->
        let destination, segments =
          Typed_tree_walk.map_build exp destination segments
        in
        Build { destination; segments }
    | Parse form ->
        let subject = exp form.subject in
        let on_done = exp form.on_done in
        let on_need = exp form.on_need in
        Parse { form with subject; on_done; on_need; on_bad = exp form.on_bad }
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
  bodies : Basis_bodies.t;
  functions : unit Binder_map.t;
      (* the top-level [fun]s, the lifted ones included *)
}

let program checked =
  let ({ typed; basis; environment; basis_environment = _; binders }
        : Infer.closed) =
    Match_check.closed_program checked
  in
  let lifting =
    {
      binders;
      top_level = List.fold_left top_level_binders Binder_map.empty typed;
      lifted = [];
    }
  in
  let typed = List.concat_map (functions_of_fns lifting) typed in
  match Eval.program typed with
  | { stopped = Some stopped; bindings = _; steps = _; stamps_drawn = _; entry = _ } ->
      Error stopped
  | { stopped = None; bindings; steps = _; stamps_drawn = _; entry = _ } ->
      let bodies = Basis_bodies.resolve basis in
      let cx = { bodies; uses = uses_of typed bindings } in
      Ok
        {
          typed = List.map (dec cx) typed;
          environment;
          bindings;
          bodies;
          functions = List.fold_left top_level_functions Binder_map.empty typed;
        }

let typed t = t.typed
let environment t = t.environment
let bindings t = t.bindings

let function_use t (func : Value.func) : Typed_tree.exp_desc option =
  match func with
  | Recursive { name; supplied = []; _ } when Binder_map.mem name t.functions ->
      Some (Var name)
  | Constructor_function con -> Some (Con con)
  | Primitive_function primitive -> Some (primitive_use t.bodies primitive)
  | Recursive _ | Closure _ -> None
