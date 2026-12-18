(** Regular: the check that the datatypes of one [datatype] declaration
    are regular (design 6, "Recursive datatypes are regular"), so that
    monomorphization makes finitely many instances of them.

    A use of one of the declaration's datatypes in a constructor's
    argument passes each of its type arguments on to a parameter of the
    datatype it names: unchanged when the argument is a parameter alone,
    grown when the argument holds a parameter inside a larger type.  The
    declaration is regular unless a chain of passes leads from a parameter
    back to itself through a grown one.  Datatypes declared before it
    cannot name it, so only the declaration's own uses are followed. *)

(** A grown pass on a chain back to its parameter. *)
type growth = {
  constructor : Constructor.t;  (** whose argument holds [use] *)
  use : Types.t;
      (** the use of one of the declaration's datatypes that passes
          [parameter] on grown *)
  parameter : Types.t;  (** a parameter of [constructor]'s datatype *)
}

type verdict = {
  growth : growth option;
      (** the first grown pass on a chain back to its parameter, in the
          order of the datatypes, their constructors and the uses in each
          argument, or [None] when the declaration is regular *)
  visited : int;
      (** the parts of the constructors' arguments the walk met, counted
          each time: a part an abbreviation shares is walked only the
          first time, so this stays linear in the declaration (design 6),
          which a counting test checks *)
}

(** [check datatypes] decides whether the datatypes of one declaration are
    regular, each constructor's scheme quantifying its datatype's
    parameters (Infer). *)
val check : Typed_tree.datatype_declaration list -> verdict
