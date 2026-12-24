(* Constructor: datatype constructors, identified by datatype and position.
   Entry points: the initial constructors, [of_builtin], [of_datatype],
   [sibling], [redeclarable], [equal].  Callers: Initial, Infer, and the
   stages that read the typed tree. *)

type owner = Builtin of Types.builtin | Declared of Types.datatype

type t = {
  owner : owner;
  index : int;
  name : string;
  has_argument : bool;
}

(* The constructors of each built-in datatype, in declaration order: the
   one statement of their names and positions. *)
let builtin_constructors : Types.builtin -> (string * bool) list = function
  | Bool -> [ ("false", false); ("true", false) ]
  | List -> [ ("nil", false); ("::", true) ]
  | Option -> [ ("NONE", false); ("SOME", true) ]
  | Result -> [ ("Ok", true); ("Err", true) ]
  | Ref -> [ ("ref", true) ]
  | Integer _ | Float _ | Char | String | Array | Vector | Bytes | Bits | Pid
  | Mailbox | Service | Reply_to | Device | Kind _ ->
      []

let of_builtin builtin =
  List.mapi
    (fun index (name, has_argument) ->
      { owner = Builtin builtin; index; name; has_argument })
    (builtin_constructors builtin)

let initial builtin index =
  match List.nth_opt (of_builtin builtin) index with
  | Some constructor -> constructor
  | None -> Internal_error.unlocated "no initial constructor at this index"

let bool_false = initial Bool 0

let bool_true = initial Bool 1

let nil = initial List 0

let cons = initial List 1

let none = initial Option 0

let some = initial Option 1

let ok = initial Result 0

let err = initial Result 1

let ref_cell = initial Ref 0

let of_declared datatype index (declared : Types.declared_constructor) =
  {
    owner = Declared datatype;
    index;
    name = declared.constructor_name;
    has_argument = declared.has_argument;
  }

let of_datatype datatype =
  List.mapi (of_declared datatype) (Types.constructors datatype)

let of_parse_reason (reason : Types.parse_reason) =
  let index = match reason with Literal -> 0 | Length -> 1 | Alignment -> 2 in
  of_declared Types.parse_failure_datatype index
    { constructor_name = Types.parse_reason_name reason; has_argument = false }

let of_origin_kind kind =
  List.nth (of_datatype Types.origin_datatype) (Isa.origin_kind_info kind).number

let sibling constructor index =
  match constructor.owner with
  | Builtin builtin -> List.nth_opt (of_builtin builtin) index
  | Declared datatype ->
      Option.map
        (of_declared datatype index)
        (Types.constructor_at datatype index)

(* The allow-list: a declared datatype's constructors, and those of
   [option] and [result], which no typing rule names. *)
let redeclarable constructor =
  match constructor.owner with
  | Declared _ | Builtin (Option | Result) -> true
  | Builtin
      ( Bool | List | Ref | Integer _ | Float _ | Char | String | Array
      | Vector | Bytes | Bits | Pid | Mailbox | Service | Reply_to | Device | Kind _ ) ->
      false

let tycon = function
  | Builtin builtin -> Types.Builtin builtin
  | Declared datatype -> Types.Datatype datatype

let equal a b =
  Types.same_tycon (tycon a.owner) (tycon b.owner) && Int.equal a.index b.index
