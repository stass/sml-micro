(* Which parameters of a function take code (code_parameter.mli).

   [of_function] lists the function leaves of the declared parameters by
   their types ([function_positions]), keeps those that every clause binds
   to one name or to a wildcard ([bound_at]), and drops those with a name
   that the text reads in any way but applying it or passing it on
   ([Reads]), and those left that a call which passes another of them on
   leaves out ([passed_together]). *)

module Var_set = Set.Make (Value_var)

type position = { argument : int; components : int list }
type t = { position : position; names : Value_var.t list }

(* The types of the components of a tuple or a record type, by position. *)
let component_types ty =
  match Types.revealed_view ty with
  | Tuple types -> types
  | Record fields ->
      List.map (fun (field : Types.field) -> field.field_ty) fields
  | Variable _ | Constructed _ | Function _ -> []

(* The part of a pattern, an expression or a type at [span] for the component
   [index], which typing gives every one of the type. *)
let component span index parts =
  match List.nth_opt parts index with
  | Some part -> part
  | None -> Internal_error.at span "a component its type does not have"

(* The path to each function leaf of [ty], through its tuples and records:
   a function under a type variable or inside a datatype is none. *)
let rec function_paths ty =
  match Types.revealed_view ty with
  | Function _ -> [ [] ]
  | Tuple _ | Record _ ->
      List.concat
        (List.mapi
           (fun index part -> List.map (List.cons index) (function_paths part))
           (component_types ty))
  | Variable _ | Constructed _ -> []

let function_positions (clause : Typed_tree.clause Ast.node) =
  List.concat
    (List.mapi
       (fun argument (pat : Typed_tree.pat) ->
         List.map
           (fun components -> { argument; components })
           (function_paths pat.ty))
       clause.desc.params)

(* How a clause binds the leaf at a path of a parameter pattern: to the names
   [Some names], one or none, or, [None], in a way no code can stand in for:
   under a name of a larger value, or to a layered pattern's names. *)
let rec bound_at (pat : Typed_tree.pat) components =
  match (pat.desc, components) with
  | Pat_wildcard, _ -> Some []
  | Pat_bind var, [] -> Some [ var ]
  | Pat_tuple parts, index :: rest -> 
      bound_at (component pat.span index parts) rest
  | Pat_record fields, index :: rest -> (
      match
        List.find_opt
          (fun (field : (Typed_tree.position, _) Typed_tree.field) ->
            field.label = index)
          fields
      with
      | Some field -> bound_at field.value rest
      | None -> Some [])
  | ( ( Pat_bind _ | Pat_as _ | Pat_literal _ | Pat_con _ | Pat_tuple _
      | Pat_list _ | Pat_record _ | Pat_bits _ ),
      _ ) ->
      None

(* The names a parameter has, one for each clause that names it, if every
   clause binds it so that code can stand in for it. *)
let names_at (binding : Typed_tree.function_binding) position =
  List.fold_left
    (fun names (clause : Typed_tree.clause Ast.node) ->
      match
        ( names,
          bound_at
            (component clause.span position.argument clause.desc.params)
            position.components )
      with
      | Some names, Some bound -> Some (names @ bound)
      | None, _ | _, None -> None)
    (Some []) binding.clauses

let written_at position arguments =
  let rec part (exp : Typed_tree.exp) components =
    match (exp.desc, components) with
    | _, [] -> Some exp
    | Tuple parts, index :: rest -> part (component exp.span index parts) rest
    | Record fields, index :: rest ->
        Option.bind
          (List.find_opt
             (fun (field : (Typed_tree.position, _) Typed_tree.field) ->
               field.label = index)
             fields)
          (fun (field : (Typed_tree.position, _) Typed_tree.field) ->
            part field.value rest)
    | ( ( Var _ | Literal _ | Con _ | Operation _ | Select _ | Sequence _
        | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _ | While _
        | Case _ | Fn _ | Region_block _ | At _ | Build _ | Parse _ ),
        _ :: _ ) ->
        None
  in
  Option.bind
    (List.nth_opt arguments position.argument)
    (fun argument -> part argument position.components)

let passed_on parameter arguments =
  let name (exp : Typed_tree.exp) =
    match exp.desc with
    | Var var when List.exists (Value_var.equal var) parameter.names ->
        Some exp
    | Var _ | Literal _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
    | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
    | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
        None
  in
  Option.bind (written_at parameter.position arguments) name

(* What the text of a function does with [parameters], those that code could
   be given to: [read], the values it reads other than by applying them or
   passing them on, and those that a [fn] written with [at] captures; and
   [calls], the parameters that each of its calls of itself passes on. *)
module Reads = struct
  type reads = {
    captures : Captures.t;
    binding : Typed_tree.function_binding;
    parameters : t list;
    mutable read : Var_set.t;
    mutable calls : t list list;
    mutable passing : Typed_tree.exp list;
        (* the names that the innermost call of itself being read passes on *)
  }

  (* Whether [arguments] are all that the function takes. *)
  let full reads arguments =
    match reads.binding.clauses with
    | first :: _ ->
        List.compare_lengths arguments first.desc.params >= 0
    | [] -> false

  let rec exp reads (e : Typed_tree.exp) =
    let each = List.iter (exp reads) in
    match e.desc with
    | Var var ->
        if not (List.memq e reads.passing) then
          reads.read <- Var_set.add var reads.read
    | Literal _ | Con _ | Operation _ -> ()
    | Tuple parts | Sequence parts | List parts -> each parts
    | Select { record; _ } -> exp reads record
    | Record fields ->
        each (List.map (fun { Typed_tree.value; _ } -> value) fields)
    | Let { decs; body } ->
        List.iter (dec reads) decs;
        exp reads body
    | Apply { func; arg } -> application reads func [ arg ]
    | Andalso { left; right } | Orelse { left; right } -> each [ left; right ]
    | If { condition; consequent; alternative } ->
        each [ condition; consequent; alternative ]
    | While { condition; body } -> each [ condition; body ]
    | Case { subject; rules = cases; written = _ } ->
        exp reads subject;
        rules reads cases
    | Fn cases -> rules reads cases
    | Region_block { limit; body; region = _ } -> each [ limit; body ]
    | At { exp = placed; region = _ } ->
        (match placed.desc with
        | Fn cases ->
            reads.read <-
              Var_set.add_seq
                (List.to_seq (Captures.of_fn reads.captures cases))
                reads.read
        | Var _ | Literal _ | Con _ | Operation _ | Tuple _ | Select _
        | Record _ | Sequence _ | List _ | Let _ | Apply _ | Andalso _
        | Orelse _ | If _ | While _ | Case _ | Region_block _ | At _ | Build _
        | Parse _ ->
            ());
        exp reads placed
    | Build { destination; segments } ->
        each (Typed_tree_walk.build_exps destination segments)
    | Parse { subject; on_done; on_need; on_bad; _ } ->
        each [ subject; on_done; on_need; on_bad ]

  (* [func] applied to [arguments]. *)
  and application reads (func : Typed_tree.exp) arguments =
    match func.desc with
    | Apply { func; arg } -> application reads func (arg :: arguments)
    | Var var ->
        if Value_var.equal var reads.binding.var && full reads arguments then
          call reads arguments
        else List.iter (exp reads) arguments
    | Literal _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
    | Sequence _ | List _ | Let _ | Andalso _ | Orelse _ | If _ | While _
    | Case _ | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
        List.iter (exp reads) (func :: arguments)

  (* The function called by itself with [arguments]. *)
  and call reads arguments =
    let passed =
      List.filter_map
        (fun parameter ->
          Option.map
            (fun exp -> (parameter, exp))
            (passed_on parameter arguments))
        reads.parameters
    in
    reads.calls <- List.map fst passed :: reads.calls;
    let around = reads.passing in
    reads.passing <- List.map snd passed;
    List.iter (exp reads) arguments;
    reads.passing <- around

  and rules reads cases =
    List.iter
      (fun rule -> List.iter (exp reads) (Typed_tree_walk.rule_exps rule))
      cases

  and dec reads (d : Typed_tree.dec) =
    match d.desc with
    | Val bindings ->
        List.iter
          (fun (binding : Typed_tree.val_binding) ->
            exp reads binding.definition)
          bindings
    | Fun { functions; _ } -> List.iter (clauses reads) functions
    | Datatype _ -> ()
    | Local { hidden; visible } -> List.iter (dec reads) (hidden @ visible)

  and clauses reads (binding : Typed_tree.function_binding) =
    List.iter
      (fun (clause : Typed_tree.clause Ast.node) ->
        List.iter (exp reads) (Typed_tree_walk.clause_exps clause.desc))
      binding.clauses

  let of_function captures binding parameters =
    let reads =
      {
        captures;
        binding;
        parameters;
        read = Var_set.empty;
        calls = [];
        passing = [];
      }
    in
    clauses reads binding;
    reads
end

(* Those of [parameters] that each call of [calls], the ones it passes on,
   passes on if it passes on any of [parameters]. *)
let passed_together parameters calls =
  let of_these = List.filter (fun parameter -> List.memq parameter parameters) in
  let passing = List.filter (( <> ) []) (List.map of_these calls) in
  List.filter
    (fun parameter -> List.for_all (List.memq parameter) passing)
    parameters

let of_function captures (binding : Typed_tree.function_binding) =
  match binding.clauses with
  | [] -> []
  | first :: _ -> (
      let named position =
        Option.map (fun names -> { position; names }) (names_at binding position)
      in
      match List.filter_map named (function_positions first) with
      | [] -> []
      | parameters ->
          let reads = Reads.of_function captures binding parameters in
          let read parameter =
            List.exists (fun var -> Var_set.mem var reads.read) parameter.names
          in
          passed_together
            (List.filter (fun parameter -> not (read parameter)) parameters)
            reads.calls)

let leaves_before span position ~count types =
  let sum = List.fold_left (fun total ty -> total + count ty) 0 in
  let rec before types index components =
    let earlier = sum (List.filteri (fun i _ -> i < index) types) in
    match components with
    | [] -> earlier
    | next :: rest ->
        let parts = component_types (component span index types) in
        earlier + before parts next rest
  in
  before types position.argument position.components
