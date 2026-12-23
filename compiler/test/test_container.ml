(* Tests of the writer of an image's container (Container).

   Expected bytes are written here as the image format states the
   container (a 32-byte header, 12-byte records, little-endian fields,
   four-byte alignment), read back with String.get_int32_le and
   get_uint16_le, independently of the writer's field table.  The
   runtime's container reader reads every image the end-to-end test
   builds (compiler/test/end_to_end/run.rb, through smlm-verify).

   - The empty image is the empty container of spec/bytes/empty_image.hex,
     byte for byte.
   - An image with code: the header, the records in kind order, each
     section where its record says, the padding zero, the CRC that of the
     image with its field zero.
   - The largest sections Code_sections.write makes fit the container.
   - The CRC is the IEEE CRC-32 of its check value. *)

(* The shape section of a program with no shape: no bytes. *)
let no_shapes = Result.get_ok (Shape_section.write [])

let written functions =
  match Code_sections.write functions with
  | Ok sections -> sections
  | Error rule -> Alcotest.failf "refused: %s" (Image.form_rule_info rule).name

let units text =
  match Asm.assemble text with
  | Ok bytes -> (
    match Code_units.of_bytes bytes with
    | Some units -> units
    | None -> Alcotest.failf "%S: not a code section" text)
  | Error e -> Alcotest.failf "assemble %S: %s" text (Asm.describe e)

(* The bytes of a hex fixture: every pair of hex digits outside the
   comments, which run from # to the end of the line. *)
let fixture path =
  let text = In_channel.with_open_bin path In_channel.input_all in
  let digits =
    String.split_on_char '\n' text
    |> List.map (fun line ->
           match String.index_opt line '#' with
           | Some at -> String.sub line 0 at
           | None -> line)
    |> String.concat ""
    |> String.to_seq
    |> Seq.filter (fun c -> c <> ' ' && c <> '\t' && c <> '\r')
    |> String.of_seq
  in
  String.init (String.length digits / 2) (fun i ->
      Char.chr (int_of_string ("0x" ^ String.sub digits (2 * i) 2)))

let u16 image at = String.get_uint16_le image at
let u32 image at = Int32.to_int (String.get_int32_le image at) land 0xFFFFFFFF

let header_bytes = 32
let record_bytes = 12
let crc_at = 28

(* The image with its CRC field zero, as the CRC covers it. *)
let crc_field_zero image =
  let bytes = Bytes.of_string image in
  Bytes.fill bytes crc_at 4 '\000';
  Bytes.to_string bytes

let empty_is_the_fixture () =
  let expected = fixture "../../spec/bytes/empty_image.hex" in
  Alcotest.(check int) "fixture size" 116 (String.length expected);
  Alcotest.(check string)
    "the empty container" expected
    (Container.write (written []) no_shapes ~schemas:Schema_section.empty ~constants:"" ~classes:[])

let image_with_code () =
  (* Five units of code and two words of table: the code ends off the
     alignment, so the table after it starts past two bytes of padding. *)
  let sections =
    written
      [ { code = units "LI r0,3\nNOP\n"; last_slot = 0; root_maps = [] };
        { code = units "LI r1,1\n"; last_slot = 1; root_maps = [] } ]
  in
  let image = Container.write sections no_shapes ~schemas:Schema_section.empty ~constants:"" ~classes:[] in
  let code = sections.code_section and table = sections.function_table in
  let directory_end = header_bytes + (7 * record_bytes) in
  let table_at = (directory_end + String.length code + 3) / 4 * 4 in
  let table_end = table_at + String.length table in
  Alcotest.(check int) "code bytes" 10 (String.length code);
  Alcotest.(check int) "total" table_end (String.length image);
  Alcotest.(check string) "magic" "SMLM" (String.sub image 0 4);
  Alcotest.(check (list int))
    "header"
    [ Image.major_version; Image.minor_version; header_bytes; String.length image; 0;
      header_bytes; 7; Image.cost_profile; 0; Image.import_abi ]
    [ Char.code image.[4]; Char.code image.[5]; u16 image 6; u32 image 8;
      u32 image 12; u32 image 16; u16 image 20; u16 image 22; u16 image 24;
      u16 image 26 ];
  let record kind =
    let at = header_bytes + ((kind - 1) * record_bytes) in
    (u16 image at, u16 image (at + 2), u32 image (at + 4), u32 image (at + 8))
  in
  let expected =
    [ (1, 0, directory_end, String.length code);
      (2, 0, table_at, String.length table) ]
    @ List.init 5 (fun i -> (i + 3, 0, table_end, 0))
  in
  Alcotest.(check (list (pair (pair int int) (pair int int))))
    "records"
    (List.map (fun (k, f, o, b) -> ((k, f), (o, b))) expected)
    (List.map
       (fun (k, f, o, b) -> ((k, f), (o, b)))
       (List.init 7 (fun i -> record (i + 1))));
  Alcotest.(check string) "code" code (String.sub image directory_end 10);
  Alcotest.(check string) "padding" "\000\000" (String.sub image (directory_end + 10) 2);
  Alcotest.(check string) "table" table (String.sub image table_at 8);
  Alcotest.(check int)
    "crc" (Container.crc32 (crc_field_zero image)) (u32 image crc_at)

let largest_sections_fit () =
  let full =
    Code_units.of_bytes (String.make (Image.max_code_units * 2) '\000')
    |> Option.get
  in
  let sections = written [ { code = full; last_slot = 255; root_maps = [] } ] in
  let image = Container.write sections no_shapes ~schemas:Schema_section.empty ~constants:"" ~classes:[] in
  Alcotest.(check int) "total" (String.length image) (u32 image 8)

let crc_check_value () =
  Alcotest.(check int) "CRC-32 of 123456789" 0xCBF43926 (Container.crc32 "123456789");
  Alcotest.(check int) "CRC-32 of nothing" 0 (Container.crc32 "")

let () =
  Alcotest.run "container"
    [ ( "writer",
        [ Alcotest.test_case "empty image" `Quick empty_is_the_fixture;
          Alcotest.test_case "image with code" `Quick image_with_code;
          Alcotest.test_case "largest sections" `Quick largest_sections_fit;
          Alcotest.test_case "crc" `Quick crc_check_value ] ) ]
