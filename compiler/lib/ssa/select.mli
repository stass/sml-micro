(** Instruction selection (design 9, "Integers"; design 8, "SSA and
    slots"): the steps a leaf computation runs as, and how a switch by
    constants compares.  It is the one place that decides which operands an
    instruction reads from a slot, by the B role (spec/isa) of each opcode
    it picks: slot assignment places the words that need, Slots_check
    checks them, and emission writes the steps.  A constant that a step
    reads from a slot is loaded into the instruction's scratch words first;
    one that an opcode's B holds as an immediate takes no word. *)

(** What a step's B field gives it, by its opcode's B role. *)
type second =
  | Value of { var : Core_name.var; word : int }
      (** B reads a slot: [var]'s words from word [word], as many as the
          role reads *)
  | Scratch of int
      (** B reads a slot: the instruction's scratch words from this
          offset *)
  | Immediate of int  (** B holds this number *)

(** One step: A is the result's place from word [word]. *)
type step = { opcode : Isa.opcode; word : int; second : second }

(** A leaf computation in the two-address form of design 9: the first
    [placed] words of [first] are put at the result's place, copied from
    its slots or loaded when it is a constant; the words of the [scratch]
    constants are loaded, in order, into the scratch words; then [steps]
    run in order.  A constant first operand takes no scratch word, and
    neither does the constant of a commutative operation, which selection
    makes [first]. *)
type t = {
  first : Core_ir.operand;
  placed : int;
  scratch : Core_ir.constant list;
  steps : step list;
}

(** [computation layout computation] is the selection of an operation or
    an integer operation, and of a conversion's first operand; None for a
    call or a constructor, whose operands go where the calling convention
    or the layout puts them.  A conversion's steps (design 9,
    "Conversions") are fits, extensions and moves on the result's own
    words, and a narrowing fit of a 64-bit value that reads the source
    pair in place; they are selected with emission (tracker
    select_conversion_steps), so its [steps] is empty here and only its
    [first] and [placed] bind. *)
val computation : Layout.t -> Core_ir.computation -> t option

(** The scratch words [t] loads: the words of its [scratch] constants. *)
val scratch_words : Layout.t -> t -> int

(** The values [t]'s steps read from their own slots once [first] is
    placed, so no load may write over them. *)
val step_values : t -> Core_name.var list

(** How a switch compares its subject with its cases' constants. *)
type switch =
  | Static  (** a subject of one value or a constant: the case is known *)
  | Branch  (** a [bool] subject: a branch on its slot *)
  | Compare of Isa.opcode
      (** each case's constant is loaded into the switch's scratch words,
          A of [opcode], which compares it with the subject in B *)
  | Constructors
      (** a datatype subject by its constructors, read by its layout *)

val switch : Layout.t -> Core_ir.operand -> Ssa_ir.case list -> switch

(** The scratch words a switch takes: as many as A of its comparison
    reads, and none for any other switch. *)
val switch_words : switch -> int

(** The leaf type of an operand. *)
val operand_leaf : Core_ir.operand -> Core_type.leaf
