(** Known_ranges: the work on integers that their ranges show to change
    nothing, left out.

    The range of each integer value is known from the types of what it is
    computed from, the constants and the operations (Interval), and from
    the comparisons that hold where it is read.  No stage before this one
    asks what a value can be: each writes every test, extension and wide
    computation that its rule asks for, and here

    - a comparison with one possible outcome is that outcome, and an
      operation that cannot fault and has one possible result is that
      constant, so a switch on either is a jump;
    - a check of a value for a build's field that every value passes is
      dropped, and a conversion that every value survives becomes one that
      takes no step ([Always_fits]);
    - a conversion of a widened number reads the number that was widened,
      or is that number where it goes back to its type;
    - an [i64] whose range fits [int], computed from such values and read
      only where an [int] serves, is computed as an [int] (Narrowing);
    - a quotient and a remainder by a power of two that round down are a
      shift and an and;
    - a product by a constant is a shift for a power of two, a sum for 2, or
      its other operand for 1; a product divided by a constant is one
      product or one quotient, where one constant divides the other; and an
      [i64] calculation of [int]s that is brought back to [int] is the
      checked one at [int], which overflows where the conversion did;
    - two additions of constants are one, where the first cannot overflow
      and nothing else reads it: the one overflows where the second did;
    - a product that cannot overflow has no test for it ([Low_product]), and
      a number shifted right by 32 and cut to 32 bits is its high word
      ([Keep_high_word]).

    What the rewrites leave unread is dropped where it cannot fault.  A
    computation that can fault for some value of its operands' ranges keeps
    its fault: none is dropped, and none moves past another effect.

    - a test that a loop's counter equals the bound it counts to is one of
      their order, whose branch the loop can take as it goes on
      (Emit.block_order).

    A range is a fact of a value at a place: that of a block's parameter
    joins those of its arguments.  Where an edge comes from later in the
    walk, a loop's, the parameter keeps the side that no jump back moves it
    past, and never passes a bound that it counts to (Counters); else it
    has its type's range.  So one pass over the function in reverse
    postorder is enough.

    The input is a checker verdict and the output is checked again.  The
    checker does not know ranges: that an [Always_fits] conversion or a
    dropped test is right rests on Interval, which the differential test
    holds to the evaluator and an exhaustive test to every value of small
    types.  A wrong one could give a wrong number, never an invalid image:
    the runtime checks every image and every access by itself.  The off
    switch [Ignore_ranges] returns the verdict it is given. *)

type switch =
  | Use_ranges
  | Ranges_without_counters  (** nothing is known of what a jump back passes *)
  | Ignore_ranges

(** Whether the constant in the index of an element of two bytes, and in that
    of a byte of a byte string, is added by the step that loads or stores it,
    which then costs no step ([Constants_in_steps]), or before it
    ([Constants_apart], the off switch).  Only a sum that cannot overflow is
    taken in: the step has no such fault.  The
    bit position of a byte becomes its index too. *)
type addresses = Constants_in_steps | Constants_apart

(** [program switch addresses names checked]: the program [checked] holds with its
    functions rewritten as above, checked again, or the first invariant
    the result breaks (a compiler error).  [names] numbers the program's
    values. *)
val program :
  switch -> addresses -> Core_name.supply -> Ssa_check.t -> (Ssa_check.t, Ssa_check.failure) result
