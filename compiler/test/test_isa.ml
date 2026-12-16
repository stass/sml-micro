(* The build's wiring of the instruction table: Isa, which the build
   generates from spec/isa, looks an opcode number up, and finds none for the
   WIDE prefix byte (design section 9).  tools/gen/test_gen.rb checks every
   row of the table against the specification. *)

let mnemonic op = (Isa.opcode_info op).mnemonic

let opcode_number_finds_opcode () =
  match Isa.opcode_of_number (Isa.opcode_info Add).number with
  | Some op -> Alcotest.(check string) "found opcode" "ADD" (mnemonic op)
  | None -> Alcotest.fail "found no opcode, not ADD"

let wide_prefix_finds_no_opcode () =
  match Isa.opcode_of_number Isa.wide_prefix with
  | None -> ()
  | Some op -> Alcotest.failf "found %s, not none" (mnemonic op)

let () =
  Alcotest.run
    "isa"
    [ ( "lookup",
        [ Alcotest.test_case
            "an opcode number finds its opcode"
            `Quick
            opcode_number_finds_opcode;
          Alcotest.test_case
            "the WIDE prefix finds no opcode"
            `Quick
            wide_prefix_finds_no_opcode ] ) ]
