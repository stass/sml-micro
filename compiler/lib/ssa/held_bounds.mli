(** Held_bounds: the loops that leave where a value falls to a constant,
    turned so that their test can close them.

    An instruction that compares and branches is taken where a value is
    below another, so a loop that goes on while [x >= c] leaves by it and
    comes back to it with a jump.  Here the constant below [c] is held in a
    parameter of the loop's header, passed on unchanged by each jump back,
    and the loop goes on while [c - 1 < x]: the branch is taken to the
    loop, so the order of the blocks can write the test last
    (Emit.block_order).  [x > c] holds [c] itself.  A pass that ends in the
    block before the test saves its jump back; the entry loads the constant
    and jumps to the test, so a loop of few passes runs more steps.

    A loop is turned where
    - its header ends in such a test of an integer, and the other arm
      leaves the loop;
    - one instruction loads the held constant, so [x >= 0] stays: -1 takes
      two;
    - only jumps enter the header, since only a jump passes an argument;
    - no pass makes a call: across one the constant would lengthen the
      frame, to save one step beside the call's own.
    Where the header is the function's entry, a new entry jumps to it.

    It runs after Branch_fusion, whose [Compare_branch] it reads, so it
    leaves a program with none as it is.  The input is a checker verdict
    and the output is checked again; the held parameter is a trivial one
    (Trivial_parameters), which no later pass removes. *)

type switch = Hold_bounds | Keep_tests

(** [program switch layout names checked]: the program [checked] holds with
    its loops turned as above, checked again, or the first invariant the
    result breaks (a compiler error); the verdict given, under
    [Keep_tests].  [names] numbers the program's values. *)
val program :
  switch -> Layout.t -> Core_name.supply -> Ssa_check.t -> (Ssa_check.t, Ssa_check.failure) result
