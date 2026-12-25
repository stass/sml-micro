(* Project_places: see project_places.mli. *)

let number = Option.value ~default:0

let need (manifest : Manifest.t) ~name_of (need : Container.need) =
  let line = number (Device_table.line manifest.devices need.name) in
  let asked = Option.fold ~none:"-" ~some:(fun (r : Container.request) -> r.device) need.request in
  Printf.sprintf "need %d %s %s %s\n" line (name_of need) need.name asked

let process_class (stated : Manifest.process_class) (built : Container.process_class) =
  let size key bytes =
    Printf.sprintf "size %d %d %s\n" (number (Toml_table.line_of_key stated.table key)) bytes key
  in
  String.concat ""
    [ Printf.sprintf "class %d %d %s\n" (number (Toml_table.line stated.table)) built.slots
        stated.name;
      size "stack_bytes" built.stack_bytes;
      size "heap_space_bytes" built.heap_space_bytes;
      size "scratch_bytes" built.scratch_bytes;
      Option.fold ~none:""
        ~some:(fun (mailbox : Container.mailbox) -> size "mailbox_bytes" mailbox.bytes)
        built.mailbox ]

let text (manifest : Manifest.t) ~name_of classes =
  let needs = List.concat_map (fun (built : Container.process_class) -> built.needs) classes in
  String.concat "" (List.map (need manifest ~name_of) needs)
  ^ String.concat "" (List.map2 process_class manifest.classes classes)
