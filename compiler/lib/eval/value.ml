(* The types are documented in the interface. *)

type t =
  | Integer of Exact.t
  | Float of Float_pattern.t
  | Char of Source_text.character
  | String of { bits : Bit_string.t; home : origin }
  | Record of t iarray
  | Constructed of {
      con : Constructor.t;
      arg : t option;
      stamp : int;
      origin : origin;
    }
  | Ref of cell
  | Array of slots
  | Vector of { elements : global iarray; stamp : int; home : origin }
  | Function of { func : func; stamp : int; origin : origin }
  | Process of process_name
  | Region of region
  | Writer of { writer : Writer.t; home : origin }
  | Bit_string of { bits : Bit_string.t; home : origin }

and cell = { mutable contents : global; placed : origin }

and region = { scope : scope; entered : int; mutable ended : bool }

and scope = Block of Value_var.t | Lent_by of { operation : string }

and origin = Global | Local of region

and slots = { slots : global array; home : origin }

and global = t

and func =
  | Closure of { rules : Typed_tree.rule list; env : env }
  | Recursive of {
      group : Typed_tree.function_binding list;
      env : env;
      name : Value_var.t;
      supplied : t list;
    }
  | Constructor_function of Constructor.t
  | Primitive_function of Primitive.t

and process_name =
  | Class of { class_name : string }
  | Address of address
  | Mailbox of address
  | Device of int  (** its place among the devices of the process *)
  | Reply_target of reply_address

and address = { slot : int; generation : int }

and reply_address = { target : int; serial : int }

and env = t Binder_map.t

let youngest a b =
  match (a, b) with
  | Global, origin | origin, Global -> origin
  | Local x, Local y -> if x.entered >= y.entered then a else b

let rec origin value =
  match value with
  | Integer _ | Float _ | Char _ | Process _ -> Global
  | String { home; _ } | Bit_string { home; _ } | Writer { home; _ } -> home
  | Array slots -> slots.home
  | Vector { home; _ } -> home
  | Record fields ->
      Iarray.fold_left
        (fun found field -> youngest found (origin field))
        Global
        fields
  | Constructed { origin; _ } | Function { origin; _ } -> origin
  | Ref cell -> cell.placed
  | Region region -> Local region

let global value =
  match origin value with Global -> Ok value | Local region -> Error region
