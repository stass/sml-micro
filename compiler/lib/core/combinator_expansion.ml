(* Combinator_expansion: calls of the functions of Option and Result
   replaced by their fully expanded bodies, then the function values they
   only apply made direct calls.  Two walks: [block] copies and expands,
   [direct] removes the closures no use needs. *)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

type switch = Expand | Keep_calls

type t = { switch : switch; binders : Value_var.t list }

(* The structures whose functions expand. *)
let structures = [ "Option"; "Result" ]

(* Every function the Basis declares, in a structure or not. *)
let rec declared (dec : Typed_tree.dec) =
  match dec.desc with
  | Fun { functions; generalized = _ } ->
      List.map (fun (binding : Typed_tree.function_binding) -> binding.var) functions
  | Val _ | Datatype _ -> []
  | Local { hidden; visible } -> List.concat_map declared (hidden @ visible)

let of_checked switch checked =
  let ({ basis; environment; typed = _ } : Infer.closed) =
    Match_check.closed_program checked
  in
  let in_basis = List.concat_map declared basis in
  let binders name =
    match Env.find_structure environment [ name ] with
    | None -> []
    | Some structure ->
        List.filter_map
          (fun (binding : Env.binding) ->
            match binding with
            | Value_name { entry = Value { var; scheme = _ }; name = _ }
              when List.exists (Value_var.equal var) in_basis ->
                Some var
            | Value_name { entry = Value _ | Constructor _ | Primitive _; name = _ }
            | Type_name _ | Structure_name _ | Opened _ ->
                None)
          (Env.bindings structure)
  in
  { switch; binders = List.concat_map binders structures }

let expands t binder = List.exists (Value_var.equal binder) t.binders

(* Expansion *)

(* [combinators] are the bodies a call may be replaced by, as the input
   program declares them; [open_calls] the functions whose expansion
   encloses the walk, innermost first; [copying] whether the walk is in a
   copied body, where every variable defined is made new, since the
   original body keeps its own. *)
type context = {
  names : Core_name.supply;
  combinators : Core_ir.func list;
  open_calls : Core_name.func list;
  copying : bool;
}

(* What each variable of the walked code stands for in the result: a
   parameter of a copied body for its argument, a renamed variable for
   its copy, a leaf an expanded call defined for the body's result. *)
let operand substitution (operand : Core_ir.operand) =
  match operand with
  | Var var -> (
      match Var_map.find_opt var substitution with
      | Some replaced -> replaced
      | None -> operand)
  | Constant _ -> operand

let define cx substitution var =
  if cx.copying then
    let copy =
      Core_name.var cx.names (Core_name.var_name var) (Core_name.var_type var)
        (Core_name.var_span var)
    in
    (Var_map.add var (Core_ir.Var copy) substitution, copy)
  else (substitution, var)

let define_all cx substitution vars =
  List.fold_left_map (define cx) substitution vars

(* The body that replaces a call of [callee]: none for a function that is
   not a combinator or whose expansion is in progress. *)
let expansion cx callee =
  if List.exists (Core_name.same_func callee) cx.open_calls then None
  else
    List.find_opt
      (fun (func : Core_ir.func) -> Core_name.same_func func.name callee)
      cx.combinators

let bind_all ~what substitution vars operands =
  if List.compare_lengths vars operands <> 0 then
    Internal_error.unlocated ("Combinator_expansion: " ^ what ^ " do not match")
  else List.fold_left2 (fun map var o -> Var_map.add var o map) substitution vars operands

let rec block cx substitution (block : Core_ir.block) : Core_ir.block =
  let substitution, reversed =
    List.fold_left
      (fun (substitution, reversed) b -> binding cx substitution reversed b)
      (substitution, []) block.bindings
  in
  { bindings = List.rev reversed; result = List.map (operand substitution) block.result }

(* [binding cx substitution reversed b]: the bindings [b] becomes, put
   before [reversed], and what the walk after it reads. *)
and binding cx substitution reversed (b : Core_ir.binding) =
  match b.computation with
  | Call { callee; arguments } -> (
      let arguments = List.map (operand substitution) arguments in
      match expansion cx callee with
      | Some func ->
          let inner =
            { cx with open_calls = func.name :: cx.open_calls; copying = true }
          in
          let body =
            block inner
              (bind_all ~what:"parameters and arguments" substitution
                 func.parameters arguments)
              func.body
          in
          ( bind_all ~what:"results and defined leaves" substitution b.defined
              body.result,
            List.rev_append body.bindings reversed )
      | None ->
          let substitution, defined = define_all cx substitution b.defined in
          (substitution, { b with defined; computation = Call { callee; arguments } } :: reversed))
  | Operation _ | Integer_operation _ | Convert _ | Fault _
  | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _ | Match _ | Decide _ ->
      let computation = computation cx substitution b.computation in
      let substitution, defined = define_all cx substitution b.defined in
      (substitution, { b with defined; computation } :: reversed)

and computation cx substitution (c : Core_ir.computation) : Core_ir.computation =
  let op = operand substitution in
  let ops = List.map op in
  match c with
  | Operation o -> Operation { o with left = op o.left; right = op o.right }
  | Integer_operation o ->
      Integer_operation { o with left = op o.left; right = op o.right }
  | Convert o -> Convert { o with operand = op o.operand }
  | Fault _ -> c
  | Call o -> Call { o with arguments = ops o.arguments }
  | Call_with_environment o ->
      Call_with_environment
        { o with environment = op o.environment; arguments = ops o.arguments }
  | Fn o -> Fn { o with captures = ops o.captures }
  | Call_value o -> Call_value { callee = op o.callee; arguments = ops o.arguments }
  | Construct o -> Construct { o with payload = ops o.payload }
  | New_ref leaves -> New_ref (ops leaves)
  | Read_ref o -> Read_ref { o with ref = op o.ref }
  | Write_ref o -> Write_ref { o with ref = op o.ref; value = op o.value }
  | New_array o -> New_array { length = op o.length; initial = ops o.initial }
  | New_zeroed_array o -> New_zeroed_array { o with length = op o.length }
  | Freeze o -> Freeze (op o)
  | Read_element o -> Read_element { indexed = op o.indexed; index = op o.index }
  | Write_element o ->
      Write_element { array = op o.array; index = op o.index; value = ops o.value }
  | Length o -> Length (op o)
  | Match o ->
      let subjects = ops o.subjects in
      let kept = kept_subjects cx o.subjects o.rules in
      Match
        {
          subjects = List.filteri (fun i _ -> List.nth kept i) subjects;
          rules = List.map (rule cx substitution subjects kept) o.rules;
        }
  | Decide o ->
      Decide { joins = List.map (join cx substitution) o.joins; tree = tree cx substitution o.tree }

(* Which subjects of a copied match stay: a function of several clauses
   matches its parameters, so the parameter a combinator only applies
   reaches its body through a pattern that names it in every rule.  A
   subject whose pattern in every rule is a wildcard or a plain variable
   decides nothing; in a copied body it leaves the match, and the
   variable stands for the subject, so the guard and the body apply the
   argument itself.  One subject at least stays, so the match keeps its form. *)
and kept_subjects cx subjects (rules : Core_ir.rule list) =
  let names_only (p : Core_ir.pattern) =
    match p with
    | Pat_wildcard | Pat_bind { pattern = Pat_wildcard; var = _ } -> true
    | Pat_bind _ | Pat_constant _ | Pat_constructor _ -> false
  in
  let decides i =
    not (List.for_all (fun (r : Core_ir.rule) -> names_only (List.nth r.patterns i)) rules)
  in
  let decided = List.mapi (fun i _ -> decides i) subjects in
  if cx.copying && List.mem true decided then decided
  else List.map (fun _ -> true) subjects

and rule cx substitution subjects kept (r : Core_ir.rule) : Core_ir.rule =
  let substitution, patterns =
    List.fold_left
      (fun (substitution, patterns) (p, subject, keep) ->
        if keep then
          let substitution, p = pattern cx substitution p in
          (substitution, p :: patterns)
        else
          match (p : Core_ir.pattern) with
          | Pat_bind { var; pattern = _ } -> (Var_map.add var subject substitution, patterns)
          | Pat_wildcard | Pat_constant _ | Pat_constructor _ -> (substitution, patterns))
      (substitution, [])
      (List.combine r.patterns (List.combine subjects kept)
      |> List.map (fun (p, (subject, keep)) -> (p, subject, keep)))
  in
  {
    patterns = List.rev patterns;
    guard = Option.map (block cx substitution) r.guard;
    body = block cx substitution r.body;
  }

and pattern cx substitution (p : Core_ir.pattern) =
  match p with
  | Pat_wildcard | Pat_constant _ -> (substitution, p)
  | Pat_constructor o ->
      let substitution, payload = List.fold_left_map (pattern cx) substitution o.payload in
      (substitution, Pat_constructor { o with payload })
  | Pat_bind o ->
      let substitution, var = define cx substitution o.var in
      let substitution, inner = pattern cx substitution o.pattern in
      (substitution, Pat_bind { var; pattern = inner })

and join cx substitution (j : Core_ir.join) : Core_ir.join =
  let substitution, join_parameters = define_all cx substitution j.join_parameters in
  { join_parameters; join_body = block cx substitution j.join_body }

and tree cx substitution (t : Core_ir.tree) : Core_ir.tree =
  match t with
  | Jump o -> Jump { o with arguments = List.map (operand substitution) o.arguments }
  | Switch o ->
      Switch
        {
          subject = operand substitution o.subject;
          cases = List.map (case cx substitution) o.cases;
          default = Option.map (tree cx substitution) o.default;
        }
  | Guard o ->
      Guard
        {
          guard = block cx substitution o.guard;
          pass = tree cx substitution o.pass;
          fail = tree cx substitution o.fail;
        }

and case cx substitution (c : Core_ir.case) : Core_ir.case =
  match c with
  | Value_case o -> Value_case { o with tree = tree cx substitution o.tree }
  | Constructor_case o ->
      let substitution, fields =
        List.fold_left_map
          (fun substitution field ->
            match field with
            | None -> (substitution, None)
            | Some var ->
                let substitution, var = define cx substitution var in
                (substitution, Some var))
          substitution o.fields
      in
      Constructor_case { o with fields; tree = tree cx substitution o.tree }

(* What a walk of a block meets *)

(* The blocks a rule runs: its guard, if any, then its body. *)
let rule_blocks (r : Core_ir.rule) = Option.to_list r.guard @ [ r.body ]

(* Every binding of [block], those of its nested blocks included. *)
let rec bindings (block : Core_ir.block) =
  List.concat_map
    (fun (b : Core_ir.binding) ->
      b
      ::
      (match b.computation with
      | Match { rules; subjects = _ } ->
          List.concat_map bindings (List.concat_map rule_blocks rules)
      | Decide { joins; tree } ->
          List.concat_map (fun (j : Core_ir.join) -> bindings j.join_body) joins
          @ List.concat_map bindings (Core_tree.guards tree)
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _ ->
          []))
    block.bindings

(* Every operand [block] reads, nested blocks and trees included, each
   with whether it is the callee of a [Call_value]. *)
let rec uses (block : Core_ir.block) =
  List.concat_map
    (fun (b : Core_ir.binding) -> computation_uses b.computation)
    block.bindings
  @ plain block.result

and plain operands = List.map (fun o -> (o, false)) operands

and computation_uses (c : Core_ir.computation) =
  match c with
  | Operation { left; right; _ } | Integer_operation { left; right; _ } ->
      plain [ left; right ]
  | Convert { operand; _ } | Freeze operand | Length operand -> plain [ operand ]
  | Fault _ -> []
  | New_zeroed_array { length; element = _ } -> plain [ length ]
  | Call { arguments; callee = _ } -> plain arguments
  | Call_with_environment { environment; arguments; callee = _ } ->
      plain (environment :: arguments)
  | Fn { captures; code = _ } -> plain captures
  | Call_value { callee; arguments } -> (callee, true) :: plain arguments
  | Construct { payload; constructor = _ } -> plain payload
  | New_ref leaves -> plain leaves
  | Read_ref { ref; leaf = _ } -> plain [ ref ]
  | Write_ref { ref; value; leaf = _ } -> plain [ ref; value ]
  | New_array { length; initial } -> plain (length :: initial)
  | Read_element { indexed; index } -> plain [ indexed; index ]
  | Write_element { array; index; value } -> plain (array :: index :: value)
  | Match { subjects; rules } ->
      plain subjects @ List.concat_map uses (List.concat_map rule_blocks rules)
  | Decide { joins; tree } ->
      List.concat_map (fun (j : Core_ir.join) -> uses j.join_body) joins
      @ tree_uses tree

and tree_uses (t : Core_ir.tree) =
  match t with
  | Jump { arguments; join = _ } -> plain arguments
  | Switch { subject; cases; default } ->
      ((subject, false) :: List.concat_map case_uses cases)
      @ Option.fold ~none:[] ~some:tree_uses default
  | Guard { guard; pass; fail } -> uses guard @ tree_uses pass @ tree_uses fail

and case_uses (c : Core_ir.case) =
  match c with
  | Value_case { tree; value = _ } | Constructor_case { tree; _ } -> tree_uses tree

(* For each use of [var] in [uses], whether it is an application. *)
let uses_of var uses =
  List.filter_map
    (fun ((o : Core_ir.operand), applied) ->
      match o with
      | Var v when Core_name.same_var v var -> Some applied
      | Var _ | Constant _ -> None)
    uses

(* Function values made direct calls *)

(* A function value no use needs built: the variable a [Fn] of [code]
   defined, and the captures the [Fn] passed. *)
type applied = { value : Core_name.var; code : Core_name.func; captures : Core_ir.operand list }

let find_applied applied var =
  List.find_opt (fun a -> Core_name.same_var a.value var) applied

(* [direct applied block]: [block] without the [Fn]s of [applied], each
   call through one a plain call of its code. *)
let rec direct applied (block : Core_ir.block) : Core_ir.block =
  { block with bindings = List.filter_map (direct_binding applied) block.bindings }

and direct_binding applied (b : Core_ir.binding) =
  match b.computation with
  | Fn _ when List.exists (fun var -> Option.is_some (find_applied applied var)) b.defined ->
      None
  | Call_value { callee; arguments } -> (
      let through =
        match callee with
        | Var var -> find_applied applied var
        | Constant _ -> None
      in
      match through with
      | Some a ->
          Some { b with computation = Call { callee = a.code; arguments = arguments @ a.captures } }
      | None -> Some b)
  | Match o ->
      Some
        {
          b with
          computation =
            Match
              {
                o with
                rules =
                  List.map
                    (fun (r : Core_ir.rule) ->
                      {
                        r with
                        guard = Option.map (direct applied) r.guard;
                        body = direct applied r.body;
                      })
                    o.rules;
              };
        }
  | Decide o ->
      Some
        {
          b with
          computation =
            Decide
              {
                joins =
                  List.map
                    (fun (j : Core_ir.join) ->
                      { j with join_body = direct applied j.join_body })
                    o.joins;
                tree = Core_tree.map_guards (direct applied) o.tree;
              };
        }
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
  | Call_with_environment _ | Fn _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _ ->
      Some b

(* The variables [body] passes as an argument of a call of a combinator. *)
let combinator_arguments combinators body =
  List.concat_map
    (fun (b : Core_ir.binding) ->
      match b.computation with
      | Call { callee; arguments }
        when List.exists
               (fun (func : Core_ir.func) -> Core_name.same_func func.name callee)
               combinators ->
          List.filter_map
            (fun (o : Core_ir.operand) ->
              match o with Var var -> Some var | Constant _ -> None)
            arguments
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _ | Match _ | Decide _ ->
          [])
    (bindings body)

(* The function values of [original], expanded into [expanded], that
   could stay unbuilt: each built by a [Fn], used once in [original], as
   an argument of a combinator, and only applied in [expanded]. *)
let only_applied combinators (original : Core_ir.func) (expanded : Core_ir.func) =
  let passed = combinator_arguments combinators original.body in
  let before = uses original.body and after = uses expanded.body in
  List.filter_map
    (fun (b : Core_ir.binding) ->
      match (b.computation, b.defined) with
      | Fn { code; captures }, [ value ]
        when List.exists (Core_name.same_var value) passed
             && List.length (uses_of value before) = 1
             && List.for_all Fun.id (uses_of value after) ->
          Some { value; code; captures }
      | ( ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Call_with_environment _ | Fn _ | Call_value _ | Construct _
          | New_ref _ | Read_ref _ | Write_ref _ | New_array _
          | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
          | Length _ | Match _ | Decide _ ),
          _ ) ->
          None)
    (bindings expanded.body)

let program t names combinators (p : Core_ir.program) =
  match t.switch with
  | Keep_calls -> p
  | Expand ->
      let combinators =
        List.filter
          (fun (func : Core_ir.func) ->
            List.exists (Core_name.same_func func.name) combinators)
          p.functions
      in
      let cx = { names; combinators; open_calls = []; copying = false } in
      let expanded =
        List.map
          (fun (func : Core_ir.func) ->
            let own = { cx with open_calls = [ func.name ] } in
            let into = { func with body = block own Var_map.empty func.body } in
            (into, only_applied combinators func into))
          p.functions
      in
      (* A code with another [Fn] keeps its closures: it stays closure
         code, entered only through one. *)
      let built =
        List.concat_map
          (fun ((func : Core_ir.func), _) ->
            List.filter_map
              (fun (b : Core_ir.binding) ->
                match b.computation with
                | Fn { code; captures = _ } -> Some code
                | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
                | Call_with_environment _ | Call_value _ | Construct _ | New_ref _
                | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
                | Freeze _ | Read_element _ | Write_element _ | Length _ | Match _
                | Decide _ ->
                    None)
              (bindings func.body))
          expanded
      in
      let sole code = List.length (List.filter (Core_name.same_func code) built) = 1 in
      let functions =
        List.map
          (fun ((func : Core_ir.func), candidates) ->
            match List.filter (fun a -> sole a.code) candidates with
            | [] -> func
            | applied -> { func with body = direct applied func.body })
          expanded
      in
      { p with functions }
