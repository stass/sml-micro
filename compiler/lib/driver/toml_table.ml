(* Toml_table: see toml_table.mli.  Otoml parses the text. *)

(* OCaml reads the digits of another base as a pattern of bits, so a great
   number would be a negative one: an integer without a sign has none. *)
module Number = struct
  include Otoml.Base.OCamlNumber

  let int_of_string text =
    let number = int_of_string text in
    if number < 0 && not (String.starts_with ~prefix:"-" text) then
      failwith "an integer is too great";
    number
end

module Otoml = struct
  include Otoml.Base.Make (Number) (Otoml.Base.StringDate)
end

(* Otoml's work grows with the square of a hostile text: it compares each key
   with the ones before it and walks a dotted header for each key under it.
   The bound keeps one parse below a second, at many times the size of a
   file that a person writes. *)
let max_bytes = 8192

(* The way from the top level to a value. *)
type step = Key of string | Item of int

(* [at] is the way to the table; [header] is empty for the top level alone. *)
type t = { header : string; at : step list; members : (string * Otoml.t) list }

exception Refused of { at : step list; reason : string }

let refuse_at at format =
  Printf.ksprintf (fun reason -> raise (Refused { at; reason })) format

(* Untrusted text as a diagnostic shows it. *)
let shown text = Source_text.escaped_path (Source_text.path text)

let after_header table text =
  if table.header = "" then text else table.header ^ " " ^ text

let refuse table format =
  Printf.ksprintf
    (fun text -> refuse_at table.at "%s" (after_header table text))
    format

let refuse_key table key format =
  Printf.ksprintf
    (fun text ->
      let at = table.at @ [ Key key ] in
      refuse_at at "%s" (after_header table (shown key ^ text)))
    format

let keys table = List.map fst table.members
let states table key = List.mem_assoc key table.members

let takes_only table known ~file ~idle =
  List.iter
    (fun key ->
      if List.mem key idle then
        refuse_key table key
          ": nothing in this smlmc acts on the key, so it is refused";
      if not (List.mem key known) then
        refuse_key table key ": %s has no such key" file)
    (keys table)

let member table key =
  match List.assoc_opt key table.members with
  | Some value -> value
  | None -> refuse table "has no key %s, which has no default" key

let text table key =
  match Otoml.get_string (member table key) with
  | text -> text
  | exception Otoml.Type_error _ -> refuse_key table key " is not a string"

let number table key =
  match Otoml.get_integer (member table key) with
  | number -> number
  | exception Otoml.Type_error _ -> refuse_key table key " is not an integer"

let flag table key =
  match Otoml.get_boolean (member table key) with
  | flag -> flag
  | exception Otoml.Type_error _ -> refuse_key table key " is not true or false"

let between table key ~least ~most =
  let number = number table key in
  if number < least || number > most then
    refuse_key table key " is not from %d to %d" least most;
  number

let texts table key =
  let string value = Otoml.get_string value in
  match Otoml.get_array string (member table key) with
  | texts -> texts
  | exception Otoml.Type_error _ ->
    refuse_key table key " is not an array of strings"

let table parent key ~header =
  match Otoml.get_table (member parent key) with
  | members -> Some { header; at = parent.at @ [ Key key ]; members }
  | exception Otoml.Type_error _ -> None

let tables parent key ~header =
  match Otoml.get_array Otoml.get_table (member parent key) with
  | tables ->
    Some
      (List.mapi
         (fun index members ->
           { header; at = parent.at @ [ Key key; Item index ]; members })
         tables)
  | exception Otoml.Type_error _ -> None

(* The tree of [text].  Otoml raises Failure for some malformed texts, such
   as a string of three quotes left open and a table that a dotted key has
   already made, beside its own exceptions. *)
let parsed text =
  match Otoml.Parser.from_string text with
  | toml -> toml
  | exception Otoml.Parse_error (_, message) ->
    refuse_at [] "not TOML: %s" (shown message)
  | exception
      ( Otoml.Duplicate_key message
      | Otoml.Type_error message
      | Failure message ) ->
    refuse_at [] "not TOML: %s" (shown message)

let rec holds toml = function
  | [] -> true
  | step :: steps -> (
    let next =
      match step with
      | Key key -> List.assoc_opt key (Otoml.get_table toml)
      | Item index -> List.nth_opt (Otoml.get_array Fun.id toml) index
    in
    match next with
    | Some value -> holds value steps
    | None -> false
    | exception Otoml.Type_error _ -> false)

(* The most parses that the search for a line may take: enough to halve the
   lines of any text and to pass a value of a few lines.  They bound the
   wait on a hostile text, each at most the parse of the whole. *)
let max_line_parses = 14

(* The line of [text] on which the value at [at] is first complete.  Otoml's
   tree has no positions, so ever shorter openings of the text are parsed
   again, which no second reading of the syntax can disagree with.  [None]
   where the search takes more than [max_line_parses]. *)
let line_of text at =
  let lines = Array.of_list (String.split_on_char '\n' text) in
  let opening count =
    String.concat "\n" (Array.to_list (Array.sub lines 0 count)) ^ "\n"
  in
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
          match holds (parsed (opening count)) at with
          | true -> search ~absent ~present:count ~parses:(parses - 1)
          | false -> search ~absent:middle ~present ~parses:(parses - 1)
          | exception Refused _ -> ask (count - 1) ~parses:(parses - 1)
      in
      ask middle ~parses
  in
  search ~absent:0 ~present:(Array.length lines) ~parses:max_line_parses

let read judge text =
  let judged () =
    judge { header = ""; at = []; members = Otoml.get_table (parsed text) }
  in
  match judged () with
  | judged -> Ok judged
  | exception Refused { at = []; reason } -> Error reason
  | exception Refused { at; reason } -> (
    match line_of text at with
    | Some line -> Error (Printf.sprintf "line %d: %s" line reason)
    | None -> Error reason)
