(** The assembler: instruction text as a code section. *)

(** What is wrong at a place in the text. *)
type problem =
  | Unexpected_character  (** a byte that no token holds *)
  | Expected_mnemonic  (** not a mnemonic of the instruction table *)
  | Expected of Instruction.operand  (** not the spelling of that operand *)
  | Out_of_range of Instruction.operand
  | Slot_without_words
      (** a slot other than r0 in a return or a tail call of no words *)
  | Expected_comma
  | Expected_end_of_line
  | Code_too_large  (** this line takes the code past its bound *)

(** A line and a column, both from 1; a column counts bytes. *)
type position = { line : int; column : int }

type error = { at : position; problem : problem }

(** The largest source the assembler reads: room for the text of any code
    section in the spelling of Dis. *)
val max_source_bytes : int

(** [assemble text] is the bytes of the code section that [text] spells, or
    the first error.  A line holds at most one instruction; blanks are
    spaces and tabs; a semicolon starts a comment that runs to the end of
    the line. *)
val assemble : string -> (string, error) result

(** [describe error] is one line of text that says where and what, without
    a newline.  It quotes nothing from the source. *)
val describe : error -> string
