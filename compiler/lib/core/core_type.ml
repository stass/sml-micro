(* Core_type: leaf types of the core IR and the identities of datatype
   instances, numbered from a supply in the order monomorphization meets
   them, so the numbering is deterministic.  Callers: Core_name (a
   variable's type), Core_ir, Core_check, Core_print. *)

type datatype = { id : int; name : string; at : Span.t }

type supply = { mutable next_id : int }

let supply () = { next_id = 0 }

let datatype supply name span =
  let id = supply.next_id in
  supply.next_id <- id + 1;
  { id; name; at = span }

(* Identity is the value itself: numbers from two supplies can collide. *)
let same_datatype (a : datatype) b = a == b

let compare_datatype a b = Int.compare a.id b.id

let datatype_span datatype = datatype.at

let datatype_text datatype = Printf.sprintf "%s.%d" datatype.name datatype.id

type leaf = Integer of Types.integer | Bool | Char | Datatype of datatype

let equal a b =
  match (a, b) with
  | Integer x, Integer y -> x = y
  | Bool, Bool | Char, Char -> true
  | Datatype x, Datatype y -> same_datatype x y
  | (Integer _ | Bool | Char | Datatype _), _ -> false

let text = function
  | Integer integer -> Types.integer_name integer
  | Bool -> "bool"
  | Char -> "char"
  | Datatype datatype -> datatype_text datatype
