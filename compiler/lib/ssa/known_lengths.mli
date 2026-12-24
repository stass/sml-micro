(** Known_lengths: the length of an array or a vector, read once or known.

    A length never changes, so a second read of it gives what the first
    gave, and

    - the length of a constant vector, of an array made of a constant count
      and of a vector frozen from either is that constant.  A count held in a
      variable is no better than a read: to stay past the array's making it
      needs a slot of its own, and a move into it;
    - a read that another read of the same value dominates is the value of
      that one;
    - a read that a loop makes on every pass, of a value from outside the
      loop, is made at the end of the block that dominates the loop's header,
      so once also where the loop makes no pass.  It reads no memory that a
      program writes, and it cannot fault.

    A length read before a loop keeps a slot over it, so none leaves a loop
    that makes a call which may run the function again (Recursion): the slot
    would be kept once for each activation.  Nor does one move in a function
    with a build open from one block to the next, which admits no other
    instruction.

    It runs before Known_ranges, which settles the tests on a constant
    length.  The input is a checker verdict and the output is checked
    again. *)

type switch =
  | Reuse_lengths  (** a length is read once, or not at all where it is constant *)
  | Read_each_time  (** the off switch: every length is read where it is written *)

(** [program switch checked]: the program [checked] holds with its lengths
    known as above, checked again, or the first invariant the result breaks
    (a compiler error); the verdict given, under [Read_each_time]. *)
val program : switch -> Ssa_check.t -> (Ssa_check.t, Ssa_check.failure) result
