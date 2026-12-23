(* Closed_type: see closed_type.mli. *)

type t = { ty : Types.t; nodes : int }

let unit = { ty = Types.tuple []; nodes = 1 }
let ty closed = closed.ty
let nodes closed = closed.nodes
let text closed = String.concat "" (Types.describe [ closed.ty ])

exception Past_limit

let close ~limit variable ty =
  let nodes = ref 0 in
  let count more =
    nodes := !nodes + more;
    if !nodes > limit then raise Past_limit
  in
  let rec closed ty =
    match Types.view ty with
    | Variable v ->
        let stands_for = variable v in
        count stands_for.nodes;
        stands_for.ty
    | Constructed { tycon; args } ->
        count 1;
        Types.constructed tycon (List.map closed args)
    | Tuple components ->
        count 1;
        Types.tuple (List.map closed components)
    | Record fields ->
        count 1;
        Types.record
          (List.map
             (fun (field : Types.field) -> (field.label, closed field.field_ty))
             fields)
    | Function { domain; range } -> (
        count 1;
        match Types.function_marks ty with
        | Some (domain_marks, range_marks) ->
            Types.marked_arrow
              ~domain:(closed domain, domain_marks)
              ~range:(closed range, range_marks)
        | None -> Internal_error.unlocated "a function type without marks")
  in
  match closed ty with
  | ty -> Some { ty; nodes = !nodes }
  | exception Past_limit -> None

let rec compare_types a b =
  match (Types.view a, Types.view b) with
  | Constructed a, Constructed b -> (
      match Types.compare_tycon a.tycon b.tycon with
      | 0 -> List.compare compare_types a.args b.args
      | order -> order)
  | Tuple a, Tuple b -> List.compare compare_types a b
  | Record a, Record b ->
      List.compare
        (fun (a : Types.field) (b : Types.field) ->
          match String.compare a.label b.label with
          | 0 -> compare_types a.field_ty b.field_ty
          | order -> order)
        a b
  | Function a, Function b -> (
      match compare_types a.domain b.domain with
      | 0 -> compare_types a.range b.range
      | order -> order)
  | (Constructed _ | Tuple _ | Record _ | Function _ | Variable _), _ ->
      Int.compare (rank a) (rank b)

and rank ty =
  match Types.view ty with
  | Constructed _ -> 0
  | Tuple _ -> 1
  | Record _ -> 2
  | Function _ -> 3
  | Variable _ -> Internal_error.unlocated "a closed type with a variable"

let compare a b = compare_types a.ty b.ty
