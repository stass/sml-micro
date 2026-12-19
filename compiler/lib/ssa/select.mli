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

(** What a step's B field gives it, by its opcode's B role, or the slot a
    field store reads its word from. *)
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

(** How a field instruction moves one word of a ref's cell: [Load] (LDF)
    writes it to the result's place at [word]; [Store] (STF) writes the
    word [from] gives into the cell. *)
type access = Load of { word : int } | Store of { from : second }

(** One word of the cell of [ref], at payload word [index], under the
    shape of [cell] (a ref type); B of the instruction is [ref]'s slot. *)
type field = { cell : Layout.subject; ref : Core_name.var; index : int; access : access }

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
    and the zero words its constructor does not use.

    A constructor of a boxed datatype with a payload [creates] an object:
    its parts are its payload, put at the result's place, and its one step
    is ALLOC, whose B reads them from the result's first word and whose A
    is that same word, so the reference replaces the payload's first word;
    ALLOC names the shape of [creates].  Room for the object, its payload
    and header words, is reserved before the parts are placed (a collection
    point).  Every other computation creates nothing.

    A new ref creates its cell the same way, its parts the leaves it
    holds.  A read of a leaf of a ref is a field load ([fields]) for each
    of the leaf's words, at the result's place; a write is a field store
    for each, from the value's own slots or from the scratch words its
    constant is loaded into, and defines nothing.  Fields run after the
    steps, in order. *)
type t = {
  parts : part list;
  scratch : Core_ir.constant list;
  steps : step list;
  creates : Layout.subject option;
  fields : field list;
}

(** What selection does not compile: a constant of a boxed datatype other
    than null, a reference to an object of the image, and so a nullary
    constructor of one other than its null constructor, an image
    singleton.  The null constructor of a boxed datatype is a placement of
    null and its constant the null word. *)
type not_compiled = Boxed_constant of Core_type.datatype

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

(** [reserved t] is the words to reserve before [t]'s parts are placed:
    the payload and header words of the object [t] creates, if any. *)
val reserved : t -> int option

(** The scratch words [t] loads: the words of its [scratch] constants. *)
val scratch_words : Layout.t -> t -> int

(** The values [t]'s steps and fields read from their own slots once its
    parts are placed, so no load may write over them. *)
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
  | Tag of { null : bool }
      (** a boxed datatype with more than one constructor other than its
          null one: TAG reads the constructor number of the subject's
          object into the switch's first scratch word, which is then
          compared as an unsigned word, each key loaded into the second
          scratch word.  With [null] a branch on the subject's slot comes
          first, null taking the null constructor's case, since TAG reads
          no object from null *)
  | Unswitched of not_compiled
      (** a constant subject no instruction loads
          ([constant_not_compiled]) *)

(** Where a constructor case's target obtains its payload leaves: the
    subject's own words (a datatype that allocates nothing), or field
    loads from the subject's object under the shape of this constructor
    (a boxed one: LDF of each payload word). *)
type payload_source = Subject_words | Fields of Layout.subject

(** [payload_source layout constructor] is where a case of [constructor]
    reads its payload leaves. *)
val payload_source : Layout.t -> Core_ir.constructor -> payload_source

(** [is_null layout constructor]: whether [constructor] is its datatype's
    null constructor (Layout.null_constructor), whose value is the null
    word. *)
val is_null : Layout.t -> Core_ir.constructor -> bool

(** [switch layout subject]: how a switch on [subject] decides its case;
    the decision is the subject type's, whatever cases the switch has. *)
val switch : Layout.t -> Core_ir.operand -> switch

(** The scratch words a switch takes: as many as A of its comparison
    reads, for a [Tag] switch the tag word and as many as A of EQ reads,
    and none for any other switch. *)
val switch_words : switch -> int

(** [integer_words layout integer value]: the words of an integer constant as
    its value occupies them in slots (design 6), the low word first. *)
val integer_words : Layout.t -> Types.integer -> Exact.t -> int list

(** The leaf type of an operand. *)
val operand_leaf : Core_ir.operand -> Core_type.leaf
