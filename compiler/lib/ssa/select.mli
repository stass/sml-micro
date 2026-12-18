(** Instruction selection (design 9, "Integers"; design 8, "SSA and
    slots"): the steps a leaf computation runs as, and how a switch
    compares.  It is the one place that decides which operands an
    instruction reads from a slot, by the B role (spec/isa) of each opcode
    it picks: slot assignment places the words that need, Slots_check
    checks them, and emission writes the steps.  A constant that a step
    reads from a slot is loaded into the instruction's scratch words first;
    one that an opcode's B holds as an immediate takes no word.  It also
    names what it does not compile ([not_compiled]): slot assignment
    refuses it with a diagnostic. *)

(** What a step's B field gives it, by its opcode's B role. *)
type second =
  | Value of { var : Core_name.var; word : int }
      (** B reads a slot: [var]'s words from word [word], as many as the
          role reads *)
  | Scratch of int
      (** B reads a slot: the instruction's scratch words from this
          offset *)
  | Result_word of int
      (** B reads a slot: the result's own place, at this word (the low
          word a widening extends into its high word) *)
  | Immediate of int
      (** B holds this number; for [LI], whose B takes none, the number
          its trailing unit loads *)

(** One step: A is the result's place from word [word]. *)
type step = { opcode : Isa.opcode; word : int; second : second }

(** The first [words] words of [operand], put at the result's place. *)
type part = { operand : Core_ir.operand; words : int }

(** A leaf computation in the two-address form of design 9: its [parts]
    are put at the result's place one after another from its first word,
    each copied from its operand's slots or loaded when it is a constant;
    the words of the [scratch] constants are loaded, in order, into the
    scratch words; then [steps] run in order.  An operation's or a
    conversion's one part is its first operand; a constant first operand
    takes no scratch word, and neither does the constant of a commutative
    operation, which selection makes the first, except the bitwise
    operations design 8 gives their other operand first ("A constant
    operand is loaded where its instruction reads it").  A constructor that
    allocates nothing (design 8) is its parts alone: its tag, its payload
    and the zero words its constructor does not use. *)
type t = { parts : part list; scratch : Core_ir.constant list; steps : step list }

(** What selection does not compile: the constructor of a boxed datatype
    other than its null constructor, which allocates or names an image
    singleton; a switch on one that reads its object's tag or a case that
    reads a payload from its object; and a constant of one other than
    null, a reference to an object of the image.  None of these
    instructions is in spec/isa.  The null constructor of a boxed
    datatype is a placement of null and its constant the null word
    (design 8, "A constructor that allocates nothing is a placement"). *)
type not_compiled =
  | Boxed_construction of Core_type.datatype
  | Boxed_switch of Core_type.datatype
  | Boxed_constant of Core_type.datatype

type selection =
  | Selected of t
  | By_convention  (** a call: its operands go where the calling convention puts them *)
  | Not_compiled of not_compiled

(** [computation layout computation] is the selection of an operation, an
    integer operation, a conversion (design 9, "Conversions": a fit, an
    extension, a widening into the result's high word, or nothing) or a
    constructor. *)
val computation : Layout.t -> Core_ir.computation -> selection

(** [constant_not_compiled layout constant]: the boxed datatype of
    [constant] or of a constant inside it, if any.  Every word of a
    constant that slot assignment places passes this test. *)
val constant_not_compiled : Layout.t -> Core_ir.constant -> not_compiled option

(** The operand whose slot the result may take where the instruction is
    its last use: the operand of [t]'s first part, when that part starts
    at the result's first word with a value. *)
val first : t -> Core_name.var option

(** The words [t]'s parts put at the result's place. *)
val placed : t -> int

(** The scratch words [t] loads: the words of its [scratch] constants. *)
val scratch_words : Layout.t -> t -> int

(** The values [t]'s steps read from their own slots once its parts are
    placed, so no load may write over them. *)
val step_values : t -> Core_name.var list

(** How a switch compares its subject with its cases. *)
type switch =
  | Static  (** a subject of one value or a constant: the case is known *)
  | Branch
      (** a [bool], or a datatype with a null constructor and one other:
          a branch on its slot, null taking the null constructor's case *)
  | Compare of { equal : Isa.opcode; below : Isa.opcode }
      (** each key a test reads, a case's constant or constructor number,
          is loaded into the switch's scratch words, A of [equal], which
          tests the key equal to the subject in B, or of [below], which
          tests it below the subject in the order of the subject's type
          (signed for a signed integer, unsigned otherwise): a scalar's
          words, an enumeration's word or a flat datatype's tag word
          (design 8, "A switch by comparisons searches its keys") *)
  | Unswitched of not_compiled
      (** a boxed subject whose tag must be read, or with a case that
          reads a payload from its object, or a constant subject no
          instruction loads ([constant_not_compiled]) *)

(** [is_null layout constructor]: whether [constructor] is its datatype's
    null constructor (Layout.null_constructor), whose value is the null
    word. *)
val is_null : Layout.t -> Core_ir.constructor -> bool

(** [switch layout subject cases]: how a switch on [subject] with
    [cases] compares. *)
val switch : Layout.t -> Core_ir.operand -> Ssa_ir.case list -> switch

(** The scratch words a switch takes: as many as A of its comparison
    reads, and none for any other switch. *)
val switch_words : switch -> int

(** [integer_words layout integer value]: the words of an integer constant as
    its value occupies them in slots (design 6), the low word first. *)
val integer_words : Layout.t -> Types.integer -> Exact.t -> int list

(** The leaf type of an operand. *)
val operand_leaf : Core_ir.operand -> Core_type.leaf
