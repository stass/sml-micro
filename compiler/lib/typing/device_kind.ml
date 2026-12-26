(* Device_kind: see device_kind.mli. *)

type scalar = Bool | Integer of Types.integer
type form = Call | Take | Take_prefix | Fill
type error_case = { case : string; carries : scalar list }

type operation = {
  operation : string;
  form : form;
  arguments : scalar list;
  results : scalar list;
  errors : error_case list;
  price : int;
}

type values =
  | Flag
  | Integers of { integer : Types.integer; least : int; greatest : int }
  | Words of string list
  | Bytes of { least : int; greatest : int }

type parameter = { parameter : string; values : values; default : int option }

let is_string { values; _ } =
  match values with Bytes _ -> true | Flag | Integers _ | Words _ -> false

type t = {
  name : string;
  identification : string;
  operations : operation list;
  ends : string list;
  default_end : string;
  parameters : parameter list;
  identity : string list;
  setting : bool;
}

type structure = { structure : string; basis : bool; kinds : t list }

let named structures kind =
  List.find
    (fun ({ name; _ } : t) -> String.equal name kind)
    (List.concat_map (fun { kinds; _ } -> kinds) structures)

let scalar_words = function
  | Bool -> 1
  | Integer integer ->
    let { Types.bits; _ } = Types.integer_form integer in
    (bits + Isa.slot_bits - 1) / Isa.slot_bits

let words scalars = List.fold_left (fun sum scalar -> sum + scalar_words scalar) 0 scalars

let argument_words { arguments; _ } = words arguments

let answer_words { results; errors; _ } =
  let status = if errors = [] then 0 else 1 in
  let carried = List.map (fun { carries; _ } -> words carries) errors in
  status + List.fold_left max (words results) carried

(* A driver's word is any word, which only a type of whole words may hold. *)
let raw : scalar -> Types.integer = function
  | Bool -> U32
  | Integer integer ->
    if (Types.integer_form integer).bits < Isa.slot_bits then U32 else integer

let answers ({ results; errors; _ } as operation) : Types.integer list =
  if errors = [] then List.map raw results
  else List.init (answer_words operation) (fun _ : Types.integer -> U32)

type call = { kind : string; number : int; called : operation }

let calls { name; operations; _ } =
  List.mapi (fun number called -> { kind = name; number; called }) operations

let spelled { kind; called; _ } = kind ^ "." ^ called.operation

let is_call { called = { form; _ }; _ } =
  match form with Call -> true | Take | Take_prefix | Fill -> false
