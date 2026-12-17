(* Tests of the writer of the code section and the function table
   (Code_sections).

   Expected bytes are written here in hex, as spec/image states the
   function word (entry in bits 0 to 23, last slot in bits 24 to 31) and
   spec/isa the code units, and packed little-endian with
   Buffer.add_int32_le and add_uint16_le, independently of the writer.

   - One function and several: the codes follow each other in the code
     section and the function table gives each the PC where its code
     starts and its last slot.
   - Refusals: each rule of spec/image a list of functions can break, the
     first by rank when two are broken, and the bounds themselves admitted.
     A last slot that its field cannot hold is an argument error. *)

let units text =
  match Asm.assemble text with
  | Ok bytes -> (
      match Code_units.of_bytes bytes with
      | Some units -> units
      | None -> Alcotest.failf "%S: not a code section" text)
  | Error e -> Alcotest.failf "assemble %S: %s" text (Asm.describe e)

(* [n] units of NOP. *)
let nops n =
  match Code_units.of_bytes (String.make (n * Isa.code_unit_bytes) '\000') with
  | Some units -> units
  | None -> Alcotest.failf "%d units of NOP: not a code section" n

let written functions =
  match Code_sections.write functions with
  | Ok sections -> sections
  | Error rule -> Alcotest.failf "refused: %s" (Image.form_rule_info rule).name

let packed add values =
  let buffer = Buffer.create 16 in
  List.iter (add buffer) values;
  Buffer.contents buffer

let words = packed (fun b w -> Buffer.add_int32_le b (Int32.of_int w))
let code_units = packed Buffer.add_uint16_le
let bytes_t = Alcotest.testable (fun ppf s -> Fmt.pf ppf "%S" s) String.equal

let expect name ~functions ~code (sections : Code_sections.t) =
  Alcotest.check bytes_t (name ^ ": function table") (words functions)
    sections.function_table;
  Alcotest.check bytes_t (name ^ ": code") (code_units code) sections.code_section

let one_function () =
  expect "one function" ~functions:[ 0x0200_0000 ] ~code:[ 0x2200 ]
    (written [ { code = units "RET r0,0\n"; last_slot = 2 } ])

let several_functions () =
  let functions =
    List.mapi
      (fun i text -> Code_sections.{ code = units text; last_slot = i * 100 })
      [ "RET r0,0\n"; "NOP\nNOP\nRET r1,3\n"; "RET r16,13\n" ]
  in
  expect "several"
    ~functions:[ 0x0000_0000; 0x6400_0001; 0xC800_0004 ]
    ~code:[ 0x2200; 0x0000; 0x0000; 0x2213; 0xFF10; 0x220D ]
    (written functions)

let no_function () = expect "none" ~functions:[] ~code:[] (written [])

let refused expected functions =
  match Code_sections.write functions with
  | Ok _ ->
      Alcotest.failf "admitted, expected %s" (Image.form_rule_info expected).name
  | Error rule ->
      Alcotest.(check string)
        "rule" (Image.form_rule_info expected).name
        (Image.form_rule_info rule).name

let refusals () =
  let one = Code_sections.{ code = nops 1; last_slot = 0 } in
  let none = Code_sections.{ code = nops 0; last_slot = 0 } in
  let ones n = List.init n (fun _ -> one) in
  refused Functions_do_not_tile [ one; none ];
  ignore (written (ones Image.max_functions));
  refused Function_table_size (ones (Image.max_functions + 1));
  refused Function_table_size (none :: ones Image.max_functions);
  let full = Code_sections.{ code = nops Image.max_code_units; last_slot = 255 } in
  ignore (written [ full ]);
  refused Code_section_size [ full; one ];
  refused Code_section_size (full :: none :: ones Image.max_functions);
  Alcotest.check_raises "last slot 256"
    (Invalid_argument
       "Code_sections.write: last_slot 256 does not fit the function word")
    (fun () -> ignore (Code_sections.write [ { one with last_slot = 256 } ]))

let () =
  Alcotest.run "code sections"
    [ ( "writer",
        [ Alcotest.test_case "one function" `Quick one_function;
          Alcotest.test_case "several functions" `Quick several_functions;
          Alcotest.test_case "no function" `Quick no_function;
          Alcotest.test_case "refusals" `Quick refusals ] ) ]
