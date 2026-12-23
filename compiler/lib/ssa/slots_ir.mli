(** The slots of an SSA program: for each function of a validated SSA program,
    the first slot of each value, the frame size, the moves of each edge,
    call, return and tail call, and the root map of each reservation and call
    continuation.

    It mirrors the SSA program it was assigned for: its functions, blocks
    and instructions are those of the SSA program, in the same order, so
    the n-th of each here describes the n-th there.  A slot is a 32-bit
    word of the frame, from 0; a value of several words is in consecutive
    slots from its first.  It names no PC: emission keys each root map by
    the PC of its point.  Slots_check states and checks its invariants;
    nothing may assume them of an assignment it has not accepted. *)

(** Where a moved word comes from: a slot of the frame, or word [word]
    (from 0) of a constant, which emission loads. *)
type source =
  | Slot of int
  | Constant_word of { constant : Core_ir.constant; word : int }

(** One word written into [destination]. *)
type move = { destination : int; source : source }

(** The scratch words of an instruction or a switch: [words] slots from
    [first], where the operands it reads from there (Select) are loaded or
    copied, for that instruction or switch alone.  A word of an operand
    that its value's own slot already holds in that place is not written,
    and is a root where that value is one; no other scratch word holds a
    value or is a root. *)
type scratch = { first : int; words : int }

(** Room reserved before an allocation: [words] words, its object's
    payload and header, reserved by a collection point whose [roots] are
    the reference slots live on entry to it, ascending. *)
type reservation = { words : int; roots : int list }

(** The form a computation's selection takes (Select.assigned): the one
    selection chooses by itself; that of a commutative operation with its
    operands in the other order; or that of a checked addition or
    subtraction of a constant as the one instruction that holds the
    constant; or that of an element access that reads its array and its
    index from copies in scratch words. *)
type form = Chosen | Exchanged | Constant_added | Element_copied

(** An instruction of the SSA program: its results are in their values'
    slots (a call's in its window). *)
type instruction =
  | Compute of {
      form : form;
      reservation : reservation option;
      moves : move list;
      scratch : scratch option;
      step_roots : int list option;
    }
      (** not a call.  Its selection is of the form [form].  It runs the
          [reservation] of the object it creates, if any, then [moves], in the order they run, which
          place its selection's parts at its result's place (the
          two-address copy, or the load of a constant; a constructor's
          tag, payload and zero words; a region exit's live results from
          the operands it gives) and load its scratch constants, in
          Select's order, into [scratch]; when one of its steps is a
          collection point, [step_roots] is that step's root map: the
          reference slots live on entry to the step, which are those
          live across the instruction and the reference words of the
          parts at the result's place (a new array's copied initial
          element), ascending; [None] for an instruction whose steps do
          not collect *)
  | Call of { record : int; moves : move list; roots : int list }
      (** a call, direct or through a function value, whose frame record
          is in slot [record]: [moves], in the order they run, place its
          argument words in the slots from [record] + 1 upward, a closure
          first where the call passes one (Select.window_operands); its
          results come back in those slots; [roots] is the reference slots
          live at its continuation, ascending *)

(** Whether a test and its branch are one instruction, where the
    compare-and-branch instructions compute the test, or two. *)
type branches = Compare_and_branch | Compare_then_branch

(** The terminator of a block. *)
type terminator =
  | Jump of { moves : move list }
      (** [moves], in the order they run, place the arguments in the
          target's live parameters' slots *)
  | Switch of { branches : branches; scratch : scratch option }
      (** no move, its tests of keys selected as [branches] says: a
          constructor case's target reads the payload leaves it takes into its parameters' slots, from the subject's words
          or, for a boxed constructor other than null, by field loads from
          the subject's object; a switch that compares (Select.Compare) loads
          each case's constant that its test does not hold into
          [scratch], and one that reads a tag
          (Select.Tag) reads it into [scratch]'s first word and each key
          its test does not hold into its second *)
  | Compare_branch of { scratch : scratch option }
      (** no move: each constant its instruction does not hold is loaded
          into [scratch], in order *)
  | Return of { first : int; words : int; moves : move list }
      (** [moves] gather the result words in [words] slots from [first],
          which the return then moves to slot 0 *)
  | Tail_call of { first : int; words : int; moves : move list }
      (** [moves] gather the argument words in [words] slots from
          [first], which the tail call then moves to slot 0 *)
  | Fault  (** no move *)

type block = { instructions : instruction list; terminator : terminator }

(** A value of at least one word and its first slot; a value of no words
    has none. *)
type value = { var : Core_name.var; first : int }

(** A function: its frame size in slots, its values in the order of their
    definitions, and its blocks. *)
type func = {
  name : Core_name.func;
  frame : int;
  values : value list;
  blocks : block list;
}

type program = { functions : func list }
