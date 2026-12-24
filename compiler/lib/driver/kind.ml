(* Kind: see kind.mli.

   [read] judges the text into the canonical form, a structure whose every
   list of names is in their order, and the identification is computed from
   that form alone, so what the form lacks cannot change it. *)

open Toml_table

type scalar = Bool | Integer of Types.integer
type form = Call | Take | Fill
type error_case = { case : string; carries : scalar list }

type operation = {
  operation : string;
  form : form;
  arguments : scalar list;
  results : scalar list;
  errors : error_case list;
  price : int;
}

type t = {
  name : string;
  identification : string;
  operations : operation list;
  ends : string list;
  fields : (string * scalar) list;
  identity : string list;
}

type structure = { structure : string; kinds : t list }

let file = "a kind's declaration"

let scalars =
  [ ("bool", Bool);
    ("i8", Integer I8);
    ("i16", Integer I16);
    ("i32", Integer I32);
    ("i64", Integer I64);
    ("u8", Integer U8);
    ("u16", Integer U16);
    ("u32", Integer U32);
    ("u64", Integer U64) ]

let forms = [ ("call", Call); ("take", Take); ("fill", Fill) ]

(* The spelling of a value in one of the two lists above. *)
let spelled values value =
  fst (List.find (fun (_, other) -> other = value) values)

let words scalars =
  let word_count = function
    | Bool -> 1
    | Integer integer ->
      let { Types.bits; _ } = Types.integer_form integer in
      (bits + Isa.slot_bits - 1) / Isa.slot_bits
  in
  List.fold_left (fun sum scalar -> sum + word_count scalar) 0 scalars

let argument_words { arguments; _ } = words arguments

let answer_words { results; errors; _ } =
  let status = if errors = [] then 0 else 1 in
  let carried = List.map (fun { carries; _ } -> words carries) errors in
  status + List.fold_left max (words results) carried

(* {1 The identification} *)

(* What a program can tell of a kind, a line for each fact.  No name holds a
   blank or a line's end, so two kinds of one text are one kind. *)
let told name operations =
  let line word values = String.concat " " (word :: values) ^ "\n" in
  let types = List.map (spelled scalars) in
  let error { case; carries } = line "error" (case :: types carries) in
  let operation { operation; form; arguments; results; errors; price } =
    line "operation" [ operation; spelled forms form; string_of_int price ]
    ^ line "arguments" (types arguments)
    ^ line "results" (types results)
    ^ String.concat "" (List.map error errors)
  in
  line "kind" [ name ] ^ String.concat "" (List.map operation operations)

let identification name operations =
  let digest = Digest.BLAKE256.string (told name operations) in
  String.sub digest 0 Image.process_need_kind.size

(* {1 Names} *)

let max_name_bytes = 32

(* The most names of one list, which numbers of one byte tell apart. *)
let max_names = Isa.operand_values

let is_word name =
  let letter = function 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false in
  let later = function '0' .. '9' | '_' -> true | c -> letter c in
  let length = String.length name in
  length > 0 && length <= max_name_bytes
  && letter name.[0]
  && String.for_all later name

(* The key at fault is the name itself, or the one whose value it is. *)
let judged_word table key name =
  if not (is_word name) then
    refuse_key table key
      ": %s is no name: at most %d letters, digits and _ from a letter on"
      (shown name) max_name_bytes

let judged_name table key name =
  judged_word table key name;
  if not (Initial.bindable name) then
    refuse_key table key
      ": %s is no name that a program can declare: it is a reserved word, an \
       operator or a built-in constructor"
      name

let alike key items =
  let keyed = List.map (fun item -> (key item, item)) items in
  let by_key (a, _) (b, _) = String.compare a b in
  let rec first_two = function
    | (key, item) :: ((next, other) :: _ as rest) ->
      if String.equal key next then Some (item, other) else first_two rest
    | [ _ ] | [] -> None
  in
  first_two (List.stable_sort by_key keyed)

let folded = String.lowercase_ascii

(* The keys of a table that are names of the text's own, in their order. *)
let names_of table ~judged =
  let names = keys table in
  if List.length names > max_names then
    refuse table "has more than %d names" max_names;
  List.iter (fun name -> judged table name name) names;
  Option.iter
    (fun (name, other) ->
      refuse_key table other
        ": %s and %s differ only in the case of their letters" name other)
    (alike folded names);
  List.sort String.compare names

(* The array of names at [key], in their order. *)
let listed table key =
  let names = texts table key in
  if List.length names > max_names then
    refuse_key table key " has more than %d names" max_names;
  List.iter (judged_word table key) names;
  Option.iter
    (fun (name, other) ->
      refuse_key table key
        " names %s and %s, which are one but for the case of letters" name
        other)
    (alike folded names);
  List.sort String.compare names

(* {1 The keys} *)

let subtable parent key ~header =
  match table parent key ~header with
  | Some table -> table
  | None -> refuse_key parent key " is not a table"

let scalar_of table key spelling =
  match List.assoc_opt spelling scalars with
  | Some scalar -> scalar
  | None ->
    refuse_key table key ": %s is no type of a declaration: it has %s"
      (shown spelling)
      (String.concat ", " (List.map fst scalars))

let scalars_at table key = List.map (scalar_of table key) (texts table key)

let scalars_stated table key =
  if states table key then scalars_at table key else []

let form table =
  match List.assoc_opt (text table "form") forms with
  | Some form -> form
  | None ->
    refuse_key table "form" " is not \"call\", \"take\" or \"fill\""

let errors table ~header =
  if not (states table "errors") then []
  else
    let cases = subtable table "errors" ~header:(header "errors") in
    List.map
      (fun case -> { case; carries = scalars_at cases case })
      (names_of cases ~judged:judged_name)

let operation_keys = [ "form"; "price"; "arguments"; "results"; "errors" ]

let operation_of operations operation ~header =
  let header key = header (operation ^ key) in
  let table = subtable operations operation ~header:(header "") in
  takes_only table operation_keys ~file ~idle:[];
  let form = form table in
  if form <> Call && states table "results" then
    refuse_key table "results"
      ": a take and a fill have none, their callback's value being what comes \
       back";
  let judged =
    { operation; form;
      arguments = scalars_stated table "arguments";
      results = scalars_stated table "results";
      errors = errors table ~header:(fun key -> header ("." ^ key));
      price = between table "price" ~least:0 ~most:Isa.device_units_max }
  in
  if argument_words judged > Isa.device_argument_slots then
    refuse_key table "arguments"
      " take %d words, and a call has registers for %d" (argument_words judged)
      Isa.device_argument_slots;
  if answer_words judged > Isa.device_result_slots then
    refuse table
      "answers in %d words, one of them a status where it can fail, and a call \
       has registers for %d"
      (answer_words judged) Isa.device_result_slots;
  judged

(* What a board states of every device, whatever its kind. *)
let device_keys = [ "kind"; "unit"; "end" ]

let fields_of table ~header =
  if not (states table "fields") then []
  else
    let fields = subtable table "fields" ~header in
    let judged table key name =
      judged_word table key name;
      if List.mem name device_keys then
        refuse_key table key
          ": a board states it of every device, so no field has the name"
    in
    List.map
      (fun name -> (name, scalar_of fields name (text fields name)))
      (names_of fields ~judged)

let identity_of table fields =
  let identity =
    if states table "identity" then listed table "identity" else []
  in
  List.iter
    (fun name ->
      if not (List.mem_assoc name fields) then
        refuse_key table "identity" ": %s is no field of the kind" name)
    identity;
  identity

let kind_keys = [ "operations"; "ends"; "fields"; "identity" ]

(* A kind and the table of its operations. *)
let kind_of kinds ~structure kind =
  let header key = Printf.sprintf "[kind.%s%s]" kind key in
  let table = subtable kinds kind ~header:(header "") in
  takes_only table kind_keys ~file ~idle:[];
  let operations_table =
    subtable table "operations" ~header:(header ".operations")
  in
  let operations =
    List.map
      (operation_of operations_table ~header:(fun key ->
           header (".operations." ^ key)))
      (names_of operations_table ~judged:judged_name)
  in
  if operations = [] then refuse table "has no operation";
  let ends = listed table "ends" in
  if ends = [] then
    refuse_key table "ends"
      " is empty, and a board states an end policy of every device";
  let fields = fields_of table ~header:(header ".fields") in
  let name = structure ^ "." ^ kind in
  ( { name;
      identification = identification name operations;
      operations;
      ends;
      fields;
      identity = identity_of table fields },
    operations_table )

(* The operations of a structure's kinds are functions of one structure. *)
let one_list_of_operations kinds =
  let operations =
    List.concat_map
      (fun ({ name; operations; _ }, table) ->
        List.map (fun { operation; _ } -> (operation, name, table)) operations)
      kinds
  in
  Option.iter
    (fun ((operation, owner, _), (other, _, table)) ->
      refuse_key table other
        ": %s has the operation %s, and the kinds of one structure have no \
         two of one name, whatever the case of its letters"
        owner operation)
    (alike (fun (operation, _, _) -> folded operation) operations)

let judged top =
  takes_only top [ "structure"; "kind" ] ~file ~idle:[];
  let structure = text top "structure" in
  judged_name top "structure" structure;
  if not (states top "kind") then
    refuse top "the declaration has no [kind.NAME] table";
  let table = subtable top "kind" ~header:"[kind]" in
  let kinds =
    List.map (kind_of table ~structure) (names_of table ~judged:judged_name)
  in
  if kinds = [] then refuse table "has no kind";
  one_list_of_operations kinds;
  { structure; kinds = List.map fst kinds }

let read = Toml_table.read judged
