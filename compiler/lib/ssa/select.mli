(** Instruction selection: the steps a leaf computation runs as, and how
    a switch compares.  It is the one place that decides which operands an
    instruction reads from a slot, by the B role the instruction set gives
    each opcode it picks: slot assignment places the words that need,
    Slots_check checks them, and emission writes the steps.  A constant
    that a step reads from a slot is loaded into the instruction's scratch
    words first; one that an opcode's B holds as an immediate takes no
    word. *)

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
  | Bit_window of { base : int; width : int; displacement : int }
      (** for [LDW]: B reads the load's base, an owner word and a bit
          offset, from the instruction's scratch words at offset [base],
          and the trailing unit holds the window, [width] bits at
          [displacement] bits past the offset *)

(** One step: [a] is where its A field points, the result's place at a
    word ([Result_word]) or the scratch words ([Scratch]). *)
type step = { opcode : Isa.opcode; a : second; second : second }

(** The first [words] words of [operand], put at the result's place. *)
type part = { operand : Core_ir.operand; words : int }

(** How a field instruction moves one word of a ref's cell: [Load] (LDF)
    writes it to the result's place at [word]; [Store] (STF) writes the
    word [from] gives into the cell. *)
type access = Load of { word : int } | Store of { from : second }

(** One word of the cell of [ref], at payload word [index], under the
    shape of [cell] (a ref type); B of the instruction is [ref]'s slot. *)
type field = { cell : Layout.subject; ref : Core_name.var; index : int; access : access }

(** The shape a selection's steps name: [Allocated] for ALLOC, which
    creates an object of a fixed payload whose room is reserved before the
    parts are placed (a collection point); [Named] for a step that names
    the shape of an object it creates of a computed length (ALLOCN, which
    tests its own room), reads or writes (LDE, STE, LEN) or freezes
    (FREEZE), and for a step that creates an object of a fixed payload
    in a region (ALLOCR, which tests its own room). *)
type shape = Allocated of Layout.subject | Named of Layout.subject

(** A leaf computation in two-address form: its [parts]
    are put at the result's place one after another from its first word,
    each copied from its operand's slots or loaded when it is a constant;
    the words of the [scratch] operands are loaded or copied, in order,
    into the scratch words; then [steps] run in order.  An operation's or
    a conversion's one part is its first operand; a constant first operand
    takes no scratch word, and neither does the constant of a commutative
    operation, which selection makes the first, except a bitwise
    operation's: selection makes its other operand the first, and its
    constant is loaded where its instruction reads it.  A constructor that
    allocates nothing is its parts alone: its tag, its payload
    and the zero words its constructor does not use.

    A constructor of a boxed datatype with a payload creates an object:
    its parts are its payload, put at the result's place, and its one step
    is ALLOC, whose B reads them from the result's first word and whose A
    is that same word, so the reference replaces the payload's first word.
    A new ref creates its cell the same way, its parts the leaves it
    holds, and a closure allocation ([Fn]) its closure, its parts the
    capture leaves, under the shape of its code's closures.  A read of a leaf of a ref is a field load ([fields]) for each
    of the leaf's words, at the result's place; a write is a field store
    for each, from the value's own slots or from the scratch words its
    constant is loaded into, and defines nothing.  Fields run after the
    steps, in order.

    A new array's parts are its length and then its initial element, and
    its one step is ALLOCN, reading them from the result's first word and
    writing the reference there.  A builder's array of zeros is the same
    ALLOCN, its parts its length and then a zero constant in each word of
    the element, so no element starts as a reference.  A freeze's one part
    is the array's reference, and its one step is FREEZE on the result's
    first word under the vector's shape, which changes the object's shape
    in place: the reference is the vector's.  An element read copies the
    object and the index into two scratch words, which LDE reads as B and
    B + 1, and writes the element at the result's place, the defined
    leaves one run in leaf order (an element of no word is written
    nowhere: LDE's A is the immediate 0).  An element write copies the
    array, the index and the element into the scratch words, which STE
    reads, and defines nothing.  A length is LEN from the object's own
    slot into the result.

    A window load copies the owner and the offset into two scratch words,
    which LDW reads as its base ([Bit_window]), and writes the window's
    words at the result's place.  A byte reversal's one part is its
    operand, and its one step is REV, or REV64 for a pair, with the count
    of bytes in B.

    [exchange] is the operand a commutative operation's steps read as B:
    [computation ~exchanged] with [exchanged] the other way has it as the
    first part, at as many steps and loads; a constant then loads into a
    scratch word instead of the result's place.  [None] for any other
    computation. *)
type t = {
  parts : part list;
  scratch : Core_ir.operand list;
  steps : step list;
  shape : shape option;
  fields : field list;
  exchange : Core_ir.operand option;
}

type selection =
  | Selected of t
  | By_convention  (** a call: its operands go where the calling convention puts them *)

(** [computation layout operation] is the selection of an operation, an
    integer operation, a conversion (a fit, an
    extension, a widening into the result's high word, or nothing) or a
    constructor, or a closure allocation; [By_convention] for a call of
    any kind.  An allocation placed in a region is its heap selection with
    ALLOCR for ALLOC, under a [Named] shape: it tests its own room against
    the region's ceiling, so nothing is reserved before it and it is no
    collection point.  A region's entry is the one step ENTER, reading
    its limit from the one scratch word it is loaded into, and its exit
    the one step LEAVE.  With [exchanged] (default false) a commutative
    operation ([exchange]) takes its operands in the other order; every
    other selection is the same with and without it. *)
val computation : ?exchanged:bool -> Layout.t -> Ssa_ir.operation -> selection

(** [assigned layout operation slots] is the selection of [operation] in
    the order of operands slot assignment gave it in [slots]. *)
val assigned : Layout.t -> Ssa_ir.operation -> Slots_ir.instruction -> selection

(** What a call places in its window, from the slot above its record
    upward, and a tail call in the span it moves to slot 0: [closure], one
    word, for a call through a function value (the value, as CALLC and
    TAILCALLC take it) or a direct call with an environment (the
    environment, as closure code finds its closure in slot 0), none for a
    direct call; then [arguments].  The bound on a call's argument words
    counts [arguments] alone. *)
type window = { closure : Core_ir.operand option; arguments : Core_ir.operand list }

(** [call_window operation] is the window of a call of any kind; none
    for an operation that is no call, a region's entry and exit
    included. *)
val call_window : Ssa_ir.operation -> window option

(** [tail_call_window terminator] is the span of a tail call of any kind;
    none for a terminator that is no tail call. *)
val tail_call_window : Ssa_ir.terminator -> window option

(** [window_operands window] is what the window holds in order from its
    first slot: the closure first, then the arguments. *)
val window_operands : window -> Core_ir.operand list

(** The operand whose slot the result may take where the instruction is
    its last use: the operand of [t]'s first part, when that part starts
    at the result's first word with a value. *)
val first : t -> Core_name.var option

(** The words [t]'s parts put at the result's place. *)
val placed : t -> int

(** [reserved t] is the words to reserve before [t]'s parts are placed:
    the payload and header words of the object [t] creates by ALLOC, if
    any. *)
val reserved : t -> int option

(** Whether one of [t]'s steps is a collection point, by its opcode's
    [collection_point] fact in the instruction table: the step may collect
    once [t]'s parts are placed, and reads its inputs from the result's
    place (a new array's ALLOCN, whose copied initial element must survive
    the collection there); such a step is its selection's only step and
    reads no scratch word, which slot assignment holds it to.  Its root map is then the references live
    across the instruction and the reference words of the parts
    ([placed_references]). *)
val collects : t -> bool

(** [placed_references layout t] is the offsets, from the result's first
    word, of the reference words [t]'s parts put at the result's place,
    ascending. *)
val placed_references : Layout.t -> t -> int list

(** The scratch words [t] loads: the words of its [scratch] operands. *)
val scratch_words : Layout.t -> t -> int

(** Whether [t]'s steps only read its scratch words, so a word that
    already lies where the steps would read it needs no copy, even one of
    a value live after them. *)
val keeps_scratch : t -> bool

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
          words, an enumeration's word or a flat datatype's tag word; the
          switch searches its keys by these comparisons *)
  | Tag of { null : bool }
      (** a boxed datatype with more than one constructor other than its
          null one: TAG reads the constructor number of the subject's
          object into the switch's first scratch word, which is then
          compared as an unsigned word, each key loaded into the second
          scratch word.  With [null] a branch on the subject's slot comes
          first, null taking the null constructor's case, since TAG reads
          no object from null *)

(** Where a constructor case's target obtains its payload leaves: the
    subject's own words (a datatype that allocates nothing), or field
    loads from the subject's object under the shape of this constructor
    (a boxed one: LDF of each payload word). *)
type payload_source = Subject_words | Fields of Layout.subject

(** [payload_source layout constructor] is where a case of [constructor]
    reads its payload leaves. *)
val payload_source : Layout.t -> Core_ir.constructor -> payload_source

(** [tag_words layout constructor] is the count of words before the
    payload in the slots of a value [constructor] built: its tag word, if
    any.  Only a constructor whose value lies in slots has any. *)
val tag_words : Layout.t -> Core_ir.constructor -> int

(** [payload_words_before layout constructor field] is the count of the
    words of [constructor]'s payload before its leaf [field] (from 0). *)
val payload_words_before : Layout.t -> Core_ir.constructor -> int -> int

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

(** [object_constructor objects id] is the constructor the constant object
    [id] of [objects] holds.  Applied to [objects] alone, it gives the
    function every switch on a constant object of the program looks its
    constructor up with. *)
val object_constructor : Core_ir.constant_object list -> int -> Core_ir.constructor

(** The way a switch goes on: one of its cases, or its default's block. *)
type way = Case of Ssa_ir.case | Default of Ssa_ir.label

(** [case_or_default case default]: [case] where there is one, else the
    default; [None] where it has neither, which no reachable switch of a
    checked program has. *)
val case_or_default : Ssa_ir.case option -> Ssa_ir.label option -> way option

(** [known_way ~constructor_of subject cases default] is the way a
    [Static] switch on [subject] goes on, the one way its code takes.  A
    variable, of a type of one constructor: the first case.  A scalar
    constant: the value case naming it.  A constructed constant: the case
    of its constructor.  A constant object: the case of the constructor
    [constructor_of] gives for its object number.  Where no case names
    the subject: the default. *)
val known_way :
  constructor_of:(int -> Core_ir.constructor) ->
  Core_ir.operand ->
  Ssa_ir.case list ->
  Ssa_ir.label option ->
  way option

(** The block a way goes to. *)
val way_target : way -> Ssa_ir.label

(** What a terminator's code does that liveness needs: [targets], the
    blocks it can go to, and [reads], the operands it reads before it
    goes. *)
type flow = { targets : Ssa_ir.label list; reads : Core_ir.operand list }

(** [flow layout ~constructor_of ~parameters terminator]: a jump goes to
    its target and reads its arguments, each only where the parameter it
    is passed to is live there, which liveness itself decides; a tail call reads its window
    (window_operands) and a return its operands.  A [Static] switch's
    code is a jump along its known way (known_way), so it goes there and
    to no other block, and reads its subject only where that way is a
    constructor case whose target's parameters ([parameters target]) take
    a word of the payload.  Any other switch goes to every case's block
    and its default's, and reads its subject.  Liveness follows these
    edges and reads and no others: a value only a way the code never
    takes would read is dead, so a call whose continuation runs straight
    into a collection point keeps no reference live that the collection
    point's map drops. *)
val flow :
  Layout.t ->
  constructor_of:(int -> Core_ir.constructor) ->
  parameters:(Ssa_ir.label -> Core_name.var list) ->
  Ssa_ir.terminator ->
  flow

(** [integer_words layout integer value]: the words of an integer constant as
    its value occupies them in slots, the low word first. *)
val integer_words : Layout.t -> Types.integer -> Exact.t -> int list

(** The leaf type of an operand. *)
val operand_leaf : Core_ir.operand -> Core_type.leaf
