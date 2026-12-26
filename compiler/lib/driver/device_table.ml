(* Device_table: see device_table.mli. *)

open Toml_table

(* The top level of the file. *)
type t = Toml_table.t

(* A device that an entry takes: the field that has it, its kind, and the name
   and the [[process]] table of the class. *)
type taken = {
  field : string;
  kind : Device_kind.t;
  process_class : string;
  process : Toml_table.t;
}

let key = "devices"
let header = "[devices]"

(* The table, where the file has one. *)
let table_of top =
  if not (states top key) then None
  else
    match table top key ~header with
    | Some _ as table -> table
    | None -> refuse_key top key " is not a %s table" header

let of_top top =
  let (_ : Toml_table.t option) = table_of top in
  top

(* {1 What a refusal says to write} *)

let listed = function
  | [] -> ""
  | [ item ] -> item
  | items ->
    let before = List.filteri (fun at _ -> at < List.length items - 1) items in
    let last = List.nth items (List.length items - 1) in
    String.concat ", " before ^ " and " ^ last

(* A field as a key of TOML.  A name of letters with a prime, or one of symbols,
   stands in quotes there. *)
let spelled_key field =
  let is_bare = function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true
    | _ -> false
  in
  if String.for_all is_bare field then field
  else "\"" ^ String.concat "\\\\" (String.split_on_char '\\' field) ^ "\""

(* What a line shows for a parameter: a number that it admits, or the
   parameter's own name in capitals, in whose place one of its words goes. *)
let shown_value ({ parameter; values; _ } : Device_kind.parameter) =
  match values with
  | Flag -> "false"
  | Integers { least; _ } -> string_of_int least
  | Words _ | Bytes _ -> Printf.sprintf "\"%s\"" (String.uppercase_ascii parameter)

let choice ({ parameter; values; _ } : Device_kind.parameter) =
  match values with
  | Flag | Integers _ | Bytes _ -> ""
  | Words words ->
    Printf.sprintf ", and %s is one of the words %s"
      (String.uppercase_ascii parameter)
      (listed words)

let is_required ({ default; _ } : Device_kind.parameter) = default = None

(* The line of a device, with each parameter that has no default. *)
let line { field; kind; _ } =
  let required = List.filter is_required kind.parameters in
  let stated (parameter : Device_kind.parameter) =
    Printf.sprintf ", %s = %s" parameter.parameter (shown_value parameter)
  in
  let device =
    match required with
    | [] -> "\"NAME\""
    | _ :: _ ->
      Printf.sprintf "{ %s = \"NAME\"%s }" Kind.name_key
        (String.concat "" (List.map stated required))
  in
  Printf.sprintf
    "%s = %s, where NAME is the name that the board prints beside it, such as \
     D7 or I2C0%s"
    (spelled_key field) device
    (String.concat "" (List.map choice required))

(* {1 One line} *)

(* A name that the request of an image can hold. *)
let is_name name =
  let is_name_byte c =
    Char.code c >= Image.least_name_byte
    && Char.code c <= Image.greatest_name_byte
  in
  name <> ""
  && String.length name <= Image.greatest_device_name
  && String.for_all is_name_byte name

let name_at table key taken =
  match text_or_none table key with
  | None ->
    refuse_key table key " is not the name of a device: write %s" (line taken)
  | Some name when is_name name -> name
  | Some name ->
    refuse_key table key
      ": \"%s\" is no name that a board prints, which has 1 to %d letters, \
       digits and marks of ASCII and no blank: write %s"
      (shown name) Image.greatest_device_name (line taken)

(* Refuses the first parameter that has neither a default nor, as [is_stated]
   says of its name, a value in the line of the device. *)
let refuse_unstated table ({ field; kind; _ } as taken) ~is_stated =
  let is_missing (parameter : Device_kind.parameter) =
    is_required parameter && not (is_stated parameter.parameter)
  in
  Option.iter
    (fun ({ parameter; _ } : Device_kind.parameter) ->
      refuse_key table field
        " states no %s, a parameter without a default of %s: write %s" parameter
        kind.name (line taken))
    (List.find_opt is_missing kind.parameters)

let refuse_unknown stated (kind : Device_kind.t) =
  let name ({ parameter; _ } : Device_kind.parameter) = parameter in
  let known =
    (Kind.name_key :: List.map name kind.parameters) @ [ Kind.end_key ]
  in
  List.iter
    (fun key ->
      if not (List.mem key known) then
        refuse_key stated key ": the line of a %s has no such key, only %s"
          kind.name (listed known))
    (keys stated)

(* The number of what the device does when the app ends, which counts from 1:
   what its line states or, where that states nothing, the kind's default. *)
let end_policy stated ({ ends; default_end; name; _ } : Device_kind.t) =
  let numbered word =
    Option.map succ (List.find_index (String.equal word) ends)
  in
  match stated with
  | Some stated when states stated Kind.end_key -> (
    match Option.bind (text_or_none stated Kind.end_key) numbered with
    | Some number -> number
    | None ->
      refuse_key stated Kind.end_key
        " is not what a %s can do when the app ends: write one of %s" name
        (String.concat ", " (List.map (Printf.sprintf "\"%s\"") ends)))
  | Some _ | None -> Option.get (numbered default_end)

(* What the line of a device asks for: the name alone, or a table. *)
let request table ({ field; kind; _ } as taken) : Container.request =
  let device, stated =
    match Toml_table.table table field ~header:(header ^ " " ^ shown field) with
    | None ->
      let device = name_at table field taken in
      refuse_unstated table taken ~is_stated:(fun _ -> false);
      (device, None)
    | Some stated ->
      refuse_unknown stated kind;
      if not (states stated Kind.name_key) then
        refuse stated "has no key %s, the name of the device: write %s"
          Kind.name_key (line taken);
      let device = name_at stated Kind.name_key taken in
      refuse_unstated table taken ~is_stated:(states stated);
      (device, Some stated)
  in
  (* A parameter without a value has a default: [refuse_unstated] saw to it. *)
  let value ({ parameter; values; default } : Device_kind.parameter) =
    match stated with
    | Some stated when states stated parameter ->
      Kind.value_at stated parameter values
    | Some _ | None -> Option.get default
  in
  let values = List.map value kind.parameters in
  { device; values; end_policy = end_policy stated kind }

(* {1 The table} *)

(* Applies [judge] to each item and those before it, the nearest first. *)
let each_with_earlier judge items =
  let judged earlier item =
    judge earlier item;
    item :: earlier
  in
  let (_ : _ list) = List.fold_left judged [] items in
  ()

let refuse_shared_field =
  each_with_earlier (fun earlier { field; process; process_class; _ } ->
      let has_field other = String.equal other.field field in
      Option.iter
        (fun other ->
          refuse process
            "the entries of the classes %s and %s both take a device %s: each \
             class needs an entry of its own, whose field has a name of its \
             own, so that each has a line in %s"
            other.process_class process_class field header)
        (List.find_opt has_field earlier))

let refuse_untaken table taken =
  let is_taken key =
    List.exists (fun { field; _ } -> String.equal field key) taken
  in
  let told { field; kind; _ } = Printf.sprintf "%s (%s)" field kind.name in
  List.iter
    (fun key ->
      if not (is_taken key) then
        if taken = [] then
          refuse_key table key
            ": no entry of the program takes a device: remove the line"
        else
          refuse_key table key
            ": no entry of the program takes a device of this name, only %s"
            (listed (List.map told taken)))
    (keys table)

let refuse_unnamed table ({ field; _ } as taken) =
  if not (states table field) then
    refuse table "has no line for %s, which the program takes: add %s" field
      (line taken)

(* The values of the parameters that make the kind's identity. *)
let identity (kind : Device_kind.t) (request : Container.request) =
  let is_of_it ({ parameter; _ } : Device_kind.parameter) =
    List.mem parameter kind.identity
  in
  List.filter
    (fun (parameter, _) -> is_of_it parameter)
    (List.combine kind.parameters request.values)
  |> List.map snd

(* A name, the kind it is used as and the identity tell one device of the board
   from another. *)
let refuse_repeated table =
  each_with_earlier
    (fun earlier ({ field; kind; _ }, (request : Container.request)) ->
      let is_same (other, (asked : Container.request)) =
        String.equal asked.device request.device
        && String.equal other.kind.name kind.name
        && identity kind asked = identity kind request
      in
      let others = List.map (fun name -> "another " ^ name) kind.identity in
      Option.iter
        (fun (other, _) ->
          refuse_key table field
            ": %s has the device \"%s\" already: write %s for one of the two"
            other.field request.device
            (String.concat " or " ("another name" :: others)))
        (List.find_opt is_same earlier))

(* The devices that [classes] take. *)
let taken_by classes ~kinds =
  List.concat
    (List.map
       (fun (process_class, process, devices) ->
         List.map
           (fun ({ field; kind } : Process_entry.device) ->
             { field; kind = Device_kind.named kinds kind; process_class; process })
           devices)
       classes)

(* A line has no way to state a string of bytes, and no default stands for one.
   So no device that is asked for has a parameter of that form. *)
let refuse_string { field; kind; process_class; process } =
  Option.iter
    (fun ({ parameter; _ } : Device_kind.parameter) ->
      refuse process
        "the entry of the class %s takes a device %s of the kind %s, whose parameter \
         %s is a string of bytes, which no line of %s can state"
        process_class field kind.name parameter header)
    (List.find_opt Device_kind.is_string kind.parameters)

(* The lines are judged in the file's order, so that of two that name one device
   the later is refused. *)
let requests_of table taken =
  refuse_untaken table taken;
  List.iter (refuse_unnamed table) taken;
  let asked =
    List.map
      (fun key ->
        let device =
          List.find (fun { field; _ } -> String.equal field key) taken
        in
        (device, request table device))
      (keys table)
  in
  refuse_repeated table asked;
  List.map (fun ({ field; _ }, request) -> (field, request)) asked

let requests top ~kinds classes =
  judged (fun () ->
      let taken = taken_by classes ~kinds in
      List.iter refuse_string taken;
      refuse_shared_field taken;
      match (table_of top, taken) with
      | Some table, _ -> requests_of table taken
      | None, [] -> []
      | None, ({ process; process_class; field; _ } as first) :: _ ->
        let table = absent top ~header in
        refuse process "the entry of the class %s takes a device %s, and %s: %s"
          process_class field (without table field) (adding table (line first)))

let line top field =
  Option.bind (table_of top) (fun table -> Toml_table.line_of_key table field)
