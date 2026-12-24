(* Crossing: which message types may travel from one app to another.  One
   walk of the type with its seals, which the sendable check reads through.
   That check has accepted the type, so the walk ends: no datatype is inside
   itself, and the nodes are within the bounds of a canonical form.  Entry
   point: [check]. *)

type part =
  | Address of string
  | Abstract of string
  | Sealed_datatype of string
  | Hidden_argument of { datatype : string; argument : string }

type error = { ty : Types.t; part : part; place : Sendable.step list }

exception Refused of part * Sendable.step list

let type_text ty = String.concat "" (Types.describe [ ty ])

let rec mentions variable ty =
  match Types.view ty with
  | Variable other -> Types.same_variable variable other
  | Function { domain; range } ->
      mentions variable domain || mentions variable range
  | Tuple components -> List.exists (mentions variable) components
  | Record fields ->
      List.exists
        (fun ({ label = _; field_ty } : Types.field) ->
          mentions variable field_ty)
        fields
  | Constructed { tycon = _; args } -> List.exists (mentions variable) args

(* For each parameter of a datatype, whether the payload of the constructor of
   type [scheme] mentions it. *)
let shown (scheme : Types.scheme) =
  let in_payload variable =
    match Types.view scheme.body with
    | Function { domain; range = _ } -> mentions variable domain
    | Variable _ | Tuple _ | Record _ | Constructed _ -> false
  in
  List.map in_payload scheme.quantified

(* The first of [args] whose parameter no constructor's payload mentions. *)
let hidden_argument (message : Sendable.t) tycon args =
  let schemes = Mono.constructor_schemes message.program message.span tycon in
  let mentioned =
    List.fold_left
      (fun before scheme -> List.map2 ( || ) before (shown scheme))
      (List.map (fun _ -> false) args)
      schemes
  in
  List.find_map
    (fun (argument, mentioned) -> if mentioned then None else Some argument)
    (List.combine args mentioned)

(* [steps]: those from the message type to [ty], innermost first. *)
let rec walk (message : Sendable.t) steps ty =
  let refuse part = raise (Refused (part, List.rev steps)) in
  let within (step : Sendable.step) = walk message (step :: steps) in
  match Types.view ty with
  | Variable _ | Function _ ->
      Internal_error.at message.span "a part that the sendable check refuses"
  | Tuple components ->
      List.iteri (fun i component -> within (Component (i + 1)) component) components
  | Record fields ->
      List.iter
        (fun ({ label; field_ty } : Types.field) -> within (Field label) field_ty)
        fields
  | Constructed { tycon; args } -> (
      match (tycon, args) with
      | Builtin (Integer _ | Float _ | Bool | Char | String | Bytes), _ -> ()
      | Builtin (Pid | Service | Reply_to), _ -> refuse (Address (type_text ty))
      | Builtin Vector, _ -> List.iter (within Element) args
      | Builtin (Ref | Array | Bits | Mailbox | Device | Kind _), _ ->
          Internal_error.at message.span "a part that the sendable check refuses"
      | Abstract _, _ -> (
          match Types.constructed_datatype tycon with
          | Some _ -> refuse (Sealed_datatype (Types.tycon_name tycon))
          | None -> refuse (Abstract (type_text ty)))
      | (Builtin (List | Option | Result) | Datatype _), _ ->
          datatype message steps tycon args)

and datatype message steps tycon args =
  (match hidden_argument message tycon args with
  | Some argument ->
      let hidden =
        Hidden_argument
          { datatype = Types.tycon_name tycon; argument = type_text argument }
      in
      raise (Refused (hidden, List.rev steps))
  | None -> ());
  List.iter
    (fun (name, payload) ->
      Option.iter (walk message (Payload name :: steps)) payload)
    (Mono.constructors message.program message.span tycon args)

let check (message : Sendable.t) =
  match walk message [] message.ty with
  | () -> Ok ()
  | exception Refused (part, place) -> Error { ty = message.ty; part; place }

let describe { ty; part; place } =
  let holds, instead =
    match part with
    | Address name ->
        ( Printf.sprintf
            "a value of type %s, the address of a process of this app, which \
             no other app can use"
            name,
          "send a number or a constructor that the other app knows it by" )
    | Abstract name ->
        ( Printf.sprintf
            "a value of the abstract type %s, which only its own module can \
             make"
            name,
          "send the plain data and check it on arrival" )
    | Sealed_datatype name ->
        ( Printf.sprintf
            "a value of the datatype %s, whose structure is sealed with :>" name,
          "seal the structure with : or declare the datatype outside it" )
    | Hidden_argument { datatype; argument } ->
        ( Printf.sprintf
            "a value of the datatype %s, whose type argument %s is part of \
             none of its values, so the other app could take it for a %s of \
             another type"
            datatype argument datatype,
          "declare one datatype for each meaning" )
  in
  Printf.sprintf "a value of type %s cannot be sent to another app: it holds %s%s; %s"
    (type_text ty) holds
    (Sendable.place_text place)
    instead
