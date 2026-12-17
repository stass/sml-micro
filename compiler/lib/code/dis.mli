(** The disassembler: a code section as instruction text, one instruction
    per line, in the one spelling the assembler reads. *)

(** Why a code section has no text. *)
type refusal =
  | Code_section_size
      (** The image rule: the bytes are not a whole number of code units, or
          hold more units than a code section may. *)
  | Instruction of { pc : int; reason : Isa.reason }
      (** The instruction at [pc] breaks a rule on encoding. *)

(** [operand_text operand value] is the spelling of one operand: r and the
    number of a slot, a constant in decimal, a delta in decimal with its
    sign. *)
val operand_text : Instruction.operand -> int -> string

(** [line t] is the spelling of [t]: its mnemonic, then its operands
    separated by commas, with no newline. *)
val line : Instruction.t -> string

(** [instructions units] is each instruction of [units] with the PC it
    starts at, in order, decoded as [disassemble] decodes them, or the first
    refusal: at the lowest PC. *)
val instructions :
  Code_units.t -> ((int * Instruction.decoded) list, refusal) result

(** [disassemble bytes] is the text of the code section [bytes], each line
    ended by a newline, or the first refusal: at the lowest PC. *)
val disassemble : string -> (string, refusal) result

(** [describe refusal] is one line of text that names the rule, without a
    newline. *)
val describe : refusal -> string
