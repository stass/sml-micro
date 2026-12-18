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
  parameters : Types.t list;
      (** the parameters of [constructor]'s datatype, in order, by which a
          diagnostic names the variables of [use] as the declaration does *)
  use : Types.t;
      (** the use of one of the declaration's datatypes that passes
          [parameter] on grown *)
  parameter : Types.t;  (** a parameter of [constructor]'s datatype *)
}

(** [growth datatypes] is the first grown pass on a chain back to its
    parameter, in the order of [datatypes], their constructors and the
    uses in each argument, or [None] when the declaration is regular.
    [datatypes] are the datatypes of one declaration, each constructor's
    scheme quantifying its datatype's parameters (Infer). *)
val growth : Typed_tree.datatype_declaration list -> growth option
