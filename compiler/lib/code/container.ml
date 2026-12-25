(* The writer of an image's container.

   The image is laid out in one pass: the header, the directory and then
   each section at the next aligned offset, so the sections ascend, are
   disjoint, start past the directory and are padded with the zero bytes
   the image starts as; the image ends at the end of its last section
   rounded up to the alignment.  The header and the records are written
   into that zeroed image field by field, each where spec/image places it,
   and the CRC last, over the image with its CRC field still zero. *)

(* The IEEE reflected CRC-32: polynomial 0xEDB88320, initial value and
   final mask all ones, one bit at a time. *)
let crc32_of_bytes bytes =
  let step crc =
    if crc land 1 = 1 then (crc lsr 1) lxor 0xEDB88320 else crc lsr 1
  in
  let add crc char =
    let crc = ref (crc lxor Char.code char) in
    for _ = 1 to 8 do
      crc := step !crc
    done;
    !crc
  in
  Bytes.fold_left add 0xFFFFFFFF bytes lxor 0xFFFFFFFF

let crc32 text = crc32_of_bytes (Bytes.of_string text)

let put image ~base field value =
  Image_word.put image ~writer:"Container.write" ~base field value

type mailbox = { descriptor : int; bytes : int; registrations : int }

type restart = {
  on_fault : Image.fault_policy;
  on_exit : Image.exit_policy;
  limit : int;
  window_ms : int;
}

type request = { device : string; values : int list; end_policy : int }
type need = { kind : string; name : string; request : request option }

type process_class = {
  entry : int;
  start : int;
  slots : int;
  memory : Image.process_memory;
  stack_bytes : int;
  heap_space_bytes : int;
  scratch_bytes : int;
  mailbox : mailbox option;
  restart : restart option;
  needs : need list;
}

(* A request as its bytes: the header, the values and the name. *)
let request_text { device; values; end_policy } =
  if
    String.length device = 0
    || String.length device > Image.greatest_device_name
    || not
         (String.for_all
            (fun c -> Char.code c >= Image.least_name_byte && Char.code c <= Image.greatest_name_byte)
            device)
  then invalid_arg "Container: a request for a name that no board can print";
  let head = Bytes.make Image.device_request_size '\000' in
  put head ~base:0 Image.device_request_value_count (List.length values);
  put head ~base:0 Image.device_request_end_policy end_policy;
  put head ~base:0 Image.device_request_name_bytes (String.length device);
  let value number =
    let bytes = Bytes.make Image.request_value_size '\000' in
    put bytes ~base:0 Image.request_value_low (number land 0xffff_ffff);
    put bytes ~base:0 Image.request_value_high ((number asr 32) land 0xffff_ffff);
    Bytes.to_string bytes
  in
  Bytes.to_string head ^ String.concat "" (List.map value values) ^ device

(* The quota section: the message limit and the count of restarts, then the
   table of process classes, the table of restarts and the table of the needs of
   the classes, each one entry after another, then the names of the needs, and
   last their requests. *)
let quota_section ~message_limit classes =
  let restarts =
    List.concat
      (List.mapi
         (fun index { restart; _ } ->
           Option.to_list (Option.map (fun restart -> (index, restart)) restart))
         classes)
  in
  let restarts_at = Image.app_quota_size + (List.length classes * Image.process_class_size) in
  let needs = List.concat_map (fun { needs; _ } -> needs) classes in
  let needs_at = restarts_at + (List.length restarts * Image.class_restart_size) in
  let names_at = needs_at + (List.length needs * Image.process_need_size) in
  let names = String.concat "" (List.map (fun { name; _ } -> name) needs) in
  let request_of { request; _ } = Option.fold ~none:"" ~some:request_text request in
  let requests = List.map request_of needs in
  let requests_at = names_at + String.length names in
  let asked = String.concat "" requests in
  let section = Bytes.make (requests_at + String.length asked) '\000' in
  put section ~base:0 Image.app_quota_max_message_bytes message_limit;
  put section ~base:0 Image.app_quota_restart_count (List.length restarts);
  List.iteri
    (fun index { entry; start; slots; memory; stack_bytes; heap_space_bytes; scratch_bytes; mailbox;
           restart = _; needs } ->
      let put = put section ~base:(Image.app_quota_size + (index * Image.process_class_size)) in
      put Image.process_class_entry entry;
      put Image.process_class_stack_bytes stack_bytes;
      put Image.process_class_heap_space_bytes heap_space_bytes;
      put Image.process_class_scratch_bytes scratch_bytes;
      put Image.process_class_start start;
      put Image.process_class_slots slots;
      put Image.process_class_needs (List.length needs);
      put Image.process_class_memory (Image.process_memory_info memory).id;
      Option.iter
        (fun { descriptor; bytes; registrations } ->
          put Image.process_class_mailbox (descriptor + 1);
          put Image.process_class_mailbox_bytes bytes;
          put Image.process_class_registrations registrations)
        mailbox)
    classes;
  List.iteri
    (fun index (class_index, { on_fault; on_exit; limit; window_ms }) ->
      let put = put section ~base:(restarts_at + (index * Image.class_restart_size)) in
      put Image.class_restart_class class_index;
      put Image.class_restart_on_fault (Image.fault_policy_info on_fault).id;
      put Image.class_restart_on_exit (Image.exit_policy_info on_exit).id;
      put Image.class_restart_restart_limit limit;
      put Image.class_restart_restart_window_ms window_ms)
    restarts;
  Bytes.blit_string names 0 section names_at (String.length names);
  Bytes.blit_string asked 0 section requests_at (String.length asked);
  let ends texts =
    snd
      (List.fold_left_map
         (fun at text ->
           let text_end = at + String.length text in
           (text_end, text_end))
         0 texts)
  in
  let name_ends = ends (List.map (fun { name; _ } -> name) needs) in
  List.iteri
    (fun index ({ kind; name = _; request = _ }, (name_end, request_end)) ->
      let base = needs_at + (index * Image.process_need_size) in
      Bytes.blit_string kind 0 section (base + Image.process_need_kind.offset)
        Image.process_need_kind.size;
      put section ~base Image.process_need_name_end name_end;
      put section ~base Image.process_need_request_end request_end)
    (List.combine needs (List.combine name_ends (ends requests)));
  Bytes.to_string section

(* The bytes of the section of [kind], or [None] for the optional kind,
   which the image leaves out. *)
let contents ~debug (sections : Code_sections.t) (shapes : Shape_section.t) (schemas : Schema_section.t)
    constants ~message_limit classes
    (kind : Image.section_kind) =
  match kind with
  | Code -> Some sections.code_section
  | Functions -> Some sections.function_table
  | Shapes -> Some (shapes :> string)
  | Root_maps -> Some sections.root_map_table
  | Constants -> Some constants
  | Needs_quotas_and_process_classes -> Some (quota_section ~message_limit classes)
  | Message_schemas -> Some (schemas :> string)
  | Debug_metadata -> debug

let aligned offset =
  (offset + Image.alignment - 1) / Image.alignment * Image.alignment

(* Each present section with the offset it starts at, and the end of the
   last one. *)
let placed present ~after =
  List.fold_left_map
    (fun at (kind, bytes) ->
      let start = aligned at in
      (start + String.length bytes, (kind, start, bytes)))
    after present

let header image ~total ~count ~classes =
  let put = put image ~base:0 in
  put Image.header_magic Image.magic;
  put Image.header_major Image.major_version;
  put Image.header_minor Image.minor_version;
  put Image.header_header_bytes Image.header_size;
  put Image.header_total_bytes total;
  put Image.header_required_features 0;
  put Image.header_directory_offset Image.header_size;
  put Image.header_section_count count;
  put Image.header_cost_profile Image.cost_profile;
  put Image.header_process_class_count classes;
  put Image.header_import_abi Image.import_abi

(* The directory record of the section at [index], and the section's
   bytes copied to where the record says. *)
let section image index (kind, start, bytes) =
  let base = Image.header_size + (index * Image.directory_record_size) in
  let put = put image ~base in
  put Image.directory_record_kind (Image.section_kind_info kind).id;
  put Image.directory_record_flags 0;
  put Image.directory_record_offset start;
  put Image.directory_record_bytes (String.length bytes);
  Bytes.blit_string bytes 0 image start (String.length bytes)

let write ?debug sections shapes ~schemas ~constants ~message_limit ~classes =
  let present =
    List.filter_map
      (fun kind ->
        Option.map
          (fun bytes -> (kind, bytes))
          (contents ~debug sections shapes schemas constants ~message_limit classes kind))
      Image.section_kind_list
  in
  let count = List.length present in
  let directory_end =
    Image.header_size + (count * Image.directory_record_size)
  in
  let last_end, records = placed present ~after:directory_end in
  let total = aligned last_end in
  let image = Bytes.make total '\000' in
  header image ~total ~count ~classes:(List.length classes);
  List.iteri (section image) records;
  put image ~base:0 Image.header_crc32 (crc32_of_bytes image);
  Bytes.to_string image
