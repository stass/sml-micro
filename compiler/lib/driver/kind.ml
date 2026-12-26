(* Kind: see kind.mli.

   [read] judges the text into the canonical form, a structure whose every
   list of names is in their order, and the identification is computed from
   that form alone, so what the form lacks cannot change it. *)

open Toml_table

include Device_kind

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

let forms =
  [ ("call", Call); ("take", Take); ("take_prefix", Take_prefix); ("fill", Fill) ]

(* The spelling of a value in one of the two lists above. *)
let spelling_in values value =
  fst (List.find (fun (_, other) -> other = value) values)

let scalar_name = spelling_in scalars
let form_name = spelling_in forms

(* The type of a parameter that is a string of bytes, which is no scalar. *)
let bytes_type = "bytes"

(* {1 The identification} *)

(* What an image can tell of a kind, a line for each fact.  No name holds a
   blank or a line's end, so two kinds of one text are one kind. *)
let told ~name ~operations ~parameters ~ends =
  let line word values = String.concat " " (word :: values) ^ "\n" in
  let types = List.map scalar_name in
  let error { case; carries } = line "error" (case :: types carries) in
  let operation { operation; form; arguments; results; errors; price } =
    line "operation" [ operation; form_name form; string_of_int price ]
    ^ line "arguments" (types arguments)
    ^ line "results" (types results)
    ^ String.concat "" (List.map error errors)
  in
  let parameter { parameter; values; _ } =
    line "parameter"
      (parameter
       ::
       (match values with
        | Flag -> types [ Bool ]
        | Integers { integer; _ } -> types [ Integer integer ]
        | Words words -> "words" :: words
        | Bytes _ -> [ bytes_type ]))
  in
  line "kind" [ name ]
  ^ String.concat "" (List.map operation operations)
  ^ String.concat "" (List.map parameter parameters)
  ^ line "ends" ends

let identification text =
  let digest = Digest.BLAKE256.string text in
  String.sub digest 0 Image.process_need_kind.size

(* {1 Names} *)

let max_name_bytes = 32

(* The most names of one list, which numbers of one byte tell apart. *)
let max_names = Isa.operand_values

(* An end policy is numbered from 1 in one byte of a request. *)
let max_ends = 255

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

(* [others] are the types beside the scalars that [key] admits. *)
let scalar_of table key ~others spelling =
  match List.assoc_opt spelling scalars with
  | Some scalar -> scalar
  | None ->
    refuse_key table key ": %s is none of the types %s" (shown spelling)
      (String.concat ", " (List.map fst scalars @ others))

let scalars_at table key =
  List.map (scalar_of table key ~others:[]) (texts table key)

let scalars_stated table key =
  if states table key then scalars_at table key else []

let flag_stated table key = states table key && flag table key

let form table =
  match List.assoc_opt (text table "form") forms with
  | Some form -> form
  | None ->
    refuse_key table "form" " is not \"call\", \"take\", \"take_prefix\" or \"fill\""

let errors table ~header =
  if not (states table "errors") then []
  else
    let cases = subtable table "errors" ~header:(header "errors") in
    List.map
      (fun case -> { case; carries = scalars_at cases case })
      (names_of cases ~judged:judged_name)

(* The case that every fill has for its callback's error, beside the declared
   ones: no driver answers it, so it has no number. *)
let callback_case = Kind_structure.callback_case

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
  let errors = errors table ~header:(fun key -> header ("." ^ key)) in
  if form <> Call && errors = [] then
    refuse table
      "declares no case of an error, and a driver needs one to decline a take or \
       a fill with";
  if form = Fill && List.exists (fun { case; _ } -> String.equal case callback_case) errors
  then
    refuse_key table "errors"
      ": %s is the case of every fill for the error of its callback, and none \
       declares it"
      callback_case;
  let judged =
    { operation; form;
      arguments = scalars_stated table "arguments";
      results = scalars_stated table "results";
      errors;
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

(* The keys that a device's line of a project file has beside its parameters. *)
let name_key = "at"
let end_key = "end"
let line_keys = [ name_key; end_key ]

let parameter_keys = [ "type"; "least"; "greatest"; "words"; "default" ]

let has_none table keys what =
  List.iter
    (fun key -> if states table key then refuse_key table key ": %s has none" what)
    keys

(* The integers that a parameter admits: all of its type where it states no
   end of its range. *)
let integers_of table integer =
  let { Types.bits; signed } = Types.integer_form integer in
  if words [ Integer integer ] > 1 then
    refuse_key table "type" ": a parameter's value has %d bits at most"
      Isa.slot_bits;
  let first = if signed then -(1 lsl (bits - 1)) else 0 in
  let last = first + (1 lsl bits) - 1 in
  let least =
    if states table "least" then between table "least" ~least:first ~most:last
    else first
  in
  let greatest =
    if states table "greatest" then
      between table "greatest" ~least ~most:last
    else last
  in
  Integers { integer; least; greatest }

(* The lengths of a string of bytes, both stated: no length goes without saying,
   as an integer's range does by its type. *)
let lengths_of table =
  let length = between table ~most:Image.greatest_string_bytes in
  let least = length "least" ~least:0 in
  Bytes { least; greatest = length "greatest" ~least }

let values_of table =
  if states table "words" then begin
    has_none table [ "type"; "least"; "greatest" ] "a closed list of words";
    match listed table "words" with
    | [] -> refuse_key table "words" " is empty"
    | words -> Words words
  end
  else
    let spelling = text table "type" in
    if String.equal spelling bytes_type then lengths_of table
    else
      match scalar_of table "type" ~others:[ bytes_type ] spelling with
      | Integer integer -> integers_of table integer
      | Bool ->
        has_none table [ "least"; "greatest" ] "a bool";
        Flag

let value_at table key = function
  | Flag -> Bool.to_int (flag table key)
  | Integers { least; greatest; _ } -> between table key ~least ~most:greatest
  | Words words -> (
    let word = text table key in
    match List.find_index (String.equal word) words with
    | Some place -> place
    | None ->
      refuse_key table key ": %s is none of the words %s" (shown word)
        (String.concat ", " words))
  | Bytes _ -> refuse_key table key ": a string of bytes cannot be stated here"

let parameter_of parameters parameter ~header =
  let table = subtable parameters parameter ~header:(header ("." ^ parameter)) in
  takes_only table parameter_keys ~file ~idle:[];
  let values = values_of table in
  { parameter; values;
    default =
      (if states table "default" then Some (value_at table "default" values) else None) }

let parameters_of table ~header =
  if not (states table "parameters") then []
  else
    let parameters = subtable table "parameters" ~header:(header "") in
    let judged table key name =
      judged_word table key name;
      if List.mem name line_keys then
        refuse_key table key
          ": a project file has the key for every device, so no parameter has \
           the name"
    in
    List.map (parameter_of parameters ~header) (names_of parameters ~judged)

let identity_of table parameters =
  let identity =
    if states table "identity" then listed table "identity" else []
  in
  List.iter
    (fun name ->
      if not (List.exists (fun { parameter; _ } -> String.equal parameter name) parameters)
      then refuse_key table "identity" ": %s is no parameter of the kind" name)
    identity;
  identity

let kind_keys =
  [ "operations"; "ends"; "default_end"; "parameters"; "identity"; "setting" ]

let ends_of table =
  let ends = listed table "ends" in
  if List.length ends > max_ends then
    refuse_key table "ends" " has more than %d names" max_ends;
  if ends = [] then
    refuse_key table "ends" " is empty, and every device has an end policy";
  let default = text table "default_end" in
  if not (List.mem default ends) then
    refuse_key table "default_end" ": %s is none of the end policies"
      (shown default);
  (ends, default)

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
  let ends, default_end = ends_of table in
  let parameters =
    parameters_of table ~header:(fun key -> header (".parameters" ^ key))
  in
  let name = structure ^ "." ^ kind in
  ( { name;
      identification = identification (told ~name ~operations ~parameters ~ends);
      operations; ends; default_end; parameters;
      identity = identity_of table parameters;
      setting = flag_stated table "setting" },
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
  takes_only top [ "structure"; "basis"; "kind" ] ~file ~idle:[];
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
  { structure; basis = flag_stated top "basis"; kinds = List.map fst kinds }

let read = Toml_table.read judged
