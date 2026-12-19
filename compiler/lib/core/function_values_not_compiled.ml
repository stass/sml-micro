(* Function_values_not_compiled: the first function type a core program
   names, alone or inside another type. *)

let message = "a function value is not compiled yet"

exception Found of Span.t

let check checked =
  let rec visit (leaf : Core_type.leaf) span =
    match leaf with
    | Integer _ | Float _ | Bool | Char | Datatype _ -> ()
    | Ref held | Array held | Vector held ->
        List.iter (fun held -> visit held span) held
    | Function _ -> raise (Found span)
  in
  match Leaf_uses.iter (Core_check.program checked) visit with
  | () -> Ok ()
  | exception Found span -> Error span
