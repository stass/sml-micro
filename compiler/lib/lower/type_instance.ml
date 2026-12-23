(* Type_instance: see type_instance.mli.  Mono reads the instance a use names
   through the bindings, and Message_variables the variables that reach a
   message. *)

let parts (view : Types.view) =
  match view with
  | Variable _ -> []
  | Constructed { args; _ } -> args
  | Tuple components -> components
  | Record fields -> List.map (fun (field : Types.field) -> field.field_ty) fields
  | Function { domain; range } -> [ domain; range ]

(* The type constructor that seals [ty], if one does. *)
let seal ty =
  match Types.view ty with
  | Constructed { tycon; _ } -> (
      match tycon with
      | Abstract _ -> Some tycon
      | Builtin _ | Datatype _ -> None)
  | Variable _ | Tuple _ | Record _ | Function _ -> None

let opened ty =
  match Types.open_seal ty with
  | Some representation -> representation
  | None -> Internal_error.unlocated "a seal that does not open"

(* Two types under the seals that both have.  An abstract type is declared
   after its representation, so opening the later of two seals ends at one that
   they share, if they share any. *)
let rec under_shared_seals generic at =
  match (seal generic, seal at) with
  | None, None -> (generic, at)
  | Some _, None -> under_shared_seals (opened generic) at
  | None, Some _ -> under_shared_seals generic (opened at)
  | Some a, Some b ->
      let order = Types.compare_tycon a b in
      if order = 0 then (generic, at)
      else if order > 0 then under_shared_seals (opened generic) at
      else under_shared_seals generic (opened at)

exception Past_limit

let counter limit =
  let left = ref limit in
  fun () ->
    decr left;
    if !left < 0 then raise Past_limit

(* [views] gives the two types, the first no variable, as they are matched, and
   [count] is called at each pair.  [bound]: the variables met so far, the last
   first. *)
let rec match_type ~count ~views span group bound generic at =
  count ();
  match Types.view generic with
  | Variable variable ->
      let same (other, _) = Types.same_variable variable other in
      if
        List.exists (Types.same_variable variable) group
        && not (List.exists same bound)
      then (variable, at) :: bound
      else bound
  | Constructed _ | Tuple _ | Record _ | Function _ -> (
      let generic, at' = views generic at in
      match (Types.view generic, Types.view at') with
      | Variable _, _ -> match_type ~count ~views span group bound generic at'
      | (Constructed _ as generic), (Constructed _ as at)
      | (Tuple _ as generic), (Tuple _ as at)
      | (Record _ as generic), (Record _ as at)
      | (Function _ as generic), (Function _ as at) ->
          let generic = parts generic and at = parts at in
          if List.compare_lengths generic at <> 0 then
            Internal_error.at span "types of different shapes"
          else
            List.fold_left2
              (match_type ~count ~views span group)
              bound generic at
      | (Constructed _ | Tuple _ | Function _ | Record _), _ ->
          Internal_error.at span
            "a use whose type is no instance of its binder's")

let bindings span group ~generic ~at =
  let views generic at = (Types.reveal generic, Types.reveal at) in
  List.rev (match_type ~count:ignore ~views span group [] generic at)

let sealed_bindings ~limit span group ~generic ~at =
  match
    match_type ~count:(counter limit) ~views:under_shared_seals span group []
      generic at
  with
  | bound -> Some (List.rev bound)
  | exception Past_limit -> None

let variables ~limit ty =
  let count = counter limit in
  let rec met ty =
    count ();
    match Types.view ty with
    | Variable variable -> [ variable ]
    | (Constructed _ | Tuple _ | Record _ | Function _) as view ->
        List.concat_map met (parts view)
  in
  match met ty with
  | variables -> Some variables
  | exception Past_limit -> None
