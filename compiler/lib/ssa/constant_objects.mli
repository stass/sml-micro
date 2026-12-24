(** Constant_objects: the objects that a function builds of constants alone,
    built by the compiler.

    A construction whose payload leaves are all constants gives the same
    immutable object each time, and no operation of the language tells one
    from another of the same contents.  So it is an object of the image, as
    a top-level value's are: each use of the object is a constant, and no step
    builds it and no heap holds it.  One made of such objects is one too, so a
    list of literals is whole in the image.  Equal ones are one object, over
    the program and with those of its top-level values.

    A construction stays
    - where it is placed in a region, whose memory a program can see run out;
    - where an exit passes its value, which keeps the name of what it
      passes;
    - where its values lie in slots: its words are loaded once and not at
      each use.  An object may hold it still.

    It runs before Load_sinking, whose loads name the object they read.

    The input is a checker verdict and the output is checked again.  The off
    switch [Build_each] returns the verdict it is given. *)

type switch = Hold_in_image | Build_each

(** [program switch layout checked]: the program [checked] holds with its
    functions rewritten as above and the objects they name after its own,
    checked again, or the first invariant the result breaks (a compiler
    error). *)
val program :
  switch -> Layout.t -> Ssa_check.t -> (Ssa_check.t, Ssa_check.failure) result
