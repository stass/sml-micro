(** Load_sinking: the fields a match binds, each loaded at its first use on
    each path instead of on the match's edge, so a path that never reads a
    field never loads it.

    What moves is exactly what a constructor case's edge passes from the
    object its constructor built: a payload leaf.  No operation of the
    language writes one, and the case has shown which constructor built the
    object, so a load gives the same value wherever the case dominates it
    and cannot fault.  Every other read, of a ref's contents, of an
    element, of a window of bytes, is an instruction, and no instruction
    moves.  A read of a leaf of a ref whose value nothing reads is left out:
    it cannot fault, and reading a ref of several leaves for one of them
    reads them all.  An object built in the heap that nothing reads is
    left out as well, which no program can see; one built in a region stays,
    since it takes some of the region's memory.

    Where a load goes, for a field of the object [s] whose case enters
    block [T]:

    - Down only, to blocks [T] dominates: right before the first
      instruction of a block that reads the field, or before the block's
      terminator.
    - Not past a point that may collect, a call included, where the field
      is live and [s] is not: the load stands right before that point.  So
      [s], and what only its other fields reach, is in no root map that it
      would not be in with the loads on the edge.
    - Not past a region's entry or leave where the field is live after it:
      a value belongs to the regions open where it is defined.
    - One load for each group of uses that no other group's path meets.
      Where the block of one load could reach the block of another, or its
      own again, without passing [T], one load in the block that dominates
      them takes their place.  So no path runs a field's load twice for
      one run of the match, and none moves into a loop.

    So on every path a field is loaded at most once, where the edge loaded
    it always once.  A field nothing reads is not loaded: first a block
    parameter that is dead, a loop's that is only passed back to itself
    included, is dropped with its arguments, since passing a field there is
    no use of it.  A switch whose one case is known without a test and
    passes nothing becomes a jump, so naming its subject there is no use
    either.

    A case reached by more than one edge, and one on a constant object,
    keep their loads on the edge.

    No join gains a parameter and no edge a different argument except by
    a new name for a load of the same field, so no parameter becomes
    trivial (Trivial_parameters).

    The input is a checker verdict and the output is checked again, the
    constructor behind each load included ([Ssa_check.Built]).  The off
    switch [Keep_loads] returns the verdict it is given; the differential
    test runs both. *)

type switch = Sink | Keep_loads

(** [program switch layout names checked]: under [Sink], the program
    [checked] holds with its loads moved, validated again; [names] is the
    program's supply, which names the copies of a load. *)
val program :
  switch ->
  Layout.t ->
  Core_name.supply ->
  Ssa_check.t ->
  (Ssa_check.t, Ssa_check.failure) result
