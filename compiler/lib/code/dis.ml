(* Dis: a code section as instruction text.

   The section is decoded as the first pass of admission decodes a
   function: from PC 0, each instruction starts where the one before it
   ends, whatever the control flow.  Admitted code tiles each function
   with whole instructions, so decoding the section in one run finds the
   same starts as decoding it function by function.  A unit sequence that
   does not decode has no text: the first refusal is the answer, never a
   partial listing.

   The spelling, which Asm reads back:
     MNEMONIC                        no operand
     MNEMONIC op,op,...              one space, then operands in the order
                                     of Instruction.operands, no blanks
   A slot is r and its number (r0, r255); a constant k, a function ID, a
   shape ID and a word index are decimal numbers (64), a field's shape ID
   then its word index (LDF r0,r1,4,1); a delta s always has its sign (+0,
   +1, -4).  Numbers have no
   leading zero.  Every name and number comes from the tables and the
   instruction, so the text holds nothing read from the input as text.

   Entry points: [disassemble]; [instructions], for the listing of a
   build.  Callers: Cli; Listing; tests. *)

type refusal =
  | Code_section_size
  | Instruction of { pc : int; reason : Isa.reason }

let operand_text (operand : Instruction.operand) value =
  match operand with
  | Slot_a | Slot_b | Index_slot -> "r" ^ Int.to_string value
  | Immediate | Constant | Function | Shape | Descriptor | Need | Word_index | Operation | Width | Displacement ->
    Int.to_string value
  | Delta when value < 0 -> Int.to_string value
  | Delta -> "+" ^ Int.to_string value

let operand_value (t : Instruction.t) (operand : Instruction.operand) =
  match operand with
  | Slot_a -> t.a
  | Slot_b | Immediate -> t.b
  | Constant | Delta | Function | Shape | Descriptor | Need | Width -> t.imm
  | Word_index | Index_slot | Operation | Displacement -> t.index

let line (t : Instruction.t) =
  let mnemonic = (Isa.opcode_info t.opcode).mnemonic in
  let text operand = operand_text operand (operand_value t operand) in
  match List.map text (Instruction.operands t.opcode) with
  | [] -> mnemonic
  | operands -> mnemonic ^ " " ^ String.concat "," operands

let instructions units =
  let rec from pc decoded =
    if pc >= Code_units.count units then Ok (List.rev decoded)
    else
      match Instruction.decode units ~pc with
      | Error reason -> Error (Instruction { pc; reason })
      | Ok (one : Instruction.decoded) ->
        from (pc + one.length) ((pc, one) :: decoded)
  in
  from 0 []

let listing units =
  Result.map
    (fun decoded ->
      String.concat ""
        (List.map
           (fun (_, (one : Instruction.decoded)) -> line one.instruction ^ "\n")
           decoded))
    (instructions units)

let disassemble bytes =
  match Code_units.of_bytes bytes with
  | None -> Error Code_section_size
  | Some units -> listing units

let describe = function
  | Code_section_size ->
    Printf.sprintf
      "%s: the input is not a whole number of %d-byte code units, or holds \
       more than %d units"
      (Image.form_rule_info Image_types.Code_section_size).name
      Isa.code_unit_bytes
      Image.max_code_units
  | Instruction { pc; reason } ->
    Printf.sprintf "%s at PC %d" (Isa.reason_info reason).name pc
