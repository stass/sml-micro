(** Value: the values of the reference evaluator (Eval).  Type-only:
    Eval builds them, Value_text shows them.

    A value carries no type: the typed tree has every type the evaluator
    needs at the node that needs it.  An integer is exact and lies within
    the range of its integer type (Integer_arithmetic), whatever that type
    is.  A float is its pattern, which names its own format, since a
    pattern is read only with its width.  A tuple, a record and [()] are
    one kind of value, as in SML: its fields in Types' label order, the
    tuple's components in order, none for [()].  A value holds no label:
    typing decided each field's position.  [true], [false], [nil]
    and [::] are constructors like any declared one; [x :: xs] holds the
    pair [(x, xs)].  A function holds what applying it needs.

    A constructed value, a vector and a function value are objects: each
    holds a [stamp] no other object of the same run of the evaluator
    (Eval.program) holds, so two such values are one object exactly when
    their stamps are equal.  Lowering keys its constant objects by stamp,
    so an object's identity is a number, never its structure. *)

type t =
  | Integer of Exact.t
  | Float of Float_pattern.t
      (** a float as its bit pattern (design 8, "Reference evaluator") *)
  | Char of Source_text.character
  | String of Source_text.t
  | Record of t iarray
      (** the fields in Types' label order, each at its position
          (Typed_tree.position) *)
  | Constructed of { con : Constructor.t; arg : t option; stamp : int }
      (** a datatype's value; [ref v] is a [Ref], never a [Constructed] *)
  | Ref of cell
  | Array of slots
  | Vector of { elements : t iarray; stamp : int }
      (** an immutable vector (design 4, "Vectors"), its elements in index
          order; the evaluator builds it whole, never through an array
          (design 8, "What may run") *)
  | Function of { func : func; stamp : int }

(** A ref cell (design 4): a location whose contents [:=] replaces.  A
    location is its record: two refs are the same location exactly when
    they hold the same record, so sharing in a value is the sharing of
    its cells. *)
and cell = { mutable contents : t }

(** An array (design 4): locations, one per index, whose contents
    [Array.update] replaces.  As a ref's cell, an array is its record, so
    two arrays are the same exactly when they hold the same record, the
    empty ones included. *)
and slots = { slots : t array }

and func =
  | Closure of { rules : Typed_tree.rule list; env : env }
      (** [fn rules], with the scope it was evaluated in *)
  | Recursive of {
      group : Typed_tree.function_binding list;
      env : env;  (** the scope around the group *)
      name : Value_var.t;  (** which function of the group *)
      supplied : t list;
          (** the curried arguments applied so far, first first; fewer
              than the function's clauses take *)
    }
      (** a function of a [fun] group, or of [val rec] *)
  | Constructor_function of Constructor.t
      (** a constructor that takes an argument, as a value *)
  | Primitive_function of Primitive.t
      (** a primitive (design 8, "Primitives") at the type of its use *)

(** The values bound in a scope, by binder. *)
and env = t Binder_map.t
