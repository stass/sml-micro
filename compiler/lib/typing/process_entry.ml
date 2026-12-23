type form = Process of { message : Types.t } | Unit_function | Other_type
type t = { var : Value_var.t; ty : Types.t; form : form }

type refusal =
  | Unbound
  | Not_function
  | Polymorphic of { var : Value_var.t; ty : Types.t }

let spelled (name : Ast.long_name) = String.concat "." (name.qualifiers @ [ name.name ])

let is_unit ty =
  match Types.revealed_view ty with
  | Tuple [] -> true
  | Tuple (_ :: _) | Variable _ | Record _ | Function _ | Constructed _ -> false

(* The type of the messages of the mailbox [ty] is, its seals kept. *)
let messages_of ty =
  match Types.view ty with
  | Constructed { tycon; args = [ message ] }
    when Types.same_tycon tycon (Builtin Mailbox) ->
      Some message
  | Constructed _ | Variable _ | Tuple _ | Record _ | Function _ -> None

let form ty =
  match Types.view ty with
  | Function { domain; range } -> (
      if is_unit domain then Unit_function
      else
        match Types.view domain with
        | Tuple [ argument; mailbox ] when is_unit argument && is_unit range -> (
            match messages_of mailbox with
            | Some message -> Process { message }
            | None -> Other_type)
        | Tuple _ | Variable _ | Record _ | Function _ | Constructed _ -> Other_type)
  | Variable _ | Tuple _ | Record _ | Constructed _ -> Other_type

let bound environment (name : Ast.long_name) =
  Option.bind (Env.find_structure environment name.qualifiers) (fun structure ->
      Env.find structure name.name)

let declared environment name =
  match bound environment name with
  | Some (Value { var; scheme = { quantified = []; body } }) ->
      Some { var; ty = body; form = form body }
  | Some (Value _ | Constructor _ | Constructor_value _ | Primitive _ | Build _) | None -> None

(* The function [var] of a top-level [fun] group, with the variables the group
   quantifies: a structure's declarations stand among the program's. *)
let rec top_level_function var (dec : Typed_tree.dec) =
  match dec.desc with
  | Fun { functions; generalized; _ } ->
      List.find_map
        (fun (binding : Typed_tree.function_binding) ->
          if Value_var.equal binding.var var then Some (binding, generalized) else None)
        functions
  | Local { hidden; visible } -> List.find_map (top_level_function var) (hidden @ visible)
  | Val _ | Datatype _ -> None

(* A curried function starts no process at its first argument. *)
let has_one_parameter (binding : Typed_tree.function_binding) =
  match binding.clauses with
  | clause :: _ -> List.compare_length_with clause.desc.params 1 = 0
  | [] -> false

let find environment program name =
  match bound environment name with
  | None -> Error Unbound
  | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) -> Error Not_function
  | Some (Value { var; scheme = { body = ty; _ } }) -> (
      match List.find_map (top_level_function var) program with
      | None -> Error Not_function
      | Some (binding, _ :: _) -> Error (Polymorphic { var; ty = binding.function_ty })
      | Some (binding, []) ->
          Ok { var; ty; form = (if has_one_parameter binding then form ty else Other_type) })

let process_type ~message =
  Types.arrow
    ~domain:(Types.tuple [ Types.tuple []; Types.constructed (Builtin Mailbox) [ message ] ])
    ~range:(Types.tuple [])
