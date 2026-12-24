(** Slots: slot assignment over a validated SSA program, with the words of each
    leaf type and which of them hold references from Layout.

    Each value gets the lowest run of free slots at its definition, the
    blocks visited in reverse postorder, so a block follows its dominator;
    a value first tries the place a use fixes (its first operand's slot in
    a two-address form, its parameter's slot, its place in a call's window
    or a return's span).  A call's record slot is the slot above every
    value live across it.  Every placement is a simultaneous assignment,
    made sequential with at most one temporary slot.  An allocation
    reserves its object's words before its moves, a collection point whose
    root map is the reference slots live on entry; root maps come from
    liveness and layout.

    Its result is not validated: Slots_check is the only way to a checked
    assignment, and an assignment it refuses is a compiler error. *)

(** Why slot assignment refuses a function of the source program:
    [Frame_full], it needs more slots than a frame holds (tracker
    [frame_over_256_slots_diagnostic]), which assignment finds at the
    first slot past the bound, so its search never runs beyond the frame. *)
type reason = Frame_full

type refusal = { func : Core_name.func; reason : reason }

(** Whether a value is put straight into the place its one move would take
    it to ([Coalesce]): a constructor case's parameter in the subject's
    words, where the subject dies; the operands an instruction reads side
    by side in one run, each already in its place not copied; and a
    commutative operation's operands in the order whose first one dies
    where the result is wanted.  Its off switch, [Keep_moves], gives each a
    place of its own and moves it. *)
type coalescing = Coalesce | Keep_moves

(** Whether a checked addition or subtraction of a constant is the one
    instruction that holds the constant (Select.added_constant), or the
    constant's load and the operation. *)
type additions = Add_constant | Load_constant

(** Whether an element access reads its array and its index from their own
    slots, or from copies side by side in scratch words. *)
type elements = Access_in_place | Copy_operands

(** The most slots a frame holds. *)
val max_frame : int

(** [program coalescing branches additions elements layout checked] is the slots of every
    function of [checked], its switches' tests of keys selected as [branches] says
    and its additions of constants as [additions] does and its element accesses
    as [elements] does,
    or the first function, in program order, that would need a slot at or
    above [max_frame] or holds what selection does not compile.  A call, a return or a tail call over the 12-word limits
    of the VM, which lowering refuses at each declaration, stops as an
    internal error. *)
val program :
  coalescing ->
  Slots_ir.branches ->
  additions ->
  elements ->
  Layout.t -> Ssa_check.t -> (Slots_ir.program, refusal) result

(** [func coalescing branches additions elements layout ~constructor_of
    func] is the
    slots of one function of a validated program, as [program] gives them,
    or [None] where its frame would be too long.  [constructor_of] is as
    Select.flow takes it. *)
val func :
  coalescing ->
  Slots_ir.branches ->
  additions ->
  elements ->
  Layout.t ->
  constructor_of:(int -> Core_ir.constructor) ->
  Ssa_ir.func ->
  Slots_ir.func option

(** [describe refusal] is the diagnostic, naming the function or the
    span. *)
val describe : refusal -> string

(** [written_width layout selection ~defined result] is the count of words an
    instruction whose selection (Select.computation) is [selection] writes
    from [result]'s first slot: a two-address form of the VM first
    places its parts there, so it writes as many words as it
    places when more than [result] has and [result] is all that is [defined]. *)
val written_width :
  Layout.t -> Select.selection -> defined:Core_name.var list -> Core_name.var -> int
