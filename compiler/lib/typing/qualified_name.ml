(* A name as the list of its parts, its own first, so that a name shares
   the list of the structure around it. *)

type t = string list

let root = []

let is_root = List.is_empty

let inside outer name = name :: outer

let spelled t = String.concat "." (List.rev t)
