(** An instruction in its one normal form, and its encoding as code units. *)

(** An instruction: its opcode, the operands [a] and [b], the value [imm]
    of its first trailing unit, zero-extended for k, a function ID and a
    shape ID and signed for s, and the value [index] of its second, a
    field's word index.  Every operand is within its range and every field
    that the opcode does not use is 0.  Only [make] and [decode] build one,
    so [encode] is total, and a field has its shape ID and its word index
    both or is not made. *)
type t = private {
  opcode : Isa.opcode;
  a : int;
  b : int;
  imm : int;
  index : int;
}

(** The operands an instruction's opcode names: slot A, slot B, an
    immediate in B (a number, its range judged by admission), a trailing
    constant k (zero-extended), a trailing branch delta s (signed, in code
    units from the end of the instruction), a trailing function ID
    (zero-extended; admission judges it against the function table), a
    trailing shape ID (zero-extended; admission judges it against the
    shape table and the row's kinds) and a field's word index, the unit
    after its shape ID (zero-extended; admission judges it against the
    shape's payload), and a window load's width (1 to 64) and displacement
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
  | Index_slot  (** the slot of an element's index *)
  | Operation
  | Width
  | Displacement

(** [operands opcode] is the operands of the opcode, in the order an
    instruction is written: A, B, then the trailing unit. *)
val operands : Isa.opcode -> operand list

(** The values an operand can take, from [low] to [high]. *)
type range = { low : int; high : int }

val range : operand -> range

(** [make opcode value] is the instruction whose operands take the values
    [value o], for each operand [o] of the opcode, or [Error o] for
    the first operand whose value is outside its range.  [value] is asked
    only for those operands. *)
val make : Isa.opcode -> (operand -> int) -> (t, operand) result

(** [encode t] is the code units of [t]: a WIDE prefix exactly when an
    operand is above what its field holds, the instruction word, and the
    trailing units of the opcode's kind. *)
val encode : t -> int list

(** An instruction read from code, and its length in units, its prefix
    included. *)
type decoded = { instruction : t; length : int }

(** [decode units ~pc] reads the instruction that starts at [pc], which is
    below [Code_units.count units], or the first rule, in rank order, that
    its units break among the four rules on encoding: undefined_opcode,
    truncated_instruction, redundant_prefix, unused_field_nonzero. *)
val decode : Code_units.t -> pc:int -> (decoded, Isa.reason) result
