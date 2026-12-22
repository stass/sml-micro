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
}

type t = process_class list

(* Otoml's work grows with the square of a hostile text: it compares each key
   with the ones before it and walks a dotted header for each key under it.
   The bound keeps that small, at many times the size of a manifest. *)
let max_bytes = 8192

exception Refused of string

let refuse format = Printf.ksprintf (fun message -> raise (Refused message)) format

(* Untrusted text as a diagnostic shows it. *)
let shown text = Source_text.escaped_path (Source_text.path text)

let word_bytes = 4
let size_end = 1 lsl 32

(* A class's counts are two bytes each in an image. *)
let max_count = 0xFFFF

let table_keys =
  [ "name"; "entry"; "start"; "slots"; "memory"; "stack_bytes"; "heap_space_bytes"; "scratch_bytes" ]

let member table key =
  match List.assoc_opt key table with
  | Some value -> value
  | None -> refuse "[[process]] has no key %s, which has no default" key

let text table key =
  match Otoml.get_string (member table key) with
  | text -> text
  | exception Otoml.Type_error _ -> refuse "[[process]] %s is not a string" key

let number table key =
  match Otoml.get_integer (member table key) with
  | number -> number
  | exception Otoml.Type_error _ -> refuse "[[process]] %s is not an integer" key

let size table key ~least =
  let bytes = number table key in
  if bytes < least || bytes >= size_end || bytes mod word_bytes <> 0 then
    refuse "[[process]] %s is not a whole number of %d-byte words from %d to %d bytes" key word_bytes least
      (size_end - word_bytes);
  bytes

let count table key ~least =
  let count = number table key in
  if count < least || count > max_count then
    refuse "[[process]] %s is not from %d to %d" key least max_count;
  count

(* The slots of a class that starts [start] processes: as many, or for a class
   whose processes are spawned the count it states. *)
let slots table ~start =
  if List.mem_assoc "slots" table then begin
    let slots = count table "slots" ~least:1 in
    if start > 0 && slots <> start then
      refuse
        "[[process]] slots is %d and start is %d: a class starts a process in every slot, or with start = 0 in none"
        slots start;
    slots
  end
  else if start = 0 then
    refuse "[[process]] has no key slots, which a class with start = 0 states"
  else start

let memory table : Image.process_memory =
  if not (List.mem_assoc "memory" table) then Normal
  else
    match text table "memory" with
    | "normal" -> Normal
    | "fast" -> Fast
    | _ -> refuse "[[process]] memory is not \"normal\" or \"fast\""

let letter c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
let digit c = c >= '0' && c <= '9'

let class_name table =
  let name = text table "name" in
  if name = "" || not (String.for_all (fun c -> letter c || digit c || c = '_' || c = '-') name) then
    refuse "[[process]] name is not letters, digits, _ and - alone";
  name

let identifier word =
  word <> "" && letter word.[0]
  && String.for_all (fun c -> letter c || digit c || c = '_' || c = '\'') word

let entry table =
  let written = text table "entry" in
  let words = String.split_on_char '.' written in
  if not (List.for_all identifier words) then
    refuse "[[process]] entry is not the name of a function";
  match List.rev words with
  | name :: qualifiers -> { Ast.qualifiers = List.rev qualifiers; name }
  | [] -> refuse "[[process]] entry is empty"

let process table =
  List.iter
    (fun (key, _) ->
      if not (List.mem key table_keys) then
        refuse "[[process]] %s: this smlmc does not take the key" (shown key))
    table;
  let start = count table "start" ~least:0 in
  { name = class_name table;
    entry = entry table;
    start;
    slots = slots table ~start;
    memory = memory table;
    stack_bytes = size table "stack_bytes" ~least:word_bytes;
    heap_space_bytes = size table "heap_space_bytes" ~least:word_bytes;
    scratch_bytes = size table "scratch_bytes" ~least:0 }

(* The classes of [tables]; a refusal of one of several says which. *)
let processes tables =
  let several = List.length tables in
  let classes =
    List.mapi
      (fun index table ->
        match process table with
        | made -> made
        | exception Refused reason when several > 1 ->
          refuse "%s, in table %d of %d" reason (index + 1) several)
      tables
  in
  let rec distinct = function
    | [] -> ()
    | { name; _ } :: rest ->
      if List.exists (fun other -> String.equal other.name name) rest then
        refuse "[[process]] name: two classes are named %s" name;
      distinct rest
  in
  distinct classes;
  classes

let judged toml =
  let members = Otoml.get_table toml in
  List.iter
    (fun (key, _) ->
      if key <> "process" then
        refuse "%s: this smlmc takes no table or key but [[process]]" (shown key))
    members;
  match List.map (fun (_, tables) -> Otoml.get_array Otoml.get_table tables) members with
  | [ (_ :: _ as tables) ] -> processes tables
  | [] | [ [] ] | _ :: _ :: _ -> refuse "the manifest has no [[process]] table"
  | exception Otoml.Type_error _ -> refuse "process is not a [[process]] table"

(* The tree of [text].  Otoml raises Failure for some malformed texts, such
   as a string of three quotes left open and a table that a dotted key has
   already made, beside its own exceptions. *)
let parsed text =
  match Otoml.Parser.from_string text with
  | toml -> toml
  | exception Otoml.Parse_error (_, message) -> refuse "not TOML: %s" (shown message)
  | exception (Otoml.Duplicate_key message | Otoml.Type_error message | Failure message) ->
    refuse "not TOML: %s" (shown message)

let read text =
  match judged (parsed text) with
  | manifest -> Ok manifest
  | exception Refused message -> Error message
