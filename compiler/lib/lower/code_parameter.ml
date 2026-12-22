(* Which parameters of a function take code (code_parameter.mli).

   [of_function] lists the function leaves of the declared parameters by
   their types ([function_positions]), keeps those that every clause binds
   to one name or to a wildcard ([bound_at]), and drops those with a name
   that the text reads in any way but applying it ([Reads]). *)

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

(* The values that some code reads other than by applying them, or that a
   [fn] written with [at] captures. *)
module Reads = struct
  type t = { captures : Captures.t; mutable read : Var_set.t }

  let rec exp reads (e : Typed_tree.exp) =
    let each = List.iter (exp reads) in
    match e.desc with
    | Var var -> reads.read <- Var_set.add var reads.read
    | Literal _ | Con _ | Operation _ -> ()
    | Tuple parts | Sequence parts | List parts -> each parts
    | Select { record; _ } -> exp reads record
    | Record fields ->
        each (List.map (fun { Typed_tree.value; _ } -> value) fields)
    | Let { decs; body } ->
        List.iter (dec reads) decs;
        exp reads body
    | Apply { func = { desc = Var _; _ }; arg } -> exp reads arg
    | Apply { func; arg } -> each [ func; arg ]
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

  let of_function captures binding =
    let reads = { captures; read = Var_set.empty } in
    clauses reads binding;
    reads.read
end

let of_function captures (binding : Typed_tree.function_binding) =
  match binding.clauses with
  | [] -> []
  | first :: _ -> (
      match function_positions first with
      | [] -> []
      | positions ->
          let read = Reads.of_function captures binding in
          List.filter_map
            (fun position ->
              match names_at binding position with
              | Some names
                when not (List.exists (fun var -> Var_set.mem var read) names)
                ->
                  Some { position; names }
              | Some _ | None -> None)
            positions)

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
