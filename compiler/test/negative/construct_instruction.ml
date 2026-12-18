(* expect-error: Cannot create values of the private type Instruction.t *)
(* An instruction built outside Instruction.make and Instruction.decode
   could hold an operand out of range, which encode would pack into the
   wrong fields. *)

let wide_nop : Instruction.t =
  { Instruction.opcode = Isa_types.Opcode_nop; a = 300; b = 0; imm = 0;
    index = 0 }
