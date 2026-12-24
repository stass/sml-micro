(** Flat_refs: the refs that live only in the object that holds them, each
    stored as a word or more of that object.

    A program that writes a record with a ref in it, as in
    [datatype node = End | Node of {value : int, next : node ref}], has two
    objects for a node: one of the payload, and one for the contents of the
    ref.  Where the whole program only reads and writes the ref through the
    node, no value is the ref itself, and its contents can take the ref's
    place in the payload.  A read of the ref is then a load of a field, and a
    write of it a store into one.

    A ref field of a constructor is flat when all of this holds in every
    function of the program:

    - each construction places its object in the heap and takes there a ref
      that the same function made in the heap, and makes again before each
      time the construction runs, so that each ref goes into one object: made
      outside a loop, it could go into all that the loop makes.  What else
      uses the ref is a read or a write of it after the construction;
    - each ref that a match takes from the field is only read and written.

    Any other use leaves the field a ref: passed on, compared, captured,
    stored or returned, a ref is a value of its own.

    The datatype keeps its representation, and the constructor must be the
    only one of it that has an object, so that no program asks such an object
    for a tag.

    It runs before Sinking, which can carry a ref that a match takes through a
    join. *)

type switch =
  | Store_flat  (** a ref that lives only in its object is a field of it *)
  | Keep_objects  (** every ref in a payload is an object *)

(** [program switch layout checked]: [checked] with its flat refs, checked
    again, and the layout of its objects. *)
val program :
  switch -> Layout.t -> Ssa_check.t -> (Ssa_check.t * Layout.t, Ssa_check.failure) result
