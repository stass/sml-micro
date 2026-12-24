(** Sinking: work done where a path first needs it, instead of on the
    match's edge or above the branch that decides, so a path that never needs
    it never does it.

    What moves cannot fault, allocates nothing and reads nothing a program
    can change: the payload leaves a constructor case's edge passes from an
    object, which the case has shown its constructor built; and among the
    instructions a length, a comparison, arithmetic that has no fault at its
    type, a conversion that has none, and a constructor that lies in slots.
    Every other instruction stays where it is, an object built in a region
    among them, which takes some of the region's memory.  What gives only
    values that nothing reads is left out first (Dead_values).

    The fields of a case that one edge alone enters are first loads at the
    head of its block.  A case reached by more than one edge, and one on a
    constant object, keep their loads on the edge.  Then work goes

    - down, on each path to the first instruction or terminator that reads
      its result;
    - not past a point that may collect, a call of a function that may
      included, unless all it reads is live there for another use: so no
      object is in a root map that it would not be in with the work in its
      place;
    - not past a region's entry or leave where the result is read after it: a
      value belongs to the regions open where it is defined; nor past a step
      of a build, which admits no other work while it is open; nor past the
      freezing of an array, whose length is no array's after it;
    - into a block only where every edge into it passes the work on, so none
      moves into a loop, and each path does it at most once for one run of
      the place it left.  Where paths that did it apart meet, the block takes
      the result as a parameter; an edge from a block with several ways to go
      to one that others enter gets a block of its own, taken out again if
      nothing is put there.

    A match's load goes to its first uses.  Other work leaves its block only
    where a path is spared it or where one place takes it.  No work is copied
    to more than four places.  A result that an
    exit passes keeps its name, so its work has one place or stays.

    A load that would leave the block of its match stays beside one that
    does not, where the two are of neighboring fields and three words at the
    most: one step can load them all, where two paths apart take one each.

    A field nothing reads is not loaded.  A switch whose one case is known
    without a test and passes nothing becomes a jump, so naming its subject
    there is no use.

    No parameter it adds is left trivial (Trivial_parameters).

    The input is a checker verdict and the output is checked again, the
    constructor behind each load included ([Ssa_check.Built]).  The off
    switch [Keep_places] returns the verdict it is given; the differential
    test runs both. *)

(** All of the above ([Sink]); the loads of a match alone, on however many
    paths that do not meet and above those that do, none a parameter of a
    block or beside a neighbor, and past a whole build that does not read
    them ([Sink_loads]), for a frame that is near full,
    since other work can hold two operands where it held one result; or
    nothing. *)
type switch = Sink | Sink_loads | Keep_places

(** [program switch layout names checked]: the program
    [checked] holds with its work moved as [switch] says, validated again; [names] is the
    program's supply, which names the copies of a result. *)
val program :
  switch ->
  Layout.t ->
  Core_name.supply ->
  Ssa_check.t ->
  (Ssa_check.t, Ssa_check.failure) result
