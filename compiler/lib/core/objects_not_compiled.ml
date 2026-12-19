(* Objects_not_compiled: the first array or vector type a core program
   names, alone or inside a ref. *)

let message = "an array or a vector value is not compiled yet"

exception Found of Span.t

let check checked =
  let rec visit (leaf : Core_type.leaf) span =
    match leaf with
    | Integer _ | Float _ | Bool | Char | Datatype _ -> ()
    | Ref held -> List.iter (fun held -> visit held span) held
    | Array _ | Vector _ -> raise (Found span)
  in
  match Leaf_uses.iter (Core_check.program checked) visit with
  | () -> Ok ()
  | exception Found span -> Error span
