(** Slots: slot assignment over a validated SSA program (design 8, "SSA
    and slots"), with the words of each leaf type and which of them hold
    references from Layout (design 6).

    Each value gets the lowest run of free slots at its definition, the
    blocks visited in reverse postorder, so a block follows its dominator;
    a value first tries the place a use fixes (its first operand's slot in
    a two-address form, its parameter's slot, its place in a call's window
    or a return's span).  A call's record slot is the slot above every
    value live across it.  Every placement is a simultaneous assignment,
    made sequential with at most one temporary slot.  Root maps come from
    liveness and layout.

    Its result is not validated: Slots_check is the only way to a checked
    assignment, and an assignment it refuses is a compiler error. *)

(** Why slot assignment refuses a function of the source program:
    [Frame_full], it needs more slots than a frame holds (tracker
    [frame_over_256_slots_diagnostic]), which assignment finds at the
    first slot past the bound, so its search never runs beyond the frame;
    or [Not_compiled], the instruction or switch at [span] is one that
    selection does not compile (Select.not_compiled). *)
type reason = Frame_full | Not_compiled of { span : Span.t; what : Select.not_compiled }

type refusal = { func : Core_name.func; reason : reason }

(** The most slots a frame holds (design 9). *)
val max_frame : int

(** [program layout checked] is the slots of every function of [checked],
    or the first function, in program order, that would need a slot at or
    above [max_frame] or holds what selection does not compile.  A call, a return or a tail call over the 12-word limits
    of design 9, which lowering refuses at each declaration, stops as an
    internal error. *)
val program : Layout.t -> Ssa_check.t -> (Slots_ir.program, refusal) result

(** [describe refusal] is the diagnostic, naming the function or the
    span. *)
val describe : refusal -> string

(** [collection_point layout computation] says whether an instruction of
    [computation] can allocate, which makes it a collection point: a
    constructor of a boxed datatype instance. *)
val collection_point : Layout.t -> Core_ir.computation -> bool

(** [written_width layout selection result] is the count of words an
    instruction whose selection (Select.computation) is [selection] writes
    from [result]'s first slot: a two-address form of design 9 first
    places its parts there, so it writes as many words as it
    places when more than [result] has. *)
val written_width : Layout.t -> Select.selection -> Core_name.var -> int
