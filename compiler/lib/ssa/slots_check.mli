(** Slots_check: the independent check of a slot assignment (design 8,
    "SSA and slots", invariant "Frame safety"; design 6, "Collection
    points and root maps").  It recomputes liveness its own way, apart
    from Slots, and its verdict is the only way to a checked assignment,
    which emission takes.  A failure is a compiler error, never a
    diagnostic about the source program: it names the invariant broken,
    the function and what broke it. *)

(** The invariants, each named by what it keeps true. *)
type invariant =
  | Shape
      (** the assignment mirrors the SSA program: its functions, blocks and
          instructions in order, a call as a call, and an allocation with
          a reservation of its object's payload and header words, which
          no other instruction has *)
  | Value_slots
      (** every value of at least one word has one first slot, and no
          other value has one *)
  | Frame_bound
      (** the frame has 1 to 256 slots, and every slot a value, a move, a
          record, a window or a span names lies in it *)
  | Entry_parameters
      (** the entry's parameter words are in slots 0 upward, closure
          code's in slots 1 upward above its closure in slot 0; each capture
          closure code loads from its closure on entry takes no word of the
          closure, the entry's parameters or an earlier capture *)
  | No_clobber
      (** a definition, a block's parameters and an unused result
          included, takes no word of a value live across it; an operation
          of two operands writes as many words as Slots.written_width
          says *)
  | Operand_overlap
      (** a result takes no word of its operands but the first slot of a
          dying first operand of a two-address form, and a constructor
          case's parameters no word of its subject *)
  | Call_window
      (** every value live across a call is below its record slot, and its
          results are from the slot above the record upward *)
  | Result_run
      (** the results of a computation that defines several leaves, an
          element read, are one run of slots in leaf order, which its one
          step writes *)
  | Simultaneous
      (** every placement gives what reading every source before writing
          any destination gives, and writes no word of a value live across
          it *)
  | Root_maps
      (** the root map of each reservation, call continuation and step
          that collects is exactly the reference slots live on entry
          there; an instruction has a step's map exactly when one of its
          steps is a collection point *)

type failure = { invariant : invariant; func : Core_name.func; what : string }

(** A slot assignment the check accepted, with the SSA program it is
    for. *)
type t

(** [check layout program slots] is [slots] checked against [program], or
    the first invariant it breaks, in the order of the functions, then of
    the invariants as declared, then of the blocks and instructions. *)
val check : Layout.t -> Ssa_check.t -> Slots_ir.program -> (t, failure) result

val program : t -> Ssa_ir.program
val slots : t -> Slots_ir.program

(** [invariant_name invariant] is the invariant's name in messages:
    ["no clobber"], ["root maps"] and so on. *)
val invariant_name : invariant -> string
