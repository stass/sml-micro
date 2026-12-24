(** Forwarding: what a ref holds is not loaded again after a join or in the
    next round of a loop, where the paths there tell it.

    A read gives what the last read or write of its place gave or stored.
    Value_numbering finds it where one block above holds it for every path.
    Here each path to the read is followed on its own, to a read, a write or
    the making of the ref or of the object that holds it flat, and a join that
    the paths meet at takes the value as a parameter, as in

    {v val () = if !x > limit then x := limit else ()   ... !x ... v}

    where one arm has stored [limit] and the other has just loaded [x].  A
    loop's header is a join too, so a ref that no round writes is loaded on the
    way into the loop, and one that a round writes is passed on.

    A load is put on a path only on the way into a loop, and only where the
    first round comes to the read, by tests that the constants it starts with
    settle, so no path loads more often than before.  Everywhere else a path
    without the value leaves the read as it is.  The path ends, with nothing
    known, at an instruction that may write the place (Written_places), at one
    that defines the object, and at the leave of a region, whose values end
    there.

    No read of a ref faults, so no fault moves.  A value held longer keeps no
    object alive that was not: until the read that is left out, the program
    held the object read from, and the place in it held the value.

    It runs after Flat_refs, so that the fields of an object, which are never
    one place, are apart.  Elements of arrays are not followed.  What it
    costs is a slot for each value from where it was loaded or stored to its
    last use.  The input is a checker verdict and the output is checked again;
    that a place was not written between rests on Written_places.  The off
    switch [Read_after_joins] returns the verdict it is given. *)

type switch = Follow_paths | Read_after_joins

val program :
  switch ->
  Separate_objects.switch ->
  Core_name.supply ->
  Ssa_check.t ->
  (Ssa_check.t, Ssa_check.failure) result
