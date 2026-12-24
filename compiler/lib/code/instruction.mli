(** An instruction and its encoding as bytes. *)

(** An instruction: its opcode and the value of each operand of
    [operands opcode], in that order, a delta and an addend signed and every
    other value zero-extended.  Every value is within its operand's range.  Only [make]
    and [decode] build one, so [encode] is total. *)
type t = private {
  opcode : Isa.opcode;
  values : int list;
}

(** The operands an instruction's opcode names: slot A, slot B, an immediate
    in the last operand field that the row names (a number, its range judged
    by admission), a constant k, a branch delta s (in bytes, from the first
    byte of the instruction), a function ID (admission judges it against the
    function table), a shape ID (admission judges it against the shape table
    and the row's kinds) and a field's word index (admission judges it
    against the shape's payload), a message's descriptor number, the slot of
    an element's index, and a window load's width (1 to 64) and displacement
    in bits, which share one trailing unit, every value of which names a
    window. *)
type operand =
  | Slot_a
  | Slot_b
  | Immediate
  | Constant
  | Delta
  | Function
  | Shape
  | Descriptor
  | Need  (** the number of a need of the image, whose kind has the operation *)
  | Word_index
  | Addend  (** the constant added to a field, of one byte *)
  | Index_slot  (** the slot of an element's index *)
  | Operation
  | Width
  | Displacement

(** [operands opcode] is the operands of the opcode, in the order an
    instruction is written and its bytes hold them. *)
val operands : Isa.opcode -> operand list

(** The values an operand can take, from [low] to [high]. *)
type range = { low : int; high : int }

val range : operand -> range

(** [make opcode value] is the instruction whose operands take the values
    [value o], for each operand [o] of the opcode, or [Error o] for
    the first operand whose value is outside its range, or [Error Slot_a]
    when a return or a tail call moves no words and its slot is not 0.
    [value] is asked only for those operands. *)
val make : Isa.opcode -> (operand -> int) -> (t, operand) result

(** [value t operand] is the value of [operand] in [t].
    @raise Invalid_argument when the opcode of [t] has no such operand. *)
val value : t -> operand -> int

(** [length t] is the count of bytes of [t], which its opcode alone gives. *)
val length : t -> int

(** [encode t] is the bytes of [t]: its opcode, a byte for each of its
    operand fields and the bytes of its trailing kind. *)
val encode : t -> string

(** [decode code ~pc] is the instruction whose first byte is at [pc], which
    is below the length of [code], or the first rule, in rank order, that its
    bytes break among the three rules on encoding: undefined_opcode,
    truncated_instruction, unused_field_nonzero. *)
val decode : string -> pc:int -> (t, Isa.reason) result
