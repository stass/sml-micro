(* Tests of the writer of the schema section (Schema_section).

   Expected words are written here as spec/image states the section,
   independently of the writer's field table: a run word has its kind in bits
   0 to 3 (leaf 1, vector 2, object 3, datatype 4, end 5), a representation in
   bits 4 and 5 (flat 1, nullable 2, boxed 3), where an end mark leaves in
   bits 6 and 7 (inline 1, object 2, element 3), its unused slots in bits 8 to
   15 and what it names from bit 16; an alternative its kind in bits 0 to 2
   (null 1, singleton 2, empty 3, run 4) and its operand from bit 3.  Real
   tables are read back in codec_facts.

   - No descriptor is no bytes.
   - A small record, a vector of records and a datatype of ten constructors:
     every word, and the bytes of the section.
   - An image with every word a table has is the fixture
     spec/bytes/schemas_every.hex, which its own decoder reads, and written
     twice is the same bytes.
   - A shape that does not fit its field is an argument error. *)

let figures table : Schema_section.descriptor =
  { slots = 2; objects = 1; words = 3; smallest = 4; largest = 5; table }

let words descriptors =
  let section = (Schema_section.write descriptors :> string) in
  Alcotest.(check int) "whole words" 0 (String.length section mod 4);
  List.init (String.length section / 4) (fun i ->
      Int32.to_int (String.get_int32_le section (4 * i)) land 0xFFFFFFFF)

let table_words entries = List.drop 4 (words [ figures entries ])

let same = Alcotest.(check (list int))

let empty () =
  Alcotest.(check string) "no bytes" "" (Schema_section.write [] :> string)

let head_and_records () =
  same "the head, two records and their tables"
    [ 2; 7; 0x0003_0102; 0x0005_0004; 8; 0x0003_0102; 0x0005_0004; 0x0007_0001; 0x0004_0001 ]
    (words [ figures [ Leaf I32 ]; figures [ Leaf U16 ] ])

(* {id : i32, value : u16}: 24 bytes of a section of its own. *)
let small_record : Schema_section.run = [ Leaf I32; Leaf U16 ]

let record () =
  same "a word a field" [ 0x0007_0001; 0x0004_0001 ] (table_words small_record);
  Alcotest.(check int) "words of the section" 6 (List.length (words [ figures small_record ]))

let vector_of_records () =
  let table : Schema_section.run = [ Vector { shape = 9; element = small_record } ] in
  same "the vector, its object, the element, its end"
    [ 0x0005_0002; 0x0009_0003; 0x0007_0001; 0x0004_0001; 0x0000_00C5 ]
    (table_words table);
  Alcotest.(check int) "words of the section" 9 (List.length (words [ figures table ]))

(* Ten constructors, each of an i32: the datatype, its size and layout, ten
   alternatives, and a leaf and an end mark for each. *)
let ten_constructors () =
  let table : Schema_section.run =
    [
      Datatype
        (Flat
           {
             slots = 2;
             layout = [ 0 ];
             alternatives =
               List.init 10 (fun _ : Schema_section.in_place ->
                   Run { run = [ Leaf I32 ]; unused = 0 });
           });
    ]
  in
  let run n = 13 + (2 * n) in
  same "every word"
    ([ 0x0021_0014; 0x0002_000A; 0 ]
    @ List.init 10 (fun n -> (run n lsl 3) lor 4)
    @ List.concat (List.init 10 (fun _ -> [ 0x0007_0001; 0x0000_0045 ])))
    (table_words table);
  Alcotest.(check int) "words of the section" 37 (List.length (words [ figures table ]))

(* The image of the fixture.  Its shapes from ID 4 on: two constructors of a
   boxed datatype, the second's payload a scalar and a reference, and a vector
   of packed u16 with its array; its constant is the first's singleton. *)
let every_word () =
  let shapes : Shape_section.entry list =
    [
      Constructor { tag = 1; payload = { slots = 0; bitmap = [] } };
      Constructor { tag = 2; payload = { slots = 2; bitmap = [ 0b10 ] } };
      Packed_array Two_bytes;
      Vector { array = 6 };
    ]
  in
  let singleton = Bytes.make 4 '\000' in
  Bytes.set_int32_le singleton 0 (Int32.of_int (4 lsl Image.object_header_shape_shift));
  let vector : Schema_section.entry = Vector { shape = 7; element = [ Leaf U16 ] } in
  let boxed : Schema_section.datatype =
    Boxed
      [
        Null_reference;
        Singleton { word = 0 };
        Object { shape = 5; run = [ Leaf U32; Datatype (Nullable [ Null; Payload [ vector ] ]) ] };
      ]
  in
  let flat : Schema_section.datatype =
    Flat
      {
        slots = 3;
        layout = [ 0 ];
        alternatives =
          [
            Empty { unused = 2 };
            Run { run = [ Leaf U8 ]; unused = 1 };
            Run { run = [ Leaf U16; Leaf U16 ]; unused = 0 };
          ];
      }
  in
  let descriptors : Schema_section.descriptor list =
    [
      { slots = 2; objects = 0; words = 0; smallest = 6; largest = 6; table = small_record };
      {
        slots = 4;
        objects = 2;
        words = 19;
        smallest = 2;
        largest = 507;
        table = [ Datatype boxed; Datatype flat ];
      };
    ]
  in
  let image () =
    Container.write
      (Result.get_ok (Code_sections.write []))
      (Result.get_ok (Shape_section.write shapes))
      ~schemas:(Schema_section.write descriptors)
      ~constants:(Bytes.to_string singleton) ~message_limit:64 ~classes:[]
  in
  let hex text = List.map (fun c -> Printf.sprintf "%02X" (Char.code c)) (List.of_seq (String.to_seq text)) in
  let fixture =
    In_channel.with_open_text "../../spec/bytes/schemas_every.hex" In_channel.input_lines
    |> List.concat_map (fun line ->
           String.split_on_char ' ' (List.hd (String.split_on_char '#' line)))
    |> List.filter (( <> ) "")
  in
  Alcotest.(check (list string)) "the fixture" fixture (hex (image ()));
  Alcotest.(check string) "written twice" (image ()) (image ())

let does_not_fit () =
  match Schema_section.write [ figures [ Vector { shape = 0x10000; element = [] } ] ] with
  | _ -> Alcotest.fail "a shape past its field was written"
  | exception Invalid_argument what ->
      Alcotest.(check string) "the field"
        "Schema_section.write: names 65536 does not fit its field" what

let () =
  let case name run = Alcotest.test_case name `Quick run in
  Alcotest.run "schema_section"
    [
      ( "section",
        [
          case "no descriptor" empty;
          case "head and records" head_and_records;
          case "record" record;
          case "vector of records" vector_of_records;
          case "ten constructors" ten_constructors;
          case "every word" every_word;
          case "a value past its field" does_not_fit;
        ] );
    ]
