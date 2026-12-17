(** The slots of an SSA program (design 8, "SSA and slots"; design 9,
    "Call and return"; design 6, "Collection points and root maps"): for
    each function of a validated SSA program, the first slot of each value,
    the frame size, the moves of each edge, call, return and tail call, and
    the root map of each collection point and call continuation.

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
    [first], which hold no value, where the constants it reads from a slot
    are loaded (Select).  They live for that instruction or switch alone
    and are never a root. *)
type scratch = { first : int; words : int }

(** An instruction of the SSA program: its results are in their values'
    slots (a call's in its window). *)
type instruction =
  | Compute of { moves : move list; scratch : scratch option }
      (** neither a collection point nor a call: [moves], in the order
          they run, place its selection's parts at its result's place (the
          two-address copy, or the load of a constant; a constructor's
          tag, payload and zero words) and load
          its scratch constants, in Select's order, into [scratch] *)
  | Collect of { roots : int list }
      (** a collection point (an allocation): [roots] is the reference
          slots live on entry to it, ascending *)
  | Call of { record : int; moves : move list; roots : int list }
      (** a direct call whose frame record is in slot [record]: [moves],
          in the order they run, place its argument words in the slots
          from [record] + 1 upward, where its results come back; [roots]
          is the reference slots live at its continuation, ascending *)

(** The terminator of a block. *)
type terminator =
  | Jump of { moves : move list }
      (** [moves], in the order they run, place the arguments in the
          target's live parameters' slots *)
  | Switch of { scratch : scratch option }
      (** no move: a constructor case's target reads the payload leaves
          it takes from the subject into its parameters' slots; a switch
          that compares (Select.Compare) loads each case's constant into
          [scratch] *)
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
