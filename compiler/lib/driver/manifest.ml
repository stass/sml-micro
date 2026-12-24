(* Manifest: see manifest.mli.

   Otoml parses the text; what a manifest may say is judged here, key by
   key, over the tree it returns. *)

type process_class = {
  name : string;
  entry : Ast.long_name;
  start : int;
  slots : int;
  memory : Image.process_memory;
  stack_bytes : int;
  heap_space_bytes : int;
  scratch_bytes : int;
  mailbox_bytes : int option;
  registrations : int option;
  restart : Container.restart option;
}

type t = {
  max_message_bytes : int;
  classes : process_class list;
}

(* Otoml's work grows with the square of a hostile text: it compares each key
   with the ones before it and walks a dotted header for each key under it.
   The bound keeps one parse below a second, at many times the size of a manifest. *)
let max_bytes = 8192

(* What a refusal is about: the table at the top level, numbered where it is
   one of an array, and the key in it, or the table itself. *)
type place = { table : string; position : int option; key : string option }

exception Refused of { place : place option; reason : string }

let refuse_at place format =
  Printf.ksprintf (fun reason -> raise (Refused { place; reason })) format

let refuse format = refuse_at None format

(* Untrusted text as a diagnostic shows it. *)
let shown text = Source_text.escaped_path (Source_text.path text)

let word_bytes = 4
let size_end = 1 lsl 32

(* A class's counts are two bytes each in an image. *)
let max_count = 0xFFFF

(* A program compiled without a manifest is no app that states a limit. *)
let limit_without_manifest = 64

let message_limit = function
  | Some { max_message_bytes; _ } -> max_message_bytes
  | None -> limit_without_manifest

let app_keys = [ "max_message_bytes" ]

let process_keys =
  [ "name"; "entry"; "start"; "slots"; "memory"; "stack_bytes"; "heap_space_bytes"; "scratch_bytes";
    "mailbox_bytes"; "registrations"; "on_fault"; "on_exit"; "restart_limit"; "restart_window_ms" ]

(* The tables and keys of a manifest that nothing here acts on. *)
let idle_tables = [ "route" ]
let idle_app_keys =
  [ "id"; "abi"; "weight"; "pending_io"; "fuel_per_period"; "imports"; "pool_blocks" ]

let idle_process_keys = [ "heartbeat_ms" ]

(* A table as its keys are read: the [header] that a refusal calls it, where
   it stands, and its members. *)
type table = { header : string; at : place; members : (string * Otoml.t) list }

let refuse_table table format =
  Printf.ksprintf (fun text -> refuse_at (Some table.at) "%s %s" table.header text) format

(* A refusal of the value of [key], which the text follows at once. *)
let refuse_key table key format =
  Printf.ksprintf
    (fun text ->
      refuse_at (Some { table.at with key = Some key }) "%s %s%s" table.header (shown key) text)
    format

let takes_only table keys ~idle =
  List.iter
    (fun (key, _) ->
      if List.mem key idle then
        refuse_key table key ": nothing in this smlmc acts on the key, so it is refused";
      if not (List.mem key keys) then refuse_key table key ": a manifest has no such key")
    table.members

let states table key = List.mem_assoc key table.members

let member table key =
  match List.assoc_opt key table.members with
  | Some value -> value
  | None -> refuse_table table "has no key %s, which has no default" key

let text table key =
  match Otoml.get_string (member table key) with
  | text -> text
  | exception Otoml.Type_error _ -> refuse_key table key " is not a string"

let number table key =
  match Otoml.get_integer (member table key) with
  | number -> number
  | exception Otoml.Type_error _ -> refuse_key table key " is not an integer"

let size table key ~least =
  let bytes = number table key in
  if bytes < least || bytes >= size_end || bytes mod word_bytes <> 0 then
    refuse_key table key " is not a whole number of %d-byte words from %d to %d bytes" word_bytes
      least (size_end - word_bytes);
  bytes

let between table key ~least ~most =
  let number = number table key in
  if number < least || number > most then refuse_key table key " is not from %d to %d" least most;
  number

let count table key ~least = between table key ~least ~most:max_count

(* The slots of a class that starts [start] processes: as many, or for a class
   whose processes are spawned the count it states. *)
let slots table ~start =
  if states table "slots" then begin
    let slots = count table "slots" ~least:1 in
    if start > 0 && slots <> start then
      refuse_key table "slots"
        " is %d and start is %d: a class starts a process in every slot, or with start = 0 in none"
        slots start;
    slots
  end
  else if start = 0 then
    refuse_table table "has no key slots, which a class with start = 0 states"
  else start

let memory table : Image.process_memory =
  if not (states table "memory") then Normal
  else
    match text table "memory" with
    | "normal" -> Normal
    | "fast" -> Fast
    | _ -> refuse_key table "memory" " is not \"normal\" or \"fast\""

let on_fault table : Image.fault_policy =
  if not (states table "on_fault") then
    refuse_table table
      "has no key on_fault, which every class states: \"restart\", \"restart-app\" or \"stop\", as in \
       on_fault = \"stop\"";
  match text table "on_fault" with
  | "stop" -> Fault_policy_stop
  | "restart" -> Fault_policy_restart
  | "restart-app" -> Fault_policy_restart_app
  | _ -> refuse_key table "on_fault" " is not \"restart\", \"restart-app\" or \"stop\""

let on_exit table : Image.exit_policy =
  if not (states table "on_exit") then Exit_policy_stop
  else
    match text table "on_exit" with
    | "stop" -> Exit_policy_stop
    | "restart" -> Exit_policy_restart
    | _ -> refuse_key table "on_exit" " is not \"restart\" or \"stop\""

(* The restart limit and window, stated together or not at all. *)
let restart_bound table =
  let limit_key = "restart_limit" and window_key = "restart_window_ms" in
  let read key ~least ~most =
    if states table key then Some (between table key ~least ~most) else None
  in
  match
    ( read limit_key ~least:Image.least_restart_limit ~most:Image.greatest_restart_limit,
      read window_key ~least:1 ~most:(size_end - 1) )
  with
  | Some limit, Some window_ms -> Some (limit, window_ms)
  | None, None -> None
  | Some _, None -> refuse_key table limit_key " is stated without %s" window_key
  | None, Some _ -> refuse_key table window_key " is stated without %s" limit_key

(* What follows an end of the processes of a class that starts [start], [None]
   for a class that stops either way.  The engine keeps no argument of a spawn,
   so it could start no spawned process again. *)
let restart table ~start : Container.restart option =
  let on_fault = on_fault table in
  let on_exit = on_exit table in
  let bound = restart_bound table in
  let restarts key =
    if start = 0 then
      refuse_key table key " is not \"stop\", and a class with start = 0 restarts no process";
    match bound with
    | Some (limit, window_ms) -> Some { Container.on_fault; on_exit; limit; window_ms }
    | None ->
      refuse_key table key
        " is not \"stop\", and a class that restarts states how often, as in restart_limit = 3 \
         and restart_window_ms = 60000"
  in
  match (on_fault, on_exit) with
  | Fault_policy_stop, Exit_policy_stop -> None
  | (Fault_policy_restart | Fault_policy_restart_app), _ -> restarts "on_fault"
  | Fault_policy_stop, Exit_policy_restart -> restarts "on_exit"

let letter c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
let digit c = c >= '0' && c <= '9'

let class_name table =
  let name = text table "name" in
  let is_constructor =
    match Env.find Initial.environment name with
    | Some (Constructor _) -> true
    | Some (Value _ | Constructor_value _ | Primitive _ | Build _) | None -> false
  in
  if is_constructor || not (Lexer.is_identifier name) then
    refuse_key table "name"
      ": %s is no name that a program can give a value: letters, digits, _ and ' \
       from a letter on, and no reserved word, operator or built-in constructor"
      (shown name);
  name

let identifier word =
  word <> "" && letter word.[0]
  && String.for_all (fun c -> letter c || digit c || c = '_' || c = '\'') word

let entry table =
  let written = text table "entry" in
  let words = String.split_on_char '.' written in
  if not (List.for_all identifier words) then
    refuse_key table "entry" " is not the name of a function";
  match List.rev words with
  | name :: qualifiers -> { Ast.qualifiers = List.rev qualifiers; name }
  | [] -> refuse_key table "entry" " is empty"

let max_message_bytes table =
  takes_only table app_keys ~idle:idle_app_keys;
  between table "max_message_bytes" ~least:Image.least_message_limit
    ~most:Image.greatest_message_limit

let process table =
  takes_only table process_keys ~idle:idle_process_keys;
  let start = count table "start" ~least:0 in
  { name = class_name table;
    entry = entry table;
    start;
    slots = slots table ~start;
    memory = memory table;
    stack_bytes = size table "stack_bytes" ~least:word_bytes;
    heap_space_bytes = size table "heap_space_bytes" ~least:word_bytes;
    scratch_bytes = size table "scratch_bytes" ~least:0;
    mailbox_bytes =
      (if states table "mailbox_bytes" then Some (size table "mailbox_bytes" ~least:word_bytes)
       else None);
    registrations =
      (if states table "registrations" then Some (count table "registrations" ~least:0) else None);
    restart = restart table ~start }

let distinct_names tables classes =
  let rec distinct = function
    | [] -> ()
    | (table, { name; _ }) :: before ->
      if List.exists (fun (_, other) -> String.equal other.name name) before then
        refuse_key table "name" ": two classes are named %s" name;
      distinct before
  in
  distinct (List.rev (List.combine tables classes))

(* One word names a process slot of the app and a registration slot of it, in
   which every slot has as many numbers as the class of the most registrations. *)
let slots_told_apart tables classes =
  let registrations { registrations; _ } = Option.value registrations ~default:0 in
  let slots = List.fold_left (fun sum { slots; _ } -> sum + slots) 0 classes in
  let most = List.fold_left (fun most stated -> max most (registrations stated)) 0 classes in
  if slots * most > size_end then
    let table, _ =
      List.find (fun (_, stated) -> registrations stated = most) (List.combine tables classes)
    in
    refuse_key table "registrations"
      " is %d, and the app has %d process slots: the two may multiply to at most %d" most slots size_end

let processes tables =
  let classes = List.map process tables in
  distinct_names tables classes;
  slots_told_apart tables classes;
  classes

let judged toml =
  let members = Otoml.get_table toml in
  List.iter
    (fun (name, _) ->
      let at = Some { table = name; position = None; key = None } in
      let refuse format = refuse_at at format in
      if List.mem name idle_tables then
        refuse "[[%s]]: nothing in this smlmc acts on the table, so it is refused" name;
      if name <> "app" && name <> "process" then
        refuse "%s: a manifest has no table or key but [app] and [[process]]" (shown name))
    members;
  let tables =
    match Option.map (Otoml.get_array Otoml.get_table) (List.assoc_opt "process" members) with
    | Some (_ :: _ as tables) ->
      List.mapi
        (fun index members ->
          { header = "[[process]]"; members;
            at = { table = "process"; position = Some index; key = None } })
        tables
    | Some [] | None -> refuse "the manifest has no [[process]] table"
    | exception Otoml.Type_error _ -> refuse "process is not a [[process]] table"
  in
  let app =
    match Option.map Otoml.get_table (List.assoc_opt "app" members) with
    | Some members -> { header = "[app]"; members; at = { table = "app"; position = None; key = None } }
    | None -> refuse "the manifest has no [app] table"
    | exception Otoml.Type_error _ -> refuse "app is not an [app] table"
  in
  let max_message_bytes = max_message_bytes app in
  { max_message_bytes; classes = processes tables }

(* The tree of [text].  Otoml raises Failure for some malformed texts, such
   as a string of three quotes left open and a table that a dotted key has
   already made, beside its own exceptions. *)
let parsed text =
  match Otoml.Parser.from_string text with
  | toml -> toml
  | exception Otoml.Parse_error (_, message) -> refuse "not TOML: %s" (shown message)
  | exception (Otoml.Duplicate_key message | Otoml.Type_error message | Failure message) ->
    refuse "not TOML: %s" (shown message)

let holds toml { table; position; key } =
  let within value =
    match position with
    | None -> Some value
    | Some index -> List.nth_opt (Otoml.get_array Fun.id value) index
  in
  match (Option.bind (List.assoc_opt table (Otoml.get_table toml)) within, key) with
  | None, _ -> false
  | Some _, None -> true
  | Some table, Some key -> List.mem_assoc key (Otoml.get_table table)
  | exception Otoml.Type_error _ -> false

(* The most parses that the search for a line may take: enough to halve the
   lines of any manifest and to pass a value of a few lines.  They bound the
   wait on a hostile text, each at most the parse of the whole. *)
let max_line_parses = 14

(* The line of [text] on which [place] is first complete.  Otoml's tree has no
   positions, so ever shorter openings of the text are parsed again, which no
   second reading of the syntax can disagree with.  [None] where the search
   takes more than [max_line_parses]. *)
let line_of text place =
  let lines = Array.of_list (String.split_on_char '\n' text) in
  let opening count = String.concat "\n" (Array.to_list (Array.sub lines 0 count)) ^ "\n" in
  (* The first [present] lines hold the place and the first [absent] do not.
     An opening that ends inside a value does not parse, and the one a line
     shorter is asked instead: those that do not parse hold nothing, so where
     the first that does lacks the place, all of them do. *)
  let rec search ~absent ~present ~parses =
    if present - absent <= 1 then Some present
    else
      let middle = (absent + present) / 2 in
      let rec ask count ~parses =
        if parses = 0 then None
        else if count = absent then search ~absent:middle ~present ~parses
        else
          match holds (parsed (opening count)) place with
          | true -> search ~absent ~present:count ~parses:(parses - 1)
          | false -> search ~absent:middle ~present ~parses:(parses - 1)
          | exception Refused _ -> ask (count - 1) ~parses:(parses - 1)
      in
      ask middle ~parses
  in
  search ~absent:0 ~present:(Array.length lines) ~parses:max_line_parses

let read text =
  match judged (parsed text) with
  | manifest -> Ok manifest
  | exception Refused { place; reason } -> (
      match Option.bind place (line_of text) with
      | Some line -> Error (Printf.sprintf "line %d: %s" line reason)
      | None -> Error reason)
