(* Lower: the core program from the typed tree, one function instance at a
   time (design 8, "Lowering").

   Data flow.  [program] first reads, from the text of every function
   instance's binding, which values each function uses and binds
   ([scope_of]), and from that which variables of enclosing functions
   each function must take as parameters ([captures]).  Then it lowers
   each instance in Mono's order ([lower_function]): an expression
   lowers into the bindings of the block being built and answers the
   operands of its leaves ([lower_exp]); a pattern lowers to one core
   pattern for each leaf and the variables it binds ([lower_pat]).

   Invariants.  The environment maps each source variable in scope to the
   operands of its leaves, so a variable bound to a variable or a
   constant costs no binding.  Every type is spread by Mono's lookup at
   the instance being lowered.  A [while] becomes a loop function lowered
   inside the same instance, its variables taken as parameters as a
   nested function's are.

   Failure.  A refusal of the program raises [Refused], which [program]
   answers as an error; a state Mono or the match check already excluded
   stops with Internal_error. *)

type reason =
  | Too_many_argument_words of {
      name : string;
      own_words : int;
      captured : (string * int) list;
    }
  | Too_many_result_words of { name : string; words : int }
  | Hidden_value
  | Constant_too_large

type error = { reason : reason; span : Span.t }

exception Refused of error

let max_argument_words = 12

let max_result_words = 12

let max_constant_nodes = 65_536

(* The captured variables a refusal names; the rest it counts. *)
let named_captures = 6

let refuse reason span = raise (Refused { reason; span })

let words_text words =
  if words = 1 then "1 word" else Printf.sprintf "%d words" words

let describe_error error =
  match error.reason with
  | Too_many_argument_words { name; own_words; captured = [] } ->
      Printf.sprintf
        "%s takes %d argument words, more than the %d a call passes; pass \
         some of them in a datatype"
        name own_words max_argument_words
  | Too_many_argument_words { name; own_words; captured } ->
      let total =
        List.fold_left (fun sum (_, words) -> sum + words) own_words captured
      in
      let named =
        List.filteri (fun index _ -> index < named_captures) captured
      in
      let more = List.length captured - List.length named in
      let uses =
        String.concat ", "
          (List.map
             (fun (name, words) ->
               Printf.sprintf "%s (%s)" name (words_text words))
             named)
        ^ if more > 0 then Printf.sprintf " and %d more" more else ""
      in
      Printf.sprintf
        "%s uses %s of enclosing functions, which with its own %s are %d \
         argument words, more than the %d a call passes; use fewer of them, \
         group them in a datatype, or write %s as a val-bound fn, which \
         holds them in a closure"
        name uses (words_text own_words) total max_argument_words name
  | Too_many_result_words { name; words } ->
      Printf.sprintf
        "%s returns %d result words, more than the %d a call returns; return \
         some of them in a datatype"
        name words max_result_words
  | Hidden_value ->
      "a value of the hidden part of a top-level local is not compiled yet"
  | Constant_too_large ->
      Printf.sprintf
        "the uses of top-level values up to this one unfold into more than \
         %d constants; values that large, or ones that share their parts, \
         are not compiled yet"
        max_constant_nodes

module Var_map = Map.Make (Value_var)
module Var_set = Set.Make (Value_var)

module Datatype_map = Map.Make (struct
  type t = Core_type.datatype

  let compare = Core_type.compare_datatype
end)

(* What a piece of a function's text uses and binds *)

(* [uses]: the values it names; [calls]: the known functions it names;
   [binds]: the values its patterns bind, nested functions' included;
   [nested]: the functions of the [fun] groups inside it. *)
type tally = {
  mono : Mono.t;
  mutable uses : Var_set.t;
  mutable calls : Var_set.t;
  mutable binds : Var_set.t;
  mutable nested : Typed_tree.function_binding list;
  binder_types : Types.t Var_map.t ref;
}

let rec tally_exp tally (exp : Typed_tree.exp) =
  let each = List.iter (tally_exp tally) in
  match exp.desc with
  | Var var -> (
      match Mono.classify tally.mono var with
      | Known_function -> tally.calls <- Var_set.add var tally.calls
      | Value -> tally.uses <- Var_set.add var tally.uses
      (* Never a capture: Mono refuses a reached use from nested code, and
         an unreached nested function must not add one to its parent. *)
      | Polymorphic_value -> ())
  | Literal _ | Con _ | Operation _ -> ()
  | Tuple parts | Sequence parts | List parts -> each parts
  | Select { record; _ } -> each [ record ]
  | Record fields ->
      each (List.map (fun (field : _ Ast.field) -> field.value) fields)
  | Let { decs; body } ->
      List.iter (tally_dec tally) decs;
      each [ body ]
  | Apply { func; arg } -> each [ func; arg ]
  | Andalso { left; right } | Orelse { left; right } -> each [ left; right ]
  | If { condition; consequent; alternative } ->
      each [ condition; consequent; alternative ]
  | While { condition; body } -> each [ condition; body ]
  | Case { subject; rules } ->
      each [ subject ];
      List.iter (tally_rule tally) rules
  | Fn rules -> List.iter (tally_rule tally) rules

and tally_rule tally (rule : Typed_tree.rule) =
  tally_pat tally rule.pat;
  tally_exp tally rule.body

and tally_pat tally (pat : Typed_tree.pat) =
  let bind var =
    tally.binds <- Var_set.add var tally.binds;
    tally.binder_types := Var_map.add var pat.ty !(tally.binder_types)
  in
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
        (fun (field : _ Ast.field) -> tally_pat tally field.value)
        fields

and tally_dec tally (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      List.iter
        (fun (binding : Typed_tree.val_binding) ->
          tally_exp tally binding.definition;
          tally_pat tally binding.pattern)
        bindings
  | Fun { functions; _ } ->
      tally.nested <- tally.nested @ functions;
      List.iter (tally_clauses tally) functions
  | Local { hidden; visible } -> List.iter (tally_dec tally) (hidden @ visible)
  | Datatype _ | Abbreviation | Open -> ()

and tally_clauses tally (binding : Typed_tree.function_binding) =
  List.iter
    (fun (clause : Typed_tree.clause Ast.node) ->
      List.iter (tally_pat tally) clause.desc.params;
      tally_exp tally clause.desc.clause_body)
    binding.clauses

let new_tally mono binder_types =
  {
    mono;
    uses = Var_set.empty;
    calls = Var_set.empty;
    binds = Var_set.empty;
    nested = [];
    binder_types;
  }

(* The variables of enclosing functions that every function uses *)

(* [binder_types]: every value bound in the text of a lowered function,
   with its type; a value used and not among them is a top-level value.
   [captures]: for each function, the values bound outside its text and
   inside an enclosing function that it uses, itself or through the
   nested functions it calls (design 5). *)
type scope = {
  binder_types : Types.t Var_map.t;
  captures : Var_set.t Var_map.t;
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
let rec tally_all mono binder_types tallies = function
  | [] -> tallies
  | (binding : Typed_tree.function_binding) :: rest ->
      if Var_map.mem binding.var tallies then
        tally_all mono binder_types tallies rest
      else
        let tally = new_tally mono binder_types in
        tally_clauses tally binding;
        tally_all mono binder_types
          (Var_map.add binding.var tally tallies)
          (tally.nested @ rest)

(* A function's captures grow with those of the functions it calls, until
   none grows: a fixpoint over the recursive groups. *)
let rec settle_captures binder_types tallies captures =
  let next = Var_map.map (captured_by binder_types captures) tallies in
  if Var_map.equal Var_set.equal next captures then captures
  else settle_captures binder_types tallies next

let scope_of mono =
  let binder_types = ref Var_map.empty in
  let tallies =
    tally_all mono binder_types Var_map.empty
      (List.map Mono.binding (Mono.functions mono))
  in
  let binder_types = !binder_types in
  let captures =
    settle_captures binder_types tallies
      (Var_map.map (fun _ -> Var_set.empty) tallies)
  in
  { binder_types; captures }

(* Lowering *)

type state = {
  names : Core_name.supply;
  mono : Mono.t;
  scope : scope;
  values : Value.t Var_map.t;
  constant_nodes : int ref;
      (* the constant nodes the uses of top-level values may still make,
         all uses of the program together *)
  declarations : Core_ir.datatype_declaration Datatype_map.t;
  mutable loops : Core_ir.func list;
      (* the loop functions of the instance being lowered, last first *)
}

(* A variable of a polymorphic local [val] at one of its value
   instances. *)
module Instance_var_map = Map.Make (struct
  type t = Value_var.t * int

  let compare (a, i) (b, j) =
    match Value_var.compare a b with 0 -> Int.compare i j | order -> order
end)

(* [instance]: the function instance being lowered; [place]: where its
   types are spread, its body or a value instance's definition in it;
   [env]: the operands of the leaves of each source variable in scope;
   [instance_env]: those of each variable of a polymorphic local [val] in
   scope, at each of its value instances (by Mono.value_number). *)
type cx = {
  state : state;
  instance : Mono.instance;
  place : Mono.place;
  env : Core_ir.operand list Var_map.t;
  instance_env : Core_ir.operand list Instance_var_map.t;
}

(* The bindings of the block being built, last first. *)
type builder = { mutable rev_bindings : Core_ir.binding list }

let block build : Core_ir.block =
  let builder = { rev_bindings = [] } in
  let result = build builder in
  { bindings = List.rev builder.rev_bindings; result }

let emit builder binding =
  builder.rev_bindings <- binding :: builder.rev_bindings

let leaves cx span ty = Mono.leaves cx.state.mono cx.place span ty

let fresh cx name span leaf = Core_name.var cx.state.names name leaf span

let operands vars = List.map (fun var -> Core_ir.Var var) vars

(* Fresh variables for [leaves], defined by [computation]. *)
let define cx builder name span leaves computation =
  let defined = List.map (fresh cx name span) leaves in
  emit builder { Core_ir.defined; computation; span };
  operands defined

let declaration state span datatype =
  match Datatype_map.find_opt datatype state.declarations with
  | Some declaration -> declaration
  | None -> Internal_error.at span "a datatype instance Mono did not declare"

(* Design 9's limits of a call, checked once at the function's
   declaration in the words of layout (design 8, "Lowering"): its
   arguments, its own [own] and the variables of enclosing functions
   [captured] with their leaves, and its [results].  A captured variable
   of no words, such as a unit, adds no word and is not named. *)
let check_call_words cx ~name span ~own captured ~results =
  let layout = Mono.layout cx.state.mono in
  let captured =
    List.filter_map
      (fun (var, leaves) ->
        match Layout.count layout leaves with
        | 0 -> None
        | words -> Some (Types.printed_name (Value_var.name var), words))
      captured
  in
  let own_words = Layout.count layout own in
  let argument_words =
    List.fold_left (fun sum (_, words) -> sum + words) own_words captured
  in
  if argument_words > max_argument_words then
    refuse (Too_many_argument_words { name; own_words; captured }) span;
  let result_words = Layout.count layout results in
  if result_words > max_result_words then
    refuse (Too_many_result_words { name; words = result_words }) span

(* The captured variables of [captured] as parameters: each one's leaves at
   the instance, as fresh variables named after it. *)
let capture_parameters cx captured =
  List.map
    (fun var ->
      let ty =
        match Var_map.find_opt var cx.state.scope.binder_types with
        | Some ty -> ty
        | None ->
            Internal_error.at (Value_var.span var)
              "a captured variable with no binder"
      in
      let span = Value_var.span var in
      (var, List.map (fresh cx (Value_var.name var) span) (leaves cx span ty)))
    (Var_set.elements captured)

let lookup cx span var =
  match Var_map.find_opt var cx.env with
  | Some found -> found
  | None -> Internal_error.at span "a local variable out of scope"

(* Constants *)

let integer_leaf cx span ty =
  match leaves cx span ty with
  | [ Integer integer ] -> integer
  | [] | [ (Bool | Char | Datatype _) ] | _ :: _ :: _ ->
      Internal_error.at span "an integer literal not of an integer type"

let literal_constant cx span ty (literal : Ast.literal) : Core_ir.constant =
  let integer ~negative magnitude =
    let integer = integer_leaf cx span ty in
    match Integer_arithmetic.literal integer ~negative magnitude with
    | Some value -> Core_ir.Integer { integer; value }
    | None -> Internal_error.at span "an integer literal out of range"
  in
  match literal with
  | Int { negative; magnitude } -> integer ~negative magnitude
  | Word magnitude -> integer ~negative:false magnitude
  | Char character -> Char character
  | Real _ | String _ -> Internal_error.at span "a literal Mono refused"

let is_bool (con : Constructor.t) =
  match con.tycon with
  | Builtin Bool -> true
  | Builtin (Integer _ | Float _ | Char | String | List | Option | Result | Ref)
  | Datatype _ ->
      false

let constructor_at cx span ty (con : Constructor.t) : Core_ir.constructor =
  match leaves cx span ty with
  | [ Datatype datatype ] -> { datatype; index = con.index }
  | [] | [ (Integer _ | Bool | Char) ] | _ :: _ :: _ ->
      Internal_error.at span "a constructor not of a datatype instance"

(* A nullary constructor as a constant: [true] and [false] are scalars. *)
let nullary_constant cx span ty (con : Constructor.t) : Core_ir.constant =
  if is_bool con then Bool (Constructor.equal con Constructor.bool_true)
  else Constructed { constructor = constructor_at cx span ty con; payload = [] }

(* A value of the evaluator as the constants of its leaves: a tuple or a
   record is its fields in label order, which is the order of the leaves
   (Value). *)
let rec atoms (value : Value.t) =
  match value with
  | Record fields ->
      List.concat_map (fun (field : _ Ast.field) -> atoms field.value) fields
  | Integer _ | Float _ | Char _ | String _ | Constructed _
  | Function _ -> [ value ]

(* [nodes]: the constant nodes the program's uses of top-level values may
   still make, so values whose sharing would unfold, over all their uses
   together, past [max_constant_nodes] are refused before they are
   built, and a short source cannot multiply one large value by its
   uses. *)
let rec value_constant state span nodes (leaf : Core_type.leaf)
    (value : Value.t) : Core_ir.constant =
  decr nodes;
  if !nodes < 0 then refuse Constant_too_large span;
  match (leaf, value) with
  | Integer integer, Integer value -> Integer { integer; value }
  | Bool, Constructed { con; arg = None } when is_bool con ->
      Bool (Constructor.equal con Constructor.bool_true)
  | Char, Char character -> Char character
  | Datatype datatype, Constructed { con; arg } ->
      let { Core_ir.constructors; _ } = declaration state span datatype in
      let payload_types =
        match List.nth_opt constructors con.index with
        | Some constructor -> constructor.payload_types
        | None ->
            Internal_error.at span "a constructor its datatype does not have"
      in
      let payload = match arg with None -> [] | Some arg -> atoms arg in
      Constructed
        {
          constructor = { datatype; index = con.index };
          payload = value_constants state span nodes payload_types payload;
        }
  (* A function never arrives: Mono refuses every function-typed leaf
     where a top-level value is used, so a value holding one is never
     converted. *)
  | ( (Integer _ | Bool | Char | Datatype _),
      ( Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
      | Function _ ) ) ->
      Internal_error.at span "a top-level value not of its type"

and value_constants state span nodes leaves atoms =
  if List.compare_lengths leaves atoms <> 0 then
    Internal_error.at span "a top-level value of other leaves than its type"
  else List.map2 (value_constant state span nodes) leaves atoms

(* Records and tuples *)

(* The fields of a record or tuple type in the order of its leaves. *)
let fields_of span ty =
  match Types.view ty with
  | Record fields ->
      List.map
        (fun (field : Types.field) -> (field.label, field.field_ty))
        fields
  | Tuple components ->
      List.mapi
        (fun index component -> (string_of_int (index + 1), component))
        components
  | Variable _ | Constructed _ | Function _ ->
      Internal_error.at span "a field of a type with no fields"

(* [items] cut into consecutive runs of [counts]. *)
let rec split counts items =
  match counts with
  | [] -> []
  | count :: counts ->
      let run = List.filteri (fun index _ -> index < count) items in
      let rest = List.filteri (fun index _ -> index >= count) items in
      run :: split counts rest

(* Patterns *)

(* A pattern that binds and never fails: lowering binds it to the leaves
   without a match. *)
let rec simple (pat : Typed_tree.pat) =
  match pat.desc with
  | Pat_wildcard | Pat_bind _ -> true
  | Pat_as { pat; _ } -> simple pat
  | Pat_tuple parts -> List.for_all simple parts
  | Pat_record fields ->
      List.for_all (fun (field : _ Ast.field) -> simple field.value) fields
  | Pat_literal _ | Pat_con _ | Pat_list _ -> false

let field_pattern fields label =
  List.find_map
    (fun (field : _ Ast.field) ->
      if field.label = label then Some field.value else None)
    fields

(* [simple pat] bound to [found], the operands of its leaves. *)
let rec bind_simple cx env (pat : Typed_tree.pat) found =
  match pat.desc with
  | Pat_wildcard -> env
  | Pat_bind var -> Var_map.add var found env
  | Pat_as { var; pat = inner } ->
      bind_simple cx (Var_map.add var found env) inner found
  | Pat_tuple parts ->
      let counts =
        List.map
          (fun (part : Typed_tree.pat) ->
            List.length (leaves cx part.span part.ty))
          parts
      in
      List.fold_left2 (bind_simple cx) env parts (split counts found)
  | Pat_record fields ->
      let typed = fields_of pat.span pat.ty in
      let counts =
        List.map (fun (_, ty) -> List.length (leaves cx pat.span ty)) typed
      in
      List.fold_left2
        (fun env (label, _) run ->
          match field_pattern fields label with
          | Some field -> bind_simple cx env field run
          | None -> env)
        env typed (split counts found)
  | Pat_literal _ | Pat_con _ | Pat_list _ ->
      Internal_error.at pat.span "a pattern that can fail bound without a match"

(* Fresh variables for the leaves of [simple pat], named after what binds
   them. *)
let rec pattern_vars cx (pat : Typed_tree.pat) =
  let named name ty =
    List.map (fresh cx name pat.span) (leaves cx pat.span ty)
  in
  match pat.desc with
  | Pat_bind var -> named (Value_var.name var) pat.ty
  | Pat_as { var; pat = { desc = Pat_wildcard; _ } } ->
      named (Value_var.name var) pat.ty
  | Pat_as { pat = inner; _ } -> pattern_vars cx inner
  | Pat_wildcard -> named "_" pat.ty
  | Pat_tuple parts -> List.concat_map (pattern_vars cx) parts
  | Pat_record fields ->
      List.concat_map
        (fun (label, ty) ->
          match field_pattern fields label with
          | Some field -> pattern_vars cx field
          | None -> named "_" ty)
        (fields_of pat.span pat.ty)
  | Pat_literal _ | Pat_con _ | Pat_list _ ->
      Internal_error.at pat.span "parameters for a pattern that can fail"

(* [pat] as one core pattern for each leaf, and [env] with what it
   binds. *)
let rec lower_pat cx env (pat : Typed_tree.pat) : Core_ir.pattern list * _ =
  match pat.desc with
  | Pat_wildcard ->
      ( List.map (fun _ -> Core_ir.Pat_wildcard) (leaves cx pat.span pat.ty),
        env )
  | Pat_bind var ->
      let vars =
        List.map
          (fresh cx (Value_var.name var) pat.span)
          (leaves cx pat.span pat.ty)
      in
      ( List.map
          (fun var -> Core_ir.Pat_bind { var; pattern = Pat_wildcard })
          vars,
        Var_map.add var (operands vars) env )
  | Pat_as { var; pat = inner } ->
      let inner_patterns, env = lower_pat cx env inner in
      let bound =
        List.map2
          (fun leaf pattern ->
            let bound = fresh cx (Value_var.name var) pat.span leaf in
            (bound, Core_ir.Pat_bind { var = bound; pattern }))
          (leaves cx pat.span pat.ty) inner_patterns
      in
      (List.map snd bound, Var_map.add var (operands (List.map fst bound)) env)
  | Pat_literal literal ->
      ( [ Pat_constant (literal_constant cx pat.span pat.ty literal) ],
        env )
  | Pat_con { con; arg = _ } when is_bool con ->
      ( [ Pat_constant (Bool (Constructor.equal con Constructor.bool_true)) ],
        env )
  | Pat_con { con; arg } ->
      let constructor = constructor_at cx pat.span pat.ty con in
      let payload, env =
        match arg with None -> ([], env) | Some arg -> lower_pat cx env arg
      in
      ([ Pat_constructor { constructor; payload } ], env)
  | Pat_tuple parts -> lower_pats cx env parts
  | Pat_record fields ->
      let patterns, env =
        List.fold_left
          (fun (found, env) (label, ty) ->
            match field_pattern fields label with
            | Some field ->
                let patterns, env = lower_pat cx env field in
                (found @ patterns, env)
            | None ->
                ( found
                  @ List.map
                      (fun _ -> Core_ir.Pat_wildcard)
                      (leaves cx pat.span ty),
                  env ))
          ([], env) (fields_of pat.span pat.ty)
      in
      (patterns, env)
  | Pat_list elements ->
      let datatype = constructor_at cx pat.span pat.ty Constructor.nil in
      let lowered, env =
        List.fold_left
          (fun (found, env) element ->
            let patterns, env = lower_pat cx env element in
            (found @ [ patterns ], env))
          ([], env) elements
      in
      let nil =
        Core_ir.Pat_constructor { constructor = datatype; payload = [] }
      in
      let cons element tail =
        Core_ir.Pat_constructor
          { constructor = { datatype with index = Constructor.cons.index };
            payload = element @ [ tail ] }
      in
      ([ List.fold_right cons lowered nil ], env)

and lower_pats cx env pats =
  List.fold_left
    (fun (found, env) pat ->
      let patterns, env = lower_pat cx env pat in
      (found @ patterns, env))
    ([], env) pats

(* Integers *)

let integer_constant integer value : Core_ir.operand =
  Constant (Integer { integer; value })

let integer_at span (leaf : Core_type.leaf) =
  match leaf with
  | Integer integer -> integer
  | Bool | Char | Datatype _ ->
      Internal_error.at span "an integer primitive at another type"

(* The least and the greatest value of [integer]. *)
let integer_bounds integer =
  let { Types.negative_limit; positive_limit } = Types.integer_range integer in
  let exact ~negative magnitude =
    match Integer_arithmetic.literal integer ~negative magnitude with
    | Some value -> value
    | None -> Internal_error.unlocated "an integer type's own bound"
  in
  (exact ~negative:true negative_limit, exact ~negative:false positive_limit)

(* The value of [integer] whose every bit is set: -1, or the greatest. *)
let every_bit integer = Integer_arithmetic.complement integer Exact.zero

(* [~x] at an integer type: [0 - x], which faults where negation does. *)
let negation integer x : Core_ir.computation =
  Operation
    {
      operation = Arithmetic Subtract;
      at = Integer integer;
      left = integer_constant integer Exact.zero;
      right = x;
    }

(* Expressions *)

let bool_rules ~on_true ~on_false : Core_ir.rule list =
  [
    { patterns = [ Pat_constant (Bool true) ]; body = block on_true };
    { patterns = [ Pat_constant (Bool false) ]; body = block on_false };
  ]

(* The application [exp] taken apart: its head and, in application order, each
   argument with the application node that applies it. *)
let rec spine (exp : Typed_tree.exp) applied =
  match exp.desc with
  | Apply { func; arg } -> spine func ((exp, arg) :: applied)
  | Literal _ | Var _ | Con _ | Operation _ | Tuple _
  | Select _ | Record _ | Sequence _ | List _ | Let _ | Andalso _ | Orelse _
  | If _ | While _ | Case _ | Fn _ ->
      (exp, applied)

let arity (binding : Typed_tree.function_binding) =
  match binding.clauses with
  | first :: _ -> List.length first.desc.params
  | [] ->
      Internal_error.at (Value_var.span binding.var) "a function with no clause"

let rec lower_exp ?(name = "t") cx builder (exp : Typed_tree.exp) :
    Core_ir.operand list =
  match exp.desc with
  | Literal literal ->
      [ Constant (literal_constant cx exp.span exp.ty literal) ]
  | Var var -> lower_var cx exp var
  | Con con -> [ Constant (nullary_constant cx exp.span exp.ty con) ]
  | Operation _ | Fn _ ->
      Internal_error.at exp.span "a function value Mono refused"
  | Tuple parts -> List.concat (lower_each cx builder parts)
  | Record fields ->
      let lowered =
        List.combine
          (List.map (fun (field : _ Ast.field) -> field.label) fields)
          (lower_each cx builder
             (List.map (fun (field : _ Ast.field) -> field.value) fields))
      in
      List.concat_map
        (fun (label, _) -> List.assoc label lowered)
        (fields_of exp.span exp.ty)
  | Select { label; record } ->
      let found = lower_exp cx builder record in
      let typed = fields_of record.span record.ty in
      let counts =
        List.map (fun (_, ty) -> List.length (leaves cx record.span ty)) typed
      in
      List.assoc label (List.combine (List.map fst typed) (split counts found))
  | Sequence parts -> (
      match List.rev (lower_each cx builder parts) with
      | last :: _ -> last
      | [] -> Internal_error.at exp.span "an empty sequence")
  | List elements -> lower_list cx builder exp elements
  | Let { decs; body } ->
      lower_decs cx builder ~whole:exp decs (fun cx builder ->
          lower_exp ~name cx builder body)
  | Apply _ -> lower_apply ~name cx builder exp
  | Andalso { left; right } ->
      let subject = lower_exp cx builder left in
      define cx builder name exp.span (leaves cx exp.span exp.ty)
        (Match
           {
             subjects = subject;
             rules =
               bool_rules
                 ~on_true:(fun builder -> lower_exp cx builder right)
                 ~on_false:(fun _ -> [ Constant (Bool false) ]);
           })
  | Orelse { left; right } ->
      let subject = lower_exp cx builder left in
      define cx builder name exp.span (leaves cx exp.span exp.ty)
        (Match
           {
             subjects = subject;
             rules =
               bool_rules
                 ~on_true:(fun _ -> [ Constant (Bool true) ])
                 ~on_false:(fun builder -> lower_exp cx builder right);
           })
  | If { condition; consequent; alternative } ->
      let subject = lower_exp cx builder condition in
      define cx builder name exp.span (leaves cx exp.span exp.ty)
        (Match
           {
             subjects = subject;
             rules =
               bool_rules
                 ~on_true:(fun builder -> lower_exp cx builder consequent)
                 ~on_false:(fun builder -> lower_exp cx builder alternative);
           })
  | While { condition; body } -> lower_while cx builder exp ~condition ~body
  | Case { subject; rules } ->
      let subjects = lower_exp cx builder subject in
      let rule (rule : Typed_tree.rule) : Core_ir.rule =
        let patterns, env = lower_pat cx cx.env rule.pat in
        {
          patterns;
          body =
            block (fun builder ->
                lower_exp { cx with env } builder rule.body);
        }
      in
      define cx builder name exp.span (leaves cx exp.span exp.ty)
        (Match { subjects; rules = List.map rule rules })

(* Each of [exps] in order, the operands of each. *)
and lower_each cx builder exps =
  List.rev
    (List.fold_left
       (fun found exp -> lower_exp cx builder exp :: found)
       [] exps)

(* A variable in scope, or a top-level value as its constants. *)
and lower_var cx (exp : Typed_tree.exp) var =
  match Var_map.find_opt var cx.env with
  | Some found -> found
  | None -> (
      match Mono.classify cx.state.mono var with
      | Known_function ->
          Internal_error.at exp.span "a function value Mono refused"
      | Polymorphic_value -> (
          let value =
            Mono.value_used cx.state.mono cx.place exp.span var exp.ty
          in
          match
            Instance_var_map.find_opt
              (var, Mono.value_number value)
              cx.instance_env
          with
          | Some found -> found
          | None ->
              Internal_error.at exp.span "a value instance out of scope")
      | Value when Var_map.mem var cx.state.scope.binder_types ->
          Internal_error.at exp.span "a local variable out of scope"
      | Value -> (
          match Var_map.find_opt var cx.state.values with
          | Some value ->
              List.map
                (fun constant -> Core_ir.Constant constant)
                (value_constants cx.state exp.span
                   cx.state.constant_nodes
                   (leaves cx exp.span exp.ty)
                   (atoms value))
          | None -> refuse Hidden_value exp.span))

(* The elements in order, then the cells from the last: [[a, b]] is
   [a :: (b :: nil)], two constructions, as the source wrote two cells. *)
and lower_list cx builder (exp : Typed_tree.exp) elements =
  let nil = constructor_at cx exp.span exp.ty Constructor.nil in
  let cons = { nil with index = Constructor.cons.index } in
  let lowered = lower_each cx builder elements in
  let list_leaf = leaves cx exp.span exp.ty in
  let cell element tail =
    define cx builder "list" exp.span list_leaf
      (Construct { constructor = cons; payload = element @ tail })
  in
  List.fold_right cell lowered
    [ Core_ir.Constant (Constructed { constructor = nil; payload = [] }) ]

and lower_apply ~name cx builder (exp : Typed_tree.exp) =
  let head, applied = spine exp [] in
  let result = leaves cx exp.span exp.ty in
  match (head.desc, applied) with
  | Var var, _ -> lower_call ~name cx builder exp head var applied
  | Con con, [ (_, arg) ] ->
      let payload = lower_exp cx builder arg in
      define cx builder name exp.span result
        (Construct
           { constructor = constructor_at cx exp.span exp.ty con; payload })
  | Operation primitive, [ (_, arg) ] ->
      lower_primitive ~name cx builder exp result primitive arg
  | (Con _ | Operation _), _ ->
      Internal_error.at exp.span "an application of another arity"
  | ( ( Literal _ | Tuple _ | Select _ | Record _
      | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
      | While _ | Case _ | Fn _ ),
      _ ) ->
      Internal_error.at head.span "a function value Mono refused"

(* A primitive applied: its operand, then the computations
   Primitive_lowering states for it, at the leaf types of the operand and
   of [result]. *)
and lower_primitive ~name cx builder (exp : Typed_tree.exp) result
    (primitive : Primitive.t) (arg : Typed_tree.exp) =
  let found = lower_exp cx builder arg in
  let compute builder computation =
    define cx builder name exp.span result computation
  in
  match
    (Primitive_lowering.form primitive, leaves cx arg.span arg.ty, found)
  with
  (* Equality on unit: every value is equal, after the operands ran. *)
  | Operation operation, [], [] ->
      [ Constant (Bool (operation = Equality Equal_to)) ]
  | Operation operation, [ at; _ ], [ left; right ] ->
      compute builder (Operation { operation; at; left; right })
  | Integer_operation operation, [ at; _ ], [ left; right ] ->
      let at = integer_at exp.span at in
      compute builder (Integer_operation { operation; at; left; right })
  | Negate, [ at ], [ x ] ->
      compute builder (negation (integer_at exp.span at) x)
  | Absolute, [ at ], [ x ] ->
      let at = integer_at exp.span at in
      let negative =
        define cx builder "negative" exp.span [ Bool ]
          (Operation
             {
               operation = Ordering Less_than;
               at = Integer at;
               left = x;
               right = integer_constant at Exact.zero;
             })
      in
      compute builder
        (Match
           {
             subjects = negative;
             rules =
               bool_rules
                 ~on_true:(fun builder -> compute builder (negation at x))
                 ~on_false:(fun _ -> [ x ]);
           })
  | Complement, [ at ], [ x ] ->
      let at = integer_at exp.span at in
      compute builder
        (Integer_operation
           {
             operation = Xor;
             at;
             left = x;
             right = integer_constant at (every_bit at);
           })
  | Convert misfit, [ from ], [ operand ] -> (
      match result with
      | [ into ] -> compute builder (Convert { from; into; misfit; operand })
      | [] | _ :: _ :: _ ->
          Internal_error.at exp.span "a conversion to other than one leaf")
  | Convert_option into, [ from ], [ x ] ->
      lower_convert_option ~name cx builder exp result
        ~from:(integer_at exp.span from) ~into x
  | Fault fault, _, _ -> compute builder (Fault fault)
  | Float_primitive, _, _ ->
      Internal_error.at exp.span "a float primitive Mono refused"
  | ( ( Operation _ | Integer_operation _ | Negate | Absolute | Complement
      | Convert _ | Convert_option _ ),
      _,
      _ ) ->
      Internal_error.at exp.span "a primitive's operand of another shape"

(* [x] at the option of [into] (design 4's conversion naming rule): the
   bounds of [into] that a value of [from] can pass, tested, then [SOME]
   of the conversion, which cannot fault, when every test passes, and
   [NONE] when one does not. *)
and lower_convert_option ~name cx builder (exp : Typed_tree.exp) result ~from
    ~into x =
  let some = constructor_at cx exp.span exp.ty Constructor.some in
  let none = constructor_at cx exp.span exp.ty Constructor.none in
  let converted builder =
    let value =
      define cx builder "converted" exp.span [ Integer into ]
        (Convert
           {
             from = Integer from;
             into = Integer into;
             misfit = Fault_overflow;
             operand = x;
           })
    in
    define cx builder name exp.span result
      (Construct { constructor = some; payload = value })
  in
  let test ordering bound =
    define cx builder "fits" exp.span [ Bool ]
      (Operation
         {
           operation = Ordering ordering;
           at = Integer from;
           left = x;
           right = integer_constant from bound;
         })
  in
  let lowest, highest = integer_bounds into in
  let from_lowest, from_highest = integer_bounds from in
  (* The lower bound's test first: the order of the bindings is the
     order of the tests. *)
  let low =
    if Exact.compare from_lowest lowest < 0 then test Greater_or_equal lowest
    else []
  in
  let high =
    if Exact.compare from_highest highest > 0 then test Less_or_equal highest
    else []
  in
  let tests = low @ high in
  match tests with
  | [] -> converted builder
  | _ :: _ ->
      define cx builder name exp.span result
        (Match
           {
             subjects = tests;
             rules =
               [
                 {
                   patterns =
                     List.map (fun _ -> Core_ir.Pat_constant (Bool true)) tests;
                   body = block converted;
                 };
                 {
                   patterns = List.map (fun _ -> Core_ir.Pat_wildcard) tests;
                   body =
                     {
                       bindings = [];
                       result =
                         [
                           Constant
                             (Constructed { constructor = none; payload = [] });
                         ];
                     };
                 };
               ];
           })

(* A direct call of a known function: its own arguments, then the
   variables of enclosing functions it uses (design 5). *)
and lower_call ~name cx builder (exp : Typed_tree.exp)
    (head : Typed_tree.exp) var applied =
  let callee = Mono.callee cx.state.mono cx.instance head.span var head.ty in
  let arity = arity (Mono.binding callee) in
  (* Fewer arguments leave a function value, and more apply the function
     value the call answers, whose callee's body Mono refused. *)
  if List.length applied <> arity then
    Internal_error.at exp.span "a call of another arity than its callee's";
  let own = List.concat (lower_each cx builder (List.map snd applied)) in
  let captured =
    match Var_map.find_opt var cx.state.scope.captures with
    | Some captured -> Var_set.elements captured
    | None -> []
  in
  let passed = List.concat_map (lookup cx head.span) captured in
  define cx builder name exp.span (leaves cx exp.span exp.ty)
    (Call { callee = Mono.func callee; arguments = own @ passed })

(* [decs] in order, then [continue] in their scope; [whole] is the [let]
   whose value [continue] answers. *)
and lower_decs cx builder ~whole decs continue =
  match decs with
  | [] -> continue cx builder
  | (dec : Typed_tree.dec) :: rest -> (
      let next cx builder = lower_decs cx builder ~whole rest continue in
      match dec.desc with
      | Val bindings ->
          bind_patterns cx builder ~whole
            (List.concat_map (lower_definition cx builder) bindings)
            next
      | Fun _ | Datatype _ | Abbreviation | Open -> next cx builder
      | Local { hidden; visible } ->
          lower_decs cx builder ~whole (hidden @ visible) next)

(* The definition of one [val] binding, lowered where the [val] stands:
   once, or for a polymorphic one once at each of its value instances, in
   the order made, and not at all if no use reads it.  Each answers the
   pattern, its operands and the value instance it binds at, if any. *)
and lower_definition cx builder (binding : Typed_tree.val_binding) =
  let name =
    match binding.pattern.desc with
    | Pat_bind var | Pat_as { var; _ } -> Value_var.name var
    | Pat_wildcard | Pat_literal _ | Pat_con _ | Pat_tuple _ | Pat_record _
    | Pat_list _ ->
        "t"
  in
  match binding.generalized with
  | [] ->
      [ (binding.pattern, lower_exp ~name cx builder binding.definition, None) ]
  | _ :: _ ->
      List.map
        (fun value ->
          let at = { cx with place = Mono.value_place value } in
          ( binding.pattern,
            lower_exp ~name at builder binding.definition,
            Some value ))
        (Mono.value_instances cx.state.mono cx.instance binding)

(* Each pattern bound to its operands: a simple one in the environment, any
   other by a match of one rule whose block holds the rest of [whole].  A
   pattern bound at a value instance is spread there, and what it binds
   goes to [instance_env] under that instance. *)
and bind_patterns cx builder ~whole bound continue =
  match bound with
  | [] -> continue cx builder
  | ((pat : Typed_tree.pat), found, value) :: rest ->
      let at, start =
        match value with
        | None -> (cx, cx.env)
        | Some value ->
            ({ cx with place = Mono.value_place value }, Var_map.empty)
      in
      let scope env =
        match value with
        | None -> { cx with env }
        | Some value ->
            let number = Mono.value_number value in
            {
              cx with
              instance_env =
                Var_map.fold
                  (fun var found instance_env ->
                    Instance_var_map.add (var, number) found instance_env)
                  env cx.instance_env;
            }
      in
      if simple pat then
        bind_patterns
          (scope (bind_simple at start pat found))
          builder ~whole rest continue
      else
        let patterns, env = lower_pat at start pat in
        let body =
          block (fun builder ->
              bind_patterns (scope env) builder ~whole rest continue)
        in
        define cx builder "t" pat.span
          (leaves cx (whole : Typed_tree.exp).span whole.ty)
          (Match { subjects = found; rules = [ { patterns; body } ] })

(* [while condition do body] as a loop function that takes the variables
   of the function it stands in, as a nested function does, tests
   [condition] and calls itself after [body]. *)
and lower_while cx builder (exp : Typed_tree.exp) ~condition ~body =
  let tally = new_tally cx.state.mono (ref Var_map.empty) in
  List.iter (tally_exp tally) [ condition; body ];
  let captured =
    capture_parameters cx
      (captured_by cx.state.scope.binder_types cx.state.scope.captures tally)
  in
  let loop = Core_name.func cx.state.names "while" exp.span in
  let parameters = List.concat_map snd captured in
  let inside =
    {
      cx with
      env =
        List.fold_left
          (fun env (var, vars) -> Var_map.add var (operands vars) env)
          Var_map.empty captured;
      instance_env = Instance_var_map.empty;
    }
  in
  let again builder =
    ignore (lower_exp inside builder body);
    emit builder
      {
        defined = [];
        computation = Call { callee = loop; arguments = operands parameters };
        span = exp.span;
      };
    []
  in
  let loop_body =
    block (fun builder ->
        let subject = lower_exp inside builder condition in
        define inside builder "while" exp.span []
          (Match
             {
               subjects = subject;
               rules = bool_rules ~on_true:again ~on_false:(fun _ -> []);
             }))
  in
  cx.state.loops <-
    { name = loop; loop = true; parameters; results = []; body = loop_body }
    :: cx.state.loops;
  let passed =
    List.concat_map (fun (var, _) -> lookup cx exp.span var) captured
  in
  emit builder
    {
      defined = [];
      computation = Call { callee = loop; arguments = passed };
      span = exp.span;
    };
  []

(* Functions *)

(* One instance's function: the leaves of its curried arguments, then
   those of the variables of enclosing functions it uses.  One clause of
   simple patterns binds its parameters directly; otherwise the body
   matches the parameters against each clause in turn. *)
let lower_function state instance : Core_ir.func =
  let binding = Mono.binding instance in
  let declared_at = Value_var.span binding.var in
  let cx =
    {
      state;
      instance;
      place = Mono.function_place instance;
      env = Var_map.empty;
      instance_env = Instance_var_map.empty;
    }
  in
  let captured =
    capture_parameters cx
      (Option.value ~default:Var_set.empty
         (Var_map.find_opt binding.var state.scope.captures))
  in
  let cx =
    {
      cx with
      env =
        List.fold_left
          (fun env (var, vars) -> Var_map.add var (operands vars) env)
          Var_map.empty captured;
    }
  in
  let first =
    match binding.clauses with
    | first :: _ -> first
    | [] -> Internal_error.at declared_at "a function with no clause"
  in
  let results = leaves cx first.span first.desc.clause_body.ty in
  check_call_words cx
    ~name:(Types.printed_name (Value_var.name binding.var))
    declared_at
    ~own:
      (List.concat_map
         (fun (pat : Typed_tree.pat) -> leaves cx pat.span pat.ty)
         first.desc.params)
    (List.map
       (fun (var, vars) -> (var, List.map Core_name.var_type vars))
       captured)
    ~results;
  let own, body =
    match binding.clauses with
    | [ clause ] when List.for_all simple clause.desc.params ->
        let own = List.map (pattern_vars cx) clause.desc.params in
        let env =
          List.fold_left2
            (fun env pat vars -> bind_simple cx env pat (operands vars))
            cx.env clause.desc.params own
        in
        ( List.concat own,
          block (fun builder ->
              lower_exp { cx with env } builder clause.desc.clause_body) )
    | clauses ->
        let own =
          List.concat_map
            (fun (pat : Typed_tree.pat) ->
              List.map (fresh cx "arg" pat.span) (leaves cx pat.span pat.ty))
            first.desc.params
        in
        let rule (clause : Typed_tree.clause Ast.node) : Core_ir.rule =
          let patterns, env = lower_pats cx cx.env clause.desc.params in
          {
            patterns;
            body =
              block (fun builder ->
                  lower_exp { cx with env } builder clause.desc.clause_body);
          }
        in
        ( own,
          block (fun builder ->
              define cx builder "t" first.span results
                (Match
                   {
                     subjects = operands own;
                     rules = List.map rule clauses;
                   })) )
  in
  {
    name = Mono.func instance;
    loop = false;
    parameters = own @ List.concat_map snd captured;
    results;
    body;
  }

let program mono =
  let state =
    {
      names = Mono.supply mono;
      mono;
      scope = scope_of mono;
      values =
        List.fold_left
          (fun values (binding : Eval.binding) ->
            Var_map.add binding.var binding.value values)
          Var_map.empty (Mono.values mono);
      declarations =
        List.fold_left
          (fun declarations (declaration : Core_ir.datatype_declaration) ->
            Datatype_map.add declaration.declared declaration declarations)
          Datatype_map.empty (Mono.datatypes mono);
      constant_nodes = ref max_constant_nodes;
      loops = [];
    }
  in
  let lower instance =
    state.loops <- [];
    let func = lower_function state instance in
    func :: List.rev state.loops
  in
  match List.concat_map lower (Mono.functions mono) with
  | functions -> Ok { Core_ir.datatypes = Mono.datatypes mono; functions }
  | exception Refused error -> Error error
