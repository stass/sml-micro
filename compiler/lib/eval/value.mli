(** Value: the values of the reference evaluator (Eval).  Type-only:
    Eval builds them, Value_text shows them.

    A value carries no type: the typed tree has every type the evaluator
    needs at the node that needs it.  An integer is exact and lies within
    the range of its integer type (Integer_arithmetic), whatever that type
    is.  A float is its pattern, which names its own format, since a
    pattern is read only with its width.  A tuple, a record and [()] are one kind of value, as in SML: a
    tuple is the record with labels [1] to [n], [()] the record with no
    field, and fields stand in Types' label order.  [true], [false], [nil]
    and [::] are constructors like any declared one; [x :: xs] holds the
    pair [(x, xs)].  A function holds what applying it needs. *)

type t =
  | Integer of Exact.t
  | Float of Float_pattern.t
      (** a float as its bit pattern (design 8, "Reference evaluator") *)
  | Char of Source_text.character
  | String of Source_text.t
  | Record of t Ast.field list
  | Constructed of { con : Constructor.t; arg : t option }
  | Function of func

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
  | Primitive_function of { primitive : Primitive.t; ty : Types.t }
      (** a primitive (design 8, "Primitives"), with the function type
          its use has: an overload's operand type is read from it *)

(** The values bound in a scope, by binder. *)
and env = t Binder_map.t
