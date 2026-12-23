(* Tests of the encoder, the decoder, the assembler and the disassembler.

   Code is written here as lists of code units in hex, as spec/isa writes it,
   and packed into little-endian bytes with Buffer.add_uint16_le, independently
   of Code_units.

   - Programs of spec/isa: their text assembles to their
     units and their units disassemble to their text.
   - One encoding:
     for every opcode, with operands 0, 15, 16 and 255, view bases 15, 253
     and 254, and the ends of each immediate's range, make, encode and
     decode agree, and so do the text and the bytes.
   - Every first unit: the 65,536 values as the first unit, alone and after
     the prefixes FF11, FF00, FFF0 and FF0F, and followed by as many zero
     units as the longest trailing kind has, decode exactly when they begin
     the encoding of an instruction, and to that instruction.  The oracle
     is the encoder run over every opcode and every pair of slot operands:
     it checks the decoder's rules and their order against the encoder,
     but shares the field layout with it, which the hex programs above pin.
   - Refusals of the decoder, in rank order at one PC, and the errors of
     the assembler, each with its line and column.
   - The bound on the source admits the text of any code section: every
     slot value, and both ends of each immediate's range.
   - A property over random programs: text to units to text is the
     identity, and so is units to text to units.  Fixed seed. *)

module Gen = QCheck2.Gen

let units_bytes units =
  let bytes = Buffer.create 16 in
  List.iter (Buffer.add_uint16_le bytes) units;
  Buffer.contents bytes

let instruction =
  Alcotest.testable
    (fun formatter t -> Format.pp_print_string formatter (Dis.line t))
    ( = )

let printed describe = Alcotest.of_pp (fun formatter value ->
    Format.pp_print_string formatter (describe value))

let code_result = Alcotest.(result string (printed Asm.describe))

let text_result = Alcotest.(result string (printed Dis.describe))

let hex units = String.concat " " (List.map (Printf.sprintf "%04X") units)

let check_program ~name ~text ~units =
  let bytes = units_bytes units in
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
      "LI r0,3\nLI r1,0\nLI r2,1\nADD r1,r0\nSUB r0,r2\nJNZ r0,-4\nHALT r1\n"
    ~units:
      [ 0x0100; 0x0003; 0x0110; 0x0000; 0x0120; 0x0001; 0x0310; 0x0402;
        0x0500; 0xFFFC; 0x0710 ]

let wide_programs () =
  check_program
    ~name:"wide_frame"
    ~text:
      "LI r255,5\nMOV r200,r255\nADD r16,r200\nJNZ r16,+1\nNOP\nHALT r16\n"
    ~units:
      [ 0xFFF0; 0x01F0; 0x0005; 0xFFCF; 0x028F; 0xFF1C; 0x0308; 0xFF10;
        0x0500; 0x0001; 0x0000; 0xFF10; 0x0700 ];
  check_program
    ~name:"LDW over r254"
    ~text:"LDW r0,r254,8,0\nHALT r0\n"
    ~units:[ 0xFF0F; 0x400E; 0x0007; 0x0700 ];
  check_program
    ~name:"LDW of 64 bits at 4, 1 bit at 1023"
    ~text:"LDW r4,r1,64,4\nLDW r0,r1,1,1023\nHALT r0\n"
    ~units:[ 0x4041; 0x013F; 0x4001; 0xFFC0; 0x0700 ];
  check_program
    ~name:"REV and REV64"
    ~text:"REV r1,3\nREV64 r3,8\nHALT r0\n"
    ~units:[ 0xDE13; 0xDF38; 0x0700 ];
  check_program
    ~name:"the finite-run programs"
    ~text:"ENTER r0\nLEAVE\nLI r0,7\nYIELD\nJMP +0\n"
    ~units:
      [ 0x0900; 0x0A00; 0x0100; 0x0007; 0x0800; 0x0600; 0x0000 ];
  (* Rows of the integers in spec/isa's cases: immediates in B (31 with a
     prefix), the load of a high half, slot operands in both fields. *)
  check_program
    ~name:"integers"
    ~text:
      "LI r0,128\nSEXT r0,8\nSAR r0,1\nZEXT r0,8\nLI r1,65408\nLIH r1,65535\n\
       SHL r2,31\nDIV r3,r4\nSARV r5,r6\nFITS r7,0\nHALT r0\n"
    ~units:
      [ 0x0100; 0x0080; 0xC208; 0x1C01; 0xC308; 0x0110; 0xFF80; 0xC610;
        0xFFFF; 0xFF01; 0x1B2F; 0x1634; 0x1F56; 0xC470; 0x0700 ];
  (* The second forms: pairs in both fields (one at 254 with a prefix), a
     comparison, a shift by 63 with a prefix, a shift by a count in one
     slot, a fit of a pair. *)
  check_program
    ~name:"64-bit integers"
    ~text:
      "ADD64 r0,r2\nMULO64 r254,r252\nLT64 r1,r0\nSHL64 r2,63\n\
       SHLV64 r4,r5\nFITU64 r6,0\nHALT r0\n"
    ~units:
      [ 0xC702; 0xFFFF; 0xCCEC; 0xDA10; 0xFF03; 0xD32F; 0xD645; 0xDD60;
        0x0700 ];
  (* The float rows: f32 operands in words, a square root that reads only
     B, real pairs (one at 254 with a prefix), a real square root writing a
     pair, a real comparison. *)
  check_program
    ~name:"floats"
    ~text:
      "FADD r0,r1\nFSQRT r2,r3\nFLE r4,r5\nFADD64 r254,r252\nFSQRT64 r6,r8\n\
       FLT64 r10,r12\nHALT r0\n"
    ~units:
      [ 0x8001; 0x8423; 0x8745; 0xFFFF; 0x88EC; 0x8C68; 0x8EAC; 0x0700 ];
  (* The conversions into a float: A at its format's width, B at its
     source's, a real result into a pair at 16 from a u64 pair at 254
     under a prefix. *)
  check_program
    ~name:"float conversions"
    ~text:
      "F2D r0,r2\nD2F r4,r0\nI2F r5,r6\nI2D r6,r5\nL2F r8,r10\n\
       UL2D r16,r254\nUL2F r12,r14\nL2D r14,r12\nHALT r0\n"
    ~units:
      [ 0x9002; 0x9140; 0x9256; 0x9365; 0x948A; 0xFF1F; 0x970E; 0x96CE;
        0x95EC; 0x0700 ];
  (* The conversions to an integer, each rounding of each pair of types:
     A at its integer's width, B at its format's, an i64 into a pair at 16
     and at 20 under a prefix, the second from a real pair at 254. *)
  check_program
    ~name:"float conversions to integers"
    ~text:
      "F2IM r0,r1\nF2IP r1,r0\nF2IZ r2,r3\nF2IN r3,r2\nD2IM r4,r6\n\
       D2IP r5,r6\nD2IZ r7,r8\nD2IN r9,r10\nF2LM r10,r12\nF2LP r12,r13\n\
       F2LZ r14,r15\nF2LN r16,r1\nD2LM r2,r4\nD2LP r4,r6\nD2LZ r6,r8\n\
       D2LN r20,r254\nHALT r0\n"
    ~units:
      [ 0x9801; 0x9910; 0x9A23; 0x9B32; 0x9C46; 0x9D56; 0x9E78; 0x9F9A;
        0xA0AC; 0xA1CD; 0xA2EF; 0xFF10; 0xA301; 0xA424; 0xA546; 0xA668;
        0xFF1F; 0xA74E; 0x0700 ];
  (* Rounding to an integral value, each rounding in each format: A and B
     at the format's width, an f32 in place, a real pair in place at 6 and
     at 16 under a prefix from a pair at 254. *)
  check_program
    ~name:"float roundings to integral values"
    ~text:
      "FRIM r0,r1\nFRIP r2,r2\nFRIZ r3,r4\nFRIN r15,r14\n\
       FRIM64 r4,r6\nFRIP64 r6,r6\nFRIZ64 r8,r10\n\
       FRIN64 r16,r254\nHALT r0\n"
    ~units:
      [ 0xA801; 0xA922; 0xAA34; 0xABFE; 0xAC46; 0xAD66; 0xAE8A; 0xFF1F;
        0xAF0E; 0x0700 ];
  (* Returns: three words from slot 1, thirteen from slot 16 under a
     prefix, and none, whose A is then 0. *)
  check_program
    ~name:"returns"
    ~text:"RET r1,3\nRET r16,13\nRET r0,0\n"
    ~units:[ 0x2213; 0xFF10; 0x220D; 0x2200 ];
  (* Calls: a record slot and a function ID; a tail call of two words, of
     thirteen from slot 16 under a prefix, and of none to the last ID. *)
  check_program
    ~name:"calls"
    ~text:
      "CALL r2,1\nTAILCALL r2,2,0\nTAILCALL r16,13,7\nTAILCALL r0,0,65535\n\
       RET r0,0\n"
    ~units:
      [ 0x2020; 0x0001; 0x2122; 0x0000; 0xFF10; 0x210D; 0x0007; 0x2100; 0xFFFF;
        0x2200 ];
  (* Closure calls: one unit each, no trailing unit; a CALLC naming its
     record slot, the closure in the slot above it, under a prefix too; a
     TAILCALLC of two words and of thirteen. *)
  check_program ~name:"closure calls"
    ~text:"CALLC r1\nTAILCALLC r1,2\nCALLC r16\nTAILCALLC r4,13\n"
    ~units:[ 0x2310; 0x2412; 0xFF10; 0x2300; 0x244D ];
  (* Named language faults (spec/isa's faults case): the number in B, A
     unused, the ends of the range and Bounds. *)
  check_program ~name:"faults" ~text:"FAULT 1\nFAULT 10\nFAULT 3\n"
    ~units:[ 0x7001; 0x700A; 0x7003 ];
  (* The object family's first rows, as spec/isa's fields case writes them:
     a tag load; field loads and a store of three units, the word, a shape
     ID and a word index; lengths of two units, the word and a shape ID; a
     field load of four units under a prefix. *)
  check_program
    ~name:"objects"
    ~text:
      "TAG r0,r1\nLDF r0,r1,4,1\nSTF r0,r1,5,0\nLEN r0,r1,7\nLEN r0,r1,8\n\
       LDF r0,r1,9,0\nLDF r17,r1,4,1\nHALT r0\n"
    ~units:
      [ 0x3001; 0x3101; 0x0004; 0x0001; 0x3201; 0x0005; 0x0000; 0x3301;
        0x0007; 0x3301; 0x0008; 0x3101; 0x0009; 0x0000; 0xFF10; 0x3111;
        0x0004; 0x0001; 0x0700 ];
  (* Static allocation, as spec/isa's allocation case writes it: a reserve
     of two units, the word and a count of words; allocations of two units,
     the word and a shape ID. Then the largest count, the largest shape ID
     and an allocation of three units under a prefix. *)
  check_program ~name:"allocation"
    ~text:
      "RESERVE 6\nALLOC r0,r1,4\nALLOC r2,r3,5\nALLOC r0,r0,6\n\
       RESERVE 65535\nALLOC r0,r1,65535\nALLOC r17,r33,4\nHALT r0\n"
    ~units:
      [ 0x3400; 0x0006; 0x3501; 0x0004; 0x3523; 0x0005; 0x3500; 0x0006;
        0x3400; 0xFFFF; 0x3501; 0xFFFF; 0xFF12; 0x3511; 0x0004; 0x0700 ];
  (* The heap allocation of computed length, as spec/isa's
     computed_allocation case writes it: two units, the word and an array
     shape ID; three under a prefix. *)
  check_program ~name:"computed allocation"
    ~text:"ALLOCN r0,r0,4\nALLOCN r3,r3,6\nALLOCN r16,r17,4\nHALT r0\n"
    ~units:[ 0x3600; 0x0004; 0x3633; 0x0006; 0xFF11; 0x3601; 0x0004; 0x0700 ];
  (* The region allocation of computed length, as spec/isa's
     region_allocation case writes it: ALLOCN's encoding under its own
     opcode. *)
  check_program ~name:"region allocation"
    ~text:"ALLOCRN r0,r0,4\nALLOCRN r1,r1,6\nALLOCRN r16,r17,4\nHALT r0\n"
    ~units:[ 0x3700; 0x0004; 0x3711; 0x0006; 0xFF11; 0x3701; 0x0004; 0x0700 ];
  (* The region allocation of fixed payload and the checked region
     allocation of computed length, as spec/isa's region_creation case
     writes them: ALLOC's and ALLOCN's encodings under their own opcodes. *)
  check_program ~name:"region creation"
    ~text:"ALLOCR r2,r3,5\nTRYALLOCRN r0,r0,4\nTRYALLOCRN r16,r17,4\nHALT r0\n"
    ~units:[ 0x3B23; 0x0005; 0x3C00; 0x0004; 0xFF11; 0x3C01; 0x0004; 0x0700 ];
  (* The builder rows, as spec/isa's build case writes them: one unit each,
     two under a prefix, the width of a write less one in B. *)
  check_program ~name:"build"
    ~text:
      "BUILDR r0,0\nPUT r1,2\nBUILD r0,1\nPUT64 r19,63\nPUT r1,15\n\
       SEAL r18\nHALT r0\n"
    ~units:
      [ 0x5100; 0x5212; 0x5001; 0xFF13; 0x533F; 0x521F; 0xFF10; 0x5420;
        0x0700 ];
  check_program ~name:"bulk writes of a build"
    ~text:"PUTV r3\nPUTZ r5\nPUTV r253\nPUTZ r16\nHALT r0\n"
    ~units:[ 0x5530; 0x5650; 0xFFF0; 0x55D0; 0xFF10; 0x5600; 0x0700 ];
  (* The compare-and-branch rows and the addition of a constant: two units,
     the word and a delta or a constant; three under a prefix, which widens a
     slot or a compared number.  The constant is printed as the unit it is. *)
  check_program ~name:"compare and branch"
    ~text:
      "JEQ r0,r1,-2\nJLT r20,r1,+0\nJEQI r0,15,+0\nJLTI r0,255,-3\nJLTI r20,5,+2\n\
       ADDOI r1,r0,65535\nADDOI r0,r16,32767\nHALT r0\n"
    ~units:
      [ 0xB001; 0xFFFE; 0xFF10; 0xB141; 0x0000; 0xB20F; 0x0000; 0xFF0F;
        0xB30F; 0xFFFD; 0xFF10; 0xB345; 0x0002; 0xB410; 0xFFFF; 0xFF01;
        0xB400; 0x7FFF; 0x0700 ];
  (* Element loads and stores, as spec/isa's elements case writes them: three
     units, the word, an array or vector shape ID and the slot of the index;
     four under a prefix. *)
  check_program ~name:"elements"
    ~text:"LDE r3,r4,4,r5\nSTE r3,r4,4,r5\nLDE r3,r0,5,r1\nLDE r0,r4,7,r5\nLDE r17,r18,4,r19\nHALT r0\n"
    ~units:
      [ 0x3834; 0x0004; 0x0005; 0x3934; 0x0004; 0x0005; 0x3830; 0x0005; 0x0001; 0x3804; 0x0007;
        0x0005; 0xFF11; 0x3812; 0x0004; 0x0013; 0x0700 ];
  (* Element loads and stores of one word, as spec/isa's word_elements case
     writes them: the units of an element row. *)
  check_program ~name:"word elements"
    ~text:"LDEW r3,r0,4,r5\nLDEW r5,r1,5,r2\nSTEW r3,r0,4,r5\nLDEW r19,r18,4,r17\nHALT r0\n"
    ~units:
      [ 0x3D30; 0x0004; 0x0005; 0x3D51; 0x0005; 0x0002; 0x3E30; 0x0004; 0x0005;
        0xFF11; 0x3D32; 0x0004; 0x0011; 0x0700 ];
  (* The freeze, as spec/isa's freeze case writes it: two units, the word
     and the vector shape ID; three under a prefix, which widens only A. *)
  check_program ~name:"freeze" ~text:"FREEZE r2,5\nFREEZE r17,5\nHALT r0\n"
    ~units:[ 0x3A20; 0x0005; 0xFF10; 0x3A10; 0x0005; 0x0700 ]

(* The values each operand takes in the one-encoding test. *)
let sample_values (operand : Instruction.operand) =
  match operand with
  | Slot_a -> [ 0; 15; 16; 255 ]
  | Slot_b -> [ 0; 15; 16; 253; 254; 255 ]
  | Immediate -> [ 0; 15; 16; 31; 32; 255 ]
  | Constant -> [ 0; 1; 31; 32; 65535 ]
  | Delta -> [ -32768; -1; 0; 1; 32767 ]
  | Function -> [ 0; 1; 65535 ]
  | Shape -> [ 0; 4; 65535 ]
  | Descriptor | Need -> [ 0; 1; 65535 ]
  | Word_index | Index_slot | Operation -> [ 0; 1; 65535 ]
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

let code_of units =
  match Code_units.of_bytes (units_bytes units) with
  | Some code -> code
  | None -> Alcotest.failf "%s: not a code section" (hex units)

let check_decodes ~name units expected =
  match Instruction.decode (code_of units) ~pc:0 with
  | Ok { instruction = decoded; length } ->
    Alcotest.check instruction name expected decoded;
    Alcotest.(check int) (name ^ ": length") (List.length units) length
  | Error reason ->
    Alcotest.failf "%s: refused with %s" name (Isa.reason_info reason).name

let check_one_encoding t =
  let units = Instruction.encode t in
  let bytes = units_bytes units in
  let line = Dis.line t in
  check_decodes ~name:line units t;
  Alcotest.check code_result line (Ok bytes) (Asm.assemble line);
  Alcotest.check text_result line (Ok (line ^ "\n")) (Dis.disassemble bytes)

let one_encoding () =
  List.iter
    (fun opcode ->
      List.iter
        (fun assignment -> check_one_encoding (make_exn opcode assignment))
        (assignments_over sample_values opcode))
    Isa.opcode_list

let all_slots operand_used =
  if operand_used then List.init 256 Fun.id else [ 0 ]

let trailing_count (trailing : Isa.trailing) = (Isa.trailing_info trailing).unit

(* The units after an instruction word, the most of any kind. *)
let longest_trailing =
  List.fold_left (fun most k -> max most (trailing_count k)) 0 Isa.trailing_list

(* The units of an encoding before its trailing units. *)
let leading_units opcode units =
  let kept =
    List.length units - trailing_count (Isa.opcode_info opcode).trailing
  in
  List.filteri (fun i _ -> i < kept) units

(* Every instruction with an immediate of 0, keyed by its leading units. *)
let leading_units_table () =
  let table = Hashtbl.create 1_200_000 in
  let add opcode a b =
    let assignment =
      [ (Instruction.Slot_a, a); (Slot_b, b); (Immediate, b); (Constant, 0);
        (Delta, 0); (Function, 0); (Shape, 0); (Descriptor, 0); (Need, 0);
        (Word_index, 0); (Index_slot, 0); (Operation, 0); (Width, 1);
        (Displacement, 0) ]
    in
    match Instruction.make opcode (fun operand -> List.assoc operand assignment) with
    | Error _ -> ()
    | Ok t ->
      let units = Instruction.encode t in
      Hashtbl.replace table (leading_units opcode units) (t, List.length units)
  in
  let add_opcode opcode =
    let operands = Instruction.operands opcode in
    List.iter
      (fun a ->
        List.iter (fun b -> add opcode a b)
          (all_slots
             (List.mem Instruction.Slot_b operands
             || List.mem Instruction.Immediate operands)))
      (all_slots (List.mem Instruction.Slot_a operands))
  in
  List.iter add_opcode Isa.opcode_list;
  table

let check_first_unit table leading =
  let code = code_of (leading @ List.init longest_trailing (Fun.const 0)) in
  let name = hex leading in
  match (Hashtbl.find_opt table leading, Instruction.decode code ~pc:0) with
  | Some (t, length), Ok decoded ->
    Alcotest.check instruction name t decoded.instruction;
    Alcotest.(check int) (name ^ ": length") length decoded.length
  | None, Error _ -> ()
  | Some _, Error reason ->
    Alcotest.failf "%s: refused with %s" name (Isa.reason_info reason).name
  | None, Ok decoded ->
    Alcotest.failf "%s: decoded as %s" name (Dis.line decoded.instruction)

let every_first_unit () =
  let table = leading_units_table () in
  let prefixes = [ []; [ 0xFF11 ]; [ 0xFF00 ]; [ 0xFFF0 ]; [ 0xFF0F ] ] in
  for unit = 0 to 0xFFFF do
    List.iter
      (fun prefix -> check_first_unit table (prefix @ [ unit ]))
      prefixes
  done

let refused ~units ~reason ~pc =
  let expected = Dis.Instruction { pc; reason } in
  Alcotest.check
    text_result
    (hex units)
    (Error expected)
    (Dis.disassemble (units_bytes units))

let decoder_refusals () =
  (* A redundant prefix, and the same code without it. *)
  refused ~units:[ 0xFF00; 0x0310; 0x0700 ] ~reason:Redundant_prefix ~pc:0;
  check_program
    ~name:"ADD, HALT"
    ~text:"ADD r1,r0\nHALT r0\n"
    ~units:[ 0x0310; 0x0700 ];
  refused ~units:[ 0xFF11 ] ~reason:Truncated_instruction ~pc:0;
  refused ~units:[ 0xFF11; 0xFF11; 0x0700 ] ~reason:Undefined_opcode ~pc:0;
  refused ~units:[ 0x2F00 ] ~reason:Undefined_opcode ~pc:0;
  refused ~units:[ 0x0100 ] ~reason:Truncated_instruction ~pc:0;
  refused ~units:[ 0x0000; 0x0100 ] ~reason:Truncated_instruction ~pc:1;
  (* Two rules at one PC: the lower rank is reported. *)
  refused ~units:[ 0xFF00; 0x0100 ] ~reason:Truncated_instruction ~pc:0;
  refused ~units:[ 0xFF00; 0x0001 ] ~reason:Redundant_prefix ~pc:0;
  refused ~units:[ 0x0001 ] ~reason:Unused_field_nonzero ~pc:0;
  refused ~units:[ 0xFF01; 0x0700 ] ~reason:Unused_field_nonzero ~pc:0;
  refused ~units:[ 0x0610; 0x0000 ] ~reason:Unused_field_nonzero ~pc:0;
  (* The code ends inside a field, after its shape ID and before its word
     index: alone and under a prefix. *)
  refused ~units:[ 0x3101; 0x0004 ] ~reason:Truncated_instruction ~pc:0;
  refused ~units:[ 0xFF10; 0x3111; 0x0004 ] ~reason:Truncated_instruction
    ~pc:0;
  Alcotest.check text_result "no units" (Ok "") (Dis.disassemble "");
  Alcotest.check
    text_result
    "half a unit"
    (Error Dis.Code_section_size)
    (Dis.disassemble "\x00\x07\x00")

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
  asm_error ~text:"MOV r1,r2,r3" ~line:1 ~column:10 Expected_end_of_line;
  asm_error ~text:"NOP r0" ~line:1 ~column:5 Expected_end_of_line;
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
    (Ok (units_bytes [ 0x0100; 0x0003; 0x0700 ]))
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
    "redundant_prefix at PC 0"
    (Dis.describe (Instruction { pc = 0; reason = Redundant_prefix }))

(* Every slot, and both ends of an immediate's range: the line of an
   instruction is longest for one of them, among those of its length in
   units. *)
let bound_values (operand : Instruction.operand) =
  let { Instruction.low; high } = Instruction.range operand in
  match operand with
  | Slot_a | Slot_b | Immediate -> List.init (high - low + 1) (fun i -> low + i)
  | Constant | Delta | Function | Shape | Descriptor | Need | Word_index | Index_slot | Operation | Width | Displacement ->
    [ low; high ]

let check_line_fits ~per_unit_limit t =
  let line_bytes = String.length (Dis.line t) + 1 in
  let units = List.length (Instruction.encode t) in
  if line_bytes > per_unit_limit * units then
    Alcotest.failf
      "%s takes %d bytes for %d units"
      (Dis.line t)
      line_bytes
      units

let source_bound_admits_any_listing () =
  let per_unit_limit = Asm.max_source_bytes / Image.max_code_units in
  List.iter
    (fun opcode ->
      List.iter
        (fun assignment ->
          check_line_fits ~per_unit_limit (make_exn opcode assignment))
        (assignments_over bound_values opcode))
    Isa.opcode_list

(* Random instructions, with operands drawn often from the ends of their
   ranges and the edge of the WIDE prefix. *)
let operand_gen (operand : Instruction.operand) =
  let { Instruction.low; high } = Instruction.range operand in
  let edges =
    List.filter
      (fun v -> low <= v && v <= high)
      [ low; low + 1; 0; 15; 16; high - 1; high ]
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
    ~name:"text to units to text, and units to text to units"
    ~count:2000
    ~print:listing
    program_gen
    (fun program ->
      let text = listing program in
      let units = units_bytes (List.concat_map Instruction.encode program) in
      Asm.assemble text = Ok units && Dis.disassemble units = Ok text)

let () =
  Alcotest.run
    "code"
    [ ( "programs",
        [ Alcotest.test_case "the golden program" `Quick golden_program;
          Alcotest.test_case "the wide programs" `Quick wide_programs ] );
      ( "encoding",
        [ Alcotest.test_case "one encoding" `Quick one_encoding;
          Alcotest.test_case "every first unit" `Quick every_first_unit;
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
