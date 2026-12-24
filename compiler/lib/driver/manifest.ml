(* Manifest: see manifest.mli.

   Toml_table reads the text; what a manifest may say is judged here, key by
   key. *)

open Toml_table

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
  devices : Device_table.t;
}

let file = "a manifest"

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

let size table key ~least =
  let bytes = number table key in
  if bytes < least || bytes >= size_end || bytes mod word_bytes <> 0 then
    refuse_key table key " is not a whole number of %d-byte words from %d to %d bytes" word_bytes
      least (size_end - word_bytes);
  bytes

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
    refuse table "has no key slots, which a class with start = 0 states"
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
    refuse table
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
  if not (Initial.bindable name) then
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
  takes_only table app_keys ~file ~idle:idle_app_keys;
  between table "max_message_bytes" ~least:Image.least_message_limit
    ~most:Image.greatest_message_limit

let process table =
  takes_only table process_keys ~file ~idle:idle_process_keys;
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

let judged top =
  takes_only top [ "app"; "process"; Device_table.key ] ~file ~idle:idle_tables;
  let one_of tables = refuse top "the manifest has no %s table" tables in
  let classes =
    if not (states top "process") then one_of "[[process]]"
    else
      match tables top "process" ~header:"[[process]]" with
      | Some (_ :: _ as classes) -> classes
      | Some [] -> one_of "[[process]]"
      | None -> refuse top "process is not a [[process]] table"
  in
  if not (states top "app") then one_of "[app]";
  match table top "app" ~header:"[app]" with
  | None -> refuse top "app is not an [app] table"
  | Some app ->
    let max_message_bytes = max_message_bytes app in
    { max_message_bytes; classes = processes classes; devices = Device_table.of_top top }

let read = Toml_table.read judged
