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

type leaf =
  | Integer of Types.integer
  | Float of Types.float_format
  | Bool
  | Char
  | Datatype of datatype

let equal a b =
  match (a, b) with
  | Integer x, Integer y -> x = y
  | Float x, Float y -> x = y
  | Bool, Bool | Char, Char -> true
  | Datatype x, Datatype y -> same_datatype x y
  | (Integer _ | Float _ | Bool | Char | Datatype _), _ -> false

let integer_rank : Types.integer -> int = function
  | I8 -> 0
  | I16 -> 1
  | I32 -> 2
  | I64 -> 3
  | U8 -> 4
  | U16 -> 5
  | U32 -> 6
  | U64 -> 7

(* Every pair of constructors listed, so a new leaf type cannot fall
   into another's case. *)
let compare a b =
  match (a, b) with
  | Integer x, Integer y -> Int.compare (integer_rank x) (integer_rank y)
  | Integer _, (Float _ | Bool | Char | Datatype _) -> -1
  | Float _, Integer _ -> 1
  | Float x, Float y -> Int.compare (Float_pattern.width x) (Float_pattern.width y)
  | Float _, (Bool | Char | Datatype _) -> -1
  | Bool, (Integer _ | Float _) -> 1
  | Bool, Bool -> 0
  | Bool, (Char | Datatype _) -> -1
  | Char, (Integer _ | Float _ | Bool) -> 1
  | Char, Char -> 0
  | Char, Datatype _ -> -1
  | Datatype _, (Integer _ | Float _ | Bool | Char) -> 1
  | Datatype x, Datatype y -> compare_datatype x y

let text = function
  | Integer integer -> Types.integer_name integer
  | Float F32 -> "f32"
  | Float F64 -> "real"
  | Bool -> "bool"
  | Char -> "char"
  | Datatype datatype -> datatype_text datatype
