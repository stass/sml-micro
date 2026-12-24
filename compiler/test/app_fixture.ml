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

let app ~step_bound (manifest : Manifest.t) text =
  let program = or_fail Parse.describe (Parse.program ~path:"p.sml" text) in
  let closed =
    or_fail Type_error.describe
      (Infer.app ~basis:(Basis.declarations ()) ~kinds:kinds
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

let no_devices =
  let text =
    "[app]\nmax_message_bytes = 48\n[[process]]\nname = \"p\"\nentry = \"main\"\nstart = 1\n\
     stack_bytes = 4\nheap_space_bytes = 4\nscratch_bytes = 0\non_fault = \"stop\"\n"
  in
  match Manifest.read ~path:"p.toml" text with
  | Ok { devices; _ } -> devices
  | Error reason -> failwith reason
