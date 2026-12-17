(** The core IR (design 8, "Core IR"): the program from lowering to the
    conversion to SSA, and, before any pass of design 8 step 3, the core
    program of design 5.  It names no slot, tag or instruction.

    Every value is a leaf (Core_type); a tuple, a record or [unit] is a
    sequence of leaves in component order.  Every variable has exactly one
    definition: a function's parameter, a binding, or a pattern.  A use
    follows its definition in the same function and inside the block the
    definition lies in, and names the very variable the definition made
    (Core_name), as a datatype leaf names the very instance the program
    declares.  Functions are known code: a call names its
    function, and nothing is built.  Bindings run in order, the order of
    evaluation of the source.  These invariants, and that every operand is
    used at its own type, are stated and checked by Core_check; nothing
    else may assume them of a program Core_check has not accepted.

    This is the IR of first-order code.  Function values with their
    captures, object types, floats, regions and marks join it with the
    features that bring them, and match compilation adds its switches. *)

(** The constructor at [index] (from 0, in declaration order) of a
    datatype instance the program declares. *)
type constructor = { datatype : Core_type.datatype; index : int }

(** A constant: a scalar, or a constructor applied to constants, one for
    each payload leaf.  An integer's value is exact; Core_check refuses
    one its type does not hold. *)
type constant =
  | Integer of { integer : Types.integer; value : Exact.t }
  | Bool of bool
  | Char of Source_text.character
  | Constructed of { constructor : constructor; payload : constant list }

type operand = Var of Core_name.var | Constant of constant

type computation =
  | Operation of {
      operation : Infix.operation;
      at : Core_type.leaf;
      left : operand;
      right : operand;
    }
      (** an operation of design 4 at the leaf type [at], whose operands
          are both of that type; it defines one leaf, of type [at] for
          arithmetic and [bool] for a comparison.  Equality is at a
          scalar or at a datatype instance whose constructors carry no
          payload (a nullary enumeration). *)
  | Call of { callee : Core_name.func; arguments : operand list }
      (** a direct call: the arguments are the callee's parameter leaves,
          and it defines the callee's result leaves *)
  | Construct of { constructor : constructor; payload : operand list }
      (** the constructor applied to its payload leaves; it defines one
          leaf of the datatype instance *)
  | Match of { subjects : operand list; rules : rule list }
      (** the first rule whose patterns match the subjects runs; it
          defines the leaves of that rule's block result.  There is at
          least one rule.  The rules cover every value, which the match
          check established on the source and Core_check does not check
          again (design 8, "Core IR"). *)

(** A binding defines [defined] by [computation], which [span] locates in
    the source. *)
and binding = {
  defined : Core_name.var list;
  computation : computation;
  span : Span.t;
}

(** Bindings in order, then the leaves the block results in. *)
and block = { bindings : binding list; result : operand list }

(** One pattern for each subject leaf, and the block the rule runs. *)
and rule = { patterns : pattern list; body : block }

and pattern =
  | Pat_wildcard
  | Pat_constant of constant
  | Pat_constructor of { constructor : constructor; payload : pattern list }
      (** one pattern for each payload leaf *)
  | Pat_bind of { var : Core_name.var; pattern : pattern }
      (** binds the leaf to [var], which must also match [pattern]: a
          plain variable pattern has [Pat_wildcard] *)

(** A function: its parameter leaves, the types of its result leaves and
    its body.  Every function is closed: it uses only its parameters and
    what its body defines. *)
type func = {
  name : Core_name.func;
  parameters : Core_name.var list;
  results : Core_type.leaf list;
  body : block;
}

type constructor_declaration = {
  constructor_name : string;  (** for listings *)
  payload_types : Core_type.leaf list;
}

(** A datatype instance with its constructors in declaration order. *)
type datatype_declaration = {
  declared : Core_type.datatype;
  constructors : constructor_declaration list;
}

type program = {
  datatypes : datatype_declaration list;
  functions : func list;
}
