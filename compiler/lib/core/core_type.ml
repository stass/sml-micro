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
  | Ref of leaf list
  | Array of leaf list
  | Vector of leaf list
  | Function of { parameters : leaf list; results : leaf list }

let rec equal a b =
  match (a, b) with
  | Integer x, Integer y -> x = y
  | Float x, Float y -> x = y
  | Bool, Bool | Char, Char -> true
  | Datatype x, Datatype y -> same_datatype x y
  | Ref x, Ref y | Array x, Array y | Vector x, Vector y ->
      List.equal equal x y
  | Function x, Function y ->
      List.equal equal x.parameters y.parameters
      && List.equal equal x.results y.results
  | ( ( Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _
      | Vector _ | Function _ ),
      _ ) ->
      false

(* A datatype by its number, which its one instance holds, so equal
   leaves hash alike. *)
let rec hash leaf =
  match leaf with
  | Integer integer -> Hashtbl.hash (0, integer)
  | Float format -> Hashtbl.hash (1, format)
  | Bool -> 2
  | Char -> 3
  | Datatype datatype -> Hashtbl.hash (4, datatype.id)
  | Ref leaves -> Hashtbl.hash (5, List.map hash leaves)
  | Array leaves -> Hashtbl.hash (6, List.map hash leaves)
  | Vector leaves -> Hashtbl.hash (7, List.map hash leaves)
  | Function { parameters; results } ->
      Hashtbl.hash (8, List.map hash parameters, List.map hash results)

let integer_rank : Types.integer -> int = function
  | I8 -> 0
  | I16 -> 1
  | I32 -> 2
  | I64 -> 3
  | U8 -> 4
  | U16 -> 5
  | U32 -> 6
  | U64 -> 7

(* The order between leaf types of different constructors.  The match
   names every constructor, so a new leaf type gets a rank of its own. *)
let rank = function
  | Integer _ -> 0
  | Float _ -> 1
  | Bool -> 2
  | Char -> 3
  | Datatype _ -> 4
  | Ref _ -> 5
  | Array _ -> 6
  | Vector _ -> 7
  | Function _ -> 8

(* Leaf types of one constructor compare by what they carry; any other
   pair by rank, which differs between different constructors. *)
let rec compare a b =
  match (a, b) with
  | Integer x, Integer y -> Int.compare (integer_rank x) (integer_rank y)
  | Float x, Float y -> Int.compare (Float_pattern.width x) (Float_pattern.width y)
  | Datatype x, Datatype y -> compare_datatype x y
  | Ref x, Ref y | Array x, Array y | Vector x, Vector y ->
      List.compare compare x y
  | Function x, Function y -> (
      match List.compare compare x.parameters y.parameters with
      | 0 -> List.compare compare x.results y.results
      | order -> order)
  | ( ( Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _
      | Vector _ | Function _ ),
      _ ) ->
      Int.compare (rank a) (rank b)

let rec text = function
  | Integer integer -> Types.integer_name integer
  | Float F32 -> "f32"
  | Float F64 -> "real"
  | Bool -> "bool"
  | Char -> "char"
  | Datatype datatype -> datatype_text datatype
  | Ref held -> held_text held ^ " ref"
  | Array element -> held_text element ^ " array"
  | Vector element -> held_text element ^ " vector"
  | Function { parameters; results } ->
      "(" ^ held_text parameters ^ " -> " ^ held_text results ^ ")"

(* The leaves an object holds, written before [ref], [array] or
   [vector], or a function type's argument or result: [unit], one leaf,
   or a parenthesized product. *)
and held_text = function
  | [] -> "unit"
  | [ leaf ] -> text leaf
  | leaves -> "(" ^ String.concat " * " (List.map text leaves) ^ ")"
