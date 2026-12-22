(* What the text of the program's functions captures (captures.mli). *)

module Var_map = Map.Make (Value_var)
module Var_set = Set.Make (Value_var)

type binder = Known_function | Polymorphic_value | Value

(* What a piece of a function's text uses and binds *)

(* [uses]: the values it names; [calls]: the known functions it names;
   [binds]: the values its patterns bind, nested functions' included;
   [nested]: the functions of the [fun] groups inside it;
   [known_names]: the values bound by [val] directly to a [fn]. *)
type tally = {
  classify : Value_var.t -> binder;
  mutable uses : Var_set.t;
  mutable calls : Var_set.t;
  mutable binds : Var_set.t;
  mutable nested : Typed_tree.function_binding list;
  binder_types : Types.t Var_map.t ref;
  known_names : Var_set.t ref;
}

let rec tally_exp tally (exp : Typed_tree.exp) =
  let each = List.iter (tally_exp tally) in
  match exp.desc with
  (* A region is a name, never a value, so no function captures it. *)
  | Var _ when Types.is_region exp.ty -> ()
  | Var var -> (
      match tally.classify var with
      | Known_function -> tally.calls <- Var_set.add var tally.calls
      | Value -> tally.uses <- Var_set.add var tally.uses
      (* Never a capture: Mono refuses a reached use from nested code, and
         an unreached nested function must not add one to its parent. *)
      | Polymorphic_value -> ())
  | Literal _ | Con _ | Operation _ -> ()
  | Tuple parts | Sequence parts | List parts -> each parts
  | Select { record; _ } -> each [ record ]
  | Record fields ->
      each (List.map (fun { Typed_tree.value; _ } -> value) fields)
  | Let { decs; body } ->
      List.iter (tally_dec tally) decs;
      each [ body ]
  | Apply { func; arg } -> each [ func; arg ]
  | Andalso { left; right } | Orelse { left; right } -> each [ left; right ]
  | If { condition; consequent; alternative } ->
      each [ condition; consequent; alternative ]
  | While { condition; body } -> each [ condition; body ]
  | Case { subject; rules; written = _ } ->
      each [ subject ];
      List.iter (tally_rule tally) rules
  | Fn rules -> List.iter (tally_rule tally) rules
  | Region_block { limit; body; region = _ } -> each [ limit; body ]
  | At { exp = placed; region = _ } -> each [ placed ]
  | Build { destination; segments } ->
      List.iter
        (fun var ->
          tally_exp tally { desc = Var var; ty = Initial.int; span = exp.span })
        (Typed_tree_walk.build_size_vars segments);
      each (Typed_tree_walk.build_exps destination segments)
  | Parse { subject; layout; used; on_done; need; on_need; reason; offset; on_bad } ->
      each [ subject ];
      tally_pat tally layout;
      List.iter (Option.iter (tally_binder tally Initial.int)) [ used; need; offset ];
      Option.iter (tally_binder tally Types.parse_failure) reason;
      each [ on_done; on_need; on_bad ]

and tally_rule tally (rule : Typed_tree.rule) =
  tally_pat tally rule.pat;
  Option.iter (tally_exp tally) rule.guard;
  tally_exp tally rule.body

and tally_binder tally ty var =
  tally.binds <- Var_set.add var tally.binds;
  tally.binder_types := Var_map.add var ty !(tally.binder_types)

and tally_pat tally (pat : Typed_tree.pat) =
  let bind = tally_binder tally pat.ty in
  match pat.desc with
  | Pat_bind var -> bind var
  | Pat_as { var; pat = inner } ->
      bind var;
      tally_pat tally inner
  | Pat_con { arg = Some arg; _ } -> tally_pat tally arg
  | Pat_wildcard | Pat_literal _ | Pat_con { arg = None; _ } -> ()
  | Pat_tuple parts | Pat_list parts -> List.iter (tally_pat tally) parts
  | Pat_record fields ->
      List.iter
        (fun (field : (_, _) Typed_tree.field) -> tally_pat tally field.value)
        fields
  | Pat_bits { fields; _ } ->
      List.iter
        (fun (var, ty) -> tally_binder tally ty var)
        (Typed_tree_walk.bit_binders fields);
      (* A pin reads the variable it names, as a use of it does. *)
      List.iter
        (fun (var, ty) -> tally_exp tally { desc = Var var; ty; span = pat.span })
        (Typed_tree_walk.bit_pins fields)

and tally_dec tally (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.iter
        (fun (binding : Typed_tree.val_binding) ->
          tally_exp tally binding.definition;
          tally_pat tally binding.pattern;
          match binding.pattern.desc with
          | Pat_bind var when is_fn binding.definition ->
              tally.known_names := Var_set.add var !(tally.known_names)
          | Pat_bind _ | Pat_as _ | Pat_con _ | Pat_wildcard | Pat_literal _
          | Pat_tuple _ | Pat_list _ | Pat_record _ | Pat_bits _ ->
              ())
        bindings
  | Fun { functions; _ } ->
      tally.nested <- tally.nested @ functions;
      List.iter (tally_clauses tally) functions
  | Local { hidden; visible } -> List.iter (tally_dec tally) (hidden @ visible)
  | Datatype _ -> ()

and tally_clauses tally (binding : Typed_tree.function_binding) =
  List.iter
    (fun (clause : Typed_tree.clause Ast.node) ->
      List.iter (tally_pat tally) clause.desc.params;
      List.iter (tally_exp tally) (Typed_tree_walk.clause_exps clause.desc))
    binding.clauses

(* Whether [exp] is a [fn], placed or not. *)
and is_fn (exp : Typed_tree.exp) =
  match exp.desc with
  | Fn _ -> true
  | At { exp = placed; region = _ } -> is_fn placed
  | Var _ | Literal _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
  | While _ | Case _ | Region_block _ | Build _ | Parse _ ->
      false

let new_tally classify binder_types known_names =
  {
    classify;
    uses = Var_set.empty;
    calls = Var_set.empty;
    binds = Var_set.empty;
    nested = [];
    binder_types;
    known_names;
  }

(* The captures *)

(* [binder_types]: every value bound in the text read, with its type; a
   value used and not among them is a top-level one.  [captures]: for each
   function, the values bound outside its text and inside an enclosing
   function that it uses, itself or through the nested functions it calls.
   [known_names]: every value bound by [val] directly to a [fn] there. *)
type t = {
  classify : Value_var.t -> binder;
  binder_types : Types.t Var_map.t;
  captures : Var_set.t Var_map.t;
  known_names : Var_set.t;
}

(* The captures of a piece of text that [tally] read, given the captures
   of the functions it calls. *)
let captured_by binder_types captures tally =
  let local var = Var_map.mem var binder_types in
  let called =
    Var_set.fold
      (fun callee found ->
        match Var_map.find_opt callee captures with
        | Some captured -> Var_set.union captured found
        | None -> found)
      tally.calls Var_set.empty
  in
  Var_set.diff
    (Var_set.union (Var_set.filter local tally.uses) called)
    tally.binds

(* The tally of every function binding in the text of [bindings], each
   once, nested ones found in the text of the ones that hold them. *)
let rec tally_all classify binder_types known_names tallies = function
  | [] -> tallies
  | (binding : Typed_tree.function_binding) :: rest ->
      if Var_map.mem binding.var tallies then
        tally_all classify binder_types known_names tallies rest
      else
        let tally = new_tally classify binder_types known_names in
        tally_clauses tally binding;
        tally_all classify binder_types known_names
          (Var_map.add binding.var tally tallies)
          (tally.nested @ rest)

(* A function's captures grow with those of the functions it calls, until
   none grows: a fixpoint over the recursive groups. *)
let rec settle_captures binder_types tallies captures =
  let next = Var_map.map (captured_by binder_types captures) tallies in
  if Var_map.equal Var_set.equal next captures then captures
  else settle_captures binder_types tallies next

let of_functions classify functions =
  let binder_types = ref Var_map.empty in
  let known_names = ref Var_set.empty in
  let tallies =
    tally_all classify binder_types known_names Var_map.empty functions
  in
  let binder_types = !binder_types in
  let captures =
    settle_captures binder_types tallies
      (Var_map.map (fun _ -> Var_set.empty) tallies)
  in
  { classify; binder_types; captures; known_names = !known_names }

let of_function (t : t) var =
  match Var_map.find_opt var t.captures with
  | Some captured -> Var_set.elements captured
  | None -> []

(* The tally of a piece of the text already read, which [visit] walks. *)
let tallied (t : t) visit =
  let tally = new_tally t.classify (ref Var_map.empty) (ref Var_set.empty) in
  visit tally;
  tally

let captured_in (t : t) visit =
  Var_set.elements
    (captured_by t.binder_types t.captures (tallied t visit))

let of_fn t rules =
  captured_in t (fun tally -> List.iter (tally_rule tally) rules)

let of_loop t ~condition ~body =
  captured_in t (fun tally -> List.iter (tally_exp tally) [ condition; body ])

let binder_type (t : t) var = Var_map.find_opt var t.binder_types

let known_fn (t : t) var = Var_set.mem var t.known_names

let named t exps =
  (tallied t (fun tally -> List.iter (tally_exp tally) exps)).uses
