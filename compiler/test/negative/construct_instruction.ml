(* expect-error: Cannot create values of the private type Instruction.t *)
(* An instruction built outside Instruction.make and Instruction.decode
   could hold an operand out of range, which encode would pack into the
   wrong fields. *)

let wide_nop : Instruction.t =
  { Instruction.opcode = Isa_types.Opcode_nop; values = [ 300 ] }
