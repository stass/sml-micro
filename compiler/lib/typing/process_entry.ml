type device = { field : string; kind : string }

type form =
  | Process of { devices : device list; message : Types.t }
  | Unit_function
  | Other_type
type t = { var : Value_var.t; ty : Types.t; form : form }

type refusal =
  | Unbound
  | Not_function
  | Polymorphic of { var : Value_var.t; ty : Types.t }

let unit = Types.tuple []
let mailbox_of message = Types.constructed (Builtin Mailbox) [ message ]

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

let kind_of ty =
  match Types.view ty with
  | Constructed { tycon; args = [ kind ] } when Types.same_tycon tycon (Builtin Device) -> (
      match Types.view kind with
      | Constructed { tycon; args = _ } -> Types.kind_name tycon
      | Variable _ | Tuple _ | Record _ | Function _ -> None)
  | Constructed _ | Variable _ | Tuple _ | Record _ | Function _ -> None

let device_of ({ label; field_ty } : Types.field) =
  Option.map (fun kind -> { field = label; kind }) (kind_of field_ty)

(* The devices of a record of nothing else, or of a unit, which has none. *)
let devices_of ty =
  match Types.revealed_view ty with
  | Tuple [] -> Some []
  | Record fields ->
      let devices = List.filter_map device_of fields in
      if List.compare_lengths devices fields = 0 then Some devices else None
  | Tuple (_ :: _) | Variable _ | Function _ | Constructed _ -> None

let form ty =
  match Types.view ty with
  | Function { domain; range } -> (
      if is_unit domain then Unit_function
      else
        match Types.view domain with
        | Tuple [ argument; mailbox ] when is_unit range -> (
            match (devices_of argument, messages_of mailbox) with
            | Some devices, Some message -> Process { devices; message }
            | None, _ | _, None -> Other_type)
        | Tuple _ | Variable _ | Record _ | Function _ | Constructed _ -> Other_type)
  | Variable _ | Tuple _ | Record _ | Constructed _ -> Other_type

let bound environment (name : Ast.long_name) =
  Option.bind (Env.find_structure environment name.qualifiers) (fun structure ->
      Env.find structure name.name)

let is_free quantified ty =
  match Types.view ty with
  | Variable variable -> List.exists (Types.same_variable variable) quantified
  | Constructed _ | Tuple _ | Record _ | Function _ -> false

let same_variable a b =
  match (Types.view a, Types.view b) with
  | Variable a, Variable b -> Types.same_variable a b
  | (Variable _ | Constructed _ | Tuple _ | Record _ | Function _), _ -> false

let rec mentions quantified ty =
  match Types.view ty with
  | Variable _ -> is_free quantified ty
  | Constructed { args; _ } -> List.exists (mentions quantified) args
  | Tuple components -> List.exists (mentions quantified) components
  | Record fields ->
      List.exists (fun ({ field_ty; _ } : Types.field) -> mentions quantified field_ty) fields
  | Function { domain; range } -> mentions quantified domain || mentions quantified range

(* The type of an entry's mailbox: of units, where [ty] leaves its messages, or
   all of it, free. *)
let settled_mailbox quantified ty =
  if is_free quantified ty then mailbox_of unit
  else
    match messages_of ty with
    | Some message when is_free quantified message -> mailbox_of unit
    | Some _ | None -> ty

(* The type at which an entry of the type [body] starts, [quantified] being
   free in it: with unit for its messages and for its result where they are
   free, or none where a free type is left.  A type that is both the mailbox's
   and the result's cannot be unit, and is left. *)
let settled ({ quantified; body } : Types.scheme) =
  let result range = if is_free quantified range then unit else range in
  let ty =
    match (Types.view body, Types.function_marks body) with
    | Function { domain; range }, Some (domain_marks, range_marks) ->
        let domain, range =
          match Types.view domain with
          | Tuple [ argument; mailbox ] ->
              ( Types.tuple [ argument; settled_mailbox quantified mailbox ],
                if same_variable mailbox range then range else result range )
          | Tuple _ | Variable _ | Record _ | Function _ | Constructed _ ->
              (domain, result range)
        in
        Types.marked_arrow ~domain:(domain, domain_marks) ~range:(range, range_marks)
    | (Function _ | Variable _ | Tuple _ | Record _ | Constructed _), _ -> body
  in
  if mentions quantified ty then None else Some ty

let declared environment name =
  match bound environment name with
  | Some (Value { var; scheme }) ->
      Option.map (fun ty -> { var; ty; form = form ty }) (settled scheme)
  | Some (Constructor _ | Constructor_value _ | Primitive _ | Build _) | None -> None

(* The function [var] of a top-level [fun] group: a structure's declarations
   stand among the program's. *)
let rec top_level_function var (dec : Typed_tree.dec) =
  match dec.desc with
  | Fun { functions; _ } ->
      List.find_opt
        (fun (binding : Typed_tree.function_binding) -> Value_var.equal binding.var var)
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
  | Some (Value { var; scheme }) -> (
      match (List.find_map (top_level_function var) program, settled scheme) with
      | None, _ -> Error Not_function
      | Some binding, _ when not (has_one_parameter binding) ->
          Ok { var; ty = scheme.body; form = Other_type }
      | Some _, None -> Error (Polymorphic { var; ty = scheme.body })
      | Some _, Some ty -> Ok { var; ty; form = form ty })

let process_type ~message =
  Types.arrow ~domain:(Types.tuple [ unit; mailbox_of message ]) ~range:unit
