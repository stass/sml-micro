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

(* [value] written least significant byte first into [field] of the
   structure that starts at [base] in [image]. *)
let put image ~base (field : Image.field) value =
  if value < 0 || value >= 1 lsl (8 * field.size) then
    invalid_arg
      (Printf.sprintf "Container.write: %d does not fit a %d-byte field" value
         field.size);
  for i = 0 to field.size - 1 do
    Bytes.set_uint8 image
      (base + field.offset + i)
      ((value lsr (8 * i)) land 0xFF)
  done

type process_class = {
  entry : int;
  start : int;
  slots : int;
  memory : Image.process_memory;
  stack_bytes : int;
  heap_space_bytes : int;
  scratch_bytes : int;
}

(* The table of process classes, one entry after another. *)
let class_table classes =
  let table = Bytes.make (List.length classes * Image.process_class_size) '\000' in
  List.iteri
    (fun index { entry; start; slots; memory; stack_bytes; heap_space_bytes; scratch_bytes } ->
      let put = put table ~base:(index * Image.process_class_size) in
      put Image.process_class_entry entry;
      put Image.process_class_stack_bytes stack_bytes;
      put Image.process_class_heap_space_bytes heap_space_bytes;
      put Image.process_class_scratch_bytes scratch_bytes;
      put Image.process_class_start start;
      put Image.process_class_slots slots;
      put Image.process_class_memory (Image.process_memory_info memory).id)
    classes;
  Bytes.to_string table

(* The bytes of the section of [kind], or [None] for an optional kind,
   which the image leaves out.  Every other required kind is an empty
   table, no bytes: each table's count is its size divided by its
   entry's. *)
let contents (sections : Code_sections.t) (shapes : Shape_section.t) constants classes
    (kind : Image.section_kind) =
  match kind with
  | Code -> Some sections.code_section
  | Functions -> Some sections.function_table
  | Shapes -> Some (shapes :> string)
  | Root_maps -> Some sections.root_map_table
  | Constants -> Some constants
  | Imports_quotas_and_process_classes -> Some (class_table classes)
  | Message_schemas
  | Debug_metadata ->
    if (Image.section_kind_info kind).optional then None else Some ""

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

let write sections shapes ~constants ~classes =
  let present =
    List.filter_map
      (fun kind ->
        Option.map (fun bytes -> (kind, bytes)) (contents sections shapes constants classes kind))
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
