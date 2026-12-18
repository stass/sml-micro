(* Objects_not_compiled: the first object type a core program names. *)

let message = "a ref, an array or a vector value is not compiled yet"

exception Found of Span.t

let check checked =
  let visit (leaf : Core_type.leaf) span =
    match leaf with
    | Integer _ | Float _ | Bool | Char | Datatype _ -> ()
    | Ref _ | Array _ | Vector _ -> raise (Found span)
  in
  match Leaf_uses.iter (Core_check.program checked) visit with
  | () -> Ok ()
  | exception Found span -> Error span
