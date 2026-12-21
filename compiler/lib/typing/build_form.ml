(* Build_form: the destinations of a build (see the interface). *)

type 'target destination =
  | Bytes_in of 'target
  | Bits_in of 'target
  | Bytes_heap
  | Writer of 'target

let whole_bytes = function
  | Bytes_in _ | Bytes_heap | Writer _ -> true
  | Bits_in _ -> false

let call name destination ~builder =
  match destination with
  | Bytes_in _ | Bits_in _ -> Printf.sprintf "%s (r, %s)" name builder
  | Bytes_heap -> Printf.sprintf "%s %s" name builder
  | Writer _ -> Printf.sprintf "%s (w, %s)" name builder
