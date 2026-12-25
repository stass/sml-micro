(* Project_listing: see project_listing.mli. *)

(* A line of the table [table]: the key, its value as the format spells it, and
   where the value is from. *)
let line table key value =
  Printf.sprintf "%-32s # %s\n" (key ^ " = " ^ value)
    (if Toml_table.states table key then "stated" else "default")

let number table key value = line table key (string_of_int value)
let word table key value = line table key ("\"" ^ value ^ "\"")
let unused key reason = Printf.sprintf "# %s: none, since %s\n" key reason

let memory : Image.process_memory -> string = function Normal -> "normal" | Fast -> "fast"

let on_fault : Image.fault_policy -> string = function
  | Fault_policy_stop -> "stop"
  | Fault_policy_restart -> "restart"
  | Fault_policy_restart_app -> "restart-app"

let on_exit : Image.exit_policy -> string = function
  | Exit_policy_stop -> "stop"
  | Exit_policy_restart -> "restart"

let mailbox table : Container.mailbox option -> string list = function
  | Some { bytes; registrations; descriptor = _ } ->
      [ number table "mailbox_bytes" bytes; number table "registrations" registrations ]
  | None ->
      let reason = "no operation of the program uses a mailbox of the class" in
      [ unused "mailbox_bytes" reason; unused "registrations" reason ]

let ends table : Container.restart option -> string list = function
  | Some restart ->
      [ word table "on_fault" (on_fault restart.on_fault);
        word table "on_exit" (on_exit restart.on_exit);
        number table "restart_limit" restart.limit;
        number table "restart_window_ms" restart.window_ms ]
  | None ->
      [ word table "on_fault" (on_fault Fault_policy_stop);
        word table "on_exit" (on_exit Exit_policy_stop);
        unused "restart_limit, restart_window_ms" "the class never restarts" ]

let class_table (stated : Manifest.process_class) (built : Container.process_class) =
  let table = stated.table in
  String.concat ""
    ([ "\n[[process]]\n";
       word table "name" stated.name;
       word table "entry" (Process_entry.spelled stated.entry);
       number table "start" built.start;
       number table "slots" built.slots;
       word table "memory" (memory built.memory);
       number table "stack_bytes" built.stack_bytes;
       number table "heap_space_bytes" built.heap_space_bytes;
       number table "scratch_bytes" built.scratch_bytes ]
    @ mailbox table built.mailbox @ ends table built.restart)

let text (manifest : Manifest.t) classes =
  "project file\n[app]\n"
  ^ number manifest.app "max_message_bytes" manifest.max_message_bytes
  ^ String.concat "" (List.map2 class_table manifest.classes classes)
  ^ "\n"
