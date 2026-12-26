(* Kinds_c: see kinds_c.mli. *)

open Device_kind

type file = { name : string; contents : string }

(* {1 Names} *)

let doubled part = String.concat "__" (String.split_on_char '_' part)
let composed prefix parts = String.concat "_" (prefix :: List.map doubled parts)

(* What a name stands for: its words are of letters alone and no two are alike,
   nor is one a name written whole below ([smlm_kinds_table], the count, a
   header's guard), so names of two roles differ, however their parts read. *)
let constant role parts = composed ("SMLM_KINDS_" ^ role) parts
let lower role parts = composed ("smlm_kinds_" ^ role) parts

(* The parts that name a kind, the structure's name and its own. *)
let parts { Device_kind.name; _ } = String.split_on_char '.' name

let place kind = constant "KIND" (parts kind)
let operation kind name = constant "OPERATION" (parts kind @ [ name ])
let operation_count kind = constant "OPERATIONS" (parts kind)
let error kind name case = constant "ERROR" (parts kind @ [ name; case ])
let end_policy kind name = constant "END" (parts kind @ [ name ])
let end_count kind = constant "ENDS" (parts kind)
let parameter kind name = constant "PARAMETER" (parts kind @ [ name ])
let parameter_count kind = constant "PARAMETERS" (parts kind)
let least kind name = constant "LEAST" (parts kind @ [ name ])
let greatest kind name = constant "GREATEST" (parts kind @ [ name ])
let word kind name word = constant "WORD" (parts kind @ [ name; word ])
let calls_type kind = lower "calls" (parts kind) ^ "_t"
let scopes_type kind = lower "scopes" (parts kind) ^ "_t"
let operations_table kind = lower "operations" (parts kind)
let parameters_table kind = lower "parameters" (parts kind)
let fake_calls kind = lower "fake" (parts kind)
let fake_scopes kind = lower "fakescopes" (parts kind)
let fake_function kind name = lower "answer" (parts kind @ [ name ])
let fake_opening kind name = lower "open" (parts kind @ [ name ])
let kind_header kind = composed "smlm_kind" (parts kind) ^ ".h"

(* {1 Text} *)

let line format = Printf.ksprintf (fun text -> text ^ "\n") format
let lines each items = String.concat "" (List.map each items)

(* [sections texts] is each text after a blank line. *)
let sections texts = lines (fun text -> "\n" ^ text) texts

let include_line = line "#include \"%s\""
let written = "/* Written by smlmc kinds from the declarations of kinds: not edited. */\n"

let header guard body =
  written ^ sections [ line "#ifndef %s" guard ^ line "#define\t%s" guard ]
  ^ body ^ sections [ line "#endif /* !%s */" guard ]

let enumeration members = "enum {\n" ^ lines (line "\t%s") members ^ "};\n"

(* The members numbered from 0, after them their count. *)
let numbered names count =
  enumeration (List.map (fun name -> name ^ ",") names @ [ count ])

(* {1 The header of a kind} *)

let types scalars = "(" ^ String.concat ", " (List.map Kind.scalar_name scalars) ^ ")"

let operations_section kind =
  let member { operation = name; form; arguments; results; errors; _ } =
    let failing = if errors = [] then "" else ", or an error" in
    let answer =
      if form = Call then " -> " ^ types results ^ failing else failing
    in
    Printf.sprintf "/* %s %s%s */\n\t%s," (Kind.form_name form) (types arguments)
      answer (operation kind name)
  in
  "/*\n\
  \ * The operations by their numbers, each with its form and its types.  The\n\
  \ * arguments of a call are the words that its function takes, in order, and\n\
  \ * its results those that the function answers, 64 bits taking two words, the\n\
  \ * low half first.  Where the operation can fail, the first word answered is 0\n\
  \ * for success or the number of an error, and what either carries follows.\n\
  \ */\n"
  ^ enumeration (List.map member kind.operations @ [ operation_count kind ])

let errors_section kind { operation; errors; _ } =
  let member place { case; carries } =
    Printf.sprintf "%s = %d,\t/* %s */" (error kind operation case) (place + 1)
      (types carries)
  in
  "/* The errors of an operation, each with what it carries. */\n"
  ^ enumeration (List.mapi member errors)

let ends_section kind =
  let first = function name :: names -> (name ^ " = 1") :: names | [] -> [] in
  "/* The end policies by their numbers, from 1: none is 0. */\n"
  ^ enumeration
      (List.map (fun name -> name ^ ",") (first (List.map (end_policy kind) kind.ends))
      @ [ Printf.sprintf "%s = %d" (end_count kind) (List.length kind.ends) ])

let limits = function
  | Flag -> (0, 1)
  | Integers { least; greatest; _ } | Bytes { least; greatest } -> (least, greatest)
  | Words words -> (0, List.length words - 1)

let parameters_section kind =
  let name { Device_kind.parameter; _ } = parameter in
  let range { Device_kind.parameter; values; _ } =
    let first, last = limits values in
    line "#define\t%s\t\\\n\tINT64_C(%d)" (least kind parameter) first
    ^ line "#define\t%s\t\\\n\tINT64_C(%d)" (greatest kind parameter) last
  in
  (if List.exists is_string kind.parameters then
     "/*\n\
     \ * The parameters by their numbers, and the range of each: of a string of bytes,\n\
     \ * that of its length.\n\
     \ */\n"
   else "/* The parameters by their numbers, and the range of each. */\n")
  ^ numbered
      (List.map (fun stated -> parameter kind (name stated)) kind.parameters)
      (parameter_count kind)
  ^ sections [ lines range kind.parameters ]

let words_section kind { Device_kind.parameter; values; _ } =
  match values with
  | Flag | Integers _ | Bytes _ -> None
  | Words words ->
    let member place name = Printf.sprintf "%s = %d," (word kind parameter name) place in
    Some
      ("/* The words of a parameter, whose value is a word's number. */\n"
       ^ enumeration (List.mapi member words))

let lends { form; _ } = form <> Call
let has_scopes kind = List.exists lends kind.operations

let calls_section kind =
  "/* What a driver fills: its function for each call, at the operation's number. */\n"
  ^ line "typedef smlm_device_call_t *const\n    %s[%s];" (calls_type kind)
      (operation_count kind)

let scopes_section kind =
  "/* And its functions for each operation that lends, at its number. */\n"
  ^ line "typedef const smlm_scope_t\n    %s[%s];" (scopes_type kind) (operation_count kind)

let kind_file kind =
  let failing = List.filter (fun { errors; _ } -> errors <> []) kind.operations in
  { name = kind_header kind;
    contents =
      header (constant "HEADER" (parts kind))
        (sections
           ([ include_line "smlmicro.h"; operations_section kind ]
            @ List.map (errors_section kind) failing
            @ [ ends_section kind ]
            @ (if kind.parameters = [] then [] else [ parameters_section kind ])
            @ List.filter_map (words_section kind) kind.parameters
            @ [ calls_section kind ]
            @ if has_scopes kind then [ scopes_section kind ] else [])) }

(* {1 The table of kinds} *)

let kinds_header = "smlm_kinds.h"
let table = "smlm_kinds_table"
let kind_count = "SMLM_KINDS_COUNT"

let kinds_header_file kinds =
  { name = kinds_header;
    contents =
      header "SMLM_KINDS_H"
        (sections
           [ include_line "smlmicro.h";
             "/* The table of kinds, each at its place. */\n"
             ^ numbered (List.map place kinds) kind_count;
             line "extern const smlm_kind_t %s[%s];" table kind_count ]) }

let form_constant form = "SMLM_FORM_" ^ String.uppercase_ascii (Kind.form_name form)

let operations_rows kind =
  let row ({ operation = name; form; price; _ } as stated) =
    line "\t[%s] = {\n\t    .arguments = %d, .results = %d,\n\t    .form = %s, .units = %d },"
      (operation kind name) (argument_words stated) (answer_words stated)
      (form_constant form) price
  in
  line "static const smlm_operation_t\n%s[%s] = {" (operations_table kind)
    (operation_count kind)
  ^ lines row kind.operations ^ "};\n"

let parameters_rows kind =
  let row ({ Device_kind.parameter = name; _ } as stated) =
    line
      "\t[%s] = {\n\t    .least = %s,\n\t    .greatest = %s,\n\t    .identity = %d%s },"
      (parameter kind name) (least kind name) (greatest kind name)
      (Bool.to_int (List.mem name kind.identity))
      (if is_string stated then ", .sort = SMLM_SORT_STRING" else "")
  in
  line "static const smlm_parameter_t\n%s[%s] = {" (parameters_table kind)
    (parameter_count kind)
  ^ lines row kind.parameters ^ "};\n"

let bytes text =
  let hex byte = Printf.sprintf "0x%02x" (Char.code byte) in
  String.concat ", " (List.map hex (List.of_seq (String.to_seq text)))

let kind_row kind =
  let parameters =
    if kind.parameters = [] then ""
    else
      line "\t    .parameters = %s,\n\t    .parameter_count = %s," (parameters_table kind)
        (parameter_count kind)
  in
  line "\t[%s] = {\n\t    .operations = %s,\n\t    .operation_count = %s," (place kind)
    (operations_table kind) (operation_count kind)
  ^ parameters
  ^ line "\t    .end_count = %s,\n\t    .identification = { %s }%s }," (end_count kind)
      (bytes kind.identification)
      (if kind.setting then ",\n\t    .setting = 1" else "")

let kinds_file kinds =
  let rows kind =
    operations_rows kind
    :: (if kind.parameters = [] then [] else [ parameters_rows kind ])
  in
  { name = "smlm_kinds.c";
    contents =
      written
      ^ sections
          ([ lines include_line (kinds_header :: List.map kind_header kinds) ]
           @ List.concat_map rows kinds
           @ [ line "const smlm_kind_t %s[%s] = {" table kind_count
               ^ lines kind_row kinds ^ "};\n" ]) }

(* {1 The fake} *)

let fake_header = "smlm_kinds_fake.h"

let fake_header_file kinds =
  let declared kind =
    line "extern %s\n    %s;" (calls_type kind) (fake_calls kind)
    ^
    if has_scopes kind then line "extern %s\n    %s;" (scopes_type kind) (fake_scopes kind)
    else ""
  in
  { name = fake_header;
    contents =
      header "SMLM_KINDS_FAKE_H"
        (sections
           [ lines include_line (List.map kind_header kinds);
             "/* The functions of the fake for each kind (smlm_fake.h). */\n"
             ^ lines declared kinds ]) }

let fake_file kinds =
  (* How an operation that lends declines an opening at a wrong moment. *)
  let declines kind { operation = name; form; errors; _ } =
    let usual = if form = Fill then "Busy" else "Empty" in
    let first = match errors with [] -> usual | { case; _ } :: _ -> case in
    error kind name (if List.exists (fun { case; _ } -> case = usual) errors then usual else first)
  in
  let adapter kind ({ operation = name; _ } as stated) =
    let adapted, last_parameter, adapts, declined, last_argument =
      if lends stated then
        ( fake_opening kind name, ",\n    smlm_lent_t *lent", "smlm_fake_open",
          ",\n\t    " ^ declines kind stated, ", lent" )
      else (fake_function kind name, "", "smlm_fake_call", "", "")
    in
    line "static uint64_t\n%s(void *state,\n    uint32_t first, uint32_t second, uint32_t third%s)\n{"
      adapted last_parameter
    ^ line "\treturn (%s(state,\n\t    %s%s,\n\t    first, second, third%s));\n}" adapts
        (operation kind name) declined last_argument
  in
  let table kind table_type name row =
    line "%s\n%s = {" table_type name ^ lines row kind.operations ^ "};\n"
  in
  let call_row kind ({ operation = name; _ } as stated) =
    line "\t[%s] =\n\t    %s," (operation kind name)
      (if lends stated then "0" else fake_function kind name)
  in
  let scope_row kind { operation = name; form; _ } =
    let functions =
      match form with
      | Call -> "0"
      | Take | Take_prefix -> fake_opening kind name ^ ",\n\t    smlm_fake_close, 0"
      | Fill -> fake_opening kind name ^ ",\n\t    smlm_fake_close, smlm_fake_discard"
    in
    line "\t[%s] = {\n\t    %s }," (operation kind name) functions
  in
  let adapted kind =
    List.map (adapter kind) kind.operations
    @ [ table kind (calls_type kind) (fake_calls kind) (call_row kind) ]
    @
    if has_scopes kind then
      [ table kind (scopes_type kind) (fake_scopes kind) (scope_row kind) ]
    else []
  in
  { name = "smlm_kinds_fake.c";
    contents =
      written
      ^ sections
          (lines include_line [ "smlm_fake.h"; fake_header ]
           :: List.concat_map adapted kinds) }

(* {1 The table for the verifier} *)

(* The one byte or word that [field] of a layout of [size] bytes holds. *)
let put bytes (field : Image.field) value =
  for place = 0 to field.size - 1 do
    Bytes.set_uint8 bytes (field.offset + place) ((value lsr (8 * place)) land 0xff)
  done

let verifier_table kinds =
  let laid size fill =
    let bytes = Bytes.make size '\000' in
    fill bytes;
    Bytes.to_string bytes
  in
  let form_number operation =
    let form : Image.device_form =
      match operation.form with
      | Call -> Image_types.Call
      | Take -> Take
      | Take_prefix -> Take_prefix
      | Fill -> Fill
    in
    (Image.device_form_info form).id
  in
  let row operation =
    laid Image.kind_table_operation_size (fun bytes ->
        put bytes Image.kind_table_operation_arguments (Device_kind.argument_words operation);
        put bytes Image.kind_table_operation_results (Device_kind.answer_words operation);
        put bytes Image.kind_table_operation_form (form_number operation);
        put bytes Image.kind_table_operation_units operation.price)
  in
  let stated kind =
    laid Image.kind_table_kind_size (fun bytes ->
        Bytes.blit_string kind.identification 0 bytes
          Image.kind_table_kind_identification.offset
          Image.kind_table_kind_identification.size;
        put bytes Image.kind_table_kind_operation_count (List.length kind.operations))
    ^ lines row kind.operations
  in
  laid Image.kind_table_size (fun bytes ->
      put bytes Image.kind_table_magic Image.kinds_magic;
      put bytes Image.kind_table_kind_count (List.length kinds))
  ^ lines stated kinds

let by_name structures =
  let earlier a b = String.compare a.Device_kind.name b.Device_kind.name in
  List.sort earlier (List.concat_map (fun { kinds; _ } -> kinds) structures)

let files structures =
  let kinds = by_name structures in
  List.map kind_file kinds
  @ [ kinds_header_file kinds; kinds_file kinds; fake_header_file kinds; fake_file kinds;
      { name = "smlm_kinds.table"; contents = verifier_table kinds } ]
