(** Value_numbering: a value the program has already is not computed again.

    Down the dominator tree of each function, the pass keeps what holds at
    each place, and rewrites what it makes needless:

    - an operation, an integer operation or a conversion of the operands of
      one before it on every path is that one's result;
    - a read of a ref's leaf or of an array's or vector's element gives what
      the last read or write of that place gave or stored, where no path
      between may have written the place (Written_places);
    - a constructor case takes the payload leaves that an earlier case of the
      same object took, and takes only the others from the object;
    - a switch on a value that a case above it settles is a jump, and so is one
      on an object built above it, whose payload leaves it takes from the
      construction.

    What is left out is a repeat of a computation that has already run on
    every path to it without a fault, so no fault, write or call is dropped
    or moved.  A value found in a region is not used after its leave.

    An operation repeated only to pass its result, each time to another call,
    block or run of operands, stays: it computes the value where it is read,
    in the step that a move of the one result would take.  So does a
    comparison that no case above settles, which a branch makes in its own
    step.

    What it saves is the step of each computation left out and of each branch;
    what it costs is a value kept in the frame from its first use to its last,
    over the calls between.  The input is a checker verdict and the output is
    checked again; the checker cannot know that a place was not written
    between, which rests on Written_places.  The off switch [Compute_again]
    returns the verdict it is given. *)

type switch = Reuse_values | Compute_again

(** [program switch objects checked]: the program [checked] holds with its functions
    rewritten as above, checked again, or the first invariant the result
    breaks (a compiler error). *)
val program :
  switch -> Separate_objects.switch -> Ssa_check.t -> (Ssa_check.t, Ssa_check.failure) result
