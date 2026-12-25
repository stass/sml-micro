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
  | Value_and_constant of { var : Core_name.var; constant : int }
      (** B reads the slot of this one-word value, and the constant unit
          is this signed number *)
  | Bit_window of { base : int; width : int; displacement : int }
      (** for [LDW]: B reads the load's base, an owner word and a bit
          offset, from the instruction's scratch words at offset [base],
          and the trailing unit holds the window, [width] bits at
          [displacement] bits past the offset *)

  | Element_at of { indexed : second; index : second; addend : int }
      (** for the element rows and [LDBY]: B reads the slot of the array, the
          vector or the owner, the trailing slot is the index's, and [addend]
          is added to it, 0 where the row adds none; each of the two is a
          [Value] or a [Scratch] *)

(** One step: [a] is where its A field points, the result's place at a
    word ([Result_word]), the scratch words ([Scratch]) or the slots of a
    value a step only reads ([Value]). *)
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

(** The message of a step that sends or takes one: the number of its descriptor,
    which the step names, and the words the step takes from the reservation
    before it, those of the largest message for a receive into the heap and none
    for any other. *)
type message = { descriptor : int; taken : int }

(** The operation of a device that a step calls: the number of the need whose
    kind it is of, and its number in the kind. *)
type operation = { need : int; number : int }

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
    in place: the reference is the vector's.  An element read or write
    takes the object and the index each from its own slot, a constant one
    from a scratch word ([Element_at]).  A read writes the element at the result's place, the defined
    leaves one run in leaf order (an element of no word is written
    nowhere: LDE's A is the immediate 0).  A write copies the
    element's leaves into the scratch words where they are several, and
    defines nothing.  A length is LEN from the object's own
    slot into the result.

    A window load copies the owner and the offset into two scratch words,
    which LDW reads as its base ([Bit_window]), and writes the window's
    words at the result's place.  A byte reversal's one part is its
    operand, and its one step is REV, or REV64 for a pair, with the count
    of bytes in B.

    A field's check is the one fit of its value, on the value's own slot,
    and writes nothing.  A build is its reserve (BUILD in the heap, BUILDR
    in a region), one step a field and SEAL, which writes the view at the
    result's place: PUT or PUT64 for an integer, PUTV for a copied view and
    PUTZ for zeros, or for a constant few of them PUT or PUT64.  The three words of each copied view, and each constant
    among the length and the fields, are put into scratch words before the
    reserve, and any other operand is read from its own slots, so nothing
    stands between the steps.

    [exchange] is the operand a commutative operation's steps read as B:
    [computation] in the form [Exchanged] has it as the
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
  message : message option;
  operation : operation option;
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
    the one step LEAVE.  In the form [Exchanged] ([form] is [Chosen]
    where not given) a commutative operation ([exchange]) takes its
    operands in the other order, and every other selection is the chosen
    one.  In the form [Constant_added], which only an operation with an
    [added_constant] has, a checked addition or subtraction of a constant
    has no part and no scratch word: its first step is ADDOI, from its
    source's own slot to the result's, then its type's width step.  In the
    form [Element_copied] an element access reads its object and its index
    from two scratch words, by LDE or STE whatever the element is; in
    the others an element of one word, of two words or packed in a byte
    has rows of its own (LDEW, LDED, LDEB and their stores). *)
val computation : ?form:Slots_ir.form -> Layout.t -> Ssa_ir.operation -> selection

(** The operator, type and two operands of an infix operation; [None] for
    any other. *)
val infix :
  Ssa_ir.operation ->
  (Infix.operation * Core_type.leaf * Core_ir.operand * Core_ir.operand) option

(** [source] plus [constant] at the type [integer]. *)
type addition = { source : Core_name.var; constant : int; integer : Types.integer }

val accesses_element : t -> bool
(** Whether a step reads or writes an element: what the form
    [Element_copied] is for. *)

(** The checked addition ADDOI makes of [operation]: of a value and a
    constant at a signed one-word type, a subtraction adding its negated
    constant, where that is -32,768 to 32,767; [None] for any other
    operation. *)
val added_constant : Ssa_ir.operation -> addition option

(** [assigned layout operation slots] is the selection of [operation] in
    the form slot assignment gave it in [slots]. *)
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
    at the result's first word with a value; or the source of an addition
    of a constant, which its step reads before it writes. *)
val first : t -> Core_name.var option

(** The words [t]'s parts put at the result's place. *)
val placed : t -> int

(** The words from the result's first that [t]'s parts and steps write, which
    may be more than the result has. *)
val written : t -> int

(** [reserved t] is the words to reserve before [t]'s parts are placed:
    the payload and header words of the object [t] creates by ALLOC, or the
    words that a receive into the heap takes, if any. *)
val reserved : t -> int option

(** Whether one of [t]'s steps is a collection point, by its opcode's
    [collection_point] fact in the instruction table: the step may collect
    once [t]'s parts are placed, and reads its inputs from the result's
    place (a new array's ALLOCN, whose copied initial element must survive
    the collection there; a build's reserve, whose copies read the owner
    of each view after it); such a step is its selection's first, which
    slot assignment holds it to ([collects_first]).  Its root map is then
    the references live across the instruction and the reference words of
    the parts ([placed_references]) and of the scratch words
    ([scratch_references]). *)
val collects : t -> bool

(** [collects_first t]: of [t]'s steps the first alone may collect, so the
    collection meets every reference [t] reads where [t]'s moves put it. *)
val collects_first : t -> bool

(** [placed_references layout t] is the offsets, from the result's first
    word, of the reference words [t]'s parts put at the result's place,
    ascending. *)
val placed_references : Layout.t -> t -> int list

(** [scratch_references layout t] is the offsets, from the first scratch
    word, of the reference words among them, ascending. *)
val scratch_references : Layout.t -> t -> int list

(** The scratch words [t] loads: the words of its [scratch] operands. *)
val scratch_words : Layout.t -> t -> int

(** Whether [t]'s steps only read its scratch words, so a word that
    already lies where the steps would read it needs no copy, even one of
    a value live after them. *)
val keeps_scratch : t -> bool

(** The values [t]'s steps and fields read from their own slots once its
    parts are placed, so no load may write over them. *)
val step_values : t -> Core_name.var list

(** The comparisons of a switch's subject with a key, and whether the
    subject is one word whose values order alike when read signed. *)
type comparison = { equal : Isa.opcode; below : Isa.opcode; orders_signed : bool }

(** The comparison of a constructor's number or a character's ordinal. *)
val number_comparison : comparison

(** How a switch compares its subject with its cases. *)
type switch =
  | Static  (** a subject of one value or a constant: the case is known *)
  | Branch
      (** a [bool], or a datatype with a null constructor and one other:
          a branch on its slot, null taking the null constructor's case *)
  | Compare of comparison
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

(** One word of a constant as its value occupies it in a slot: a number, or
    the image reference of the constant object it names. *)
type constant_word = Number of int | Object_reference of int

(** The words of a constant: an integer's or a float's pattern low word
    first, a bool as 0 or 1, a character's ordinal, and a constructor's
    tag, its payload's words and the zero words it does not use. *)
val constant_words : Layout.t -> Core_ir.constant -> constant_word list

(** The number a case compares its subject's word or words with: its
    constant's words or its constructor's number. *)
val case_key : Layout.t -> Ssa_ir.case -> int list

(** What a test of a switch asks of its subject and a key: whether they are
    equal, or whether the subject is above the key. *)
type relation = Equal | Above

(** How a test of a key is made. *)
type key_test =
  | Apart of Isa.opcode
      (** the key is loaded into the scratch words, the opcode compares
          them, its A, with the subject, its B, and JNZ branches where the
          test holds *)
  | Fused of Isa.opcode
      (** the key is loaded, and this one instruction compares it, its A,
          with the subject, its B, and branches where the test holds *)
  | Held of { opcode : Isa.opcode; number : int }
      (** nothing is loaded: this one instruction compares the subject,
          its A, with [number], its B; it branches where the subject
          equals the key for [Equal], and where the subject is {e not}
          above it for [Above] *)

(** [key_test branches comparison relation key] *)
val key_test : Slots_ir.branches -> comparison -> relation -> int list -> key_test

(** The longest run of keys a switch tests one by one: splitting a run of
    four or more lowers its worst case by a test and never raises its
    mean count of tests, and splitting a shorter one raises the mean. *)
val longest_run : int

(** [switch_words branches layout switch cases]: the scratch words a
    switch takes: for one that compares, as many as a key has, or none
    where every test of [cases] is [Held]; for a [Tag] switch the tag word
    besides; and none for any other switch. *)
val switch_words : Slots_ir.branches -> Layout.t -> switch -> Ssa_ir.case list -> int

(** Whether a compare-and-branch instruction computes this operation at
    this type: an equality of one-word values other than floats, whose
    equality is not that of their words, or an ordering of integers of at
    most 32 bits other than u32, or of characters. *)
val fuses : Layout.t -> Infix.operation -> Core_type.leaf -> bool

(** The instruction of a [Compare_branch]: [opcode] compares [a] with
    [second], a value's slot, a scratch word or a held number, once the
    constants of [scratch], if any, are loaded, and branches where the
    comparison holds, or with [taken_when_holds] false where it fails. *)
type branch = {
  opcode : Isa.opcode;
  a : second;
  second : second;
  scratch : Core_ir.operand list;
  taken_when_holds : bool;
}

(** The branch of a comparison that [fuses]. *)
val branch : Layout.t -> Ssa_ir.comparison -> branch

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

(** Whether an operation is a receive that gives up at a deadline. *)
val gives_up : Ssa_ir.operation -> bool

(** [results_fill_span layout instruction]: whether the results of a receive
    have as many words as its step writes, the message, its origin and, with a
    deadline, one that says whether a message came; true of any other instruction. *)
val results_fill_span : Layout.t -> Ssa_ir.instruction -> bool
