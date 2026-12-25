(* The app of a source text and its process classes, as the evaluator runs it
   (App_run): the program parsed, typed with the services of its classes and
   its matches checked.  The check of its messages is a build's (Driver). *)

let or_fail describe = function Ok answer -> answer | Error error -> failwith (describe error)

let entry_of (closed : Infer.closed) ({ name; entry; _ } : Manifest.process_class) =
  match Process_entry.find closed.environment closed.typed entry with
  | Ok entry -> entry
  | Error (Unbound | Not_function | Polymorphic _) ->
      failwith ("the entry of class " ^ name ^ " starts no process")

let probe =
  "structure = \"Probe\"\n\
   [kind.device]\n\
   ends = [\"off\"]\n\
   default_end = \"off\"\n\
   [kind.device.operations]\n\
   read = { form = \"call\", arguments = [\"u8\", \"bool\"], results = [\"i8\"], price = 2, \
   errors = { Lost = [\"u8\"], Busy = [] } }\n\
   wide = { form = \"call\", arguments = [\"u64\"], results = [\"u64\"], price = 1 }\n\
   ready = { form = \"call\", results = [\"bool\", \"u16\"], price = 0 }\n\
   drop = { form = \"call\", price = 0 }\n\
   part = { form = \"take_prefix\", price = 1, errors = { Lost = [\"u32\"] } }\n\
   send = { form = \"fill\", arguments = [\"u8\"], price = 1, errors = { Busy = [] } }\n\
   stringEqual = { form = \"call\", price = 0 }\n\
   take = { form = \"take\", price = 1, errors = { Empty = [] } }\n"

let kinds =
  match Kinds.with_product [ ("probe.toml", probe) ] with
  | Ok kinds -> kinds
  | Error reason -> failwith reason

let service_of ({ name; entry; start; _ } : Manifest.process_class) : Infer.service option =
  if start = 1 then Some { class_name = name; entry } else None

let app ?(kinds = kinds) ~step_bound (manifest : Manifest.t) text =
  let program = or_fail Parse.describe (Parse.program ~path:"p.sml" text) in
  let closed =
    or_fail Type_error.describe
      (Infer.app ~basis:(Basis.declarations ()) ~kinds
         ~services:(List.filter_map service_of manifest.classes)
         program)
  in
  let closed =
    or_fail
      (fun errors -> String.concat "\n" (List.map Match_check.describe errors))
      (Match_check.closed closed)
    |> Match_check.closed_program
  in
  let class_of (stated : Manifest.process_class) : App_run.process_class =
    {
      name = stated.name;
      entry = entry_of closed stated;
      start = stated.start;
      slots = stated.slots;
      registrations = Option.value stated.registrations ~default:0;
    }
  in
  or_fail Eval.describe_stop
    (App_run.app closed.typed
       (List.map class_of manifest.classes)
       ~number:0 ~message_limit:manifest.max_message_bytes ~tick_hz:1000 ~step_bound)

let manifest text =
  match Manifest.read ~path:"p.toml" text with
  | Ok manifest -> manifest
  | Error text -> failwith text

let process_class lines = List.hd (manifest ("[[process]]\n" ^ lines)).classes
let no_devices = (manifest "").devices
let no_table = (manifest "").app

let slots_text addresses =
  String.concat ", " (List.map (fun ({ slot; _ } : Value.address) -> string_of_int slot) addresses)

let ending_text : App_run.ending -> string = function
  | Quiet { waiting = [] } -> "quiet"
  | Quiet { waiting } -> "quiet, waiting: " ^ slots_text waiting
  | Sleeps { waiting; wake } -> Printf.sprintf "until %d, waiting: %s" wake (slots_text waiting)
  | Schedule_ended { ready; due = [] } -> "ready: " ^ slots_text ready
  | Schedule_ended { ready; due } ->
      Printf.sprintf "ready: %s; due: %s" (slots_text ready)
        (String.concat ", "
           (List.map (fun ({ token; _ } : App_run.timer) -> string_of_int token) due))
  | Misfit { choice; misfit } ->
      Printf.sprintf "choice %d: %s" choice
        (match misfit with
        | No_process -> "no process"
        | Waits -> "waits"
        | Not_a_send -> "not a send"
        | Not_a_resource_fault -> "not a resource fault"
        | Not_due -> "not due"
        | Not_watched -> "not watched"
        | Not_a_call -> "not a call"
        | Already_lent -> "already lent"
        | Not_an_opening -> "not an opening"
        | Not_a_reading -> "not a reading")
  | Evaluation_stopped { process; stopped } ->
      Printf.sprintf "%s: %s" (slots_text [ process ]) (Eval.describe_stop stopped)

let text_of ({ events; ending } : App_run.run) =
  List.map App_run.describe_event events @ [ ending_text ending ]
