(* The seeded fault of the root-map table, for the end-to-end check: an image smlmc
   built, with the first two entries of its root-map table swapped and its
   CRC made right again, so that the one thing wrong with it is the order
   of the keys, which admission must refuse.

     root_map_fault.exe IMAGE FAULTED

   writes FAULTED and prints the line smlm-verify must print for it: the
   rule that keys ascend, at entry 1, the first whose key is not above
   the one before it.  An image whose table has fewer than two entries has
   no order to break: the tool writes nothing and exits 3.  Every offset
   and size is read from the generated Image module and the image's own
   header and directory, so the tool assumes no layout of its own. *)

let fail what =
  prerr_endline ("root_map_fault: " ^ what);
  exit 2

(* [field] of the structure at [base], least significant byte first. *)
let get image ~base (field : Image.field) =
  if base + field.offset + field.size > Bytes.length image then fail "the image is cut short";
  let value = ref 0 in
  for i = field.size - 1 downto 0 do
    value := (!value lsl 8) lor Bytes.get_uint8 image (base + field.offset + i)
  done;
  !value

let put image ~base (field : Image.field) value =
  for i = 0 to field.size - 1 do
    Bytes.set_uint8 image (base + field.offset + i) ((value lsr (8 * i)) land 0xFF)
  done

(* The offset and size of the root-map section, from the directory. *)
let root_map_section image =
  let directory = get image ~base:0 Image.header_directory_offset in
  let count = get image ~base:0 Image.header_section_count in
  let kind = (Image.section_kind_info Root_maps).id in
  let record index = directory + (index * Image.directory_record_size) in
  match
    List.find_opt
      (fun index -> get image ~base:(record index) Image.directory_record_kind = kind)
      (List.init count Fun.id)
  with
  | Some index ->
      ( get image ~base:(record index) Image.directory_record_offset,
        get image ~base:(record index) Image.directory_record_bytes )
  | None -> fail "the image has no root-map section"

let () =
  match Sys.argv with
  | [| _; source; faulted |] ->
      let image = Bytes.of_string (In_channel.with_open_bin source In_channel.input_all) in
      let start, bytes = root_map_section image in
      let entry = Image.root_map_entry_bytes in
      if bytes < 2 * entry then exit 3;
      if start + bytes > Bytes.length image then fail "the root-map section runs past the image";
      let first = Bytes.sub image start entry in
      Bytes.blit image (start + entry) image start entry;
      Bytes.blit first 0 image (start + entry) entry;
      put image ~base:0 Image.header_crc32 0;
      put image ~base:0 Image.header_crc32 (Container.crc32 (Bytes.to_string image));
      Out_channel.with_open_bin faulted (fun channel -> Out_channel.output_bytes channel image);
      Printf.printf "refused: %s, map entry 1\n"
        (Image.root_map_rule_info Map_keys_not_ascending).name
  | _ -> fail "usage: root_map_fault.exe IMAGE FAULTED"
