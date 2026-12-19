(* Tests of the writer of the shape section (Shape_section).

   Expected words are written here as spec/image part 4 states the
   section (a head of one u32 count; an entry of two little-endian words,
   the form with the kind in bits 0 to 2, the packed width in bits 3 and 4
   and the first bitmap word's index from bit 5, the names with the slots
   in bits 0 to 15 and the link from bit 16; then the bitmap words) and
   the kinds as spec/layout numbers them (constructor 0, cell 1, closure 2,
   array 3, vector 4), independently of the writer's field table.  The runtime's
   admission reads the sections Shape_entries makes of real programs
   (compiler/test/layout_facts/admitted.rb, through smlm-verify).

   - No shape is no bytes.
   - A table of every kind the compiler writes: each field where the
     specification puts it, every field a kind does not use zero, equal
     bitmaps sharing their words, a payload of no slot at bitmap index 0,
     a payload past 32 slots reading two bitmap words.
   - A closure: its function ID in the link, its captured words in the
     slots and bitmap; one of no capture has no bitmap.
   - More shapes than a table holds is refused with shape_section_size.
   - A bitmap that is not one word for each 32 slots is an argument
     error. *)

let written entries =
  match Shape_section.write entries with
  | Ok section -> (section :> string)
  | Error rule -> Alcotest.failf "refused: %s" (Image.shape_rule_info rule).name

let words section =
  List.init (String.length section / 4) (fun i ->
      Int32.to_int (String.get_int32_le section (4 * i)) land 0xFFFFFFFF)

let no_shape () = Alcotest.(check string) "no bytes" "" (written [])

let every_kind () =
  let section =
    written
      [
        Constructor { tag = 1; payload = { slots = 2; bitmap = [ 0b10 ] } };
        Cell { slots = 1; bitmap = [ 0b1 ] };
        Packed_array Two_bytes;
        Run_array { slots = 2; bitmap = [ 0b10 ] };
        Vector { array = 6 };
        Cell { slots = 0; bitmap = [] };
        Cell { slots = 33; bitmap = [ 1; 1 ] };
      ]
  in
  Alcotest.(check (list int))
    "words"
    [
      7;
      (* constructor: kind 0, bitmap 0; slots 2, tag 1 *)
      0; 2 lor (1 lsl 16);
      (* cell: kind 1, bitmap 1; slots 1 *)
      1 lor (1 lsl 5); 1;
      (* packed array: kind 3, width 2 *)
      3 lor (2 lsl 3); 0;
      (* run array: kind 3, the constructor's bitmap 0; slots 2 *)
      3; 2;
      (* vector: kind 4; the array of ID 6 *)
      4; 6 lsl 16;
      (* cell of no slot: no bitmap *)
      1; 0;
      (* cell of 33 slots: kind 1, bitmap 2 and 3 *)
      1 lor (2 lsl 5); 33;
      (* the bitmap words *)
      0b10; 0b1; 1; 1;
    ]
    (words section)

let closure () =
  let section =
    written
      [
        Closure { function_id = 5; payload = { slots = 3; bitmap = [ 0b101 ] } };
        Closure { function_id = 0; payload = { slots = 0; bitmap = [] } };
      ]
  in
  Alcotest.(check (list int))
    "words"
    [
      2;
      (* closure: kind 2, bitmap 0; slots 3, function 5 *)
      2; 3 lor (5 lsl 16);
      (* closure of no capture: kind 2, no bitmap; function 0 *)
      2; 0;
      (* the bitmap word *)
      0b101;
    ]
    (words section)

let too_many () =
  let entries =
    List.init (Image.max_table_shapes + 1) (fun _ -> Shape_section.Packed_array One_byte)
  in
  (match Shape_section.write entries with
  | Error rule ->
      Alcotest.(check string)
        "rule" "shape_section_size" (Image.shape_rule_info rule).name
  | Ok _ -> Alcotest.fail "a table past its bound written");
  match Shape_section.write (List.tl entries) with
  | Ok _ -> ()
  | Error _ -> Alcotest.fail "a table at its bound refused"

let bitmap_not_matching () =
  Alcotest.check_raises "argument error"
    (Invalid_argument "Shape_section.write: a bitmap that is not one word per 32 slots")
    (fun () -> ignore (Shape_section.write [ Cell { slots = 2; bitmap = [] } ]))

let () =
  Alcotest.run "shape_section"
    [
      ( "write",
        [
          Alcotest.test_case "no shape" `Quick no_shape;
          Alcotest.test_case "every kind" `Quick every_kind;
          Alcotest.test_case "closure" `Quick closure;
          Alcotest.test_case "too many shapes" `Quick too_many;
          Alcotest.test_case "bitmap not matching slots" `Quick bitmap_not_matching;
        ] );
    ]
