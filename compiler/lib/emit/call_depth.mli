(** Call_depth: how many words of a process's stack the calls of a program can
    occupy at once.

    A frame takes the slots its function declares.  A call that returns puts one
    word, the frame record, into a slot of its caller, and the callee's frame
    begins at the next; the caller's frame below stays.  A tail call puts the
    callee's frame in the place of the caller's.  Nothing else makes a frame.
    Both kinds are read from the encoded instructions, so what the bound counts
    is what a process does. *)

(** The bounds of every function of one program. *)
type t

(** [of_program program functions shapes]: [functions] are those that [program]
    was emitted from and [shapes] the image's.  A call through a function value
    may enter the code of each closure that has a shape in the image and the
    type of a function value that the calling function calls: a closure keeps
    its type from where it is built to where it is called, so no other can be
    there. *)
val of_program : Emit.program -> Ssa_ir.func list -> Layout.shapes -> t

(** A call that comes back to a function that waits for it, so that nothing
    bounds how many frames stand. *)
type unbounded = {
  caller : Core_name.func;
  place : Place.t;
  through_value : bool;
      (** the call is through a function value; it comes back only where the value
          is a certain one of those that it may be *)
}

type depth = {
  words : int;
      (** with no [unbounded], the most words that the calls occupy, which no run
          exceeds.  Otherwise what the calls that come back to no waiting
          function occupy: a part of the need, and no bound. *)
  frames : Core_name.func list;
      (** the functions whose frames stand when that is reached, the first the
          lowest *)
  unbounded : unbounded option;
}

(** [from t entry] is the depth of a process that starts at the function whose ID
    is [entry]. *)
val from : t -> int -> depth
