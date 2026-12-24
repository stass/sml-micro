(* Tests of the encoder, the decoder, the assembler and the disassembler.

   Code is written here as bytes in hex, a string for each instruction, as
   spec/isa writes it, independently of the encoder.

   - Programs of spec/isa: their text assembles to their bytes and their
     bytes disassemble to their text.
   - One encoding: for every opcode, with the ends of each operand's range
     and values between them, make, encode and decode agree, and so do the
     text and the bytes.
   - Every value of each byte: with the other bytes of an instruction those
     of a sample, each of the 256 values in each place, the opcode's
     included, is refused or decodes to an instruction that encodes to just
     those bytes.
   - A jump whose delta is its own length, and one to itself: a delta counts
     from the first byte of its instruction.
   - Refusals of the decoder, in rank order at one PC, and the errors of
     the assembler, each with its line and column.
   - The bound on the source admits the text of any code section: both
     ends of each operand's range.
   - A property over random programs: text to bytes to text is the
     identity, and so is bytes to text to bytes.  Fixed seed. *)

module Gen = QCheck2.Gen

(* The bytes that strings of hex digits spell, two digits a byte. *)
let bytes_of_hex strings =
  let byte digits = Char.chr (int_of_string ("0x" ^ digits)) in
  let digits = List.concat_map (String.split_on_char ' ') strings in
  String.of_seq (Seq.map byte (List.to_seq digits))

let instruction =
  Alcotest.testable
    (fun formatter t -> Format.pp_print_string formatter (Dis.line t))
    ( = )

let printed describe = Alcotest.of_pp (fun formatter value ->
    Format.pp_print_string formatter (describe value))

let code_result = Alcotest.(result string (printed Asm.describe))

let text_result = Alcotest.(result string (printed Dis.describe))

let hex code =
  let byte c = Printf.sprintf "%02X" (Char.code c) in
  String.concat " " (List.map byte (List.of_seq (String.to_seq code)))

let check_program ~name ~text ~code =
  let bytes = bytes_of_hex code in
  Alcotest.check
    code_result
    (name ^ ": assembled")
    (Ok bytes)
    (Asm.assemble text);
  Alcotest.check
    text_result
    (name ^ ": disassembled")
    (Ok text)
    (Dis.disassemble bytes)

let golden_program () =
  check_program
    ~name:"sum down from three"
    ~text:
      "LI r0,3\nLI r1,0\nLI r2,1\nADD r1,r0\nSUB r0,r2\nJNZ r0,-6\n\
       HALT r1\n"
    ~code:
      [ "01 00 03 00"; "01 01 00 00"; "01 02 01 00"; "03 01 00"; "04 00 02";
        "05 00 FA FF"; "07 01" ]

let specified_programs () =
  check_program
    ~name:"wide_frame"
    ~text:
      "LI r255,5\nMOV r200,r255\nADD r16,r200\nJNZ r16,+5\nNOP\n\
       HALT r16\n"
    ~code:
      [ "01 FF 05 00"; "02 C8 FF"; "03 10 C8"; "05 10 05 00"; "00"; "07 10" ];
  check_program
    ~name:"LDW over r254"
    ~text:
      "LDW r0,r254,8,0\nHALT r0\n"
    ~code:
      [ "40 00 FE 07 00"; "07 00" ];
  check_program
    ~name:"LDW of 64 bits at 4, 1 bit at 1023"
    ~text:
      "LDW r4,r1,64,4\nLDW r0,r1,1,1023\nHALT r0\n"
    ~code:
      [ "40 04 01 3F 01"; "40 00 01 C0 FF"; "07 00" ];
  check_program
    ~name:"REV and REV64"
    ~text:
      "REV r1,3\nREV64 r3,8\nHALT r0\n"
    ~code:
      [ "DE 01 03"; "DF 03 08"; "07 00" ];
  check_program
    ~name:"the finite-run programs"
    ~text:
      "ENTER r0\nLEAVE\nLI r0,7\nYIELD\nJMP +3\n"
    ~code:
      [ "09 00"; "0A"; "01 00 07 00"; "08"; "06 03 00" ];
  (* Rows of the integers in spec/isa's cases: immediates in B, the load of a
     high half, slot operands in both fields. *)
  check_program
    ~name:"integers"
    ~text:
      "LI r0,128\nSEXT r0,8\nSAR r0,1\nZEXT r0,8\nLI r1,65408\n\
       LIH r1,65535\nSHL r2,31\nDIV r3,r4\nSARV r5,r6\nFITS r7,0\n\
       HALT r0\n"
    ~code:
      [ "01 00 80 00"; "C2 00 08"; "1C 00 01"; "C3 00 08"; "01 01 80 FF";
        "C6 01 FF FF"; "1B 02 1F"; "16 03 04"; "1F 05 06"; "C4 07 00"; "07 00" ];
  (* The second forms: pairs in both fields, a comparison, a shift by 63, a
     shift by a count in one slot, a fit of a pair. *)
  check_program
    ~name:"64-bit integers"
    ~text:
      "ADD64 r0,r2\nMULO64 r254,r252\nLT64 r1,r0\nSHL64 r2,63\n\
       SHLV64 r4,r5\nFITU64 r6,0\nHALT r0\n"
    ~code:
      [ "C7 00 02"; "CC FE FC"; "DA 01 00"; "D3 02 3F"; "D6 04 05";
        "DD 06 00"; "07 00" ];
  (* The float rows: f32 operands in words, a square root that reads only
     B, real pairs, a real square root writing a pair, a real comparison. *)
  check_program
    ~name:"floats"
    ~text:
      "FADD r0,r1\nFSQRT r2,r3\nFLE r4,r5\nFADD64 r254,r252\n\
       FSQRT64 r6,r8\nFLT64 r10,r12\nHALT r0\n"
    ~code:
      [ "80 00 01"; "84 02 03"; "87 04 05"; "88 FE FC"; "8C 06 08";
        "8E 0A 0C"; "07 00" ];
  (* The conversions into a float: A at its format's width, B at its
     source's, a real result into a pair at 16 from a u64 pair at
     254. *)
  check_program
    ~name:"float conversions"
    ~text:
      "F2D r0,r2\nD2F r4,r0\nI2F r5,r6\nI2D r6,r5\nL2F r8,r10\n\
       UL2D r16,r254\nUL2F r12,r14\nL2D r14,r12\nHALT r0\n"
    ~code:
      [ "90 00 02"; "91 04 00"; "92 05 06"; "93 06 05"; "94 08 0A";
        "97 10 FE"; "96 0C 0E"; "95 0E 0C"; "07 00" ];
  (* The conversions to an integer, each rounding of each pair of types:
     A at its integer's width, B at its format's, an i64 into a pair at 16
     and at 20, the second from a real pair at 254. *)
  check_program
    ~name:"float conversions to integers"
    ~text:
      "F2IM r0,r1\nF2IP r1,r0\nF2IZ r2,r3\nF2IN r3,r2\nD2IM r4,r6\n\
       D2IP r5,r6\nD2IZ r7,r8\nD2IN r9,r10\nF2LM r10,r12\nF2LP r12,r13\n\
       F2LZ r14,r15\nF2LN r16,r1\nD2LM r2,r4\nD2LP r4,r6\nD2LZ r6,r8\n\
       D2LN r20,r254\nHALT r0\n"
    ~code:
      [ "98 00 01"; "99 01 00"; "9A 02 03"; "9B 03 02"; "9C 04 06";
        "9D 05 06"; "9E 07 08"; "9F 09 0A"; "A0 0A 0C"; "A1 0C 0D";
        "A2 0E 0F"; "A3 10 01"; "A4 02 04"; "A5 04 06"; "A6 06 08";
        "A7 14 FE"; "07 00" ];
  (* Rounding to an integral value, each rounding in each format: A and B
     at the format's width, an f32 in place, a real pair in place at 6 and
     at 16 from a pair at 254. *)
  check_program
    ~name:"float roundings to integral values"
    ~text:
      "FRIM r0,r1\nFRIP r2,r2\nFRIZ r3,r4\nFRIN r15,r14\nFRIM64 r4,r6\n\
       FRIP64 r6,r6\nFRIZ64 r8,r10\nFRIN64 r16,r254\nHALT r0\n"
    ~code:
      [ "A8 00 01"; "A9 02 02"; "AA 03 04"; "AB 0F 0E"; "AC 04 06";
        "AD 06 06"; "AE 08 0A"; "AF 10 FE"; "07 00" ];
  (* Returns: three words from slot 1, thirteen from slot 16, and none, whose
     A is then 0. *)
  check_program
    ~name:"returns"
    ~text:
      "RET r1,3\nRET r16,13\nRET r0,0\n"
    ~code:
      [ "22 01 03"; "22 10 0D"; "22 00 00" ];
  (* Calls: a record slot and a function ID; a tail call of two words, of
     thirteen from slot 16, and of none to the last ID. *)
  check_program
    ~name:"calls"
    ~text:
      "CALL r2,1\nTAILCALL r2,2,0\nTAILCALL r16,13,7\n\
       TAILCALL r0,0,65535\nRET r0,0\n"
    ~code:
      [ "20 02 01 00"; "21 02 02 00 00"; "21 10 0D 07 00"; "21 00 00 FF FF";
        "22 00 00" ];
  (* Closure calls, which have no trailing kind: a CALLC naming its record
     slot, the closure in the slot above it; a TAILCALLC of two words and of
     thirteen. *)
  check_program
    ~name:"closure calls"
    ~text:
      "CALLC r1\nTAILCALLC r1,2\nCALLC r16\nTAILCALLC r4,13\n"
    ~code:
      [ "23 01"; "24 01 02"; "23 10"; "24 04 0D" ];
  (* Named language faults (spec/isa's faults case): the number in A, B
     unused, the ends of the range and Bounds. *)
  check_program
    ~name:"faults"
    ~text:
      "FAULT 1\nFAULT 10\nFAULT 3\n"
    ~code:
      [ "70 01"; "70 0A"; "70 03" ];
  (* The object family's first rows, as spec/isa's fields case writes them:
     a tag load; field loads and a store, a shape ID and a word index of one
     byte after their slots; lengths, a shape ID. *)
  check_program
    ~name:"objects"
    ~text:
      "TAG r0,r1\nLDF r0,r1,4,1\nSTF r0,r1,5,0\nLEN r0,r1,7\n\
       LEN r0,r1,8\nLDF r0,r1,9,0\nLDF r17,r1,4,1\nHALT r0\n"
    ~code:
      [ "30 00 01"; "31 00 01 04 00 01"; "32 00 01 05 00 00";
        "33 00 01 07 00"; "33 00 01 08 00"; "31 00 01 09 00 00";
        "31 11 01 04 00 01"; "07 00" ];
  (* Static allocation, as spec/isa's allocation case writes it: a reserve
     of a count of words; allocations of a shape ID. Then the largest count,
     the largest shape ID and slots above 15. *)
  check_program
    ~name:"allocation"
    ~text:
      "RESERVE 6\nALLOC r0,r1,4\nALLOC r2,r3,5\nALLOC r0,r0,6\n\
       RESERVE 65535\nALLOC r0,r1,65535\nALLOC r17,r33,4\nHALT r0\n"
    ~code:
      [ "34 06 00"; "35 00 01 04 00"; "35 02 03 05 00"; "35 00 00 06 00";
        "34 FF FF"; "35 00 01 FF FF"; "35 11 21 04 00"; "07 00" ];
  (* The heap allocation of computed length, as spec/isa's
     computed_allocation case writes it: an array shape ID. *)
  check_program
    ~name:"computed allocation"
    ~text:
      "ALLOCN r0,r0,4\nALLOCN r3,r3,6\nALLOCN r16,r17,4\nHALT r0\n"
    ~code:
      [ "36 00 00 04 00"; "36 03 03 06 00"; "36 10 11 04 00"; "07 00" ];
  (* The region allocation of computed length, as spec/isa's
     region_allocation case writes it: ALLOCN's encoding under its own
     opcode. *)
  check_program
    ~name:"region allocation"
    ~text:
      "ALLOCRN r0,r0,4\nALLOCRN r1,r1,6\nALLOCRN r16,r17,4\nHALT r0\n"
    ~code:
      [ "37 00 00 04 00"; "37 01 01 06 00"; "37 10 11 04 00"; "07 00" ];
  (* The region allocation of fixed payload and the checked region
     allocation of computed length, as spec/isa's region_creation case
     writes them: ALLOC's and ALLOCN's encodings under their own opcodes. *)
  check_program
    ~name:"region creation"
    ~text:
      "ALLOCR r2,r3,5\nTRYALLOCRN r0,r0,4\nTRYALLOCRN r16,r17,4\n\
       HALT r0\n"
    ~code:
      [ "3B 02 03 05 00"; "3C 00 00 04 00"; "3C 10 11 04 00"; "07 00" ];
  (* The builder rows, as spec/isa's build case writes them: the width of a
     write less one in B. *)
  check_program
    ~name:"build"
    ~text:
      "BUILDR r0,0\nPUT r1,2\nBUILD r0,1\nPUT64 r19,63\nPUT r1,15\n\
       SEAL r18\nHALT r0\n"
    ~code:
      [ "51 00 00"; "52 01 02"; "50 00 01"; "53 13 3F"; "52 01 0F"; "54 12";
        "07 00" ];
  check_program
    ~name:"bulk writes of a build"
    ~text:
      "PUTV r3\nPUTZ r5\nPUTV r253\nPUTZ r16\nHALT r0\n"
    ~code:
      [ "55 03"; "56 05"; "55 FD"; "56 10"; "07 00" ];
  (* The compare-and-branch rows and the addition of a constant, which is
     printed as the unsigned number it is. *)
  check_program
    ~name:"compare and branch"
    ~text:
      "JEQ r0,r1,+0\nJLT r20,r1,+5\nJEQI r0,15,+5\nJLTI r0,255,+0\n\
       JLTI r20,5,+10\nADDOI r1,r0,65535\nADDOI r0,r16,32767\nHALT r0\n"
    ~code:
      [ "B0 00 01 00 00"; "B1 14 01 05 00"; "B2 00 0F 05 00";
        "B3 00 FF 00 00"; "B3 14 05 0A 00"; "B4 01 00 FF FF";
        "B4 00 10 FF 7F"; "07 00" ];
  (* Element loads and stores, as spec/isa's elements case writes them: an
     array or vector shape ID, then the slot of the index. *)
  check_program
    ~name:"elements"
    ~text:
      "LDE r3,r4,4,r5\nSTE r3,r4,4,r5\nLDE r3,r0,5,r1\nLDE r0,r4,7,r5\n\
       LDE r17,r18,4,r19\nHALT r0\n"
    ~code:
      [ "38 03 04 04 00 05"; "39 03 04 04 00 05"; "38 03 00 05 00 01";
        "38 00 04 07 00 05"; "38 11 12 04 00 13"; "07 00" ];
  (* Element loads and stores of one word, as spec/isa's word_elements case
     writes them: the bytes of an element row. *)
  check_program
    ~name:"word elements"
    ~text:
      "LDEW r3,r0,4,r5\nLDEW r5,r1,5,r2\nSTEW r3,r0,4,r5\n\
       LDEW r19,r18,4,r17\nHALT r0\n"
    ~code:
      [ "3D 03 00 04 00 05"; "3D 05 01 05 00 02"; "3E 03 00 04 00 05";
        "3D 13 12 04 00 11"; "07 00" ];
  (* The rows of two-word and byte elements, as spec/isa's stated_elements
     case writes them. *)
  check_program
    ~name:"stated elements"
    ~text:
      "LDED r4,r0,4,r3\nSTED r4,r0,4,r3\nLDEB r5,r2,6,r5\n\
       STEB r5,r2,6,r3\nLDED r18,r17,4,r16\nHALT r0\n"
    ~code:
      [ "E0 04 00 04 00 03"; "E1 04 00 04 00 03"; "E2 05 02 06 00 05";
        "E3 05 02 06 00 03"; "E0 12 11 04 00 10"; "07 00" ];
  (* The freeze, as spec/isa's freeze case writes it: the vector shape ID. *)
  check_program
    ~name:"freeze"
    ~text:
      "FREEZE r2,5\nFREEZE r17,5\nHALT r0\n"
    ~code:
      [ "3A 02 05 00"; "3A 11 05 00"; "07 00" ]

(* The values each operand takes in the one-encoding test. *)
let sample_values (operand : Instruction.operand) =
  match operand with
  | Slot_a | Slot_b | Immediate -> [ 0; 1; 127; 128; 255 ]
  | Constant -> [ 0; 1; 31; 32; 65535 ]
  | Delta -> [ -32768; -1; 0; 1; 32767 ]
  | Function -> [ 0; 1; 65535 ]
  | Shape -> [ 0; 4; 65535 ]
  | Descriptor | Need -> [ 0; 1; 65535 ]
  | Word_index | Index_slot | Operation -> [ 0; 1; 255 ]
  | Addend -> [ -128; -1; 0; 1; 127 ]
  | Width -> [ 1; 8; 32; 33; 64 ]
  | Displacement -> [ 0; 1; 1023 ]

(* Every assignment of [values o] to each operand o of an opcode that
   [Instruction.make] accepts: a counted A is 0 when its count is. *)
let assignments_over values opcode =
  let extend partial operand =
    List.concat_map
      (fun value -> List.map (fun rest -> (operand, value) :: rest) partial)
      (values operand)
  in
  let accepted assignment =
    Result.is_ok
      (Instruction.make opcode (fun operand -> List.assoc operand assignment))
  in
  List.filter accepted
    (List.fold_left extend [ [] ] (Instruction.operands opcode))

let make_exn opcode assignment =
  let value operand =
    match List.assoc_opt operand assignment with
    | Some value -> value
    | None -> Alcotest.fail "make asked for an operand the opcode lacks"
  in
  match Instruction.make opcode value with
  | Ok t -> t
  | Error _ -> Alcotest.fail "a sample value is out of range"

let check_decodes ~name code expected =
  match Instruction.decode code ~pc:0 with
  | Ok decoded ->
    Alcotest.check instruction name expected decoded;
    Alcotest.(check int) (name ^ ": length") (String.length code) (Instruction.length decoded)
  | Error reason ->
    Alcotest.failf "%s: refused with %s" name (Isa.reason_info reason).name

let check_one_encoding t =
  let code = Instruction.encode t in
  let line = Dis.line t in
  check_decodes ~name:line code t;
  Alcotest.check code_result line (Ok code) (Asm.assemble line);
  Alcotest.check text_result line (Ok (line ^ "\n")) (Dis.disassemble code)

let one_encoding () =
  List.iter
    (fun opcode ->
      List.iter
        (fun assignment -> check_one_encoding (make_exn opcode assignment))
        (assignments_over sample_values opcode))
    Isa.opcode_list

(* [code] with the byte at [at] replaced by [value], then as many zero bytes
   as the longest instruction has, so that no opcode is truncated. *)
let with_byte code ~at value =
  let longest =
    List.fold_left (fun most opcode -> max most (Isa.opcode_info opcode).length) 0 Isa.opcode_list
  in
  let changed = Bytes.of_string (code ^ String.make longest '\000') in
  Bytes.set_uint8 changed at value;
  Bytes.to_string changed

(* The one answer to a whole instruction's bytes: undefined_opcode when the
   first byte is no opcode's number, unused_field_nonzero when a counted slot,
   in the byte after the opcode, is not 0 and its count, in the next, is, and
   else the instruction that encodes to them. *)
let check_changed code =
  let byte at = Char.code code.[at] in
  let expected : (int, Isa.reason) result =
    match Isa.opcode_of_number (byte 0) with
    | None -> Error Undefined_opcode
    | Some opcode ->
      let info = Isa.opcode_info opcode in
      if (Isa.operand_info info.a).counted && byte 1 <> 0 && byte 2 = 0 then
        Error Unused_field_nonzero
      else Ok info.length
  in
  match (Instruction.decode code ~pc:0, expected) with
  | Error reason, Error rule when reason = rule -> ()
  | Ok t, Ok length ->
    Alcotest.(check string)
      (hex code)
      (hex (String.sub code 0 length))
      (hex (Instruction.encode t))
  | Error reason, _ -> Alcotest.failf "%s: refused with %s" (hex code) (Isa.reason_info reason).name
  | Ok t, Error _ -> Alcotest.failf "%s: decoded as %s" (hex code) (Dis.line t)

let every_value_of_each_byte () =
  let sample opcode =
    let highest operand = (Instruction.range operand).high in
    Instruction.encode
      (make_exn opcode (List.map (fun o -> (o, highest o)) (Instruction.operands opcode)))
  in
  List.iter
    (fun opcode ->
      let code = sample opcode in
      String.iteri
        (fun at _ ->
          for value = 0 to 0xFF do
            check_changed (with_byte code ~at value)
          done)
        code)
    Isa.opcode_list;
  let defined value =
    Result.is_ok (Instruction.decode (with_byte "\x00" ~at:0 value) ~pc:0)
  in
  Alcotest.(check int)
    "opcodes that decode"
    (List.length Isa.opcode_list)
    (List.length (List.filter defined (List.init 256 Fun.id)))

(* A delta of its jump's own length goes to the next instruction, 0 to the
   jump itself and -7 to the first instruction. *)
let deltas () =
  check_program
    ~name:"a jump of its own length"
    ~text:"LI r0,1\nLI r1,2\nJMP +3\nADD r0,r1\nHALT r0\n"
    ~code:[ "01 00 01 00"; "01 01 02 00"; "06 03 00"; "03 00 01"; "07 00" ];
  check_program
    ~name:"jumps to themselves and back"
    ~text:"LI r0,1\nJMP +0\nJMP -7\n"
    ~code:[ "01 00 01 00"; "06 00 00"; "06 F9 FF" ]

let refused ~code ~reason ~pc =
  let bytes = bytes_of_hex code in
  let expected = Dis.Instruction { pc; reason } in
  Alcotest.check text_result (hex bytes) (Error expected) (Dis.disassemble bytes)

let decoder_refusals () =
  refused ~code:[ "2F 00" ] ~reason:Undefined_opcode ~pc:0;
  refused ~code:[ "FF 11 00" ] ~reason:Undefined_opcode ~pc:0;
  (* The code ends in an operand field, in a trailing unit, and after a shape
     ID whose word index is missing. *)
  refused ~code:[ "03 01" ] ~reason:Truncated_instruction ~pc:0;
  refused ~code:[ "01 00 03" ] ~reason:Truncated_instruction ~pc:0;
  refused ~code:[ "31 00 01 04 00" ] ~reason:Truncated_instruction ~pc:0;
  refused ~code:[ "00"; "01" ] ~reason:Truncated_instruction ~pc:1;
  (* A counted slot of no words, in a return and in a tail call. *)
  refused ~code:[ "22 05 00" ] ~reason:Unused_field_nonzero ~pc:0;
  refused ~code:[ "00"; "21 05 00 00 00" ] ~reason:Unused_field_nonzero ~pc:1;
  (* Two rules at one PC: the lower rank is reported. *)
  refused ~code:[ "21 05 00 00" ] ~reason:Truncated_instruction ~pc:0;
  Alcotest.check text_result "no bytes" (Ok "") (Dis.disassemble "");
  Alcotest.check
    text_result
    "a byte more than a code section holds"
    (Error Dis.Code_section_size)
    (Dis.disassemble (String.make (Image.max_code_bytes + 1) '\x00'))

let asm_error ~text ~line ~column problem =
  let expected : (string, Asm.error) result =
    Error { at = { line; column }; problem }
  in
  Alcotest.check code_result (String.escaped text) expected (Asm.assemble text)

let assembler_errors () =
  asm_error ~text:"FROB r0" ~line:1 ~column:1 Expected_mnemonic;
  asm_error ~text:"li r0,1" ~line:1 ~column:1 Expected_mnemonic;
  asm_error ~text:"NOP\n, NOP" ~line:2 ~column:1 Expected_mnemonic;
  asm_error ~text:"LI r0,\xC3\xA9" ~line:1 ~column:7 Unexpected_character;
  asm_error ~text:"NOP\r\n" ~line:1 ~column:4 Unexpected_character;
  asm_error ~text:"LI" ~line:1 ~column:3 (Expected Slot_a);
  asm_error ~text:"LI r0" ~line:1 ~column:6 (Expected Constant);
  asm_error ~text:"LI r0 ; k" ~line:1 ~column:7 (Expected Constant);
  asm_error ~text:"LI r0 3" ~line:1 ~column:7 Expected_comma;
  asm_error ~text:"LI r0,,3" ~line:1 ~column:7 (Expected Constant);
  asm_error ~text:"LI x0,3" ~line:1 ~column:4 (Expected Slot_a);
  asm_error ~text:"LI r,3" ~line:1 ~column:4 (Expected Slot_a);
  asm_error ~text:"LI r01,3" ~line:1 ~column:4 (Expected Slot_a);
  asm_error ~text:"LI r256,3" ~line:1 ~column:4 (Out_of_range Slot_a);
  asm_error ~text:"LI r0,65536" ~line:1 ~column:7 (Out_of_range Constant);
  asm_error ~text:"LI r0,1234567890" ~line:1 ~column:7 (Out_of_range Constant);
  asm_error ~text:"LI r0,+3" ~line:1 ~column:7 (Expected Constant);
  asm_error ~text:"JMP 4" ~line:1 ~column:5 (Expected Delta);
  asm_error ~text:"JMP -0" ~line:1 ~column:5 (Expected Delta);
  asm_error ~text:"JMP +-1" ~line:1 ~column:5 (Expected Delta);
  asm_error ~text:"JMP +32768" ~line:1 ~column:5 (Out_of_range Delta);
  asm_error ~text:"JMP -32769" ~line:1 ~column:5 (Out_of_range Delta);
  asm_error ~text:"RET r5,0" ~line:1 ~column:5 Slot_without_words;
  asm_error ~text:"MOV r1,r2,r3" ~line:1 ~column:10 Expected_end_of_line;
  asm_error ~text:"NOP r0" ~line:1 ~column:5 Expected_end_of_line;
  asm_error ~text:"LDF r0,r1,4,256" ~line:1 ~column:13 (Out_of_range Word_index);
  asm_error ~text:"LDE r0,r1,4,r256" ~line:1 ~column:13 (Out_of_range Index_slot);
  asm_error ~text:"LDW r0,r300,8,0" ~line:1 ~column:8 (Out_of_range Slot_b);
  asm_error ~text:"LDW r0,r1,0,0" ~line:1 ~column:11 (Out_of_range Width);
  asm_error ~text:"LDW r0,r1,65,0" ~line:1 ~column:11 (Out_of_range Width);
  asm_error ~text:"LDW r0,r1,8,1024" ~line:1 ~column:13 (Out_of_range Displacement);
  (* The leftmost error is reported, whatever its kind. *)
  asm_error ~text:"MOV r999,x" ~line:1 ~column:5 (Out_of_range Slot_a);
  asm_error ~text:"MOV r9999999999,x" ~line:1 ~column:5 (Out_of_range Slot_a);
  asm_error
    ~text:("NOP" ^ String.make 100_000 ',')
    ~line:1
    ~column:4
    Expected_end_of_line;
  asm_error ~text:"NOP\nNOP x \x01" ~line:2 ~column:5 Expected_end_of_line

let blanks_and_comments () =
  let text = "  LI\tr0 , 3 ; load\n\t; a comment alone\n\nHALT r0;end" in
  Alcotest.check
    code_result
    "blanks and comments"
    (Ok (bytes_of_hex [ "01 00 03 00"; "07 00" ]))
    (Asm.assemble text)

let error_messages () =
  let message text =
    match Asm.assemble text with
    | Ok _ -> Alcotest.fail "assembled"
    | Error error -> Asm.describe error
  in
  Alcotest.(check string)
    "slot"
    "line 1, column 4: out of range: expected a slot, r0 to r255"
    (message "LI r256,3");
  Alcotest.(check string)
    "delta"
    "line 1, column 5: expected a delta with its sign, -32768 to +32767"
    (message "JMP 4");
  Alcotest.(check string)
    "constant"
    "line 1, column 6: expected a constant, 0 to 65535"
    (message "LI r0");
  Alcotest.(check string)
    "refusal"
    "unused_field_nonzero at PC 0"
    (Dis.describe (Instruction { pc = 0; reason = Unused_field_nonzero }))

(* Both ends of an operand's range: at one of them its text is longest. *)
let bound_values operand =
  let { Instruction.low; high } = Instruction.range operand in
  [ low; high ]

let check_line_fits ~per_byte_limit t =
  let line_bytes = String.length (Dis.line t) + 1 in
  let code_bytes = Instruction.length t in
  if line_bytes > per_byte_limit * code_bytes then
    Alcotest.failf "%s takes %d bytes for %d of code" (Dis.line t) line_bytes code_bytes

let source_bound_admits_any_listing () =
  let per_byte_limit = Asm.max_source_bytes / Image.max_code_bytes in
  List.iter
    (fun opcode ->
      List.iter
        (fun assignment ->
          check_line_fits ~per_byte_limit (make_exn opcode assignment))
        (assignments_over bound_values opcode))
    Isa.opcode_list

(* Random instructions, with operands drawn often from the ends of their
   ranges. *)
let operand_gen (operand : Instruction.operand) =
  let { Instruction.low; high } = Instruction.range operand in
  let edges =
    List.filter
      (fun v -> low <= v && v <= high)
      [ low; low + 1; 0; high - 1; high ]
  in
  Gen.map
    (fun value -> (operand, value))
    (Gen.oneof [ Gen.int_range low high; Gen.oneof_list edges ])

(* A counted A drawn with a count of 0 is made 0, the one A it may have. *)
let instruction_of_opcode opcode =
  let make assignment =
    match Instruction.make opcode (fun o -> List.assoc o assignment) with
    | Ok t -> t
    | Error _ ->
      make_exn opcode
        ((Instruction.Slot_a, 0) :: List.remove_assoc Instruction.Slot_a assignment)
  in
  Gen.map make
    (Gen.flatten_list (List.map operand_gen (Instruction.operands opcode)))

let instruction_gen =
  Gen.bind (Gen.oneof_list Isa.opcode_list) instruction_of_opcode

let program_gen = Gen.list_size (Gen.int_range 0 40) instruction_gen

let listing program =
  String.concat "" (List.map (fun t -> Dis.line t ^ "\n") program)

let round_trip =
  QCheck2.Test.make
    ~name:"text to bytes to text, and bytes to text to bytes"
    ~count:2000
    ~print:listing
    program_gen
    (fun program ->
      let text = listing program in
      let code = String.concat "" (List.map Instruction.encode program) in
      Asm.assemble text = Ok code && Dis.disassemble code = Ok text)

let () =
  Alcotest.run
    "code"
    [ ( "programs",
        [ Alcotest.test_case "the golden program" `Quick golden_program;
          Alcotest.test_case "the specification's programs" `Quick specified_programs ] );
      ( "encoding",
        [ Alcotest.test_case "one encoding" `Quick one_encoding;
          Alcotest.test_case "every value of each byte" `Quick every_value_of_each_byte;
          Alcotest.test_case "deltas" `Quick deltas;
          Alcotest.test_case "decoder refusals" `Quick decoder_refusals ] );
      ( "assembler",
        [ Alcotest.test_case "errors" `Quick assembler_errors;
          Alcotest.test_case "blanks and comments" `Quick blanks_and_comments;
          Alcotest.test_case "messages" `Quick error_messages;
          Alcotest.test_case
            "the source bound admits any listing"
            `Quick
            source_bound_admits_any_listing ] );
      ( "round trip",
        [ QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 13 |])
            round_trip ] ) ]
