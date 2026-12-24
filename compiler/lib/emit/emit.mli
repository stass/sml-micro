(** Emission: the code of
    each function of a checked slot assignment, in the form the writer of
    the code section and the function table takes (Code_sections).

    It decides nothing about slots: every placement's moves become [MOV]s
    and constant loads ([LI], and the load of the high half for a word of
    2^16 or more), every step of the one selection (Select) an
    instruction, a constructor case's edge a [MOV] for each payload word
    its target's parameters read, every call a [CALL] (a direct call,
    with its closure first where it passes an environment) or a [CALLC]
    (a call through a function value), and every terminator a branch,
    [CALL], [TAILCALL], [TAILCALLC], [RET] or [FAULT] (the language fault
    by its number in spec/isa); closure code starts with an [LDF] of each
    word of its captures from its closure in slot 0.  Each is made and
    encoded by the generated encoder (Instruction).  Functions whose keys are equal (Merging) are
    one function: each is keyed by what the image would hold of it, its
    layout, its frame, and its instructions with their slots, root maps,
    origins, and the shapes, constants and callees they name, before any
    callee is numbered.  A function's ID is its place among the functions
    emitted, in the program's order.

    Every root map slot assignment gives becomes the map at the PC of its
    point: a reservation's at its [RESERVE] (one [RESERVE] for each
    straight-line group of a block's allocations of static size, before
    its first, with that allocation's map; Reservations), a collecting step's at that
    step's instruction, a call's at its continuation, the instruction after
    the [CALL].  Where a continuation is also a collection point, the
    collection point's map is the one written, and the continuation's map
    below its record slot must lie within it, else an internal error; an
    empty map is dropped. *)

(** Why a function of the source program cannot be emitted. *)
type reason =
  | Branch_out_of_reach
      (** a branch would reach farther than its trailing unit's delta
          holds, and the VM has no longer form *)
  | Too_many_functions
      (** the program has more functions than a function table holds:
          the first past the bound is refused *)

(** [span] is the function's declaration. *)
type refusal = { func : Core_name.func; span : Span.t; reason : reason }

(** What a closure site does each time its instruction runs:
    [Closure_built] creates a closure of [captures] leaves (its [ALLOC]);
    [Closure_call] calls through a function value ([CALLC] or
    [TAILCALLC]); [Wrapper_bounce] is the direct tail call ([TAILCALL]) of
    a value wrapper (Core_name.wrapped) to the function it wraps, which
    passes its closure's captures and its argument on; a wrapper that the
    function was merged into has none.  A function named with arguments
    missing and given as code has no closure, so the tail call its code
    makes is no site. *)
type closure_site = Closure_built of { captures : int } | Closure_call | Wrapper_bounce

(** What an allocating instruction ([ALLOC], [ALLOCN], [ALLOCR], [ALLOCRN],
    [TRYALLOCRN] or a build's reserve, [BUILD] or [BUILDR]) places, as the
    operation it was written for places it: [destination] is the heap, the
    region the program names, or that region checked ([TRYALLOCRN], which
    gives [NONE] where the region's ceiling leaves no room); [bytes] is the
    size of the object, its header included, where its shape or its build's
    fields fix it, [None] for an array, a vector or a build whose length is
    computed.  The opcode always agrees with the destination:
    [ALLOC], [ALLOCN] or [BUILD] for the heap, [ALLOCR], [ALLOCRN] or
    [BUILDR] for a region, [TRYALLOCRN] for a checked one. *)
type allocation_site = {
  destination : Core_ir.array_placement;
  bytes : int option;
}

(** A function: its [name] in the program (with merging, the function
    kept for its class), its code, last slot and root maps; the origin of
    each instruction of its code, by the PC it starts at, counted from the
    function's entry, in order: one for every instruction, the place of the
    SSA instruction or the block's terminator it was written for (a move
    placing an operand or a switch edge's payload is the construct's); and its closure
    sites and its allocation sites, each by the PC of its instruction,
    counted the same way, in order.  Merging keeps two functions apart
    when their closure sites differ; their allocation sites differ only
    where their instructions do, or in the name of a region, which the
    code does not hold, so a merged class reports the sites of the
    function kept. *)
type func = {
  name : Core_name.func;
  code : Code_sections.func;
  origins : (int * Place.t) list;
  closure_sites : (int * closure_site) list;
  allocation_sites : (int * allocation_site) list;
  service_sites : (int * int) list;
      (** the instructions that name a service by a constant, with its number *)
}

(** How a switch that compares (Select.Compare) decides: by a search over
    its keys sorted by value, the compiler's choice ([Search_tree]), or
    by testing its cases one by one in their order ([Compare_chain]), the
    off switch of the search.  Both reach the same case for every subject. *)
type switch_search = Search_tree | Compare_chain

(** The order of a function's blocks in its code.  [Chained]: each block
    followed, where it can be, by the block its code goes on to without a
    branch, so that a branch on a bool or a nullable reference is one [JNZ]
    falling into its other case.  [Tests_last], the compiler's choice: the
    same, but the test that leaves a loop follows a block of the loop, so
    that a pass which ends in that block runs no jump back to the test; the
    loop is entered by a jump to the test, one step more where it makes no
    pass.  A loop whose test is the function's entry, or whose test falls
    into the loop and branches out of it, stays as [Chained] writes it.
    [Ssa_order]: the blocks in SSA order.  [Chained] and [Ssa_order] are off
    switches, which the differential test also runs.  Every order runs the
    same program; only the jumps differ. *)
type block_order = Tests_last | Chained | Ssa_order

(** Whether a branch to a block whose code is only a jump goes where that
    jump goes, and a jump nothing comes to any more is left out
    ([Jump_past_jumps], the compiler's choice), or to the jump
    ([Jump_as_written], the off switch, which the differential test also
    runs). *)
type jumps = Jump_past_jumps | Jump_as_written

(** Whether functions with equal keys are one function in the image
    ([Merge_equal], the compiler's choice), or each is emitted
    ([Emit_every], the off switch of merging, which the differential test
    also runs).  Both run the same instructions for every program. *)
type merging = Merge_equal | Emit_every

(** How neighboring fields of one object that instructions side by side load
    or store are moved: by steps of up to three words, each testing the object
    once ([Fields_together]), or by a step a word ([Fields_apart], the off
    switch, which the differential test also runs).  Both leave the same words
    in the same places. *)
type field_steps = Fields_together | Fields_apart

(** How a constant is added to a field: in one step ([Add_in_place]), or by a
    load, an addition and a store ([Add_apart], the off switch, which the
    differential test also runs). *)
type field_additions = Add_in_place | Add_apart

(** The functions emitted, by ID; the function ID that names each function
    of the program in a call or a closure's shape, under merging the ID of
    the function kept for its class; and the duplicate function bytes: the
    code bytes of every function emitted that is not the one kept for its
    class, zero under merging. *)
type program = {
  functions : func list;
  function_id : Core_name.func -> int;
  duplicate_bytes : int;
}

(** [program search order jumps merging fields additions layout shapes constants checked] is the code,
    the last slot and the origins of every function of [checked] that
    [merging] emits, in its order, or the first
    function, in that order, that cannot be emitted.  [shapes] numbers the
    shape each allocation and field load names.  A selection that
    slot assignment never builds stops as an internal error.  A constant
    object is its image reference in [constants]. *)
val program :
  switch_search -> block_order -> jumps -> merging -> field_steps -> field_additions ->
  Layout.t -> Layout.shapes ->
  Constant_section.t -> Slots_check.t ->
  (program, refusal) result

(** [constant_bytes layout constants] is the constant section holding
    [constants], each element's leaves in the words they occupy in slots. *)
val constant_bytes : Layout.t -> Constant_section.t -> string

(** [describe refusal] is the diagnostic, naming the function and the
    place. *)
val describe : refusal -> string

