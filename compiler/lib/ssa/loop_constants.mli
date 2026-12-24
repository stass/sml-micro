(** Loop_constants: a constant that a loop would load each pass, loaded
    before the loop and held in a slot while it runs.

    The loop's header takes the constant as one more parameter, which each
    jump into the loop passes and each jump back passes on.  An instruction
    reads the held value where that takes fewer steps than its constant
    does, so an operation with a form that holds the constant itself keeps
    it.  A constant is held in the outermost loop that may hold it: one that
    only jumps enter, that makes no call which may run the function again
    (Recursion), and whose every pass reads the constant or comes to a loop
    inside whose every pass does.  What a loop holds takes at most four
    steps to load, so an entry that makes no pass costs no more than those.

    A constant is held only where the function, given its slots with it and
    without it, takes fewer steps, those of a loop counted eight times for
    each loop they are in, and where a frame has room for it.  A loop headed
    by the function's entry goes behind a new entry first.  A held object is
    one of the image, so no heap needs more room.  No value, fault or order
    changes. *)

type switch = Load_before_loops | Load_at_uses

(** What gives a function its slots, as {!Slots.func} does under the choices
    of slot assignment: [None] where its frame is too long. *)
type slots =
  Layout.t ->
  constructor_of:(int -> Core_ir.constructor) ->
  Ssa_ir.func ->
  Slots_ir.func option

(** [program switch slots additions layout names checked]: [slots] and
    [additions] are those that slot assignment will take.  The functions'
    tests must be in their branches already where they will be. *)
val program :
  switch ->
  slots ->
  Slots.additions ->
  Layout.t ->
  Core_name.supply ->
  Ssa_check.t ->
  (Ssa_check.t, Ssa_check.failure) result
